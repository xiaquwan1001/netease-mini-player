import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/audio_tuning.dart';
import 'package:minincm/src/platform_is.dart' show debugForceAndroid;
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart';

/// P2-1(竞态审计 2026-12-19): 设置变更抢占当前曲响度测量后, 增益不能只入缓存
/// 不落地(当前曲停在 0 dB 直到换曲/重启), 同时保持旧曲测量晚到不覆盖新请求/新曲。
class _FakeRustApi implements RustLibApi {
  /// 已测好的曲目(响度缓存命中): trackId -> gainDb。
  final Map<int, double> cachedGains = <int, double>{};

  /// 在飞的测量: trackId -> 由测试手动完成的 Completer。
  final Map<int, Completer<rust.LoudnessDto?>> measurements =
      <int, Completer<rust.LoudnessDto?>>{};

  /// 某曲目的测量确实被调用了(用于等它走到 await 再触发并发请求)。
  Completer<void>? measureStarted;

  void reset() {
    cachedGains.clear();
    measurements.clear();
    measureStarted = null;
  }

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
  final api = _FakeRustApi();
  // RustLib.initMock 每个测试进程只能初始化一次(现有 audio_tuning_race_test
  // 在单条用例里 init, 新增用例放这里复用同一个 mock 实例)。
  RustLib.initMock(api: api);

  late double volumeGainDb;
  late bool loudnessNormalize;
  late double loudnessTargetLufs;

  setUp(() {
    debugForceAndroid = true;
    resetAudioTuningNotices();
    api.reset();
    forgetLoudnessGain();
    volumeGainDb = settings.volumeGainDb;
    loudnessNormalize = settings.loudnessNormalize;
    loudnessTargetLufs = settings.loudnessTargetLufs;
    settings.eqProfileText = null;
    settings.loudnessDynamic = false;
  });

  tearDown(() {
    debugForceAndroid = false;
    settings.volumeGainDb = volumeGainDb;
    settings.loudnessNormalize = loudnessNormalize;
    settings.loudnessTargetLufs = loudnessTargetLufs;
    settings.notifyListeners();
    forgetLoudnessGain();
    messenger.setMockMethodCallHandler(channel, null);
    resetAudioTuningNotices();
  });

  double gainOf(MethodCall call) =>
      ((call.arguments as Map)['gainDb'] as num).toDouble();

  List<double> recordApplied() {
    final applied = <double>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      applied.add(gainOf(call));
      return <String, Object?>{'eqApplied': true, 'eqFilters': 0};
    });
    return applied;
  }

  test('当前曲测量在飞期间被设置变更的新调音抢占: 缓存增益仍须补落地', () async {
    final measured = Completer<rust.LoudnessDto?>();
    api.measurements[103] = measured;
    api.measureStarted = Completer<void>();
    settings.loudnessNormalize = true;
    settings.volumeGainDb = 0.0;
    final applied = recordApplied();

    // 当前曲 103: 未缓存, 进入测量(领走序号)
    final measureFuture = applyLoudnessForTrack(103);
    await api.measureStarted!.future;

    // 测量在飞时用户改了设置(音量/EQ): 新调音先落地并抢占测量那张票
    settings.volumeGainDb = -3.0;
    await applyAudioTuning();
    expect(applied, <double>[-3.0]);

    // 测量完成: 缓存增益(-2)必须带着最新设置(-3 dB)重新落地, 不能停在 0 dB
    measured.complete(_dto(103, -2.0));
    await measureFuture;
    expect(applied.last, closeTo(-5.0, 1e-9));
    expect(hasLoudnessGain(103), isTrue);
  });

  test('当前曲响度已缓存后改设置: 重配仍带缓存增益, 不落回 0 dB', () async {
    api.cachedGains[103] = -2.0;
    settings.loudnessNormalize = true;
    settings.volumeGainDb = 0.0;
    final applied = recordApplied();

    await applyLoudnessForTrack(103);
    expect(applied, <double>[-2.0]);

    // 设置变更走默认调音请求(旧实现会传 0 dB, 把响度增益冲掉)
    settings.volumeGainDb = -3.0;
    await applyAudioTuning();
    expect(applied.last, closeTo(-5.0, 1e-9));
  });

  test('旧曲测量晚到不覆盖新曲的新调音请求', () async {
    api.cachedGains[102] = -8.0;
    final measuredA = Completer<rust.LoudnessDto?>();
    api.measurements[101] = measuredA;
    api.measureStarted = Completer<void>();
    settings.loudnessNormalize = true;
    settings.volumeGainDb = 0.0;
    final applied = recordApplied();

    final aFuture = applyLoudnessForTrack(101);
    await api.measureStarted!.future;

    // 切到 B 并立刻改设置: B 的新调音请求带着 B 的缓存增益(-8 + -3)
    await applyLoudnessForTrack(102);
    settings.volumeGainDb = -3.0;
    await applyAudioTuning();
    expect(applied, <double>[-8.0, -11.0]);

    // A 的测量这时才返回: 当前曲已是 B, 不得把 B 的增益改成 A 的
    measuredA.complete(_dto(101, -2.0));
    await aFuture;
    expect(applied, <double>[-8.0, -11.0]);
  });

  test('设置变更按协调器当前曲取增益: 本地/无曲安全回落 0 dB', () async {
    api.cachedGains[102] = -8.0;
    settings.loudnessNormalize = true;
    settings.volumeGainDb = 0.0;
    final applied = recordApplied();

    await applyLoudnessForTrack(102);
    expect(applied, <double>[-8.0]);
    await applyAudioTuningForTrack(102);
    expect(applied.last, -8.0);

    // 当前曲换成无缓存的哨兵 id(本地音频)/ null: 不沿用上一首的缓存增益
    await applyAudioTuningForTrack(-1);
    expect(applied.last, 0.0);
    await applyAudioTuningForTrack(null);
    expect(applied.last, 0.0);
  });
}
