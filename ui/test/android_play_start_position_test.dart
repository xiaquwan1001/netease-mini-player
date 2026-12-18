// 回归护栏: Android 续播起播位置必须走 Media3 的原子入口 setMediaItem(item, startMs)。
//
// 拆成 setMediaItem(item) + seekTo(startMs) + prepare() 时, 内部线程先应用新 timeline
// 再用 seekTo 携带的旧(空) timeline 解析位置失败 ⇒ resetInternal 把位置打回 0:
// 用户看到的是「记忆了位置, 却从开头出声, 进度条闪到记忆点又跳回开头」。
// 只读 Kotlin 源码文本, 不启动设备/编译。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final source = File(
    'android/app/src/main/kotlin/com/minincm/minincm/MainActivity.kt',
  ).readAsStringSync();

  test('play 用 setMediaItem(item, startMs) 原子带起播位置', () {
    expect(source.contains('c.setMediaItem(item, startMs)'), isTrue);
    expect(
      source.contains('c.seekTo(startMs)'),
      isFalse,
      reason: 'prepare 前后的裸 seekTo(startMs) 会被内部 resetInternal 打回 0',
    );
    expect(
      RegExp(r'c\.setMediaItem\(item\)\s*\n').hasMatch(source),
      isFalse,
      reason: '不许退回不带起播位置的 setMediaItem(item)',
    );
  });
}
