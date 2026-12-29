import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/clipboard_image.dart';
import 'package:minincm/src/file_pick.dart';
import 'package:minincm/src/file_platform.dart';
import 'package:minincm/src/image_io.dart';
import 'package:minincm/src/platform.dart';
import 'package:minincm/src/platform_capabilities.dart';
import 'package:minincm/src/song_share.dart';
import 'package:minincm/src/toast.dart';

const _channel = MethodChannel('ncm/files');
const _available = {
  'protocolVersion': PlatformCapabilities.protocolVersion,
  'supported': true,
};
const _url = 'https://cdn.invalid/test.wav';
final _bytes = Uint8List.fromList([1, 2, 3]);

Matcher _error(Matcher result) => isA<FileActionException>()
    .having((e) => e.result, 'result', result)
    .having(
      (e) => e.toString(),
      'sanitized',
      isNot(contains('private detail')),
    );

Matcher _failed(PlatformFailureKind kind) =>
    isA<PlatformFailed>().having((r) => r.kind, 'kind', kind);
TypeMatcher<PlatformUnsupported> _unsupported(UnsupportedReason reason) =>
    isA<PlatformUnsupported>().having((r) => r.reason, 'reason', reason);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  for (final platform in [TargetPlatform.iOS, TargetPlatform.macOS]) {
    group('$platform', () {
      late FilePlatform files;
      late List<MethodCall> calls;
      late List<String> processes;
      late Object? Function(MethodCall) handler;
      late Object? probe;

      setUp(() {
        calls = [];
        processes = [];
        probe = _available;
        files = FilePlatform(
          platform: platform,
          runProcess: (exe, args) async {
            processes.add(exe);
            fail('unexpected process: $exe');
          },
        );
        handler = (call) => fail('unexpected operation: ${call.method}');
        messenger.setMockMethodCallHandler(_channel, (call) async {
          calls.add(call);
          return call.method == 'probe' ? probe : handler(call);
        });
      });
      tearDown(() {
        messenger.setMockMethodCallHandler(_channel, null);
        AppSettings.instance.imageSaveDir = '';
        expect(processes, isEmpty);
      });

      Future<String> share() => SongShare.shareImage(
        _bytes,
        filename: 'card.png',
        text: 'caption',
        files: files,
        copyImage: (_) async => fail('unexpected clipboard fallback'),
      );
      Future<String> save() =>
          SongShare.saveImage(_bytes, filename: 'a.png', files: files);
      Future<void> copy() => copyImageToClipboard(_bytes, files: files);
      Future<String?> download() => PlatformBridge.download(
        url: _url,
        filename: 'ab/c:d.wav',
        userAgent: 'Test/1',
        files: files,
      );

      test('每项先探测，文件、保存、分享、剪贴板和下载全程不操作桌面文件', () async {
        AppSettings.instance.imageSaveDir = '/chosen';
        final temp = Directory.systemTemp;
        handler = (call) {
          switch (call.method) {
            case 'pickFile':
              expect(call.arguments, {
                'directory': '${temp.path}/cloud_upload',
              });
              return 'sample.wav';
            case 'pickDirectory':
              expect(call.arguments, {'title': 'pick'});
              return '/chosen';
            case 'copyImage':
              expect(call.arguments, {'bytes': _bytes});
              return true;
            case 'saveImage':
              expect(call.arguments, {
                'bytes': _bytes,
                'filename': 'a.png',
                'directory': '/chosen',
              });
              return 'chosen/a.png';
            case 'share':
              expect(call.arguments, {
                'bytes': _bytes,
                'filename': 'card.png',
                'text': 'caption',
              });
              return true;
            case 'download':
              expect(call.arguments, {
                'url': _url,
                'filename': 'ab_c_d.wav',
                'headers': {
                  'Referer': kMusic163Referer,
                  'User-Agent': 'Test/1',
                },
              });
              return 'saved.wav';
            default:
              fail('unknown operation');
          }
        };
        await IOOverrides.runZoned(
          () async {
            expect(defaultImageSaveDir(files: files), '保存时由系统选择');
            expect(
              await pickAudioFile(files: files),
              '${temp.path}/cloud_upload/sample.wav',
            );
            expect(await pickDirectory(title: 'pick', files: files), '/chosen');
            expect(await save(), 'chosen/a.png');
            await copy();
            expect(await share(), '已打开系统分享');
            expect(
              PlatformBridge.downloadMessage(await download()),
              '已保存到 saved.wav',
            );
          },
          getSystemTempDirectory: () => temp,
          createFile: (_) => fail('unexpected file'),
          createDirectory: (_) => fail('unexpected directory'),
        );
        expect(
          calls.map(
            (c) => c.method == 'probe'
                ? 'probe:${c.arguments['capability']}'
                : c.method,
          ),
          [
            for (final operation in [
              'pickFile',
              'pickDirectory',
              'saveImage',
              'copyImage',
              'share',
              'download',
            ]) ...['probe:$operation', operation],
          ],
        );
      });

      test('明确取消不报成功、不二次弹窗、不改写剪贴板', () async {
        handler = (_) => throw PlatformException(code: 'cancelled');
        expect(await pickAudioFile(files: files), isNull);
        expect(await files.pickDirectory(''), isA<PlatformCancelled>());
        expect(await share(), '操作已取消');
        for (final op in [save, copy, download]) {
          await expectLater(op(), throwsA(_error(isA<PlatformCancelled>())));
        }
        expect(calls, hasLength(12));
      });

      for (final missing in [false, true]) {
        test(missing ? '缺宿主不会改用桌面路径' : '拒绝授权不是取消，不换保存目录或回退', () async {
          if (missing) messenger.setMockMethodCallHandler(_channel, null);
          AppSettings.instance.imageSaveDir = '/expired';
          handler = (_) => throw PlatformException(
            code: 'permission_denied',
            message: 'private detail',
          );
          final result = missing
              ? _unsupported(UnsupportedReason.missingPlugin)
              : _failed(PlatformFailureKind.denied);
          expect(await files.pickDirectory(''), result);
          for (final op in [
            () => pickAudioFile(files: files),
            share,
            save,
            copy,
            download,
          ]) {
            await expectLater(op(), throwsA(_error(result)));
          }
          expect(calls, hasLength(missing ? 0 : 12));
          expect(AppSettings.instance.imageSaveDir, '/expired');
        });
      }

      testWidgets('目录选择兼容入口：仅取消静默，拒绝和缺宿主提示不同', (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            scaffoldMessengerKey: rootMessengerKey,
            home: const Scaffold(),
          ),
        );
        for (final (code, message) in [
          ('cancelled', null),
          ('denied', '访问被拒绝，请检查权限或重新授权'),
          ('unsupported', '系统暂不支持此操作'),
        ]) {
          handler = (_) => throw PlatformException(code: code);
          expect(await pickDirectory(title: 'pick', files: files), isNull);
          await tester.pumpAndSettle();
          if (message == null) {
            expect(find.byType(SnackBar), findsNothing);
          } else {
            expect(find.text(message), findsOneWidget);
          }
        }
      });

      test('协议不匹配与缺能力停止在探测阶段；分享提示替代操作而不执行', () async {
        for (probe in [
          null,
          {'protocolVersion': 0, 'supported': true},
        ]) {
          await expectLater(
            save(),
            throwsA(_error(_unsupported(UnsupportedReason.protocolMismatch))),
          );
        }
        probe = {..._available, 'supported': false};
        await expectLater(
          share(),
          throwsA(
            _error(
              _unsupported(UnsupportedReason.unavailable).having(
                (r) => r.alternative,
                'alternative',
                PlatformAlternative.copyImage,
              ),
            ),
          ),
        );
        expect(calls.map((c) => c.method), everyElement('probe'));
      });

      test('空值、失败标记、越界路径不能冒充取消或成功', () async {
        final invalid = throwsA(_error(_failed(PlatformFailureKind.hostError)));
        for (final name in [
          null,
          '',
          '..',
          '../escape',
          '/outside',
          'file:///x',
          'a\x00b',
        ]) {
          handler = (_) => name;
          await expectLater(pickAudioFile(files: files), invalid);
        }
        handler = (_) => false;
        await expectLater(share(), invalid);
        await expectLater(copy(), invalid);
        handler = (_) => null;
        await expectLater(download(), invalid);
        await expectLater(save(), invalid);
        expect(
          await files.pickDirectory(''),
          _failed(PlatformFailureKind.hostError),
        );
      });

      test('下载只交 HTTPS，不把错误详情传回界面', () async {
        for (final url in [
          'http://cdn.invalid/test',
          'file:///x',
          'https://u@cdn.invalid/x',
        ]) {
          await expectLater(
            PlatformBridge.download(url: url, filename: 'test', files: files),
            throwsA(_error(_failed(PlatformFailureKind.hostError))),
          );
        }
        expect(calls, isEmpty);
        handler = (_) =>
            throw PlatformException(code: 'timeout', message: 'private detail');
        await expectLater(
          download(),
          throwsA(_error(_failed(PlatformFailureKind.timeout))),
        );
      });
    });
  }

  for (final platform in [TargetPlatform.linux, TargetPlatform.windows]) {
    test('$platform：文件/目录选择器与 curl 仍走原命令', () async {
      final tmp = await Directory.systemTemp.createTemp('download-test');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final commands = <String>[];
      final files = FilePlatform(
        platform: platform,
        runProcess: (exe, args) async {
          commands.add(exe);
          return ProcessResult(1, 0, 'selection\n', '');
        },
      );
      expect(await pickAudioFile(files: files), 'selection');
      expect(await pickDirectory(title: 'test', files: files), 'selection');
      final saved = await IOOverrides.runZoned(
        () =>
            PlatformBridge.download(url: _url, filename: 'a.wav', files: files),
        createDirectory: (_) => tmp,
      );
      expect(saved, '${tmp.path}/a.wav');
      final picker = platform == TargetPlatform.linux ? 'zenity' : 'powershell';
      expect(commands, [picker, picker, 'curl']);
    });
  }

  test('Android 文件选择和下载仍走原通道', () async {
    final files = FilePlatform(
      platform: TargetPlatform.android,
      runProcess: (_, _) async => fail('unexpected process'),
    );
    const open = MethodChannel('ncm/open');
    const upload = MethodChannel('ncm/upload');
    const share = MethodChannel('ncm/share');
    messenger.setMockMethodCallHandler(share, (call) async {
      expect(call.arguments['bytes'], _bytes);
      return switch (call.method) {
        'saveImage' => 'gallery',
        'shareImage' => true,
        _ => fail('unexpected share method'),
      };
    });
    messenger.setMockMethodCallHandler(upload, (call) async {
      expect(call.method, 'pickAudio');
      return '/cache/sample.wav';
    });
    messenger.setMockMethodCallHandler(open, (call) async {
      expect(call.method, 'download');
      expect(call.arguments, {
        'url': _url,
        'filename': 'a_b.wav',
        'ua': 'Test/1',
      });
      return '123';
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(open, null);
      messenger.setMockMethodCallHandler(upload, null);
      messenger.setMockMethodCallHandler(share, null);
    });
    expect(
      await SongShare.shareImage(_bytes, filename: 'test.png', files: files),
      '已打开系统分享',
    );
    expect(
      await saveImageBytes(_bytes, filename: 'test.png', files: files),
      'gallery',
    );
    expect(
      PlatformBridge.downloadMessage('123', files: files),
      contains('Android'),
    );
    expect(await pickAudioFile(files: files), '/cache/sample.wav');
    expect(await pickDirectory(title: 'pick', files: files), isNull);
    expect(
      await PlatformBridge.download(
        url: _url,
        filename: 'a/b.wav',
        userAgent: 'Test/1',
        files: files,
      ),
      '123',
    );
  });
}
