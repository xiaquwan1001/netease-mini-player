import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;

import 'file_platform.dart';
import 'i18n/i18n.dart';

/// 复制图片到系统剪贴板失败: [message] 已经是面向用户的友好文案, 不暴露底层栈.
class ClipboardImageException implements Exception {
  const ClipboardImageException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一条可执行的剪贴板写入命令(便于单测断言候选顺序/参数).
class ClipboardImageCommand {
  const ClipboardImageCommand(this.label, this.executable, this.arguments);

  /// 给日志/提示看的工具名(wl-copy / xclip / powershell).
  final String label;
  final String executable;
  final List<String> arguments;
}

typedef ClipboardImageProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

/// Linux 下的候选剪贴板命令: Wayland 优先 `wl-copy`, X11 优先 `xclip`, 另一条兜底.
///
/// 用 `/bin/sh -c` 而不是直接 `Process.start`: 两个工具拿到选区后都会 fork 到后台
/// 常驻, 若它们的 stdout/stderr 仍连着 Dart 的管道, `Process` 的管道会一直不关闭,
/// 读流/等退出就可能卡住。这里把输出重定向到 `/dev/null`、从文件/标准输入读 PNG,
/// shell 只等工具父进程退出, 结果确定且不会挂起。
@visibleForTesting
List<ClipboardImageCommand> linuxClipboardImageCommands({
  required Map<String, String> environment,
  required String imagePath,
}) {
  const wlScript = r'wl-copy --type image/png < "$1" >/dev/null 2>&1';
  const xclipScript =
      r'xclip -selection clipboard -t image/png -i "$1" >/dev/null 2>&1';
  final wl = ClipboardImageCommand('wl-copy', '/bin/sh', [
    '-c',
    wlScript,
    'sh',
    imagePath,
  ]);
  final xclip = ClipboardImageCommand('xclip', '/bin/sh', [
    '-c',
    xclipScript,
    'sh',
    imagePath,
  ]);
  final wayland =
      (environment['WAYLAND_DISPLAY'] ?? '').isNotEmpty ||
      (environment['XDG_SESSION_TYPE'] ?? '').toLowerCase() == 'wayland';
  final x11 = (environment['DISPLAY'] ?? '').isNotEmpty;
  if (x11 && !wayland) return [xclip, wl];
  return [wl, xclip];
}

/// Windows 下用 PowerShell 把 PNG 文件读进剪贴板(STA 线程是 WinForms 剪贴板前提).
@visibleForTesting
String windowsClipboardImageScript(String imagePath) {
  final escaped = imagePath.replaceAll("'", "''");
  return "\$ErrorActionPreference = 'Stop'; "
      'Add-Type -AssemblyName System.Windows.Forms; '
      'Add-Type -AssemblyName System.Drawing; '
      "\$img = [System.Drawing.Image]::FromFile('$escaped'); "
      'try { [System.Windows.Forms.Clipboard]::SetImage(\$img) } '
      'finally { \$img.Dispose() }';
}

/// 把 PNG 字节真正写进桌面系统剪贴板(图片数据, 不是文本).
///
/// - Linux: 依次尝试 `wl-copy`(Wayland) 与 `xclip`(X11), 任一成功即返回;
/// - Windows: PowerShell + WinForms `Clipboard.SetImage`;
/// - Apple: 直接传给宿主，不创建临时文件或调用桌面命令;
/// - 桌面命令失败抛 [ClipboardImageException], 调用方直接展示其文案即可。
Future<void> copyImageToClipboard(
  Uint8List png, {
  FilePlatform? files,
  @visibleForTesting Map<String, String>? environment,
  @visibleForTesting bool? isLinux,
  @visibleForTesting bool? isWindows,
  @visibleForTesting Directory? tempDirectory,
  @visibleForTesting ClipboardImageProcessRunner? runProcess,
}) async {
  if (png.isEmpty) {
    throw ClipboardImageException(tr('图片为空, 无法复制'));
  }
  final host = files ?? FilePlatform.current;
  if (host.isApple) {
    return (await host.copyImage(png)).requireValue();
  }
  final linux = isLinux ?? host.isLinux;
  final windows = isWindows ?? host.isWindows;
  final runner = runProcess ?? host.runProcess;

  final tmp = File(
    '${(tempDirectory ?? Directory.systemTemp).path}/'
    'minincm_clipboard_${DateTime.now().microsecondsSinceEpoch}.png',
  );
  try {
    await tmp.writeAsBytes(png, flush: true);
    if (linux) {
      final commands = linuxClipboardImageCommands(
        environment: environment ?? Platform.environment,
        imagePath: tmp.path,
      );
      var lastDetail = '';
      for (final command in commands) {
        try {
          final result = await runner(
            command.executable,
            command.arguments,
          ).timeout(const Duration(seconds: 10));
          if (result.exitCode == 0) return;
          lastDetail =
              '${command.label} exit=${result.exitCode}: '
              '${result.stderr.toString().trim()}';
          debugPrint('[clipboard] $lastDetail');
        } on ProcessException catch (e) {
          lastDetail = '${command.label}: ${e.message}';
          debugPrint('[clipboard] $lastDetail');
        } on TimeoutException {
          lastDetail = '${command.label}: timeout';
          debugPrint('[clipboard] $lastDetail');
        }
      }
      debugPrint('[clipboard] all Linux commands failed: $lastDetail');
      throw ClipboardImageException(
        tr('复制图片到剪贴板失败, 请确认系统已安装 wl-clipboard (wl-copy) 或 xclip'),
      );
    }
    if (windows) {
      try {
        final result = await runner('powershell', [
          '-NoProfile',
          '-STA',
          '-Command',
          windowsClipboardImageScript(tmp.path),
        ]).timeout(const Duration(seconds: 10));
        if (result.exitCode == 0) return;
        debugPrint(
          '[clipboard] powershell exit=${result.exitCode}: '
          '${result.stderr.toString().trim()}',
        );
      } on ProcessException catch (e) {
        debugPrint('[clipboard] powershell: ${e.message}');
      } on TimeoutException {
        debugPrint('[clipboard] powershell: timeout');
      }
      throw ClipboardImageException(tr('复制图片到剪贴板失败: 系统剪贴板不可用'));
    }
    throw ClipboardImageException(tr('当前平台不支持复制图片到剪贴板'));
  } finally {
    try {
      if (await tmp.exists()) await tmp.delete();
    } on Object {
      // 临时文件清理失败不影响复制结果
    }
  }
}
