import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_settings.dart' show AudioFocusPolicy;
import 'package:minincm/src/mv_page.dart';
import 'package:minincm/src/mv_playback.dart';
import 'package:minincm/src/platform.dart' show OpenPlatform;
import 'package:minincm/src/platform_capabilities.dart'
    show PlatformCapabilities;
import 'package:minincm/src/rust/api_all.dart' as rust;

/// U-04(2026-11-18): 播 MV 时歌曲必须让路(暂停), 且 MV 结束后**不自动恢复**,
/// 返回本页给一次"要接着听点播放条"的提示。
///
/// 这里覆盖的是 Dart 侧的决策与接线(纯函数 + 注入假实现, 不触网络/平台通道);
/// 真正的听感(是否只剩 MV 声)只能在真机上确认, 见 docs/archive/plans-2026-11/mv-audio-focus-2026-11-18.md。

rust.MvDetailDto _detail() => rust.MvDetailDto(
  id: BigInt.from(5436712),
  name: '主角',
  artistName: '王菲',
  durationMs: BigInt.from(284000),
  playCount: BigInt.from(377308),
  publishTime: '2026-05-07',
  coverUrl: null,
  maxBr: 0,
  brs: Uint32List.fromList(const []),
  desc: null,
);

rust.MvUrlDto _url() => rust.MvUrlDto(
  url: 'http://vod.example.com/a.mp4?wsSecret=x',
  r: 480,
  size: BigInt.from(31157772),
);

/// 假歌曲侧: 记录调用顺序, 并把 MV 侧的 play 也写进同一条日志(用于断言先后)
class _RecordingGate extends MvSongGate {
  _RecordingGate({this.playing = true, required this.log});

  bool playing;
  final List<String> log;

  @override
  Future<bool> isPlaying() async {
    log.add('song.isPlaying');
    return playing;
  }

  @override
  Future<void> pause() async {
    log.add('song.pause');
    playing = false;
  }

  @override
  Future<void> pauseImmediately() async {
    log.add('song.pauseImmediate');
    playing = false;
  }

  @override
  Future<void> resume() async {
    log.add('song.resume');
    playing = true;
  }
}

class _RecordingPlayback extends MvPlayback {
  _RecordingPlayback({
    required this.gate,
    required this.log,
    this.fail = false,
    this.duckFocusMode = AudioFocusPolicy.followSystem,
  }) : super(songGate: gate, focusMode: () => duckFocusMode);

  final _RecordingGate gate;
  final List<String> log;
  final bool fail;

  /// 当前焦点档位(决定起播前是淡出暂停还是立即暂停, 见 [mvSongPauseMode])
  final AudioFocusPolicy duckFocusMode;

  @override
  bool get supportsInlinePlayback => true;

  @override
  Future<void> play(String url, String title) async {
    log.add('mv.play');
    if (fail) throw Exception('channel boom');
  }
}

