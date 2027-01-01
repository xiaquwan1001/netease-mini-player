import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/image_io.dart';

void main() {
  tearDown(() {
    AppSettings.instance.imageSaveDir = '';
  });

  test('桌面默认图片目录: Linux ~/Pictures/MiniNCM, Windows %USERPROFILE%', () {
    expect(
      defaultImageSaveDir(env: const {'HOME': '/home/u'}, windows: false),
      '/home/u/Pictures/MiniNCM',
    );
    expect(
      defaultImageSaveDir(
        env: const {'USERPROFILE': r'C:\Users\u'},
        windows: true,
      ),
      r'C:\Users\u\Pictures\MiniNCM',
    );
  });

  test('自定义目录优先, 空白/纯空格回落默认', () {
    expect(
      resolveImageSaveDir(
        configured: ' /data/my pics ',
        env: const {'HOME': '/home/u'},
        windows: false,
      ),
      '/data/my pics',
    );
    expect(
      resolveImageSaveDir(
        configured: '   ',
        env: const {'HOME': '/home/u'},
        windows: false,
      ),
      '/home/u/Pictures/MiniNCM',
    );
  });

  test('AppSettings.imageSaveDir 写入时去空白, 纯空白等同未设置', () {
    final s = AppSettings.instance;
    s.imageSaveDir = '  /data/my pics  ';
    expect(s.imageSaveDir, '/data/my pics');
    s.imageSaveDir = '   ';
    expect(s.imageSaveDir, '');
  });

  test('saveImageBytes 在桌面写入设置里的自定义目录', () async {
    final tmp = await Directory.systemTemp.createTemp('ncm-image-save');
    addTearDown(() async {
      AppSettings.instance.imageSaveDir = '';
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });
    AppSettings.instance.imageSaveDir = tmp.path;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      final path = await saveImageBytes(
        Uint8List.fromList(const [1, 2, 3]),
        filename: 'a.png',
      );
      expect(path, '${tmp.path}/a.png');
      expect(File(path).readAsBytesSync(), const [1, 2, 3]);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
