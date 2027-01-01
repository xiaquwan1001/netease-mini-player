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

  test('pause/resume/seek 的回包按请求意图覆写缓存里还没刷新的字段', () {
    expect(
      RegExp(
        r'"pause"\s*->\s*\{[^}]*stateMap\(c,\s*playingOverride\s*=\s*false\)',
        dotAll: true,
      ).hasMatch(source),
      isTrue,
      reason: 'c.pause() 是异步命令, 立刻 stateMap(c) 读到旧的 playing=true',
    );
    expect(
      RegExp(
        r'"resume"\s*->\s*\{[^}]*stateMap\(c,\s*playingOverride\s*=\s*true\)',
        dotAll: true,
      ).hasMatch(source),
      isTrue,
      reason: 'c.play() 是异步命令, 立刻 stateMap(c) 读到旧的 playing=false',
    );
    expect(
      RegExp(
        r'"seek"\s*->\s*\{[^}]*c\.seekTo\(target\)[^}]*stateMap\(c,\s*positionOverride\s*=\s*target\)',
        dotAll: true,
      ).hasMatch(source),
      isTrue,
      reason: 'c.seekTo 后立刻读 c.currentPosition 还是旧位置, 进度条会弹回',
    );
    expect(
      RegExp(
        r'"volume"\s*->\s*\{[^}]*stateMap\(c,\s*volumeOverride\s*=\s*v\)',
        dotAll: true,
      ).hasMatch(source),
      isTrue,
      reason: 'setUserVolume / c.volume = v 是异步命令, 立刻 stateMap(c) 读到旧 volume',
    );
  });
}
