import 'package:flutter/services.dart';

import 'keystore.dart' show checkLoginStorage;
import 'platform_capabilities.dart';
import 'rust/api_all.dart' as rust;
import 'web_cookie.dart';
import 'i18n/i18n.dart';

/// 只向登录弹层或提示条提供本地文案，不携带底层错误详情。
class _LoginError implements Exception {
  _LoginError(this.message);
  final String message;

  @override
  String toString() => message;
}

/// 登录门面: 平台差异只出现在这一层。
///
/// Android / Linux / Windows 和通过探测的 Apple 宿主 = 内嵌官方网页授权页 → 交 Rust 落盘;
/// 桌面端同时还保留官方网页登录的**扫码通道**
/// (rust.loginQrCreate / loginQrCheck, 见 login_sheet.dart): 系统缺 WebKitGTK / WebView2
/// 时降级到扫码或导入 Cookie(UI 有明示文案), 不必让用户去命令行粘贴 cookie ——
/// MUSIC_U 是 HttpOnly, 系统浏览器里读不到.
///
/// 为什么不用原生登录接口(手机号/密码/验证码): 会返 8821 安全环境风险(见项目记忆),
/// 官方网页登录是已知的零风控路径; 桌面端的扫码正是**网页登录**那套通道
/// (/api/login/qrcode/unikey + client/login, weapi), 不是 App 原生登录族。
/// `ncm login-qr` 是同一实现的 headless 版本, 排障时可直接用。
class Auth {
  Auth({PlatformCapabilities? capabilities})
    : capabilities = capabilities ?? accountCapabilities;

  final PlatformCapabilities capabilities;

  // 旧宿主的通道约定，与是否提供扫码登录无关。
  static const _nullOnCancel = {
    TargetPlatform.android,
    TargetPlatform.linux,
    TargetPlatform.windows,
  };

  bool get isAndroid => capabilities.platform == TargetPlatform.android;

  /// 现有扫码、短信与手动导入只在已支持的桌面平台开放，不从非 Android 推断。
  bool get usesLoginSheet =>
      !isAndroid &&
      switch (capabilities.platform) {
        TargetPlatform.linux || TargetPlatform.windows => true,
        _ => false,
      };

  Future<void> requireLoginStorage() async {
    if (await checkLoginStorage(capabilities) is! PlatformOk<void>) {
      throw _LoginError(tr('安全存储不可用，暂时无法登录或切换账号'));
    }
  }

  Future<bool> webViewAvailable() async {
    if (await capabilities.probe(PlatformCapability.loginWeb)
        is! PlatformOk<void>) {
      return false;
    }
    return !capabilities.isApple ||
        await checkLoginStorage(capabilities) is PlatformOk<void>;
  }

  /// 仅旧宿主关闭登录页时返回 null；新宿主须明确发出 cancelled。
  /// 不向 UI 透传宿主消息、异常详情或原始凭据。
  Future<String?> loginWeb() async {
    if (capabilities.isApple) await requireLoginStorage();
    final epoch = capabilities.isApple ? await accountWebEpoch() : null;
    const stale = PlatformFailed(PlatformFailureKind.notReady, retryable: true);
    final result = await capabilities.request<String>(
      PlatformCapability.loginWeb,
      () async {
        // 宿主探测是异步的，等待期间可能已换号或锁定。
        if (capabilities.isApple &&
            (epoch == null ||
                await checkLoginStorage(capabilities) is! PlatformOk<void> ||
                await rust.authEpoch() != epoch)) {
          return stale;
        }
        final value = await accountWebChannel.invokeMethod<Object?>(
          'loginWeb',
          usesLoginSheet ? {'title': tr('登录网易云音乐')} : null,
        );
        if (value is String && value.trim().isNotEmpty) {
          if (epoch != null && await rust.authEpoch() != epoch) return stale;
          return PlatformOk(value);
        }
        if (value == null && _nullOnCancel.contains(capabilities.platform)) {
          return const PlatformCancelled();
        }
        return const PlatformFailed(
          PlatformFailureKind.hostError,
          retryable: false,
        );
      },
    );
    return switch (result) {
      PlatformOk(:final value) => value,
      PlatformCancelled() => null,
      PlatformUnsupported() => throw _LoginError(tr('当前平台不支持内嵌网页登录')),
      PlatformFailed(kind: PlatformFailureKind.denied) => throw _LoginError(
        tr('网页登录请求被拒绝'),
      ),
      PlatformFailed() => throw _LoginError(tr('未获取到登录态')),
    };
  }

  /// 把网页登录拿到的 cookie 与设备指纹合并后落盘(device_id 永久复用).
  /// 成功即按宿主能力把 Rust 当前会话投影到 WebView。
  Future<bool> commitCookie(String cookie, {bool Function()? isCurrent}) async {
    if (capabilities.isApple) await requireLoginStorage();
    if (isCurrent != null && !isCurrent()) return false;
    final ok = await rust.loginWithCookie(cookie: cookie);
    if (ok) await WebCookieProjector.sync(capabilities: capabilities);
    return ok;
  }

  /// 退出登录(换账号用): 清 Rust 侧登录凭据, 再把 WebView 投影同步成"未登录"
  /// (只删登录键); **保留设备指纹**(deviceId/_ntes_nuid/WNMCID/NMTID 不变).
  Future<bool> logout() async {
    final ok = await rust.logout();
    await WebCookieProjector.sync(capabilities: capabilities);
    return ok;
  }
}
