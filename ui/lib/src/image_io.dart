import 'dart:io';

import 'package:flutter/services.dart';

import 'app_settings.dart';
import 'file_platform.dart';
import 'platform_is.dart' show usesDefaultTargetPlatformAndroid;
import 'i18n/i18n.dart';

/// 把图片字节保存到系统图库/图片目录, 返回保存位置(给用户看的文案用).
///
/// - Android: 走自建 `ncm/share` 通道的 `saveImage`(Kotlin 侧 MediaStore, 落到 Pictures/MiniNCM)
/// - Apple: 由系统面板或重新取得授权的宿主目录承接，不直接写文件
/// - Linux / Windows: 优先用设置里的 [AppSettings.imageSaveDir], 未设置时回落到
///   Linux `~/Pictures/MiniNCM` / Windows `%USERPROFILE%\\Pictures\\MiniNCM`
///
/// 单独成文件是**为了避免循环依赖**: `cover_art.dart`(看大图要保存)不能 import
/// `song_share.dart`(后者 import 了 cover_art).
const MethodChannel _shareChannel = MethodChannel('ncm/share');

/// 桌面默认图片保存目录(未设置自定义目录时使用).
///
/// 纯函数, 参数可注入便于单测(不读真实 HOME).
String defaultImageSaveDir({
  Map<String, String>? env,
  bool? windows,
  FilePlatform? files,
}) {
  final host = files ?? FilePlatform.current;
  if (windows == null && host.isApple) {
    return tr('保存时由系统选择');
  }
  final e = env ?? Platform.environment;
  final win = windows ?? host.isWindows;
  final home = win ? (e['USERPROFILE'] ?? '.') : (e['HOME'] ?? '.');
  return win ? '$home\\Pictures\\MiniNCM' : '$home/Pictures/MiniNCM';
}

/// 实际使用的桌面图片保存目录: 自定义目录优先(去空白后非空), 否则默认.
String resolveImageSaveDir({
  String? configured,
  Map<String, String>? env,
  bool? windows,
}) {
  final custom = (configured ?? '').trim();
  return custom.isEmpty
      ? defaultImageSaveDir(env: env, windows: windows)
      : custom;
}

Future<String> saveImageBytes(
  Uint8List bytes, {
  required String filename,
  FilePlatform? files,
}) async {
  final host = files ?? FilePlatform.current;
  if (host.isApple) {
    final directory = AppSettings.instance.imageSaveDir;
    return (await host.saveImage(bytes, filename, directory)).requireValue();
  }
  // 判据是 `platform_is.dart` 的 [usesDefaultTargetPlatformAndroid]: 那里刻意用框架的
  // `defaultTargetPlatform`, 好让「默认保存实现」回归测试用 `debugDefaultTargetPlatformOverride`
  // 跑到生产分支(见 test/detail_faces_test.dart)。
  if (files?.isAndroid ?? usesDefaultTargetPlatformAndroid) {
    final saved = await _shareChannel.invokeMethod<String>('saveImage', {
      'bytes': bytes,
      'filename': filename,
    });
    return saved ?? tr('系统图库');
  }
  if (!host.isLinux && !host.isWindows) {
    throw UnsupportedError(tr('系统暂不支持此操作'));
  }
  final dir = Directory(
    resolveImageSaveDir(
      configured: AppSettings.instance.imageSaveDir,
      windows: host.isWindows,
    ),
  );
  await dir.create(recursive: true);
  // 桌面各平台都接受 `/` 作为路径分隔符; 保持既有 `dir/filename` 拼接口径.
  final path = '${dir.path}/$filename';
  await File(path).writeAsBytes(bytes, flush: true);
  return path;
}
