// P2-3 回归: home_page `_seekTo` 的回包守卫改用协调器 `playerEpoch`(显式状态回灌代际)。
//
// 两条都用真实 HomePage + 根布局 PlayerBarHost + mock `ncm/player` 通道:
// 1) 连续两次 seek 乱序返回: 后发起的(seq 更大)结果胜出, 先发起的晚到回包作废;
// 2) seek 在途时发生显式状态回灌(pause 落地 adopt): 旧 seek 回包必须作废。
//    旧实现只比 playGeneration —— 暂停不 bump playGeneration, 旧回包会把暂停态盖回播放中。
// 换歌在途后新曲 adopt 同样会 bump playerEpoch, 见 playback_coordinator_test 的
// 「换歌在途期间捕获的 playerEpoch 在换歌 adopt 后失效」。
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_shell.dart'
    show
        NcmRouteObserver,
        PlayerBarHost,
        modalRouteOpen,
        pageDepth,
        playerBarActions,
        playerBarData,
        playerBarSlot;
import 'package:minincm/src/home/home_page.dart';
import 'package:minincm/src/platform_is.dart' show debugForceAndroid;
import 'package:minincm/src/playback.dart';

const MethodChannel _channel = MethodChannel('ncm/player');

Map<String, Object?> _stateMap({
  int trackId = 42,
  bool playing = true,
  int positionMs = 50000,
  int durationMs = 200000,
}) => <String, Object?>{
  'trackId': trackId,
  'playing': playing,
  'positionMs': positionMs,
  'durationMs': durationMs,
  'volume': 1.0,
};

typedef _Handler = Future<Object?> Function(MethodCall call);

Future<void> _pumpHome(WidgetTester tester, _Handler handler) async {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, handler);
  tester.view.physicalSize = const Size(400, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  pageDepth.value = 0;
  modalRouteOpen.value = false;
  addTearDown(() {
    playerBarData.value = null;
    playerBarActions.value = null;
    playerBarSlot.value = null;
    pageDepth.value = 0;
    modalRouteOpen.value = false;
  });
  await tester.pumpWidget(
    MaterialApp(
      navigatorObservers: [NcmRouteObserver()],
      builder: (context, child) =>
          PlayerBarHost(content: child ?? const SizedBox.shrink()),
      home: const HomePage(),
    ),
  );
  await tester.pump();
  // 先跨一次 500ms 轮询, 把 mock 的播放态投成播放条(否则没有 Slider/播放键)
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
  expect(playerBarData.value, isNotNull, reason: 'mock 播放态应已投成播放条');
  expect(find.byType(Slider), findsOneWidget);
}

Future<void> _teardownHome(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, null);
}

// 和 Slider 一样先按下锁定当前播放，再提交精确的毫秒值。
void _seek(WidgetTester tester, double target) {
  final slider = tester.widget<Slider>(find.byType(Slider));
  slider.onChangeStart!(slider.value);
  slider.onChanged!(target);
  slider.onChangeEnd!(target);
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    debugForceAndroid = true;
    Playback.debugResetActionStateCache();
    Playback.debugResetUserAgentCache();
  });

  tearDown(() {
    debugForceAndroid = false;
    Playback.debugResetActionStateCache();
    Playback.debugResetUserAgentCache();
  });

  testWidgets('连续两次 seek 乱序返回: 后发起的 seek 胜出', (tester) async {
    final gates = <Completer<void>>[];
    var seekCalls = 0;
    Future<Object?> handler(MethodCall call) async {
      switch (call.method) {
        case 'state':
          return _stateMap(positionMs: 50000);
        case 'seek':
          final pos = (call.arguments as Map)['positionMs'] as int;
          final index = seekCalls++;
          await gates[index].future;
          return _stateMap(positionMs: pos);
        case 'dataDir':
          return null;
        default:
          return <String, Object?>{};
      }
    }

    final gate1 = Completer<void>();
    final gate2 = Completer<void>();
    gates.addAll([gate1, gate2]);
    await _pumpHome(tester, handler);
    addTearDown(() => _teardownHome(tester));

    _seek(tester, 1000);
    await _settle(tester);
    _seek(tester, 2000);
    await _settle(tester);
    expect(seekCalls, 2);

    gate2.complete();
    await _settle(tester);
    expect(playerBarData.value!.player.positionMs, BigInt.from(2000));

    gate1.complete();
    await _settle(tester);
    expect(
      playerBarData.value!.player.positionMs,
      BigInt.from(2000),
      reason: '先发起晚返回的旧 seek 回包不许盖掉后一次结果',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('seek 回包跨显式 adopt(暂停/继续)作废', (tester) async {
    var paused = false;
    final seekGate = Completer<void>();
    var seekStarted = 0;
    Future<Object?> handler(MethodCall call) async {
      switch (call.method) {
        case 'state':
          return _stateMap(playing: !paused, positionMs: 50000);
        case 'pause':
          paused = true;
          return _stateMap(playing: false, positionMs: 50000);
        case 'resume':
          paused = false;
          return _stateMap(playing: true, positionMs: 50000);
        case 'seek':
          seekStarted += 1;
          await seekGate.future;
          // 旧快照: 仍宣称播放中且位置是 seek 目标(发起于暂停前)
          return _stateMap(playing: true, positionMs: 12345);
        case 'dataDir':
          return null;
        default:
          return <String, Object?>{};
      }
    }

    await _pumpHome(tester, handler);
    addTearDown(() => _teardownHome(tester));
    expect(playerBarData.value!.player.playing, isTrue);

    _seek(tester, 12345);
    await _settle(tester);
    expect(seekStarted, 1);

    // seek 在途时发生一次显式状态回灌(pause 落地 adopt 会 bump playerEpoch)
    playerBarActions.value!.onToggle();
    await _settle(tester);
    expect(playerBarData.value!.player.playing, isFalse);

    seekGate.complete();
    await _settle(tester);
    expect(
      playerBarData.value!.player.playing,
      isFalse,
      reason: '旧 seek 回包不能把已暂停状态盖回播放中',
    );
    expect(
      playerBarData.value!.player.positionMs,
      BigInt.from(50000),
      reason: '旧 seek 回包跨过显式 adopt 后过期, 不许回灌位置',
    );
    expect(tester.takeException(), isNull);
  });
}
