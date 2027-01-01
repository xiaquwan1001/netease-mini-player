import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'file_platform.dart';
import 'platform_capabilities.dart';
import 'platform_is.dart' show isAndroidPlatform;
import 'toast.dart' show showGlobalToast;

/// 选一个本地音频文件用于云盘上传, 返回**本地绝对路径**。
/// Apple 仅取消时返回 null，其他失败交给云盘页提示。
///
/// - Android: 走 `ncm/upload#pickAudio`(MainActivity 里 ACTION_OPEN_DOCUMENT),
///   原生侧把 content:// 复制到 cacheDir/cloud_upload/ 再返回路径 —— Rust 只认本地路径;
/// - Linux: 依次尝试 zenity / kdialog 的文件选择框(发行版通常至少有一个);
/// - Windows: 用 PowerShell 的 System.Windows.Forms.OpenFileDialog;
/// - Linux/Windows 没有可用选择器时仍返回 null。
Future<String?> pickAudioFile({FilePlatform? files}) async {
  if (kIsWeb) return null;
  final host = files ?? FilePlatform.current;
  if (host.isApple) {
    final result = await host.pickAudio();
    return result is PlatformCancelled ? null : result.requireValue();
  }
  if (files?.isAndroid ?? isAndroidPlatform) {
    const channel = MethodChannel('ncm/upload');
    final path = await channel.invokeMethod<String>('pickAudio');
    return (path == null || path.isEmpty) ? null : path;
  }
  if (host.isLinux) {
    final zenity = await _tryRun(host, 'zenity', [
      '--file-selection',
      '--title=选择要上传的音频',
      '--file-filter=音频文件 | *.mp3 *.flac *.m4a *.aac *.wav *.ogg',
    ]);
    if (zenity != null) return zenity;
    return _tryRun(host, 'kdialog', [
      '--getopenfilename',
      '.',
      '音频文件 (*.mp3 *.flac *.m4a *.aac *.wav *.ogg)',
    ]);
  }
  if (host.isWindows) {
    return _tryRun(host, 'powershell', [
      '-NoProfile',
      '-Command',
      r"Add-Type -AssemblyName System.Windows.Forms; $d = New-Object System.Windows.Forms.OpenFileDialog; $d.Filter = '音频文件|*.mp3;*.flac;*.m4a;*.aac;*.wav;*.ogg'; if ($d.ShowDialog() -eq 'OK') { Write-Output $d.FileName }",
    ]);
  }
  return null;
}

/// 选一个本地目录, 返回**绝对路径**(取消/不支持时 null)。
///
/// - Linux: 依次尝试 zenity / kdialog(与 [pickAudioFile] 同一份能力);
/// - Windows: PowerShell 的 System.Windows.Forms.FolderBrowserDialog;
/// - Android/Web: 返回 null(Android 图片固定走 MediaStore, 不支持自定义目录)。
Future<String?> pickDirectory({
  required String title,
  FilePlatform? files,
}) async {
  if (kIsWeb) return null;
  final host = files ?? FilePlatform.current;
  if (host.isApple) {
    // 设置页只接收路径或 null，失败需明确提示且不能覆盖旧设置。
    try {
      return (await host.pickDirectory(title)).requireValue();
    } on FileActionException catch (error) {
      if (!error.cancelled) showGlobalToast(error.toString(), isError: true);
      return null;
    }
  }
  if (host.isLinux) {
    final zenity = await _tryRun(host, 'zenity', [
      '--file-selection',
      '--directory',
      if (title.isNotEmpty) '--title=$title',
    ]);
    if (zenity != null) return zenity;
    return _tryRun(host, 'kdialog', [
      '--getexistingdirectory',
      '.',
      if (title.isNotEmpty) ...['--title', title],
    ]);
  }
  if (host.isWindows) {
    final safeTitle = title.replaceAll("'", "''");
    return _tryRun(host, 'powershell', [
      '-NoProfile',
      '-STA',
      '-Command',
      "Add-Type -AssemblyName System.Windows.Forms; "
          "\$d = New-Object System.Windows.Forms.FolderBrowserDialog; "
          "if ('$safeTitle' -ne '') { \$d.Description = '$safeTitle' }; "
          "if (\$d.ShowDialog() -eq 'OK') { Write-Output \$d.SelectedPath }",
    ]);
  }
  return null;
}

/// 跑一个系统对话框命令, 成功返回非空 stdout(第一行), 失败/取消返回 null。
Future<String?> _tryRun(
  FilePlatform host,
  String exe,
  List<String> args,
) async {
  try {
    final result = await host.runProcess(exe, args);
    if (result.exitCode != 0) return null;
    final text = (result.stdout as String).trim();
    if (text.isEmpty) return null;
    return text.split('\n').first.trim();
  } on ProcessException {
    return null;
  }
}
