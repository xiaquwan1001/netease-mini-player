import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;

/// 能力按操作分别探测。例如能打开外链不代表能安全地承载登录页。
enum PlatformCapability {
  dataDir,
  credentialBackend,
  loginWeb,
  webCookie,
  openWebPage,
  openUrl,
  download,
  pickFile,
  pickDirectory,
  saveImage,
  copyImage,
  share,
  embeddedMv,
  desktopShell,
  desktopShortcuts,
  desktopCommands,
  backgroundPlayback,
  updatePackage,
}

/// 仅供提示，未执行也不保证可用；调用方仍须校验前提（如安全存储）和用户意愿。
enum PlatformAlternative { qrLogin, openUrl, copyImage }

enum UnsupportedReason {
  platform,
  unavailable,
  missingPlugin,
  protocolMismatch,
}

enum PlatformFailureKind { denied, noHandler, notReady, timeout, hostError }

/// 由适配器显式返回，不能从 null、false 或异常推断用户放弃了操作。
sealed class PlatformResult<T> {
  const PlatformResult();
}

final class PlatformOk<T> extends PlatformResult<T> {
  const PlatformOk(this.value);

  final T value;
}

final class PlatformCancelled extends PlatformResult<Never> {
  const PlatformCancelled();
}

final class PlatformUnsupported extends PlatformResult<Never> {
  const PlatformUnsupported(this.reason, {this.alternative});

  final UnsupportedReason reason;
  final PlatformAlternative? alternative;
}

final class PlatformFailed extends PlatformResult<Never> {
  const PlatformFailed(this.kind, {required this.retryable});

  final PlatformFailureKind kind;
  final bool retryable;
}

/// 宿主适配器只报告当前操作的协议和可用性，不弹窗、不发起业务操作。
typedef PlatformHostProbe =
    FutureOr<({int protocolVersion, bool supported})> Function(
      TargetPlatform platform,
      PlatformCapability capability,
    );

/// 注入实际进程平台（不是 Flutter 的主题平台）和探针。平台策略是上限，
/// 即使宿主误报支持，也不能在 Apple 上执行 Linux/Windows 桌面命令。
final class PlatformCapabilities {
  const PlatformCapabilities({required this.platform, required this._probe});

  static const protocolVersion = 1;
  final TargetPlatform platform;
  final PlatformHostProbe _probe;

  bool get isDesktop => isDesktopTarget(platform);

  static bool isDesktopTarget(TargetPlatform platform) => switch (platform) {
    TargetPlatform.linux ||
    TargetPlatform.windows ||
    TargetPlatform.macOS => true,
    TargetPlatform.android ||
    TargetPlatform.iOS ||
    TargetPlatform.fuchsia => false,
  };

  bool get isApple =>
      platform == TargetPlatform.iOS || platform == TargetPlatform.macOS;

  /// 仅表示平台策略允许，不能据此推断宿主已实现；可用性由 [probe] 确认。
  bool allows(PlatformCapability capability) {
    if (platform == TargetPlatform.fuchsia) return false;
    return switch (capability) {
      PlatformCapability.desktopShell ||
      PlatformCapability.desktopShortcuts => isDesktop,
      PlatformCapability.desktopCommands =>
        platform == TargetPlatform.linux || platform == TargetPlatform.windows,
      PlatformCapability.backgroundPlayback => platform != TargetPlatform.iOS,
      _ => true,
    };
  }

  /// 探测成功只代表此刻可请求，不缓存插件缺失、宿主旧版等结论。
  Future<PlatformResult<void>> probe(PlatformCapability capability) =>
      request<void>(capability, () => const PlatformOk<void>(null));

  /// 先检查平台和宿主，再执行一次注入的操作。拒绝、取消或失败均不自动重试或外跳。
  Future<PlatformResult<T>> request<T>(
    PlatformCapability capability,
    FutureOr<PlatformResult<T>> Function() invoke,
  ) async {
    if (!allows(capability)) {
      return const PlatformUnsupported(UnsupportedReason.platform);
    }

    PlatformUnsupported unsupported(UnsupportedReason reason) =>
        PlatformUnsupported(
          reason,
          alternative: switch (capability) {
            PlatformCapability.loginWeb => PlatformAlternative.qrLogin,
            PlatformCapability.embeddedMv => PlatformAlternative.openUrl,
            PlatformCapability.share => PlatformAlternative.copyImage,
            _ => null,
          },
        );

    var invoking = false;
    try {
      final host = await _probe(platform, capability);
      if (host.protocolVersion != protocolVersion) {
        return unsupported(UnsupportedReason.protocolMismatch);
      }
      if (!host.supported) return unsupported(UnsupportedReason.unavailable);
      invoking = true;
      final result = await invoke();
      if (result case PlatformUnsupported(:final reason, alternative: null)) {
        return unsupported(reason);
      }
      return result;
    } on MissingPluginException {
      return unsupported(UnsupportedReason.missingPlugin);
    } on PlatformException catch (error) {
      // 探测不涉及用户交互。只认操作阶段的明确取消码，不透传宿主消息或详情。
      return switch (error.code) {
        'cancelled' when invoking => const PlatformCancelled(),
        'unsupported' => unsupported(UnsupportedReason.unavailable),
        'protocol_mismatch' => unsupported(UnsupportedReason.protocolMismatch),
        'permission_denied' || 'denied' => const PlatformFailed(
          PlatformFailureKind.denied,
          retryable: false,
        ),
        'no_handler' => const PlatformFailed(
          PlatformFailureKind.noHandler,
          retryable: false,
        ),
        'not_ready' => const PlatformFailed(
          PlatformFailureKind.notReady,
          retryable: true,
        ),
        'timeout' => const PlatformFailed(
          PlatformFailureKind.timeout,
          retryable: true,
        ),
        _ => const PlatformFailed(
          PlatformFailureKind.hostError,
          retryable: false,
        ),
      };
    } on TimeoutException {
      return const PlatformFailed(PlatformFailureKind.timeout, retryable: true);
    } on Exception {
      return const PlatformFailed(
        PlatformFailureKind.hostError,
        retryable: false,
      );
    }
  }
}
