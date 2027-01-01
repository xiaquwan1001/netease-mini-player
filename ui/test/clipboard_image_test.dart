import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/clipboard_image.dart';

void main() {
  test('Linux 候选顺序: Wayland 优先 wl-copy, 纯 X11 优先 xclip', () {
    final wayland = linuxClipboardImageCommands(
      environment: const {
        'WAYLAND_DISPLAY': 'wayland-0',
        'XDG_SESSION_TYPE': 'wayland',
        'DISPLAY': '',
      },
      imagePath: '/tmp/a.png',
    );
    expect(wayland.map((c) => c.label), ['wl-copy', 'xclip']);
    expect(wayland.first.arguments.first, '-c');
    expect(wayland.first.arguments.join(' '), contains('wl-copy'));
    expect(wayland.first.arguments.last, '/tmp/a.png');
    expect(wayland[1].arguments.join(' '), contains('xclip'));

    final x11 = linuxClipboardImageCommands(
      environment: const {'DISPLAY': ':0', 'WAYLAND_DISPLAY': ''},
      imagePath: '/tmp/a.png',
    );
    expect(x11.map((c) => c.label), ['xclip', 'wl-copy']);
  });

  test('Linux: 首个工具失败时回落第二个, 传进去的是 PNG 临时文件', () async {
    final tmp = await Directory.systemTemp.createTemp('clipboard-test');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final png = Uint8List.fromList(const [1, 2, 3, 4]);
    final calls = <List<String>>[];

    await copyImageToClipboard(
      png,
      environment: const {'WAYLAND_DISPLAY': 'wayland-0'},
      isLinux: true,
      isWindows: false,
      tempDirectory: tmp,
      runProcess: (executable, arguments) async {
        calls.add(arguments);
        final imagePath = arguments.last;
        expect(File(imagePath).readAsBytesSync(), png);
        if (calls.length == 1) {
          return ProcessResult(1, 1, '', 'wl-copy failed');
        }
        return ProcessResult(2, 0, '', '');
      },
    );

    expect(calls, hasLength(2));
    expect(calls[0].join(' '), contains('wl-copy'));
    expect(calls[1].join(' '), contains('xclip'));
    expect(tmp.listSync(), isEmpty, reason: '临时 PNG 在复制完成后必须清理');
  });

  test('Linux: 工具缺失(ProcessException)与全部失败都给友好文案', () async {
    final tmp = await Directory.systemTemp.createTemp('clipboard-test');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final png = Uint8List.fromList(const [1]);

    await expectLater(
      copyImageToClipboard(
        png,
        environment: const {},
        isLinux: true,
        isWindows: false,
        tempDirectory: tmp,
        runProcess: (executable, arguments) async =>
            throw ProcessException(executable, arguments, 'not found'),
      ),
      throwsA(
        isA<ClipboardImageException>().having(
          (e) => e.toString(),
          'message',
          contains('wl-clipboard'),
        ),
      ),
    );
  });

  test('Windows: 走 PowerShell STA Clipboard.SetImage, 结束后删掉临时 PNG', () async {
    final tmp = await Directory.systemTemp.createTemp('clipboard-win-test');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final png = Uint8List.fromList(const [9, 8, 7]);
    String? tempPath;

    await copyImageToClipboard(
      png,
      isLinux: false,
      isWindows: true,
      tempDirectory: tmp,
      runProcess: (executable, arguments) async {
        expect(executable, 'powershell');
        expect(arguments, contains('-STA'));
        final script = arguments.last;
        expect(script, contains('[System.Windows.Forms.Clipboard]::SetImage'));
        tempPath = RegExp(r"FromFile\('([^']+)'\)")
            .firstMatch(script)!
            .group(1)!;
        expect(File(tempPath!).readAsBytesSync(), png);
        return ProcessResult(0, 0, '', '');
      },
    );

    expect(tempPath, isNotNull);
    expect(File(tempPath!).existsSync(), isFalse);
  });

  test('Windows: PowerShell 非零退出给友好文案', () async {
    final tmp = await Directory.systemTemp.createTemp('clipboard-win-test');
    addTearDown(() => tmp.deleteSync(recursive: true));
    await expectLater(
      copyImageToClipboard(
        Uint8List.fromList(const [1]),
        isLinux: false,
        isWindows: true,
        tempDirectory: tmp,
        runProcess: (executable, arguments) async =>
            ProcessResult(0, 1, '', 'clipboard busy'),
      ),
      throwsA(
        isA<ClipboardImageException>().having(
          (e) => e.toString(),
          'message',
          contains('系统剪贴板不可用'),
        ),
      ),
    );
  });

  test('空图片与不支持的平台都有明确异常', () async {
    await expectLater(
      copyImageToClipboard(Uint8List(0), isLinux: true, isWindows: false),
      throwsA(isA<ClipboardImageException>()),
    );
    final tmp = await Directory.systemTemp.createTemp('clipboard-test');
    addTearDown(() => tmp.deleteSync(recursive: true));
    await expectLater(
      copyImageToClipboard(
        Uint8List.fromList(const [1]),
        isLinux: false,
        isWindows: false,
        tempDirectory: tmp,
      ),
      throwsA(
        isA<ClipboardImageException>().having(
          (e) => e.toString(),
          'message',
          contains('不支持'),
        ),
      ),
    );
  });
}
