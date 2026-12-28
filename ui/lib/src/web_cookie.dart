import 'package:flutter/services.dart';

import 'platform_is.dart' show isAndroidPlatform;
import 'rust/api_all.dart' as rust;

/// Android WebView cookie 投影(问题 1): Rust 当前会话是唯一事实源, WebView 只是投影.
///
/// - 已登录/切号: [rust.sessionWebCookie] 返回合并设备指纹的当前 cookie,
///   Kotlin `CookieProjector.apply` 先只清登录键、再逐条注入 `music.163.com`;
/// - 登出/未登录: 返回 null, Kotlin 只清登录键, 保留设备指纹/`__remember_me`
///   (不再 `removeAllCookies`).
///
/// 投影按 Rust `auth_epoch` 去重: 登录/登出/切号/导入 cookie 时 Rust 代际 +1,
/// 登录/启动时失败不阻塞主流程。打开年度报告时强制重写并核对登录键, 失败不打开匿名页。
class WebCookieProjector {
  static const _channel = MethodChannel('ncm/auth');

  static BigInt? _lastEpoch;
  static int _generation = 0;

  static Future<bool> sync({bool requireLogin = false}) async {
    if (!isAndroidPlatform) return true;
    final gen = ++_generation;
    try {
      final epoch = await rust.authEpoch();
      if (!requireLogin && epoch == _lastEpoch) return true;
      final cookie = await rust.sessionWebCookie();
      // 并发投影: 以最后发起的一次为准(旧回包到达时丢弃, 不回写 _lastEpoch).
      if (gen != _generation) return false;
      final ok = await _channel.invokeMethod<bool>('projectCookies', {
        'cookie': cookie,
        'requireLogin': requireLogin,
      });
      if (ok != true || gen != _generation) return false;
      if (requireLogin && (cookie == null || await rust.authEpoch() != epoch)) {
        return false;
      }
      if (gen != _generation) return false;
      _lastEpoch = epoch;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 仅测试用: 清掉代际缓存与在飞序号.
  static void resetForTest() {
    _lastEpoch = null;
    _generation = 0;
  }
}
