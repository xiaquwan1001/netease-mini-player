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
/// 只有强制路径(打开年度报告 / 启动)才忽略缓存. 失败不抛, 不阻塞主流程.
class WebCookieProjector {
  static const _channel = MethodChannel('ncm/auth');

  static BigInt? _lastEpoch;
  static int _generation = 0;

  static Future<void> sync({bool force = false}) async {
    if (!isAndroidPlatform) return;
    final gen = ++_generation;
    try {
      final epoch = await rust.authEpoch();
      if (!force && epoch == _lastEpoch) return;
      final cookie = await rust.sessionWebCookie();
      // 并发投影: 以最后发起的一次为准(旧回包到达时丢弃, 不回写 _lastEpoch).
      if (gen != _generation) return;
      await _channel.invokeMethod<bool>('projectCookies', {'cookie': cookie});
      _lastEpoch = epoch;
    } catch (_) {
      // 投影失败不影响登录/切号/打开页面
    }
  }

  /// 仅测试用: 清掉代际缓存与在飞序号.
  static void resetForTest() {
    _lastEpoch = null;
    _generation = 0;
  }
}
