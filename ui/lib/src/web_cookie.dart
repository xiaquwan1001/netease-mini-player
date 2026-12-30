import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show TargetPlatform, kIsWeb;
import 'package:flutter/services.dart';

import 'keystore.dart' show checkLoginStorage;
import 'platform_capabilities.dart';
import 'platform_is.dart' show isAndroidPlatform;
import 'rust/api_all.dart' as rust;

/// Apple v1：probe({capability}) → {protocolVersion: 1, supported: bool}。
/// loginWeb、webCookie → projectCookies、openWebPage 的探测与操作都走此通道，
/// 不借用系统外链 ncm/open。
const accountWebChannel = MethodChannel('ncm/auth');

/// 登录与活动页共用实际进程平台。已有三端的旧通道由此适配。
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
      if ((target == TargetPlatform.iOS || target == TargetPlatform.macOS) &&
          const {
            PlatformCapability.loginWeb,
            PlatformCapability.webCookie,
            PlatformCapability.openWebPage,
          }.contains(capability)) {
        final reply = await accountWebChannel
            .invokeMethod<Object?>('probe', {'capability': capability.name})
            .timeout(const Duration(seconds: 5));
        if (reply case {'protocolVersion': int version, 'supported': bool ok}) {
          return (protocolVersion: version, supported: ok);
        }
        throw PlatformException(code: 'protocol_mismatch');
      }
      final supported = switch (capability) {
        // 只表示可查询；是否安全由 checkLoginStorage 核对 Rust，宿主不能代答。
        PlatformCapability.credentialBackend => true,
        PlatformCapability.loginWeb => switch (target) {
          TargetPlatform.android => true,
          TargetPlatform.linux || TargetPlatform.windows =>
            await accountWebChannel.invokeMethod<Object?>('webViewAvailable') ==
                true,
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

/// 在可能等待宿主的探测前固定请求所属的账号；这里只读代次，不读凭据。
/// Rust 尚未就绪时不能把「未知」视为任意账号均可用。
Future<BigInt?> accountWebEpoch() async {
  try {
    return await rust.authEpoch();
  } catch (_) {
    // 桥尚未初始化也要关闭入口，不能向用户透传 FFI 细节。
    return null;
  }
}

/// Rust 当前会话是唯一事实源，WebView 只是投影。登出时只清登录键，
/// 保留设备指纹；打开活动页必须强制重写并核对登录键，不能打开匿名页。
class WebCookieProjector {
  static BigInt? _lastEpoch;
  static TargetPlatform? _lastPlatform;
  static int _generation = 0;
  static const _stale = PlatformFailed(
    PlatformFailureKind.notReady,
    retryable: true,
  );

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

  /// 先探测页面与投影，再读 Rust 会话；只给投影操作凭据，
  /// 页面操作只收调用方固定的官方地址。
  static Future<PlatformResult<void>> openAuthenticatedPage(
    PlatformCapabilities caps,
    Future<bool> Function() open,
  ) async {
    final gen = _generation;
    final epoch = await accountWebEpoch();
    return caps.request<void>(PlatformCapability.openWebPage, () async {
      // 迟到的页面探测不能反过来作废切号/注销刚发起的新投影。
      if (epoch == null || gen != _generation) return _stale;
      final projection = await _project(
        caps,
        requireLogin: true,
        expectedEpoch: epoch,
      );
      if (projection is! PlatformOk<void>) return projection;
      if (!await open()) {
        return const PlatformFailed(
          PlatformFailureKind.hostError,
          retryable: false,
        );
      }
      return const PlatformOk<void>(null);
    });
  }

  static Future<PlatformResult<void>> _project(
    PlatformCapabilities caps, {
    required bool requireLogin,
    BigInt? expectedEpoch,
  }) {
    final gen = ++_generation;
    return caps.request<void>(PlatformCapability.webCookie, () async {
      final storage = await checkLoginStorage(caps);
      if (storage is! PlatformOk<void>) return storage;
      if (gen != _generation) return _stale;
      final epoch = await rust.authEpoch();
      if (expectedEpoch != null && epoch != expectedEpoch) return _stale;
      if (!requireLogin &&
          epoch == _lastEpoch &&
          caps.platform == _lastPlatform) {
        return const PlatformOk<void>(null);
      }
      if (gen != _generation) return _stale;
      final cookie = await rust.sessionWebCookie();
      if (requireLogin && (cookie == null || cookie.isEmpty)) return _stale;
      // 读会话和写入 WebView 都可能跨越锁定；发送前和打开页面前分别核对。
      if (caps.isApple) {
        final current = await checkLoginStorage(caps);
        if (current is! PlatformOk<void>) return current;
      }
      if (await rust.authEpoch() != epoch || gen != _generation) return _stale;
      final ok = await accountWebChannel.invokeMethod<Object?>(
        'projectCookies',
        {'cookie': cookie, 'requireLogin': requireLogin},
      );
      if (ok != true) {
        return const PlatformFailed(
          PlatformFailureKind.hostError,
          retryable: false,
        );
      }
      if (expectedEpoch != null) {
        final current = await checkLoginStorage(caps);
        if (current is! PlatformOk<void>) return current;
      }
      if (await rust.authEpoch() != epoch || gen != _generation) return _stale;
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
