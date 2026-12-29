import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/platform_capabilities.dart';

const _available = (
  protocolVersion: PlatformCapabilities.protocolVersion,
  supported: true,
);

PlatformCapabilities _ios(PlatformHostProbe probe) =>
    PlatformCapabilities(platform: TargetPlatform.iOS, probe: probe);

Matcher _unsupported(
  UnsupportedReason reason, [
  PlatformAlternative? alternative,
]) => isA<PlatformUnsupported>()
    .having((r) => r.reason, 'reason', reason)
    .having((r) => r.alternative, 'alternative', alternative);

Matcher _failed(PlatformFailureKind kind, {required bool retryable}) =>
    isA<PlatformFailed>()
        .having((r) => r.kind, 'kind', kind)
        .having((r) => r.retryable, 'retryable', retryable);

void main() {
  for (final (platform, desktop, apple, commands, background) in [
    (TargetPlatform.android, false, false, false, true),
    (TargetPlatform.linux, true, false, true, true),
    (TargetPlatform.windows, true, false, true, true),
    (TargetPlatform.iOS, false, true, false, false),
    (TargetPlatform.macOS, true, true, false, true),
  ]) {
    test('$platform: 桌面壳、快捷键、桌面命令和后台策略先于宿主声明', () async {
      final probed = <PlatformCapability>[];
      final caps = PlatformCapabilities(
        platform: platform,
        probe: (target, capability) {
          expect(target, platform);
          probed.add(capability);
          return _available;
        },
      );
      expect(caps.isDesktop, desktop);
      expect(caps.isApple, apple);
      final policy = {
        PlatformCapability.desktopShell: desktop,
        PlatformCapability.desktopShortcuts: desktop,
        PlatformCapability.desktopCommands: commands,
        PlatformCapability.backgroundPlayback: background,
        PlatformCapability.pickFile: true,
      };
      final invoked = <PlatformCapability>[];
      for (final MapEntry(:key, :value) in policy.entries) {
        final result = await caps.request<String>(key, () async {
          invoked.add(key);
          return PlatformOk(key.name);
        });
        if (value) {
          expect(
            result,
            isA<PlatformOk<String>>().having((r) => r.value, 'value', key.name),
          );
        } else {
          expect(result, _unsupported(UnsupportedReason.platform));
        }
      }
      final allowed = policy.keys.where((key) => policy[key]!);
      expect(probed, orderedEquals(allowed));
      expect(invoked, orderedEquals(allowed));
    });
  }

  test('未支持的平台不视为桌面，也不发探测', () async {
    final caps = PlatformCapabilities(
      platform: TargetPlatform.fuchsia,
      probe: (_, _) => fail('unexpected probe'),
    );
    expect(caps.isDesktop, isFalse);
    expect(
      await caps.probe(PlatformCapability.openUrl),
      _unsupported(UnsupportedReason.platform),
    );
  });

  test('缺插件、旧版和新版协议均不调用操作；宿主恢复后重新探测', () async {
    var version = -1;
    var calls = 0;
    final caps = _ios((_, _) async {
      if (version == -1) throw MissingPluginException();
      return (protocolVersion: version, supported: true);
    });
    Future<PlatformResult<int>> call() => caps.request<int>(
      PlatformCapability.download,
      () => PlatformOk(++calls),
    );

    expect(await call(), _unsupported(UnsupportedReason.missingPlugin));
    for (final delta in [-1, 1]) {
      version = PlatformCapabilities.protocolVersion + delta;
      expect(await call(), _unsupported(UnsupportedReason.protocolMismatch));
    }
    expect(calls, 0);
    version = PlatformCapabilities.protocolVersion;
    expect(await call(), isA<PlatformOk<int>>());
    expect(calls, 1);
  });

  test('能力缺失仅提示替代路径，凭据、活动页绝不提示外跳', () async {
    final probed = <PlatformCapability>[];
    final caps = _ios((_, capability) {
      probed.add(capability);
      return (
        protocolVersion: PlatformCapabilities.protocolVersion,
        supported: false,
      );
    });
    const alternatives = {
      PlatformCapability.loginWeb: PlatformAlternative.qrLogin,
      PlatformCapability.embeddedMv: PlatformAlternative.openUrl,
      PlatformCapability.share: PlatformAlternative.copyImage,
      PlatformCapability.openWebPage: null,
      PlatformCapability.webCookie: null,
      PlatformCapability.credentialBackend: null,
      PlatformCapability.updatePackage: null,
    };
    for (final entry in alternatives.entries) {
      final result = await caps.request<void>(
        entry.key,
        () => fail('unexpected action'),
      );
      expect(result, _unsupported(UnsupportedReason.unavailable, entry.value));
    }
    expect(probed, orderedEquals(alternatives.keys));
  });

  test('探测成功后插件消失或协议改变，仍返回可处理的原因和替代路径', () async {
    final caps = _ios((_, _) => _available);
    const mv = PlatformCapability.embeddedMv;
    expect(await caps.probe(mv), isA<PlatformOk<void>>());
    expect(
      await caps.request<void>(mv, () async => throw MissingPluginException()),
      _unsupported(
        UnsupportedReason.missingPlugin,
        PlatformAlternative.openUrl,
      ),
    );
    expect(
      await caps.request<void>(
        mv,
        () => throw PlatformException(code: 'protocol_mismatch'),
      ),
      _unsupported(
        UnsupportedReason.protocolMismatch,
        PlatformAlternative.openUrl,
      ),
    );
  });

  test('适配器显式返回不支持时也标出替代路径；成功的 false 不是取消', () async {
    final caps = _ios((_, _) => _available);
    expect(
      await caps.request<void>(
        PlatformCapability.share,
        () => const PlatformUnsupported(UnsupportedReason.unavailable),
      ),
      _unsupported(
        UnsupportedReason.unavailable,
        PlatformAlternative.copyImage,
      ),
    );
    expect(
      await caps.request<bool>(
        PlatformCapability.credentialBackend,
        () => const PlatformOk(false),
      ),
      isA<PlatformOk<bool>>().having((r) => r.value, 'value', isFalse),
    );
  });

  test('只有明确的操作取消才是 cancelled，拒绝、无处理程序与探针异常不是取消', () async {
    final caps = _ios((_, _) => _available);
    const pick = PlatformCapability.pickFile;
    Future<PlatformResult<String>> error(String code) => caps.request<String>(
      pick,
      () async => throw PlatformException(code: code),
    );
    expect(
      await caps.request<String>(pick, () => const PlatformCancelled()),
      isA<PlatformCancelled>(),
    );
    expect(await error('cancelled'), isA<PlatformCancelled>());
    expect(
      await error('permission_denied'),
      _failed(PlatformFailureKind.denied, retryable: false),
    );
    expect(
      await error('no_handler'),
      _failed(PlatformFailureKind.noHandler, retryable: false),
    );
    expect(
      await error('unknown'),
      _failed(PlatformFailureKind.hostError, retryable: false),
    );
    final broken = _ios((_, _) => throw PlatformException(code: 'cancelled'));
    expect(
      await broken.probe(pick),
      _failed(PlatformFailureKind.hostError, retryable: false),
    );
  });

  test('保留显式失败及其可重试性；超时不自动重试', () async {
    const failure = PlatformFailed(
      PlatformFailureKind.notReady,
      retryable: true,
    );
    final caps = _ios((_, _) => _available);
    expect(
      await caps.request<String>(PlatformCapability.dataDir, () => failure),
      same(failure),
    );
    var attempts = 0;
    final timeout = await caps.request<void>(
      PlatformCapability.loginWeb,
      () async {
        attempts++;
        throw TimeoutException('timeout');
      },
    );
    expect(timeout, _failed(PlatformFailureKind.timeout, retryable: true));
    expect(attempts, 1);
  });
}
