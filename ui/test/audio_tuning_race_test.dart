import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/audio_tuning.dart';
import 'package:minincm/src/platform_is.dart' show debugForceAndroid;
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart';
import 'package:minincm/src/toast.dart';

/// 竞态审计 2026-12-19 P1-5: `applyAudioTuning` / `applyLoudnessForTrack`
/// 的「最新请求优先」契约。
///
/// - (a) 旧请求 `not_ready` 退避期间新请求已成功 ⇒ 旧请求重试晚到不得覆盖新参数,
///   也不得误报"播放参数暂未生效";
/// - (b) 切歌: B 已应用增益 ⇒ A 的慢测量返回后不得用旧曲增益覆盖 B;
/// - 旧请求回显的 EQ 旁路也不得再打扰用户。
class _FakeRustApi implements RustLibApi {
  /// 已测好的曲目(响度缓存命中): trackId -> gainDb。
  final Map<int, double> cachedGains = <int, double>{};

  /// 在飞的测量: trackId -> 由测试手动完成的 Completer。
  final Map<int, Completer<rust.LoudnessDto?>> measurements =
      <int, Completer<rust.LoudnessDto?>>{};

  /// 某曲目的测量确实被调用了(用于等 A 走到 await 再切 B)。
  Completer<void>? measureStarted;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');

  @override
  Future<rust.LoudnessDto?> crateApiPlaybackLoudnessCached({
    required BigInt trackId,
    required double targetLufs,
  }) async {
    final gain = cachedGains[trackId.toInt()];
    return gain == null ? null : _dto(trackId.toInt(), gain);
  }

  @override
  Future<rust.LoudnessDto?> crateApiPlaybackLoudnessMeasureCached({
    required BigInt trackId,
    required double targetLufs,
  }) {
    final pending = measurements[trackId.toInt()];
    if (pending == null) return Future<rust.LoudnessDto?>.value(null);
    final started = measureStarted;
    if (started != null && !started.isCompleted) started.complete();
    return pending.future;
  }
}

