import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/desktop_shell.dart';
import 'package:minincm/src/playback_lifecycle.dart';

void main() {
  for (final target in [
    TargetPlatform.iOS,
    TargetPlatform.macOS,
    TargetPlatform.linux,
    TargetPlatform.windows,
    TargetPlatform.android,
  ]) {
    testWidgets('$target: 只有 iOS 进入后台才暂停，只有 Linux 绑定托盘', (tester) async {
      var pauses = 0;
      var foregrounds = 0;
      final observer =
          PlaybackLifecycleController(
              platform: target,
              pauseForBackground: () async {
                pauses++;
              },
              onResumed: () => foregrounds++,
            )
            ..attach()
            ..attach();
      addTearDown(observer.detach);
      expect(DesktopShell.supports(target), target == TargetPlatform.linux);
      final change = tester.binding.handleAppLifecycleStateChanged;
      change(AppLifecycleState.inactive);
      change(AppLifecycleState.resumed);
      change(AppLifecycleState.inactive);
      change(AppLifecycleState.hidden);
      expect(pauses, 0);
      expect(foregrounds, 0);
      change(AppLifecycleState.paused);
      observer.didChangeAppLifecycleState(AppLifecycleState.paused);
      final ios = target == TargetPlatform.iOS;
      expect(pauses, ios ? 1 : 0);
      change(AppLifecycleState.hidden);
      change(AppLifecycleState.inactive);
      expect(foregrounds, 0);
      change(AppLifecycleState.resumed);
      expect(foregrounds, ios ? 1 : 0);
      change(AppLifecycleState.paused);
      expect(pauses, ios ? 2 : 0);
      observer.detach();
      change(AppLifecycleState.resumed);
      expect(foregrounds, ios ? 1 : 0);
    });
  }

  testWidgets('后台挂载首页时补处理已发生的 paused', (tester) async {
    var pauses = 0;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    final observer = PlaybackLifecycleController(
      platform: TargetPlatform.iOS,
      pauseForBackground: () async {
        pauses++;
      },
      onResumed: () {},
    )..attach();
    addTearDown(observer.detach);
    expect(pauses, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });
}