Future<void> _pumpMv(WidgetTester tester, MvPlayback playback) async {
  await tester.pumpWidget(
    MaterialApp(
      home: MvPage(
        mvId: BigInt.from(5436712),
        name: '主角',
        playback: playback,
        loadDetail: (_) async => _detail(),
        loadUrl: (_, r) async => _url(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// 平台只会发合法序列: resumed → inactive → hidden → paused, 再反向回来。
/// MV 是独立 Activity, 打开/返回在 Flutter 侧就是这一组跳变。
Future<void> _leaveAndReturn(WidgetTester tester) async {
  for (final s in const [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(s);
    await tester.pump();
  }
  for (final s in const [
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(s);
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

void main() {
  group('纯逻辑: 起播决策 / 返回策略', () {
    test('歌曲在播才暂停', () {
      expect(mvDuckPlan(songPlaying: true), MvSongDuckPlan.pause);
      expect(mvDuckPlan(songPlaying: false), MvSongDuckPlan.none);
    });

    // 候选 5(Android 审计): 淡出挂起期原生 stateMap 把 isFadeOutPending 折成
    // playing=false, 但真实 ExoPlayer 仍在出声。「总是在后台播放」档的 MV 不申请
    // 音频焦点, 没有系统兜底 ⇒ 该档必须无条件让路; 其余档位保持“真在播才暂停”。
    test('总是在后台播放档: 状态报未在播也要让路(淡出挂起期双声防线)', () {
      expect(
        mvDuckPlan(songPlaying: false, focusMode: AudioFocusPolicy.alwaysPlay),
        MvSongDuckPlan.pause,
      );
      expect(
        mvDuckPlan(
          songPlaying: false,
          focusMode: AudioFocusPolicy.followSystem,
        ),
        MvSongDuckPlan.none,
      );
      expect(
        mvDuckPlan(songPlaying: false, focusMode: AudioFocusPolicy.alwaysStop),
        MvSongDuckPlan.none,
      );
    });

    test('没暂停过歌曲 ⇒ 返回后什么都不做', () {
      expect(mvReturnPlan(songWasDucked: false), MvReturnPlan.nothing);
    });

    test('默认口径: 暂停过也不自动恢复, 只提示手动续播', () {
      expect(mvReturnPlan(songWasDucked: true), MvReturnPlan.hintManualResume);
    });

    test('显式打开 autoResume 才会自动恢复(策略开关可测)', () {
      expect(
        mvReturnPlan(songWasDucked: true, autoResumeEnabled: true),
        MvReturnPlan.autoResume,
      );
    });

    // 审计 U3(2026-11-25): 只有「总是在后台播放」档的 MV 不申请音频焦点
    // (Kotlin AudioFocusPolicy.mvRequestsFocus == false), 没有系统兜底 ⇒ 必须立即停,
    // 否则走淡出时 pause 通道立刻返回、真正 pause 在 fadeMs 之后 = 双声窗口。
    test('只有「总是在后台播放」档需要立即暂停让路', () {
      expect(
        mvSongPauseMode(AudioFocusPolicy.alwaysPlay),
        MvSongPauseMode.immediate,
      );
      expect(
        mvSongPauseMode(AudioFocusPolicy.followSystem),
        MvSongPauseMode.fade,
      );
      expect(
        mvSongPauseMode(AudioFocusPolicy.alwaysStop),
        MvSongPauseMode.fade,
      );
    });
  });

  testWidgets('点播放: 先暂停歌曲再起 MV(顺序 + 只这一次)', (tester) async {
    final log = <String>[];
    final gate = _RecordingGate(log: log);
    await _pumpMv(tester, _RecordingPlayback(gate: gate, log: log));

    await tester.tap(find.text('播放'));
    await tester.pumpAndSettle();

    expect(log, ['song.isPlaying', 'song.pause', 'mv.play']);
    expect(find.textContaining('播放失败'), findsNothing);
  });

  testWidgets('歌曲本来没在播: 不暂停, 也不提示', (tester) async {
    final log = <String>[];
    final gate = _RecordingGate(playing: false, log: log);
    await _pumpMv(tester, _RecordingPlayback(gate: gate, log: log));

    await tester.tap(find.text('播放'));
    await tester.pumpAndSettle();
    expect(log, ['song.isPlaying', 'mv.play']);

    await _leaveAndReturn(tester);
    expect(find.textContaining('歌曲已暂停'), findsNothing);
    expect(log.contains('song.resume'), isFalse);
  });

  testWidgets('总是在后台播放档: 用立即暂停让路(不走淡出), MV 立刻独占声音', (tester) async {
    final log = <String>[];
    final gate = _RecordingGate(log: log);
    await _pumpMv(
      tester,
      _RecordingPlayback(
        gate: gate,
        log: log,
        duckFocusMode: AudioFocusPolicy.alwaysPlay,
      ),
    );

    await tester.tap(find.text('播放'));
    await tester.pumpAndSettle();

    // 关键: 没有 song.pause(淡出语义, 通道立刻返回) —— 只有立即暂停
    expect(log, ['song.isPlaying', 'song.pauseImmediate', 'mv.play']);
    expect(log.contains('song.pause'), isFalse);
  });

  // 候选 5(Android 审计): 点暂停后歌曲处于淡出挂起期 —— `state().playing` 被原生
  // 折成 false, 但 ExoPlayer 仍在出声。alwaysPlay 档仍必须调用 pauseImmediately。
  testWidgets('总是在后台播放档 + 淡出挂起(playing 报 false): 仍立即静音暂停', (tester) async {
    final log = <String>[];
    final gate = _RecordingGate(playing: false, log: log);
    await _pumpMv(
      tester,
      _RecordingPlayback(
        gate: gate,
        log: log,
        duckFocusMode: AudioFocusPolicy.alwaysPlay,
      ),
    );

    await tester.tap(find.text('播放'));
    await tester.pumpAndSettle();

    expect(log, ['song.isPlaying', 'song.pauseImmediate', 'mv.play']);
    expect(log.contains('song.pause'), isFalse);

    // 防御性静音不算「暂停了用户的播放」: 返回本页不误提示、也不恢复歌曲
    await _leaveAndReturn(tester);
    expect(find.textContaining('歌曲已暂停'), findsNothing);
    expect(log.contains('song.resume'), isFalse);
  });

  // 非 alwaysPlay 档: 状态报未在播就不暂停(包括淡出挂起被报 false —— 那档有焦点兜底)
  testWidgets('总是停止档 + playing 报 false: 不暂停歌曲直接起 MV', (tester) async {
    final log = <String>[];
    final gate = _RecordingGate(playing: false, log: log);
    await _pumpMv(
      tester,
      _RecordingPlayback(
        gate: gate,
        log: log,
        duckFocusMode: AudioFocusPolicy.alwaysStop,
      ),
    );

    await tester.tap(find.text('播放'));
    await tester.pumpAndSettle();

    expect(log, ['song.isPlaying', 'mv.play']);
  });

  testWidgets('从 MV 返回: 不自动恢复歌曲, 给一次手动续播提示', (tester) async {
    final log = <String>[];
    final gate = _RecordingGate(log: log);
    await _pumpMv(tester, _RecordingPlayback(gate: gate, log: log));

    await tester.tap(find.text('播放'));
    await tester.pumpAndSettle();
    expect(log, ['song.isPlaying', 'song.pause', 'mv.play']);

    await _leaveAndReturn(tester);

    expect(find.textContaining('歌曲已暂停'), findsOneWidget);
    expect(log.contains('song.resume'), isFalse);

    // 只提示一次: 再进出一次后台不该重复弹
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    await _leaveAndReturn(tester);
    expect(find.textContaining('歌曲已暂停'), findsNothing);
  });

  group('iOS 系统打开 MV', () {
    const channel = MethodChannel('ncm/open');
    const launch = ['song.isPlaying', 'song.pause', 'probe', 'openUrl'];
    late List<String> log;
    late _RecordingGate gate;
    late Future<bool> Function() open;

    setUp(() {
      log = [];
      gate = _RecordingGate(log: log);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        log.add(call.method);
        if (call.method == 'probe') {
          return const {
            'protocolVersion': PlatformCapabilities.protocolVersion,
            'supported': true,
          };
        }
        return open();
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    });

    Future<void> pumpPage(WidgetTester tester) => _pumpMv(
      tester,
      MvPlayback(
        host: OpenPlatform(platform: TargetPlatform.iOS),
        songGate: gate,
        focusMode: () => AudioFocusPolicy.followSystem,
      ),
    );

    Future<void> tapOpen(WidgetTester tester) async {
      await tester.tap(find.text('用系统播放器打开'));
      await tester.pumpAndSettle();
    }

    testWidgets('明示外链而非桌面端，缺宿主时提示不可用并恢复歌曲', (tester) async {
      open = () async => throw MissingPluginException();
      await pumpPage(tester);
      expect(find.textContaining('浏览器'), findsOneWidget);
      expect(find.textContaining('桌面'), findsNothing);
      expect(find.text('播放'), findsNothing);
      expect(log, isEmpty);
      await tapOpen(tester);
      expect(log, [...launch, 'song.resume']);
      expect(find.text('当前平台暂不支持此打开方式'), findsOneWidget);
      expect(find.textContaining('播放失败'), findsNothing);
    });

    testWidgets('先回到前台再收到取消：只恢复本次暂停，不提示续播或失败', (tester) async {
      final response = Completer<bool>();
      open = () => response.future;
      await pumpPage(tester);
      await tapOpen(tester);
      expect(log, launch);
      await _leaveAndReturn(tester);
      expect(find.textContaining('歌曲已暂停'), findsNothing);

      response.completeError(PlatformException(code: 'cancelled'));
      await tester.pumpAndSettle();
      expect(log, [...launch, 'song.resume']);
      expect(find.textContaining('播放失败'), findsNothing);
      expect(find.textContaining('操作已取消'), findsNothing);
      await _leaveAndReturn(tester);
      expect(find.textContaining('歌曲已暂停'), findsNothing);
    });

    testWidgets('先回到前台再确认打开成功：保留一次手动续播提示，不自动恢复', (tester) async {
      final response = Completer<bool>();
      open = () => response.future;
      await pumpPage(tester);
      await tapOpen(tester);
      await _leaveAndReturn(tester);
      expect(find.textContaining('歌曲已暂停'), findsNothing);
      response.complete(true);
      await tester.pumpAndSettle();
      expect(log, launch);
      expect(find.textContaining('歌曲已暂停'), findsOneWidget);
    });

    testWidgets('上次打开成功后歌曲仍暂停，重试取消不能恢复上次的暂停', (tester) async {
      open = () async => true;
      await pumpPage(tester);
      await tapOpen(tester);
      expect(gate.playing, isFalse);
      open = () async => throw PlatformException(code: 'cancelled');
      await tapOpen(tester);
      expect(log, [...launch, 'song.isPlaying', 'probe', 'openUrl']);
      expect(find.textContaining('播放失败'), findsNothing);
      await _leaveAndReturn(tester);
      expect(find.textContaining('歌曲已暂停'), findsNothing);
    });

    testWidgets('系统拒绝时恢复并提示，原本暂停时取消则保持暂停且清除旧错误', (tester) async {
      open = () async => throw PlatformException(code: 'denied');
      await pumpPage(tester);
      await tapOpen(tester);
      expect(log, [...launch, 'song.resume']);
      expect(find.text('播放失败: 系统拒绝打开此链接'), findsOneWidget);

      gate.playing = false;
      log.clear();
      open = () async => throw PlatformException(code: 'cancelled');
      await tapOpen(tester);
      expect(log, ['song.isPlaying', 'probe', 'openUrl']);
      expect(find.textContaining('系统拒绝打开此链接'), findsNothing);
      expect(find.textContaining('播放失败'), findsNothing);
    });
  });

  testWidgets('MV 起播失败: 立刻恢复歌曲并给出错误文案', (tester) async {
    final log = <String>[];
    final gate = _RecordingGate(log: log);
    await _pumpMv(tester, _RecordingPlayback(gate: gate, log: log, fail: true));

    await tester.tap(find.text('播放'));
    await tester.pumpAndSettle();

    expect(log, ['song.isPlaying', 'song.pause', 'mv.play', 'song.resume']);
    expect(find.textContaining('播放失败'), findsOneWidget);
    expect(find.textContaining('channel boom'), findsOneWidget);

    // 回滚过就不再给"手动续播"提示(否则等于让用户点两次)
    await _leaveAndReturn(tester);
    expect(find.textContaining('歌曲已暂停'), findsNothing);
  });
}