rust.LoudnessDto _dto(int trackId, double gainDb) => rust.LoudnessDto(
  trackId: BigInt.from(trackId),
  lufs: 0,
  samplePeak: 0,
  gainDb: gainDb,
  measuredAtMs: BigInt.zero,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('ncm/player');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final settings = AppSettings.instance;

  late double volumeGainDb;
  late bool loudnessNormalize;
  late double loudnessTargetLufs;
  late String? eqProfileText;

  setUp(() {
    debugForceAndroid = true;
    resetAudioTuningNotices();
    forgetLoudnessGain();
    volumeGainDb = settings.volumeGainDb;
    loudnessNormalize = settings.loudnessNormalize;
    loudnessTargetLufs = settings.loudnessTargetLufs;
    eqProfileText = settings.eqProfileText;
    settings.eqProfileText = null;
    settings.loudnessDynamic = false;
  });

  tearDown(() {
    debugForceAndroid = false;
    settings.volumeGainDb = volumeGainDb;
    settings.loudnessNormalize = loudnessNormalize;
    settings.loudnessTargetLufs = loudnessTargetLufs;
    settings.eqProfileText = eqProfileText;
    settings.notifyListeners();
    forgetLoudnessGain();
    messenger.setMockMethodCallHandler(channel, null);
    resetAudioTuningNotices();
  });

  /// 挂一棵带根 messenger 的树: 后台提示走 rootMessengerKey(见 src/toast.dart)。
  Future<void> pumpHost(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        scaffoldMessengerKey: rootMessengerKey,
        home: const Scaffold(body: SizedBox.shrink()),
      ),
    );
    await tester.pump();
  }

  double gainOf(MethodCall call) =>
      ((call.arguments as Map)['gainDb'] as num).toDouble();

  testWidgets('(a) 旧请求 not_ready 退避中新请求已成功: 旧重试晚到不得覆盖', (tester) async {
    await pumpHost(tester);
    settings.loudnessNormalize = false;
    settings.volumeGainDb = -3.0;

    final attempts = <double>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final gain = gainOf(call);
      attempts.add(gain);
      if (gain == -3.0) {
        throw PlatformException(
          code: 'not_ready',
          message: 'PlaybackService 尚未创建',
        );
      }
      return <String, Object?>{'eqApplied': true, 'eqFilters': 0};
    });

    // 旧请求 A(-3 dB): 首发 not_ready, 进入 100ms 退避
    var aDone = false;
    unawaited(
      applyAudioTuning(retryDelaysMs: const <int>[100, 100])
          .whenComplete(() => aDone = true),
    );
    await tester.pump();
    await tester.pump();
    expect(attempts, <double>[-3.0]);

    // 新请求 B(-6 dB): 立刻成功应用
    settings.volumeGainDb = -6.0;
    var bDone = false;
    unawaited(
      applyAudioTuning(retryDelaysMs: const <int>[])
          .whenComplete(() => bDone = true),
    );
    for (var i = 0; i < 50 && !bDone; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(bDone, isTrue, reason: '新请求 B 应在退避窗口内完成');
    expect(attempts, <double>[-3.0, -6.0]);

    // 推进时间越过 A 的两次退避: 旧请求不得再重试、不得覆盖 -6 dB、不得弹失败提示
    for (var i = 0; i < 100 && !aDone; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(aDone, isTrue);
    expect(attempts, <double>[-3.0, -6.0], reason: '旧请求重试晚到不得覆盖新请求');
    await tester.pumpAndSettle();
    expect(find.textContaining('播放参数暂未生效'), findsNothing);
  });

  testWidgets('旧请求晚到的 EQ 旁路回显不得再提示', (tester) async {
    await pumpHost(tester);
    settings.loudnessNormalize = false;
    settings.volumeGainDb = -3.0;

    final aGate = Completer<Object?>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (gainOf(call) == -3.0) return aGate.future;
      return <String, Object?>{'eqApplied': true, 'eqFilters': 0};
    });

    // 旧请求 A: 在飞
    var aDone = false;
    unawaited(
      applyAudioTuning(retryDelaysMs: const <int>[])
          .whenComplete(() => aDone = true),
    );
    await tester.pump();

    // 新请求 B: 成功
    settings.volumeGainDb = -6.0;
    var bDone = false;
    unawaited(
      applyAudioTuning(retryDelaysMs: const <int>[])
          .whenComplete(() => bDone = true),
    );
    for (var i = 0; i < 50 && !bDone; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(bDone, isTrue);

    // 旧请求 A 现在返回"曲线未生效"回显: 属旧状态, 不能弹提示
    aGate.complete(<String, Object?>{
      'eqApplied': false,
      'eqError': '第 2 行: Gain 超出 ±24 dB',
      'eqFilters': 0,
    });
    for (var i = 0; i < 50 && !aDone; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(aDone, isTrue);
    await tester.pumpAndSettle();
    expect(find.textContaining('自定义响度曲线未生效'), findsNothing);
  });

  test('(b) 切歌: B 先应用后, A 的慢测量完成不得覆盖 B 的增益', () async {
    final api = _FakeRustApi();
    RustLib.initMock(api: api);
    api.cachedGains[102] = -8.0; // B: 响度已缓存, 切过去立即应用
    final measuredA = Completer<rust.LoudnessDto?>();
    api.measurements[101] = measuredA;
    api.measureStarted = Completer<void>();

    settings.loudnessNormalize = true;
    settings.volumeGainDb = 0.0;
    final applied = <double>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      applied.add(gainOf(call));
      return <String, Object?>{'eqApplied': true, 'eqFilters': 0};
    });

    // A: 未缓存, 进入慢测量(请求号在 await 之前领走)
    final aFuture = applyLoudnessForTrack(101);
    await api.measureStarted!.future;

    // 切歌到 B: B 立刻应用自己的增益
    await applyLoudnessForTrack(102);
    expect(applied, <double>[-8.0]);

    // A 的测量这时才返回: 旧曲增益不得覆盖正在播的 B
    measuredA.complete(_dto(101, -2.0));
    await aFuture;
    expect(applied, <double>[-8.0], reason: 'A 的测量晚到不得把 B 的增益改成 A 的');
  });
}
