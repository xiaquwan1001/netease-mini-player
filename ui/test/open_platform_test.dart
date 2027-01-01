import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:minincm/src/mv_playback.dart';
import 'package:minincm/src/platform.dart';
import 'package:minincm/src/platform_capabilities.dart';
import 'package:minincm/src/toast.dart';

const _open = MethodChannel('ncm/open');
const _mv = MethodChannel('ncm/mv');
const _url = 'https://media.invalid/video.mp4?test=1';
const _available = {
  'protocolVersion': PlatformCapabilities.protocolVersion,
  'supported': true,
};

Matcher _failed(PlatformFailureKind kind) =>
    isA<PlatformFailed>().having((e) => e.kind, 'kind', kind);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;
  late Object? Function(MethodCall) invoke;
  late Object? probe;

  setUp(() {
    calls = [];
    probe = _available;
    invoke = (_) => true;
    for (final channel in [_open, _mv]) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return call.method == 'probe' ? probe : invoke(call);
      });
    }
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(_open, null);
    messenger.setMockMethodCallHandler(_mv, null);
  });

  OpenPlatform host(TargetPlatform platform) => OpenPlatform(
    platform: platform,
    runProcess: (exe, args) async => fail('unexpected process: $exe'),
  );

  for (final platform in [TargetPlatform.iOS, TargetPlatform.macOS]) {
    group('$platform', () {
      final apple = host(platform);
      final mv = MvPlayback(host: apple);

      test('无内嵌时明确提供系统打开，点击仅向 openUrl 传 URL', () async {
        expect(mv.supportsInlinePlayback, isFalse);
        expect(
          await apple.capabilities.probe(PlatformCapability.embeddedMv),
          isA<PlatformUnsupported>().having(
            (r) => r.alternative,
            'alternative',
            PlatformAlternative.openUrl,
          ),
        );
        expect(calls, isEmpty);
        await mv.play(_url, 'title');
        expect(calls.map((c) => c.method), ['probe', 'openUrl']);
        expect(calls.first.arguments, {'capability': 'openUrl'});
        expect(calls.last.arguments, {'url': _url});
      });

      test('不接受非网页协议、相对地址或带用户信息的链接', () async {
        for (final url in [
          'file:///tmp/test',
          'relative',
          'https://test@media.invalid/',
        ]) {
          expect(await apple.openUrl(url), _failed(PlatformFailureKind.denied));
        }
        expect(calls, isEmpty);
      });

      test('缺插件、探测失败不调用打开，恢复后重新探测', () async {
        for (final (reply, reason) in [
          (null, UnsupportedReason.protocolMismatch),
          (
            {..._available, 'protocolVersion': 0},
            UnsupportedReason.protocolMismatch,
          ),
          ({..._available, 'supported': false}, UnsupportedReason.unavailable),
        ]) {
          probe = reply;
          expect(
            await apple.openUrl(_url),
            isA<PlatformUnsupported>().having(
              (r) => r.reason,
              'reason',
              reason,
            ),
          );
        }
        expect(calls.map((c) => c.method), ['probe', 'probe', 'probe']);
        probe = _available;
        invoke = (_) => throw MissingPluginException();
        expect(
          await apple.openUrl(_url),
          isA<PlatformUnsupported>().having(
            (r) => r.reason,
            'reason',
            UnsupportedReason.missingPlugin,
          ),
        );
        invoke = (_) => true;
        expect(await apple.openUrl(_url), isA<PlatformOk<void>>());
        expect(calls.last.method, 'openUrl');
      });

      for (final (code, result) in [
        ('cancelled', isA<PlatformCancelled>()),
        ('permission_denied', _failed(PlatformFailureKind.denied)),
        ('no_handler', _failed(PlatformFailureKind.noHandler)),
        ('timeout', _failed(PlatformFailureKind.timeout)),
      ]) {
        test('MV 外跳 $code 不重试、不吞错，允许页面回滚暂停', () async {
          invoke = (_) => throw PlatformException(code: code, message: _url);
          await expectLater(
            mv.play(_url, 'title'),
            throwsA(
              isA<OpenActionException>()
                  .having((e) => e.result, 'result', result)
                  .having(
                    (e) => e.toString(),
                    'sanitized',
                    isNot(contains(_url)),
                  ),
            ),
          );
          expect(calls.map((c) => c.method), ['probe', 'openUrl']);
        });
      }

      test('null / false 都不是打开成功或用户取消', () async {
        for (final value in [null, false]) {
          invoke = (_) => value;
          expect(
            await apple.openUrl(_url),
            _failed(PlatformFailureKind.hostError),
          );
        }
      });

      testWidgets('普通外链取消无提示，宿主缺失给明确提示，不抛未捕获异常', (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            scaffoldMessengerKey: rootMessengerKey,
            home: const Scaffold(),
          ),
        );
        invoke = (_) => throw PlatformException(code: 'cancelled');
        await PlatformBridge.openUrl(_url, host: apple);
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsNothing);
        // 保持 mock 接管通道；移除 handler 会把消息交给测试引擎，无法保证收到回执。
        messenger.setMockMethodCallHandler(_open, (call) async {
          calls.add(call);
          throw MissingPluginException();
        });
        await PlatformBridge.openUrl(_url, host: apple);
        await tester.pumpAndSettle();
        expect(calls.map((c) => c.method), ['probe', 'openUrl', 'probe']);
        expect(find.text('当前平台暂不支持此打开方式'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    });
  }

  test('Android 使用原 openUrl / play，不额外探测、不在内嵌失败后外跳', () async {
    final android = host(TargetPlatform.android);
    final mv = MvPlayback(host: android);
    expect(mv.supportsInlinePlayback, isTrue);
    await PlatformBridge.openUrl(_url, host: android);
    await mv.play(_url, 'title');
    expect(calls.last.arguments, {'url': _url, 'title': 'title'});
    invoke = (_) => throw PlatformException(code: 'denied');
    await expectLater(
      mv.play(_url, 'title'),
      throwsA(isA<OpenActionException>()),
    );
    expect(calls.map((c) => c.method), ['openUrl', 'play', 'play']);
  });

  test('Linux / Windows MV 只运行对应命令，非零退出不算成功', () async {
    for (final (platform, exe, argv) in [
      (TargetPlatform.linux, 'xdg-open', [_url]),
      (
        TargetPlatform.windows,
        'rundll32',
        ['url.dll,FileProtocolHandler', _url],
      ),
    ]) {
      var count = 0;
      final desktop = OpenPlatform(
        platform: platform,
        runProcess: (command, args) async {
          expect(command, exe);
          expect(args, argv);
          return ProcessResult(0, count++, '', '');
        },
      );
      await MvPlayback(host: desktop).play(_url, 'title');
      expect(
        await desktop.openUrl(_url),
        _failed(PlatformFailureKind.hostError),
      );
      expect(count, 2);
    }
    expect(calls, isEmpty);
  });
}
