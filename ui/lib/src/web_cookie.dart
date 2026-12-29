import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show TargetPlatform, kIsWeb;
import 'package:flutter/services.dart';

import 'keystore.dart' show checkLoginStorage;
import 'platform_capabilities.dart';
import 'platform_is.dart' show isAndroidPlatform;
import 'rust/api_all.dart' as rust;

const _channel = MethodChannel('ncm/auth');

/// 登录与活动页共用实际进程平台。已有三端的旧通道由此适配；Apple 只有
/// Rust 状态查询已接线，在安全 WebView 宿主就绪前不探用桌面通道。
PlatformCapabilities get accountCapabilities {
  final platform = switch (kIsWeb ? '' : Platform.operatingSystem) {
    _ when isAndroidPlatform => TargetPlatform.android,
    'ios' => TargetPlatform.iOS,
    'macos' => TargetPlatform.macOS,
    'linux' => TargetPlatform.linux,
    'windows' => TargetPlatform.windows,
    _ => TargetPlatform.fuchsia,
  };
  return accountCapabilitiesFor(platform);
}

/// 既有宿主适配，在不同测试机上也可明确指定要验证的进程平台。
PlatformCapabilities accountCapabilitiesFor(TargetPlatform platform) {
  return PlatformCapabilities(
    platform: platform,
    probe: (target, capability) async {
      final supported = switch (capability) {
        PlatformCapability.credentialBackend => true,
        PlatformCapability.loginWeb => switch (target) {
          TargetPlatform.android => true,
          TargetPlatform.linux || TargetPlatform.windows =>
            await _channel.invokeMethod<Object?>('webViewAvailable') == true,
          _ => false,
        },
        PlatformCapability.webCookie => target == TargetPlatform.android,
        _ => false,
      };
      return (
        protocolVersion: PlatformCapabilities.protocolVersion,
        supported: supported,
      );
    },
  );
}

/// Rust 当前会话是唯一事实源，WebView 只是投影。登出时只清登录键，
/// 保留设备指纹；打开活动页必须强制重写并核对登录键，不能打开匿名页。
class WebCookieProjector {
  static BigInt? _lastEpoch;
  static TargetPlatform? _lastPlatform;
  static int _generation = 0;

  static Future<bool> sync({
    bool requireLogin = false,
    PlatformCapabilities? capabilities,
  }) async {
    final caps = capabilities ?? accountCapabilities;
    if (!caps.isApple && caps.platform != TargetPlatform.android) return true;
    try {
      return await _project(caps, requireLogin: requireLogin)
          is PlatformOk<void>;
    } catch (_) {
      // 启动/登录后的投影是尽力而为，桥尚未初始化也不能影响 Rust 会话。
      return false;
    }
  }

  /// 先探测页面与投影，再读 Rust 会话；只给投影通道凭据，
  /// 页面通道只收调用方固定的官方地址。
  static Future<PlatformResult<void>> openAuthenticatedPage(
    PlatformCapabilities caps,
    Future<bool> Function() open,
  ) => caps.request<void>(PlatformCapability.openWebPage, () async {
    final projection = await _project(caps, requireLogin: true);
    if (projection is! PlatformOk<void>) return projection;
    if (!await open()) {
      return const PlatformFailed(
        PlatformFailureKind.hostError,
        retryable: false,
      );
    }
    return const PlatformOk<void>(null);
  });

  static Future<PlatformResult<void>> _project(
    PlatformCapabilities caps, {
    required bool requireLogin,
  }) {
    final gen = ++_generation;
    const stale = PlatformFailed(PlatformFailureKind.notReady, retryable: true);
    return caps.request<void>(PlatformCapability.webCookie, () async {
      final storage = await checkLoginStorage(caps);
      if (storage is! PlatformOk<void>) return storage;
      if (gen != _generation) return stale;
      final epoch = await rust.authEpoch();
      if (!requireLogin &&
          epoch == _lastEpoch &&
          caps.platform == _lastPlatform) {
        return const PlatformOk<void>(null);
      }
      if (gen != _generation) return stale;
      final cookie = await rust.sessionWebCookie();
      if (requireLogin && (cookie == null || cookie.isEmpty)) return stale;
      if (await rust.authEpoch() != epoch || gen != _generation) return stale;
      final ok = await _channel.invokeMethod<Object?>('projectCookies', {
        'cookie': cookie,
        'requireLogin': requireLogin,
      });
      if (ok != true) {
        return const PlatformFailed(
          PlatformFailureKind.hostError,
          retryable: false,
        );
      }
      if (await rust.authEpoch() != epoch || gen != _generation) return stale;
      _lastEpoch = epoch;
      _lastPlatform = caps.platform;
      return const PlatformOk<void>(null);
    });
  }

  static void resetForTest() {
    _lastEpoch = null;
    _lastPlatform = null;
    _generation = 0;
  }
}
