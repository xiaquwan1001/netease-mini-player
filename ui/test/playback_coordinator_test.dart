// T5: PlaybackCoordinator 直测(审计 7.5)。
//
// 拆壳 S4 之后"播放态轮询 / 换曲副作用 / 播完续播 / 取链跳过 / 现场恢复"这几条
// 主链全在这个类里, 但此前只有 home_page 的间接覆盖(整页 pump, 断言只能落在
// 播放条文案上)。这里直接构造协调器 + 现有 fake(SongDto 工厂) + RustLib 替身,
// 把每条主链与关键错误分支钉住:
//
// - 换曲 → 主色/通知栏动作态同步(= "切歌后歌词背景与红心图标跟着走")
// - 轮询值不变不重建(暂停时 500ms 一次空重建)
// - 播完兜底续播 / 队尾停住 / 拖动中不判定 / 原生 ENDED 与轮询共用临界区
// - 引导态(心动模式)续播不看 PlayMode
// - 取链失败/VIP 策略跳过, 主动点选不跳过, 预取直链一次性使用
// - 恢复现场 → 播放条显示但不播 → 按播放从保存位置续播
// - 睡眠定时「播完这首」到点后不再续播
//
// RustLib.initMock 每个进程只能调一次(见 eq_import_flow_test.dart), 所以替身是
// 全局单实例 + 每个用例 reset 行为。
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/cover_art.dart' show debugImageHttpClient;
import 'package:minincm/src/home/lyric_controller.dart';
import 'package:minincm/src/home/playback_coordinator.dart';
import 'package:minincm/src/local_audio.dart';
import 'package:minincm/src/playback.dart';
import 'package:minincm/src/playback_state.dart';
import 'package:minincm/src/queue.dart';
import 'package:minincm/src/queue_guide.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart';
import 'package:minincm/src/sleep_timer.dart';

import 'support/fakes.dart';
import 'support/temp_dir.dart';

/// 卡在封面加载处，不发出实际 HTTP 请求。
class _ArtworkGate implements HttpClient {
  final gate = Completer<HttpClientRequest>();
  bool requested = false;

  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    requested = true;
    return gate.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

/// Rust 侧替身: 只实现被测代码真的会调的入参。
///
/// 没实现的方法走 noSuchMethod 抛 UnimplementedError —— 一旦被测代码新增了
/// 未预期的 FFI 调用, 用例会立刻红, 而不是静默跑过去。
class _FakeApi implements RustLibApi {
  /// 取链返回的直链。null = 上游没给直链(会员/版权限制)。
  String? defaultUrl = 'http://m801.music.126.net/track.mp3';

  /// 按曲目 id 覆盖直链(不存在的键用 [defaultUrl])。
  final Map<String, String?> urlByTrack = <String, String?>{};

  /// 非 null = 取链抛这个错(模拟断网/风控)。
  Object? songUrlError;

  final List<BigInt> songUrlCalls = <BigInt>[];

  /// 写听歌历史 / 取歌词的曲目记录(候选 4: 旧代 seek 回包后不许再写这两项)。
  final List<BigInt> rememberPlayCalls = <BigInt>[];
  final List<BigInt> lyricCalls = <BigInt>[];

  /// 按曲目 id 挂"取链闸门": 用例自己决定这次取链何时返回。
  ///
  /// U1(代际守卫)的用例要的就是"先发起的那次取链**后**完成" —— 没有闸门就
  /// 造不出这个顺序。
  final Map<String, Completer<void>> songUrlGates = <String, Completer<void>>{};

  void reset() {
    defaultUrl = 'http://m801.music.126.net/track.mp3';
    urlByTrack.clear();
    songUrlError = null;
    songUrlCalls.clear();
    songUrlGates.clear();
    rememberPlayCalls.clear();
    lyricCalls.clear();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');

  @override
  Future<rust.StreamUrl> crateApiAccountSongUrl({
    required BigInt trackId,
    required String level,
    String? name,
    String? singer,
    String? albumName,
    BigInt? interval,
  }) async {
    songUrlCalls.add(trackId);
    final gate = songUrlGates[trackId.toString()];
    if (gate != null) await gate.future;
    final err = songUrlError;
    if (err != null) throw err;
    final key = trackId.toString();
    return rust.StreamUrl(
      url: urlByTrack.containsKey(key) ? urlByTrack[key] : defaultUrl,
      quality: level,
      isTrial: false,
    );
  }

  @override
  Future<bool> crateApiSearchRememberPlay({required rust.SongDto song}) async {
    rememberPlayCalls.add(song.id);
    return true;
  }

  @override
  Future<rust.WordLyricDto> crateApiLyricWordLyricLines({
    required BigInt trackId,
  }) async {
    lyricCalls.add(trackId);
    return const rust.WordLyricDto(
      lines: <rust.WordLyricLineDto>[],
      translationLines: <String?>[],
      hasWordTiming: false,
      lineLevel: <rust.LyricLineDto>[],
    );
  }

  @override
  Future<rust.WordLyricDto?> crateApiLyricTtmlLyricLines({
    required BigInt trackId,
  }) async {
    lyricCalls.add(trackId);
    return null;
  }

  @override
  Future<List<rust.LyricLineDto>> crateApiLyricLyricLinesI18N({
    required BigInt trackId,
  }) async {
    lyricCalls.add(trackId);
    return const <rust.LyricLineDto>[];
  }

  @override
  Future<String> crateApiAccountLyric({required BigInt trackId}) async {
    lyricCalls.add(trackId);
    return '';
  }

  @override
  Future<rust.LoudnessDto?> crateApiPlaybackLoudnessCached({
    required BigInt trackId,
    required double targetLufs,
  }) async => null;

  @override
  Future<rust.PlaybackTuningDto> crateApiPlaybackPlayerConfigure({
    required double gainDb,
    required int fadeMs,
    String? eqText,
    required double gainSlewDbPerSec,
  }) async => rust.PlaybackTuningDto(
    gainDb: gainDb,
    fadeMs: fadeMs,
    eqFilters: 0,
    eqPreampDb: 0,
    gainSlewDbPerSec: gainSlewDbPerSec,
  );
}

/// 播放门面替身: 播放态由用例直接摆放, 播放/暂停/停止只记录调用。
class _FakePlayback extends Playback {
  PlayerView current = PlayerView.empty;

  /// 非 null = state() 抛错(MediaController 连接中)。
  Object? stateError;

  /// state() 的并发闸门队列: 每项对应一次 state 调用(先取快照、再等闸门)。
  /// 用来构造「先发起的 poll 晚返回」的乱序时序。
  final List<Completer<void>> stateGates = <Completer<void>>[];

  /// 非 null = pause()/resume() 等对应闸门才返回(模拟命令回包晚到)。
  Completer<void>? pauseGate;
  Completer<void>? resumeGate;

  /// 非 null = play() 记录完入参后等它完成(模拟两次起播同时在途)。
  Completer<void>? playGate;

  /// play() 成功后的播放态(默认按入参曲目造一个"播放中")。
  PlayerView? playState;

  final List<({BigInt trackId, String url, String title})> plays =
      <({BigInt trackId, String url, String title})>[];

  /// 每次 play 带的起播位置(F7: 恢复现场后续播不该是 null/0)
  final List<BigInt?> startPositions = [];

  /// 非 null = play() 直接抛这个错(模拟无输出设备/失效流等同步失败)。
  Object? playError;

  /// 非 null = 下一次 resume() 返回这份状态(默认成功恢复并清掉 outputError)。
  PlayerView? nextResumeState;

  int pauseCalls = 0;
  int resumeCalls = 0;
  int stopCalls = 0;

  @override
  Future<PlayerView> state() async {
    final err = stateError;
    if (err != null) throw err;
    final snapshot = current;
    final gate = stateGates.isEmpty ? null : stateGates.removeAt(0);
    if (gate != null) await gate.future;
    return snapshot;
  }

  @override
  Future<PlayerView> play({
    required BigInt trackId,
    required String url,
    required String title,
    required String artist,
    BigInt? durationMs,
    Uint8List? artwork,
    BigInt? startPositionMs,
  }) async {
    plays.add((trackId: trackId, url: url, title: title));
    // F7: 恢复现场的续播位置必须随"起播"一起传到原生(不再靠起播后再 seek 一次)
    startPositions.add(startPositionMs);
    final err = playError;
    if (err != null) throw err;
    final gate = playGate;
    if (gate != null) await gate.future;
    current =
        playState ??
        PlayerView(
          trackId: trackId,
          playing: true,
          positionMs: BigInt.zero,
          durationMs: durationMs ?? BigInt.from(1000),
          volume: 1.0,
        );
    return current;
  }

  @override
  Future<PlayerView> pause() async {
    pauseCalls += 1;
    final result = _copy(current, playing: false);
    current = result;
    final gate = pauseGate;
    if (gate != null) {
      pauseGate = null;
      await gate.future;
    }
    return result;
  }

  @override
  Future<PlayerView> resume() async {
    resumeCalls += 1;
    final result =
        nextResumeState ??
        _copy(current, playing: true, clearOutputError: true);
    nextResumeState = null;
    current = result;
    final gate = resumeGate;
    if (gate != null) {
      resumeGate = null;
      await gate.future;
    }
    return result;
  }

  @override
  Future<PlayerView> stop() async {
    stopCalls += 1;
    current = PlayerView.empty;
    return current;
  }

  static PlayerView _copy(
    PlayerView v, {
    required bool playing,
    bool clearOutputError = false,
  }) => PlayerView(
    trackId: v.trackId,
    playing: playing,
    positionMs: v.positionMs,
    durationMs: v.durationMs,
    volume: v.volume,
    seekable: v.seekable,
    seekError: v.seekError,
    pendingSeekMs: v.pendingSeekMs,
    outputError: clearOutputError ? null : v.outputError,
  );
}

PlayerView _view({
  BigInt? trackId,
  bool playing = false,
  int positionMs = 0,
  int durationMs = 1000,
  rust.PlaybackFailure? outputError,
}) => PlayerView(
  trackId: trackId,
  playing: playing,
  positionMs: BigInt.from(positionMs),
  durationMs: BigInt.from(durationMs),
  volume: 1.0,
  outputError: outputError,
);

/// 模拟页面的接线: 真 PlayQueue + 真 LyricController + 记录侧效应。
class _Harness {
  _Harness({
    List<rust.SongDto>? songs,
    int startAt = 0,
    this.dataDir,
    this.sleepTimer,
  }) {
    if (songs != null) queue.setAll(songs, startAt: startAt);
    coordinator.addListener(() => notifies += 1);
  }

  final _FakePlayback playback = _FakePlayback();
  final PlayQueue<rust.SongDto> queue = PlayQueue<rust.SongDto>();
  final String? dataDir;
  final SleepTimer? sleepTimer;

  final List<String> toasts = <String>[];
  final List<String> errors = <String>[];
  final List<double> seeks = <double>[];

  /// 非 null = 桌面续播的 seekTo 等它完成(候选 4: 控制 seek 回包晚到)。
  Completer<void>? seekGate;

  /// 引导态(心动模式/私人FM)与它的"下一首"结果序列。
  QueueGuide guide = QueueGuide.none;
  final List<rust.SongDto?> guideResults = <rust.SongDto?>[];
  int guideCalls = 0;

  int paletteCalls = 0;
  int actionCalls = 0;
  int queueChangedCalls = 0;
  int startedCalls = 0;
  int restoredCalls = 0;
  int notifies = 0;

  late final LyricController lyric = LyricController(
    player: () => coordinator.player,
    pollPlayer: () => coordinator.poll(),
    itemExtentOf: () => 56,
    toast: toasts.add,
  );

  late final PlaybackCoordinator coordinator = PlaybackCoordinator(
    playback: playback,
    queue: queue,
    lyric: lyric,
    dataDirOf: () => dataDir,
    libraryTitleOf: () => '正在播放',
    toast: toasts.add,
    toastError: errors.add,
    dragActive: () => dragging,
    seekTo: (ms) async {
      seeks.add(ms);
      final gate = seekGate;
      if (gate != null) await gate.future;
    },
    onPlaybackStarted: (playlistId, source) => startedCalls += 1,
    onRestored: () => restoredCalls += 1,
    guideOf: () => guide,
    guideNext: () {
      Future<List<rust.SongDto>> fetch() async {
        guideCalls += 1;
        final song = guideResults.isEmpty ? null : guideResults.removeAt(0);
        return [?song];
      }

      final cursor = coordinator.guideCursor;
      return GuideQueueAdvance(
        fetchFm: fetch,
        fetchHeart: (_) => fetch(),
      ).next(cursor.queue, guide, isStale: cursor.isStale);
    },
    queueChanged: () => queueChangedCalls += 1,
    syncCoverPalette: () async => paletteCalls += 1,
    syncActionState: () async => actionCalls += 1,
    sleepTimer: sleepTimer,
  );

  bool dragging = false;

  void dispose() {
    coordinator.dispose();
    lyric.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final api = _FakeApi();
  RustLib.initMock(api: api);

  final settings = AppSettings.instance;
  late String audioLevel;
  late bool skipVipSongs;
  late bool loudnessNormalize;
  late int cacheLimitMb;

  setUp(() {
    api.reset();
    audioLevel = settings.audioLevel;
    skipVipSongs = settings.skipVipSongs;
    loudnessNormalize = settings.loudnessNormalize;
    cacheLimitMb = settings.cacheLimitMb;
    settings.loudnessNormalize = false;
    settings.skipVipSongs = false;
    settings.cacheLimitMb = 0; // 关掉缓存收敛, 免得多余 FFI
  });

  tearDown(() {
    settings.audioLevel = audioLevel;
    settings.skipVipSongs = skipVipSongs;
    settings.loudnessNormalize = loudnessNormalize;
    settings.cacheLimitMb = cacheLimitMb;
    settings.notifyListeners();
  });

  group('换曲副作用(切歌 → 主色/动作态)', () {
    test('轮询发现换曲: 主色与通知栏动作态各同步, 值不变不重复重建', () async {
      final h = _Harness(songs: [fakeSong(id: 1), fakeSong(id: 2)]);
      addTearDown(h.dispose);

      h.playback.current = _view(trackId: BigInt.one, playing: true);
      await h.coordinator.poll();
      expect(h.paletteCalls, 1, reason: '首播/换曲要按新封面重算主色');
      final firstActionCalls = h.actionCalls;
      expect(
        firstActionCalls,
        greaterThanOrEqualTo(1),
        reason: '换曲 + 首轮节流自愈, 至少推一次红心/模式',
      );
      final firstRebuilds = h.notifies;
      expect(firstRebuilds, 1, reason: '播放态从空 → 有曲目, 只该重建一次');

      // 同一首、同一位置: 暂停态下每 500ms 一次空重建是用户反馈过的耗电项
      await h.coordinator.poll();
      expect(h.paletteCalls, 1, reason: '同一首曲目不再重算主色');
      expect(h.actionCalls, firstActionCalls, reason: '5s 节流内不重复推动作态');
      expect(h.notifies, firstRebuilds, reason: '值没变不重建');

      // 换到第二首
      h.playback.current = _view(trackId: BigInt.two, playing: true);
      await h.coordinator.poll();
      expect(h.paletteCalls, 2, reason: '换曲必须重新取主色');
      expect(h.actionCalls, firstActionCalls + 1, reason: '通知栏红心跟新曲目走');
      expect(h.coordinator.player!.trackId, BigInt.two);
    });

    test('播放后端未就绪(state() 抛错)时轮询静默忽略, 不清播放条', () async {
      final h = _Harness(songs: [fakeSong(id: 1)]);
      addTearDown(h.dispose);
      h.coordinator.adoptPlayer(_view(trackId: BigInt.one, playing: true));
      final rebuilds = h.notifies;

      h.playback.stateError = PlatformExceptionLike('not ready');
      await h.coordinator.poll();
      expect(h.coordinator.player!.trackId, BigInt.one, reason: '状态不丢');
      expect(h.notifies, rebuilds);
      expect(h.errors, isEmpty, reason: '连接中不该弹错');
    });

    test('dispose 之后轮询不再重建(防止拆页面后仍 notify)', () async {
      final h = _Harness(songs: [fakeSong(id: 1)]);
      h.playback.current = _view(trackId: BigInt.one, playing: true);
      h.coordinator.dispose();
      await h.coordinator.poll();
      expect(h.notifies, 0);
      h.lyric.dispose();
    });
  });

  group('播完续播', () {
    test('播完兜底: 从播放落到非播放且位置在末尾 → 续到下一首并上播放器', () async {
      final h = _Harness(
        songs: [
          fakeSong(id: 1, name: 'A'),
          fakeSong(id: 2, name: 'B'),
        ],
      );
      addTearDown(h.dispose);

      h.playback.current = _view(
        trackId: BigInt.one,
        playing: true,
        positionMs: 200,
      );
      await h.coordinator.poll();

      h.playback.current = _view(
        trackId: BigInt.one,
        playing: false,
        positionMs: 1000,
      );
      await h.coordinator.poll();
      await pumpEventQueue();

      expect(h.queue.index, 1, reason: '列表循环续到下一首');
      expect(h.playback.plays.map((p) => p.trackId), [BigInt.two]);
      expect(h.queueChangedCalls, greaterThanOrEqualTo(1), reason: '面板要重排高亮');
      expect(h.coordinator.player!.trackId, BigInt.two);
      expect(h.coordinator.userStopped, isFalse);
    });

    test('顺序播放到队尾: 停在最后一首, 只通知队列重排, 不再取链', () async {
      final h = _Harness(songs: [fakeSong(id: 1), fakeSong(id: 2)], startAt: 1);
      addTearDown(h.dispose);
      h.queue.mode = PlayMode.sequence;

      h.playback.current = _view(
        trackId: BigInt.two,
        playing: true,
        positionMs: 200,
      );
      await h.coordinator.poll();
      final rebuilds = h.notifies;

      h.playback.current = _view(
        trackId: BigInt.two,
        playing: false,
        positionMs: 1000,
      );
      await h.coordinator.poll();
      await pumpEventQueue();

      expect(h.queue.index, 1);
      expect(h.playback.plays, isEmpty);
      expect(h.queueChangedCalls, greaterThanOrEqualTo(1));
      expect(h.notifies, greaterThan(rebuilds));
    });

    test('索引命中先播，补队列保持当前曲目且不覆盖手动编辑', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final songs = [fakeSong(id: 1), fakeSong(id: 2), fakeSong(id: 3)];
      await h.coordinator.playSongsList([songs[1]], 0);
      await h.coordinator.expandPlaylist((current) async => songs);
      expect(h.queue.items.length, 3);
      expect(h.queue.index, 1);
      expect(h.playback.plays.length, 1);
      await h.coordinator.expandPlaylist((current) async {
        h.queue.append(fakeSong(id: 4));
        return songs;
      });
      expect(h.queue.items.length, 4);
    });

    test('分页队列: 队尾先补一页再续播(顺序播放不停在第 100 首)', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      h.queue.mode = PlayMode.sequence;
      var loads = 0;
      await h.coordinator.playSongsList(
        [fakeSong(id: 1), fakeSong(id: 2)],
        1,
        loadMore: () async {
          loads += 1;
          return [fakeSong(id: 3)];
        },
      );
      await pumpEventQueue();
      expect(h.playback.plays.map((p) => p.trackId), [BigInt.two]);

      h.playback.current = _view(
        trackId: BigInt.two,
        playing: true,
        positionMs: 200,
      );
      await h.coordinator.poll();
      h.playback.current = _view(
        trackId: BigInt.two,
        playing: false,
        positionMs: 1000,
      );
      await h.coordinator.poll();
      await pumpEventQueue();

      expect(loads, 1, reason: '队尾先补一页');
      expect(h.queue.items.length, 3);
      expect(h.queue.index, 2);
      expect(
        h.playback.plays.last.trackId,
        BigInt.from(3),
        reason: '补页后续播新补进来的那一首',
      );
    });

    test('分页续播在途时换队列: 旧页不能拼进新队列或移动新下标', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      h.queue.mode = PlayMode.sequence;
      final page = Completer<List<rust.SongDto>>();
      var loads = 0;
      await h.coordinator.playSongsList(
        [fakeSong(id: 1)],
        0,
        loadMore: () {
          loads++;
          return page.future;
        },
      );
      h.coordinator.onNativeTrackEnded();
      await pumpEventQueue();
      expect(loads, 1);
      await h.coordinator.playSongsList([fakeSong(id: 9), fakeSong(id: 8)], 0);
      page.complete([fakeSong(id: 2)]);
      await pumpEventQueue();
      expect(h.queue.items.map((s) => s.id.toInt()), [9, 8]);
      expect(h.queue.index, 0);
      expect(h.playback.plays.last.trackId, BigInt.from(9));
    });

    test('分页队列: 续页为空/失败时仍停在队尾(不改变原有行为)', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      h.queue.mode = PlayMode.sequence;

      await h.coordinator.playSongsList(
        [fakeSong(id: 1)],
        0,
        loadMore: () async => throw StateError('offline'),
      );
      await pumpEventQueue();
      h.playback.current = _view(
        trackId: BigInt.one,
        playing: true,
        positionMs: 200,
      );
      await h.coordinator.poll();
      h.playback.current = _view(
        trackId: BigInt.one,
        playing: false,
        positionMs: 1000,
      );
      await h.coordinator.poll();
      await pumpEventQueue();

      expect(h.queue.items.length, 1);
      expect(h.queue.index, 0);
      expect(h.errors, isEmpty, reason: '续页失败静默停在队尾, 不弹错');
    });

    test('换队列即清空续页闭包: 非分页列表播到队尾仍停住', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      h.queue.mode = PlayMode.sequence;

      await h.coordinator.playSongsList(
        [fakeSong(id: 1)],
        0,
        loadMore: () async => [fakeSong(id: 2)],
      );
      // 换一份队列(页面里从别的入口起播): 不传 loadMore ⇒ 上一份闭包作废
      await h.coordinator.playSongsList([fakeSong(id: 9)], 0);
      await pumpEventQueue();

      final playsBefore = h.playback.plays.length;
      h.playback.current = _view(
        trackId: BigInt.from(9),
        playing: true,
        positionMs: 200,
      );
      await h.coordinator.poll();
      h.playback.current = _view(
        trackId: BigInt.from(9),
        playing: false,
        positionMs: 1000,
      );
      await h.coordinator.poll();
      await pumpEventQueue();

      expect(h.queue.items.length, 1, reason: '旧队列的续页闭包不许再生效');
      expect(h.playback.plays.length, playsBefore);
    });

    test('用户正在拖进度条时不做"播完"判定', () async {
      final h = _Harness(songs: [fakeSong(id: 1), fakeSong(id: 2)]);
      addTearDown(h.dispose);

      h.playback.current = _view(
        trackId: BigInt.one,
        playing: true,
        positionMs: 200,
      );
      await h.coordinator.poll();
      h.dragging = true;
      h.playback.current = _view(
        trackId: BigInt.one,
        playing: false,
        positionMs: 1000,
      );
      await h.coordinator.poll();
      await pumpEventQueue();

      expect(h.queue.index, 0, reason: '拖动期间不续播');
      expect(h.playback.plays, isEmpty);
    });

    test('原生 STATE_ENDED 与轮询共用临界区: 一次结束只处理一次', () async {
      final h = _Harness(songs: [fakeSong(id: 1), fakeSong(id: 2)]);
      addTearDown(h.dispose);
      h.playback.current = _view(trackId: BigInt.one, playing: true);

      h.coordinator.onNativeTrackEnded();
      h.coordinator.onNativeTrackEnded();
      await pumpEventQueue();

      expect(h.playback.plays.length, 1);
      expect(h.queue.index, 1);
    });

    test('引导态(心动模式): 下一首走 guideNext, 不被单曲循环钉住', () async {
      final h = _Harness(songs: [fakeSong(id: 1)]);
      addTearDown(h.dispose);
      h.queue.mode = PlayMode.repeatOne;
      h.guide = QueueGuide.heart;
      h.guideResults.add(fakeSong(id: 42, name: '心动推荐'));

      h.coordinator.onNativeTrackEnded();
      await pumpEventQueue();

      expect(h.playback.plays.single.trackId, BigInt.from(42));
      expect(h.playback.plays.single.title, '心动推荐');
    });

    test('单本地音频播完仍停住, 不因普通队列续播逻辑循环自身', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      await h.coordinator.playLocalAudio(
        const LocalAudioOpenIntent(path: '/tmp/local.mp3', title: '本地'),
      );
      h.playback.current = _view(
        trackId: localAudioTrackId,
        playing: true,
        positionMs: 100,
        durationMs: 1000,
      );
      await h.coordinator.poll();
      h.playback.current = _view(
        trackId: localAudioTrackId,
        playing: false,
        positionMs: 1000,
        durationMs: 1000,
      );
      await h.coordinator.poll();
      await pumpEventQueue();

      expect(h.playback.plays.map((p) => p.trackId), [localAudioTrackId]);
      expect(h.coordinator.userStopped, isTrue);
      expect(h.queue.items, hasLength(1));
    });

    test('混合队列: 本地自然播完续到云端, 队内跳回本地不重置队列', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      await h.coordinator.playLocalAudio(
        const LocalAudioOpenIntent(path: '/tmp/local.mp3', title: '本地'),
      );
      final cloud = fakeSong(id: 2, name: '云端');
      h.queue.insertNext(cloud);
      h.queue.mode = PlayMode.sequence;
      h.playback.current = _view(
        trackId: localAudioTrackId,
        playing: true,
        positionMs: 100,
        durationMs: 1000,
      );
      await h.coordinator.poll();
      h.playback.current = _view(
        trackId: localAudioTrackId,
        playing: false,
        positionMs: 1000,
        durationMs: 1000,
      );
      await h.coordinator.poll();
      await pumpEventQueue();

      expect(h.playback.plays.map((p) => p.trackId), [
        localAudioTrackId,
        cloud.id,
      ]);
      expect(h.queue.items.map((s) => s.id), [localAudioTrackId, cloud.id]);
      expect(api.songUrlCalls, [cloud.id]);
      expect(api.lyricCalls, isNot(contains(localAudioTrackId)));

      final previous = h.queue.previous();
      expect(previous!.id, localAudioTrackId);
      await h.coordinator.playSong(previous, backward: true);
      await pumpEventQueue();
      expect(h.playback.plays.map((p) => p.trackId), [
        localAudioTrackId,
        cloud.id,
        localAudioTrackId,
      ]);
      expect(h.queue.items.map((s) => s.id), [localAudioTrackId, cloud.id]);
      expect(api.songUrlCalls, [cloud.id], reason: '本地哨兵不进取链');
    });

    test('引导态正向跳过 VIP 后走续播回调, 不回绕旧队列', () async {
      final h = _Harness(
        songs: [fakeSong(id: 71), fakeSong(id: 72, vip: true)],
        startAt: 1,
      );
      addTearDown(h.dispose);
      h.guide = QueueGuide.fm;
      h.guideResults.add(fakeSong(id: 73));
      settings.skipVipSongs = true;

      final pending = h.coordinator.playSong(h.queue.current!);
      expect(h.queue.current!.id, BigInt.from(72));
      await pending;
      await pumpEventQueue();

      expect(h.playback.plays.map((p) => p.trackId), [BigInt.from(73)]);
      expect(h.queue.current!.id, BigInt.from(73));
      expect(api.songUrlCalls, [BigInt.from(73)]);
    });

    test('心动模式自动续播: 批尾无直链且续不到时，停在确认播放项', () async {
      final h = _Harness(songs: [fakeSong(id: 71), fakeSong(id: 72)]);
      addTearDown(h.dispose);
      h.guide = QueueGuide.heart;
      api.urlByTrack['72'] = null;
      await h.coordinator.playSong(h.queue.current!);
      await pumpEventQueue();
      final gate = api.songUrlGates['72'] = Completer<void>();
      h.coordinator.onNativeTrackEnded();
      await pumpEventQueue();
      expect(api.songUrlCalls.last, BigInt.from(72));
      expect(h.queue.index, 0, reason: '取链在途也不能高亮候选');
      gate.complete();
      await pumpEventQueue();
      expect(h.guideCalls, 1);
      expect(h.errors.single, contains('没有可用直链'));
      expect(h.playback.plays.map((p) => p.trackId), [BigInt.from(71)]);
      expect(h.queue.current!.id, h.coordinator.player!.trackId);
    });

    test('引导态反向跳过 VIP 只回退当前批次, 不取下一批', () async {
      final h = _Harness(
        songs: [fakeSong(id: 70), fakeSong(id: 71, vip: true)],
        startAt: 1,
      );
      addTearDown(h.dispose);
      h.guide = QueueGuide.fm;
      settings.skipVipSongs = true;

      await h.coordinator.playSong(h.queue.current!, backward: true);
      await pumpEventQueue();

      expect(h.playback.plays.map((p) => p.trackId), [BigInt.from(70)]);
      expect(h.queue.current!.id, BigInt.from(70));
      expect(h.guideCalls, 0, reason: '上一首不能为跳过坏曲重新拉 provider 批次');
    });

    test('引导态续不到新歌: 停在当前这首并通知队列重排', () async {
      final h = _Harness(songs: [fakeSong(id: 1)]);
      addTearDown(h.dispose);
      h.guide = QueueGuide.fm;
      h.guideResults.add(null);

      h.coordinator.onNativeTrackEnded();
      await pumpEventQueue();

      expect(h.playback.plays, isEmpty);
      expect(h.queueChangedCalls, 1);
    });

    test('睡眠定时「播完这首」到点: 这一曲播完就停, 不续播', () async {
      var clock = DateTime(2026, 1, 1, 23, 0);
      final timer = SleepTimer(now: () => clock);
      final h = _Harness(
        songs: [fakeSong(id: 1), fakeSong(id: 2)],
        sleepTimer: timer,
      );
      addTearDown(h.dispose);
      timer.start(
        duration: const Duration(minutes: 15),
        mode: SleepTimerMode.finishCurrentSong,
      );

      h.playback.current = _view(
        trackId: BigInt.one,
        playing: true,
        positionMs: 200,
      );
      await h.coordinator.poll();
      clock = clock.add(const Duration(minutes: 16));
      // 到点但仍在播: 只打"等这首播完"标记, 不立刻停
      await h.coordinator.poll();
      expect(timer.pendingFinish, isTrue);
      expect(h.playback.plays, isEmpty);

      h.playback.current = _view(
        trackId: BigInt.one,
        playing: false,
        positionMs: 1000,
      );
      await h.coordinator.poll();
      await pumpEventQueue();

      expect(timer.fired, isTrue);
      expect(h.playback.plays, isEmpty, reason: '到点后不再取下一首');
      expect(h.queue.index, 0);
    });
  });

  group('起播 / 取链错误分支', () {
    test('取不到直链: 提示一次并自动跳过到下一首', () async {
      final h = _Harness(
        songs: [
          fakeSong(id: 1, name: 'A'),
          fakeSong(id: 2, name: 'B'),
        ],
      );
      addTearDown(h.dispose);
      api.urlByTrack['1'] = null; // 这首拿不到直链(会员/版权)

      await h.coordinator.playSong(fakeSong(id: 1, name: 'A'));
      await pumpEventQueue();

      expect(h.errors.length, 1);
      expect(h.errors.single, contains('没有可用直链'));
      expect(h.playback.plays.single.trackId, BigInt.two);
      expect(h.queue.index, 1);
      expect(h.queueChangedCalls, greaterThanOrEqualTo(1));
    });

    test('取链抛错: 转成友好文案, 队列绕一圈后停下', () async {
      final h = _Harness(songs: [fakeSong(id: 1)]);
      addTearDown(h.dispose);
      api.songUrlError = rust.FfiError(
        kind: 'network',
        retryable: false,
        detail: 'os error 104',
      );

      await h.coordinator.playSong(fakeSong(id: 1));
      await pumpEventQueue();

      expect(h.errors.single, contains('网络不稳定'));
      expect(h.playback.plays, isEmpty);
    });

    test('整队不可播(playable=false): 不取链、不播放, 只重建一次', () async {
      final h = _Harness(
        songs: [
          fakeSong(id: 1, playable: false),
          fakeSong(id: 2, playable: false),
        ],
      );
      addTearDown(h.dispose);

      await h.coordinator.playSong(fakeSong(id: 1, playable: false));
      await pumpEventQueue();

      expect(api.songUrlCalls, isEmpty);
      expect(h.playback.plays, isEmpty);
      expect(h.errors, isEmpty, reason: '无版权曲目静默跳过, 不连环弹窗');
      expect(h.notifies, greaterThan(0));
    });

    test('自动续播跳过 VIP 曲目: 静默跳过并整轮提示一次', () async {
      settings.skipVipSongs = true;
      final h = _Harness(
        songs: [
          fakeSong(id: 1, name: 'VIP 曲', vip: true),
          fakeSong(id: 2, name: '免费曲'),
        ],
      );
      addTearDown(h.dispose);

      await h.coordinator.playSong(fakeSong(id: 1, name: 'VIP 曲', vip: true));
      await pumpEventQueue();

      expect(h.playback.plays.single.trackId, BigInt.two);
      expect(h.toasts.single, contains('已跳过 1 首 VIP'));

      // 用户亲手点的那一首必须播(官方也是给前 30s 试听)
      final h2 = _Harness(songs: [fakeSong(id: 1, name: 'VIP 曲', vip: true)]);
      addTearDown(h2.dispose);
      await h2.coordinator.playSong(
        fakeSong(id: 1, name: 'VIP 曲', vip: true),
        explicit: true,
      );
      await pumpEventQueue();
      expect(h2.playback.plays.single.trackId, BigInt.one);
      expect(h2.toasts, isEmpty);
    });

    test('上一首跳过 VIP 时继续往后跳(不会被弹回刚离开的那首)', () async {
      settings.skipVipSongs = true;
      // 队列: 免费 A / VIP B / 免费 C；当前在 C, 按上一首 → B(VIP)
      final h = _Harness(
        songs: [
          fakeSong(id: 1, name: '免费 A'),
          fakeSong(id: 2, name: 'VIP B', vip: true, fee: 1),
          fakeSong(id: 3, name: '免费 C'),
        ],
        startAt: 2,
      );
      addTearDown(h.dispose);

      // 页面「上一首」: 先把下标退到 B, 再把 B 交给 playSong
      final prev = h.queue.previous();
      expect(prev!.id, BigInt.two);
      await h.coordinator.playSong(prev, backward: true);
      await pumpEventQueue();

      expect(
        h.playback.plays.single.trackId,
        BigInt.one,
        reason: '跳过 VIP 必须继续往后退到 A, 而不是 next() 回到刚离开的 C',
      );
      expect(h.queue.current!.id, BigInt.one, reason: '队列下标也要落在真正播的那首');
      expect(h.toasts.single, contains('已跳过 1 首 VIP'));
    });

    test('上一首方向: 前面连着两首 VIP 也一路退到最后那首可播的', () async {
      settings.skipVipSongs = true;
      final h = _Harness(
        songs: [
          fakeSong(id: 1, name: '免费 A'),
          fakeSong(id: 2, name: 'VIP B', vip: true, fee: 1),
          fakeSong(id: 3, name: 'VIP C', vip: true, fee: 1),
          fakeSong(id: 4, name: '免费 D'),
        ],
        startAt: 3,
      );
      addTearDown(h.dispose);

      final prev = h.queue.previous();
      await h.coordinator.playSong(prev!, backward: true);
      await pumpEventQueue();

      expect(h.playback.plays.single.trackId, BigInt.one);
      expect(h.toasts.single, contains('已跳过 2 首 VIP'));
    });

    test('预取的下一首直链一次性使用: 换曲时不再重复取链', () async {
      final h = _Harness(
        songs: [fakeSong(id: 1), fakeSong(id: 2), fakeSong(id: 3)],
      );
      addTearDown(h.dispose);

      await h.coordinator.playSong(fakeSong(id: 1));
      await pumpEventQueue();
      expect(api.songUrlCalls, [BigInt.one, BigInt.two], reason: '起播后顺手预取下一首');

      // 正常链路: 队列已定位到第二首再起播(预取的那条直链被用掉)
      h.queue.jumpTo(1);
      await h.coordinator.playSong(fakeSong(id: 2));
      await pumpEventQueue();
      expect(api.songUrlCalls, [
        BigInt.one,
        BigInt.two,
        BigInt.from(3),
      ], reason: '第二首走预取, 第三次取链是给第三首预取');
      expect(h.playback.plays.map((p) => p.trackId), [BigInt.one, BigInt.two]);
    });

    test('取链成功: 直链交给播放器, 并按曲目记一次播放历史', () async {
      final h = _Harness(songs: [fakeSong(id: 1)]);
      addTearDown(h.dispose);
      api.defaultUrl = 'http://m801.music.126.net/a.mp3';

      await h.coordinator.playSong(fakeSong(id: 1));
      await pumpEventQueue();

      expect(h.playback.plays.single.url, 'http://m801.music.126.net/a.mp3');
      expect(api.songUrlCalls, contains(BigInt.one));
      expect(h.errors, isEmpty);
    });
  });

  group('iOS 前台播放', () {
    test('取链在途切后台：旧请求和后台新意图不播放，前台手动点歌可播', () async {
      final song = fakeSong();
      final h = _Harness(songs: [song]);
      addTearDown(h.dispose);
      final gate = api.songUrlGates['1'] = Completer<void>();
      final opening = h.coordinator.playSong(song);
      await pumpEventQueue();
      expect(api.songUrlCalls, [song.id]);
      final seq = PlaybackCoordinator.playActionSeq;
      final gen = h.coordinator.playGeneration;
      await h.coordinator.pauseForBackground();
      expect(h.coordinator.playGeneration, greaterThan(gen));
      expect(PlaybackCoordinator.playActionSeq, greaterThan(seq));
      await h.coordinator.toggle();
      await h.coordinator.playSongsList([fakeSong(id: 2)], 0);
      await h.coordinator.playSong(fakeSong(id: 2));
      expect(h.queue.current!.id, song.id);
      expect(api.songUrlCalls, [song.id]);
      h.coordinator.clearBackgroundPause();
      gate.complete();
      await opening;
      expect(h.playback.plays, isEmpty);
      expect(h.playback.resumeCalls, 0);
      await h.coordinator.toggle();
      expect(h.playback.plays.single.trackId, song.id);
    });

    test('恢复现场取链未返回，回到前台后仍可手动重试且旧请求不能重复起播', () async {
      final h = _Harness(songs: [fakeSong()]);
      addTearDown(h.dispose);
      final gate = api.songUrlGates['1'] = Completer<void>();
      final old = h.coordinator.toggle();
      await pumpEventQueue();
      await h.coordinator.pauseForBackground();
      h.coordinator.clearBackgroundPause();
      api.songUrlGates.clear();
      await h.coordinator.toggle();
      expect(h.playback.plays, hasLength(1));
      gate.complete();
      await old;
      expect(h.playback.plays, hasLength(1));
      expect(h.playback.current.playing, isTrue);
    });

    test('已取到直链，封面晚到也不得起播', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final client = _ArtworkGate();
      debugImageHttpClient = client;
      addTearDown(() => debugImageHttpClient = null);
      final opening = h.coordinator.playSong(
        fakeSong(coverUrl: 'https://example.invalid/p5.jpg'),
      );
      await pumpEventQueue();
      expect(client.requested, isTrue);
      await h.coordinator.pauseForBackground();
      client.gate.completeError(const HttpException('offline'));
      await opening;
      expect(h.playback.plays, isEmpty);
      expect(api.rememberPlayCalls, isEmpty);
    });

    test('后台暂停后原生 play 才落地：补停播放器，回前台不重播', () async {
      final h = _Harness(songs: [fakeSong()]);
      addTearDown(h.dispose);
      final gate = h.playback.playGate = Completer<void>();
      final opening = h.coordinator.playSong(h.queue.current!);
      await pumpEventQueue();
      expect(h.playback.plays, hasLength(1));
      await h.coordinator.pauseForBackground();
      expect(h.playback.pauseCalls, 1);
      h.coordinator.clearBackgroundPause();
      gate.complete();
      await opening;
      expect(h.playback.pauseCalls, 2);
      expect(h.playback.current.playing, isFalse);
      expect(h.coordinator.player!.playing, isFalse);
      expect(h.playback.resumeCalls, 0);
      expect(api.rememberPlayCalls, isEmpty);
    });

    test('距末尾 800ms：屏蔽轮询与迟到 ENDED，手动继续后才允许续播', () async {
      final h = _Harness(songs: [fakeSong(), fakeSong(id: 2)]);
      addTearDown(h.dispose);
      h.queue.mode = PlayMode.sequence;
      h.playback.current = _view(
        trackId: BigInt.one,
        playing: true,
        positionMs: 200,
      );
      await h.coordinator.poll();
      final gate = h.playback.pauseGate = Completer<void>();
      final pause = h.coordinator.pauseForBackground();
      await h.coordinator.poll();
      h.coordinator.onNativeTrackEnded();
      h.coordinator.clearBackgroundPause();
      h.coordinator.onNativeTrackEnded();
      await pumpEventQueue();
      expect(h.queue.index, 0);
      expect(h.playback.plays, isEmpty);
      expect(h.playback.resumeCalls, 0);
      await h.coordinator.toggle();
      gate.complete();
      await pause;
      expect(h.playback.resumeCalls, 1);
      expect(h.coordinator.player!.playing, isTrue);
      h.coordinator.onNativeTrackEnded();
      await pumpEventQueue();
      expect(h.playback.plays.single.trackId, BigInt.two);
    });

    test('定时到点只停播，拦截晚到取链，之后手动点歌不再受旧定时器限制', () async {
      var now = DateTime(2026);
      final timer = SleepTimer(now: () => now);
      final h = _Harness(
        songs: [fakeSong(), fakeSong(id: 2)],
        sleepTimer: timer,
      );
      addTearDown(h.dispose);
      h.queue.mode = PlayMode.sequence;
      timer.onExpire = h.coordinator.stopPlayback;
      timer.start(duration: const Duration(minutes: 15));
      final gate = api.songUrlGates['1'] = Completer<void>();
      final opening = h.coordinator.playSong(h.queue.current!);
      await pumpEventQueue();
      now = now.add(const Duration(minutes: 15));
      await h.coordinator.poll();
      gate.complete();
      await opening;
      expect(timer.fired, isTrue);
      expect(h.playback.stopCalls, 1);
      expect(h.playback.plays, isEmpty);
      await h.coordinator.toggle();
      expect(timer.fired, isFalse);
      h.coordinator.onNativeTrackEnded();
      await pumpEventQueue();
      expect(h.playback.plays.map((p) => p.trackId), [BigInt.one, BigInt.two]);
    });
  });

  group('并发切歌(U1 代际守卫)', () {
    test('先发起的取链后返回: 旧的那次不覆盖播放器/快照/队列', () async {
      final h = _Harness(
        songs: [
          fakeSong(id: 1, name: 'A'),
          fakeSong(id: 2, name: 'B'),
        ],
      );
      addTearDown(h.dispose);
      h.queue.mode = PlayMode.sequence;
      final gate = api.songUrlGates['1'] = Completer<void>();

      // 第一次点歌, 卡在取链上(用户等不及, 又点了第二首)
      final first = h.coordinator.playSong(fakeSong(id: 1, name: 'A'));
      await pumpEventQueue();

      // 第二次点歌(真实链路: 页面先把队列定位到那一行再起播)
      h.queue.jumpTo(1);
      await h.coordinator.playSong(fakeSong(id: 2, name: 'B'));
      await pumpEventQueue();
      expect(h.playback.plays.map((p) => p.trackId), [BigInt.two]);
      expect(h.coordinator.player!.trackId, BigInt.two);

      // 旧的那次取链现在才完成: 结果必须作废
      gate.complete();
      await first;
      await pumpEventQueue();

      expect(h.playback.plays.map((p) => p.trackId), [
        BigInt.two,
      ], reason: '旧代不许再把播放器改成自己那首');
      expect(
        h.coordinator.player!.trackId,
        BigInt.two,
        reason: '播放条快照跟随真实播放的那首, 不被晚到的旧结果覆盖',
      );
      expect(h.queue.index, 1, reason: '队列下标归第二次起播');
      expect(h.errors, isEmpty);
    });

    test('旧代取不到直链也不提示/不跳过: 提示与队列都归新的一次', () async {
      final h = _Harness(songs: [fakeSong(id: 1), fakeSong(id: 2)]);
      addTearDown(h.dispose);
      h.queue.mode = PlayMode.sequence;
      api.urlByTrack['1'] = null; // 旧的那首本来就拿不到直链
      final gate = api.songUrlGates['1'] = Completer<void>();

      final first = h.coordinator.playSong(fakeSong(id: 1, name: 'A'));
      await pumpEventQueue();
      h.queue.jumpTo(1);
      await h.coordinator.playSong(fakeSong(id: 2, name: 'B'));
      await pumpEventQueue();

      gate.complete();
      await first;
      await pumpEventQueue();

      expect(h.errors, isEmpty, reason: '被取代的那次不该弹「没有可用直链」');
      expect(h.playback.plays.map((p) => p.trackId), [BigInt.two]);
      expect(h.queue.index, 1, reason: '旧代不许把队列往后跳(那是给别人跳的)');
      expect(h.playback.startPositions.length, 1);
    });
  });

  group('输出失败可见与重试', () {
    test('异步输出失败只提示一次且不误判自然曲终/自动跳下一首', () async {
      final h = _Harness(songs: [fakeSong(id: 1), fakeSong(id: 2)]);
      addTearDown(h.dispose);
      h.queue.mode = PlayMode.sequence;
      h.playback.current = _view(
        trackId: BigInt.one,
        playing: true,
        positionMs: 200,
        durationMs: 1000,
      );
      await h.coordinator.poll();
      expect(h.errors, isEmpty);

      final failing = _view(
        trackId: BigInt.one,
        playing: false,
        positionMs: 1000,
        durationMs: 1000,
        outputError: rust.PlaybackFailure.outputUnavailable,
      );
      h.playback.current = failing;
      await h.coordinator.poll();
      await pumpEventQueue();
      expect(h.errors, hasLength(1));
      expect(h.errors.single, contains('音频输出不可用'));
      expect(
        h.coordinator.player!.outputError,
        rust.PlaybackFailure.outputUnavailable,
      );
      expect(h.playback.plays, isEmpty, reason: '输出失败不是自然播完');
      expect(h.queue.index, 0);

      await h.coordinator.poll();
      await pumpEventQueue();
      expect(h.errors, hasLength(1), reason: '同一故障轮询不重复提示');

      h.coordinator.onNativeTrackEnded();
      await pumpEventQueue();
      expect(h.playback.plays, isEmpty, reason: '原生结束也不能把输出失败当曲终跳过');
    });

    test('显式重试成功后清除错误，下一次新故障可再次提示', () async {
      final h = _Harness(songs: [fakeSong(id: 1)]);
      addTearDown(h.dispose);
      h.playback.current = _view(
        trackId: BigInt.one,
        playing: false,
        outputError: rust.PlaybackFailure.outputLost,
      );
      await h.coordinator.poll();
      expect(h.errors, hasLength(1));
      expect(h.errors.single, contains('音频输出已中断'));

      // 用户点播放重试: resume 成功时 Rust 侧清除 output_error。
      await h.coordinator.toggle();
      await pumpEventQueue();
      expect(h.playback.resumeCalls, 1);
      expect(h.coordinator.player!.outputError, isNull);
      await h.coordinator.poll();
      expect(h.errors, hasLength(1), reason: '恢复成功不重复提示');

      h.playback.current = _view(
        trackId: BigInt.one,
        playing: false,
        outputError: rust.PlaybackFailure.outputLost,
      );
      await h.coordinator.poll();
      expect(h.errors, hasLength(2), reason: '错误清除后的新故障再次可见');
    });

    test('新起播回执带旧曲错误快照不提示，也不污染新曲后续曲终判定', () async {
      final h = _Harness(
        songs: [fakeSong(id: 1), fakeSong(id: 2), fakeSong(id: 3)],
      );
      addTearDown(h.dispose);
      h.queue.mode = PlayMode.sequence;
      h.queue.jumpTo(1);
      // 新曲 2 起播，但 play() 返回旧曲 1 的输出失败快照。
      h.playback.playState = _view(
        trackId: BigInt.one,
        playing: false,
        positionMs: 1000,
        durationMs: 1000,
        outputError: rust.PlaybackFailure.outputUnavailable,
      );
      await h.coordinator.playSong(fakeSong(id: 2));
      await pumpEventQueue();
      expect(h.errors, isEmpty, reason: '旧曲快照的错误不属于新曲');

      // 轮询仍旧快照: settle guard 拦住，仍不得提示。
      h.playback.current = _view(
        trackId: BigInt.one,
        playing: false,
        positionMs: 1000,
        durationMs: 1000,
        outputError: rust.PlaybackFailure.outputUnavailable,
      );
      await h.coordinator.poll();
      expect(h.errors, isEmpty);

      // 新曲正常落地: 输出错误已清，自然播完仍能续到下一首。
      h.playback.current = _view(
        trackId: BigInt.two,
        playing: true,
        positionMs: 200,
        durationMs: 1000,
      );
      await h.coordinator.poll();
      expect(h.coordinator.player!.trackId, BigInt.two);
      expect(h.coordinator.player!.outputError, isNull);
      expect(h.errors, isEmpty);

      h.playback.current = _view(
        trackId: BigInt.two,
        playing: false,
        positionMs: 1000,
        durationMs: 1000,
      );
      await h.coordinator.poll();
      await pumpEventQueue();
      expect(h.playback.plays.map((p) => p.trackId), [
        BigInt.two,
        BigInt.from(3),
      ]);
      expect(h.queue.index, 2);
    });

    test('同步输出失败留在当前曲目并可重试，不跳过整队', () async {
      final h = _Harness(songs: [fakeSong(id: 1), fakeSong(id: 2)]);
      addTearDown(h.dispose);
      h.queue.mode = PlayMode.sequence;
      h.playback.playError = rust.FfiError(
        kind: 'playback',
        retryable: true,
        detail: 'output_unavailable',
      );
      await h.coordinator.playSong(fakeSong(id: 1));
      await pumpEventQueue();
      expect(h.errors, hasLength(1));
      expect(h.errors.single, contains('音频输出不可用'));
      expect(h.playback.plays.map((p) => p.trackId), [
        BigInt.one,
      ], reason: '输出失败不跳到下一首');
      expect(h.queue.index, 0);

      h.playback.playError = null;
      h.playback.playState = _view(
        trackId: BigInt.one,
        playing: true,
        durationMs: 1000,
      );
      await h.coordinator.toggle();
      await pumpEventQueue();
      expect(h.playback.plays.map((p) => p.trackId), [BigInt.one, BigInt.one]);
      expect(h.coordinator.player!.playing, isTrue);
      expect(h.errors, hasLength(1), reason: '重试成功不新增错误');
    });

    test('稳定失败码映射不暴露原始错误文本', () async {
      expect(
        playbackFailureFromError(
          rust.FfiError(
            kind: 'playback',
            retryable: true,
            detail: 'output_lost',
          ),
        ),
        rust.PlaybackFailure.outputLost,
      );
      expect(
        playbackFailureFromError(
          rust.FfiError(
            kind: 'internal',
            retryable: false,
            detail: 'output_lost',
          ),
        ),
        isNull,
      );
      expect(
        playbackFailureFromCode('cache_unreadable'),
        rust.PlaybackFailure.cacheUnreadable,
      );
      expect(playbackFailureFromCode('/secret/path'), isNull);
      expect(
        playbackFailureMessage(rust.PlaybackFailure.outputSuspended),
        contains('系统暂停'),
      );
    });
  });

  group('现场恢复 / 按播放续播', () {
    test('恢复现场只摆播放条不播; 播放器空时轮询不清它; 按播放从保存位置续播', () async {
      final dir = (await Directory.systemTemp.createTemp('ncm-coord')).path;
      addTearDown(() => deleteTempPathQuietly(dir));

      final songs = [fakeSong(id: 7, name: '恢复曲'), fakeSong(id: 8)];
      await PlaybackStateStore(dir).save(
        SavedPlayback(
          songs: songs,
          index: 0,
          positionMs: 42000,
          mode: PlayMode.repeatAll,
          libraryTitle: '正在播放',
        ),
      );

      final h = _Harness(dataDir: dir);
      addTearDown(h.dispose);
      await h.coordinator.restoreFromDisk(dir);
      await pumpEventQueue();

      expect(h.coordinator.player!.trackId, BigInt.from(7));
      expect(h.coordinator.player!.playing, isFalse, reason: '冷启动不自动吓人一跳');
      expect(h.queue.items.length, 2);
      expect(h.queue.index, 0);
      expect(h.restoredCalls, 1, reason: '页面态清零由 onRestored 做');
      expect(h.playback.plays, isEmpty);

      // 播放器实际为空: 不能把恢复出来的播放条覆盖掉
      h.playback.current = PlayerView.empty;
      await h.coordinator.poll();
      expect(h.coordinator.player!.trackId, BigInt.from(7));
      expect(h.coordinator.player!.positionMs, BigInt.from(42000));

      // 用户按播放 → 取链 + 从保存的位置续播
      await h.coordinator.toggle();
      await pumpEventQueue();
      expect(h.playback.plays.single.trackId, BigInt.from(7));
      // F7: 起播位置**随 play 一起**传给原生(Android 用它做 MediaItem 起播位置),
      // 不再只靠起播后的 seek —— 那条路径在真机上会先按 0 加载一段再跳。
      expect(h.playback.startPositions.single, BigInt.from(42000));
      // 桌面(Rust)没有该参数, 起播后仍 seek 同一位置 ⇒ 两条路都保住
      expect(h.seeks.single, 42000.0);
      expect(h.coordinator.player!.playing, isTrue);

      // 续播位置只对"恢复出来的那一首"生效: 用户另点一首不能从 42s 开始
      await h.coordinator.playSong(fakeSong(id: 9, name: '另一首'));
      await pumpEventQueue();
      expect(h.playback.startPositions.last, isNull);
    });

    test('桌面续播 await seekTo 期间换歌: 旧代不写历史/歌词/响度账本', () async {
      final dir = (await Directory.systemTemp.createTemp('ncm-coord')).path;
      addTearDown(() => deleteTempPathQuietly(dir));

      final songA = fakeSong(id: 7, name: '旧曲', durationMs: 200000);
      final songB = fakeSong(id: 8, name: '新曲', durationMs: 200000);
      await PlaybackStateStore(dir).save(
        SavedPlayback(
          songs: [songA, songB],
          index: 0,
          positionMs: 42000,
          mode: PlayMode.repeatAll,
          libraryTitle: '正在播放',
        ),
      );

      final h = _Harness(dataDir: dir);
      addTearDown(h.dispose);
      await h.coordinator.restoreFromDisk(dir);
      await pumpEventQueue();
      h.playback.current = PlayerView.empty;
      // 恢复现场自身对 A 取过一次歌词(基线); 之后只断言 A 的旧 seek 回包不再触发新副作用
      final lyricAFromRestore = api.lyricCalls
          .where((id) => id == songA.id)
          .length;

      final seekGate = h.seekGate = Completer<void>();
      final pendingA = h.coordinator.playSong(songA, explicit: true);
      await pumpEventQueue();
      expect(h.seeks, [42000.0], reason: '桌面续播起播后发起 seek');
      expect(h.playback.plays.map((p) => p.trackId), [BigInt.from(7)]);

      // seek 在飞: 用户点了另一首 B 并正常落地(历史/歌词都归 B)
      await h.coordinator.playSong(songB, explicit: true);
      await pumpEventQueue();
      expect(h.playback.plays.map((p) => p.trackId), [
        BigInt.from(7),
        BigInt.from(8),
      ]);
      expect(api.rememberPlayCalls, contains(BigInt.from(8)));

      // 旧代 A 的 seek 回包晚到: 必须立刻作废, 不许继续跑 A 的历史/歌词/响度账本
      seekGate.complete();
      await pendingA;
      await pumpEventQueue();
      expect(
        api.rememberPlayCalls,
        isNot(contains(BigInt.from(7))),
        reason: '旧代 seek 回包后不许把 A 写进听歌历史',
      );
      expect(
        api.lyricCalls.where((id) => id == songA.id).length,
        lyricAFromRestore,
        reason: '旧代 seek 回包后不许 lyric.load(A) 覆盖正在播的 B 的歌词',
      );

      // 响度账本: B 落地后账本已记 B; 旧代 A 若回写 A, 下一轮 poll 会把 B 当换曲重算主色
      final paletteBefore = h.paletteCalls;
      h.playback.current = _view(
        trackId: BigInt.from(8),
        playing: true,
        positionMs: 0,
        durationMs: 200000,
      );
      await h.coordinator.poll();
      expect(
        h.paletteCalls,
        paletteBefore,
        reason: '旧代不得把响度账本改回 A(否则 B 会被误判为换曲)',
      );
    });

    test('恢复现场按播放: 取链期间轮询不把记忆位置冲成 00:00', () async {
      final dir = (await Directory.systemTemp.createTemp('ncm-coord')).path;
      addTearDown(() => deleteTempPathQuietly(dir));

      final songs = [fakeSong(id: 7, name: '恢复曲')];
      await PlaybackStateStore(dir).save(
        SavedPlayback(
          songs: songs,
          index: 0,
          positionMs: 42000,
          mode: PlayMode.repeatAll,
          libraryTitle: '正在播放',
        ),
      );

      final h = _Harness(dataDir: dir);
      addTearDown(h.dispose);
      await h.coordinator.restoreFromDisk(dir);
      await pumpEventQueue();
      h.playback.current = PlayerView.empty;

      // 取链挂起: 播放器此时仍是空的, poll 不得覆盖恢复出来的播放条/位置
      final gate = api.songUrlGates['7'] = Completer<void>();
      final pending = h.coordinator.toggle();
      await pumpEventQueue();
      await h.coordinator.poll();
      expect(h.coordinator.player!.trackId, BigInt.from(7));
      expect(h.coordinator.player!.positionMs, BigInt.from(42000));

      gate.complete();
      await pending;
      await pumpEventQueue();
      expect(h.playback.startPositions.single, BigInt.from(42000));
    });

    test('恢复现场按播放后: 原生快照未刷新时轮询不把进度条冲回开头', () async {
      final dir = (await Directory.systemTemp.createTemp('ncm-coord')).path;
      addTearDown(() => deleteTempPathQuietly(dir));

      final songs = [fakeSong(id: 7, name: '恢复曲', durationMs: 200000)];
      await PlaybackStateStore(dir).save(
        SavedPlayback(
          songs: songs,
          index: 0,
          positionMs: 42000,
          mode: PlayMode.repeatAll,
          libraryTitle: '正在播放',
        ),
      );

      final h = _Harness(dataDir: dir);
      addTearDown(h.dispose);
      await h.coordinator.restoreFromDisk(dir);
      await pumpEventQueue();
      h.playback.current = PlayerView.empty;
      // Android play() 返回的合成快照: 立即带起播位置
      h.playback.playState = _view(
        trackId: BigInt.from(7),
        playing: true,
        positionMs: 42000,
        durationMs: 200000,
      );

      await h.coordinator.toggle();
      await pumpEventQueue();
      expect(h.coordinator.player!.positionMs, BigInt.from(42000));

      // 原生 PlayerInfo 还没追上: 连续两次轮询读到空/位置 0 的旧快照
      h.playback.current = PlayerView.empty;
      await h.coordinator.poll();
      expect(h.coordinator.player!.trackId, BigInt.from(7));
      expect(h.coordinator.player!.positionMs, BigInt.from(42000));

      h.playback.current = _view(
        trackId: BigInt.from(7),
        playing: true,
        positionMs: 0,
        durationMs: 200000,
      );
      await h.coordinator.poll();
      await h.coordinator.poll();
      expect(
        h.coordinator.player!.positionMs,
        BigInt.from(42000),
        reason: '未追上的旧快照不许把进度条冲回 00:00',
      );

      // 快照追上(同曲、位置不低于起播点、时长已回来) → 正常跟播
      h.playback.current = _view(
        trackId: BigInt.from(7),
        playing: true,
        positionMs: 43000,
        durationMs: 200000,
      );
      await h.coordinator.poll();
      expect(h.coordinator.player!.positionMs, BigInt.from(43000));
    });

    test('恢复现场按播放失败: 保留记忆位置, 重试仍从 42s 起播', () async {
      final dir = (await Directory.systemTemp.createTemp('ncm-coord')).path;
      addTearDown(() => deleteTempPathQuietly(dir));

      final songs = [fakeSong(id: 7, name: '恢复曲')];
      await PlaybackStateStore(dir).save(
        SavedPlayback(
          songs: songs,
          index: 0,
          positionMs: 42000,
          mode: PlayMode.repeatAll,
          libraryTitle: '正在播放',
        ),
      );

      final h = _Harness(dataDir: dir);
      addTearDown(h.dispose);
      await h.coordinator.restoreFromDisk(dir);
      await pumpEventQueue();
      h.playback.current = PlayerView.empty;

      api.songUrlError = StateError('network down');
      await h.coordinator.toggle();
      await pumpEventQueue();
      await h.coordinator.poll();
      expect(h.coordinator.player!.positionMs, BigInt.from(42000));
      expect(h.errors, isNotEmpty);

      api.songUrlError = null;
      await h.coordinator.toggle();
      await pumpEventQueue();
      expect(h.playback.startPositions.single, BigInt.from(42000));
    });

    test('点击暂停 → 播放按下 → 分别走 pause/resume 并立刻落盘', () async {
      final dir = (await Directory.systemTemp.createTemp('ncm-coord')).path;
      addTearDown(() => deleteTempPathQuietly(dir));
      final h = _Harness(songs: [fakeSong(id: 1)], dataDir: dir);
      addTearDown(h.dispose);
      // 播放态真相在协调器: 先 adopt 一个"正在播放", toggle 才会走 pause 而不是起播
      h.playback.current = _view(trackId: BigInt.one, playing: true);
      h.coordinator.adoptPlayer(h.playback.current);

      await h.coordinator.toggle();
      expect(h.playback.pauseCalls, 1);
      expect(h.coordinator.player!.playing, isFalse);

      await h.coordinator.toggle();
      expect(h.playback.resumeCalls, 1);
      expect(h.coordinator.player!.playing, isTrue);
      // 落盘是 unawaited 的真实文件 IO: 不能用固定 sleep(全量并发跑时会假红, 2026-11-20 实测),
      // 改成有界轮询, 直到文件可读为止(仍带 2s 上限, 超时照常失败)。
      final state = await _waitForPersistedState(dir);
      expect(state, isNotNull, reason: '暂停/继续必须立刻记住位置');
      expect(state!.songs.length, 1);
    });
    test('toggle() 暂停/继续推进 playActionSeq: 取数在飞期间按暂停/继续旧回包 stale', () async {
      final h = _Harness(songs: [fakeSong(id: 1)]);
      addTearDown(h.dispose);
      h.playback.current = _view(trackId: BigInt.one, playing: true);
      h.coordinator.adoptPlayer(h.playback.current);

      // 模拟心动模式/私人 FM 入口: 取数前捕获用户播放意图序号。
      final fetchAction = PlaybackCoordinator.playActionSeq;
      // 取数在飞, 用户只按暂停(队列/引导态/playGeneration 都不变)。
      final pauseGate = h.playback.pauseGate = Completer<void>();
      final pendingPause = h.coordinator.toggle();
      await pumpEventQueue();
      expect(
        PlaybackCoordinator.playActionSeq,
        isNot(fetchAction),
        reason: '暂停入口必须推进 playActionSeq(即使 pause 命令仍在途)',
      );
      expect(
        fetchAction != PlaybackCoordinator.playActionSeq,
        isTrue,
        reason: '取数在飞期间按暂停 → 旧回包 stale, 不得整队覆盖并抢播',
      );
      pauseGate.complete();
      await pendingPause;
      await pumpEventQueue();
      expect(h.playback.pauseCalls, 1);
      expect(h.coordinator.player!.playing, isFalse);

      // 继续(播放)走 resume 分支, 同样要推进序号作废在飞取数。
      final resumeAction = PlaybackCoordinator.playActionSeq;
      await h.coordinator.toggle();
      expect(h.playback.resumeCalls, 1);
      expect(
        PlaybackCoordinator.playActionSeq,
        isNot(resumeAction),
        reason: '继续入口必须推进 playActionSeq, 旧回包 stale',
      );
      expect(h.coordinator.player!.playing, isTrue);
    });
    test('恢复现场并发两次起播同一首: 后发起的一次仍带记忆位置 42s', () async {
      final dir = (await Directory.systemTemp.createTemp('ncm-coord')).path;
      addTearDown(() => deleteTempPathQuietly(dir));

      final song = fakeSong(id: 7, name: '恢复曲', durationMs: 200000);
      await PlaybackStateStore(dir).save(
        SavedPlayback(
          songs: [song],
          index: 0,
          positionMs: 42000,
          mode: PlayMode.repeatAll,
          libraryTitle: '正在播放',
        ),
      );

      final h = _Harness(dataDir: dir);
      addTearDown(h.dispose);
      await h.coordinator.restoreFromDisk(dir);
      await pumpEventQueue();
      h.playback.current = PlayerView.empty;

      final gate = h.playback.playGate = Completer<void>();
      final first = h.coordinator.playSong(song, explicit: true);
      await pumpEventQueue();
      final second = h.coordinator.playSong(song, explicit: true);
      await pumpEventQueue();
      expect(h.playback.startPositions.length, 2);
      gate.complete();
      await Future.wait([first, second]);
      await pumpEventQueue();

      expect(h.playback.startPositions.length, 2);
      expect(
        h.playback.startPositions.last,
        BigInt.from(42000),
        reason: '续播位置只能成功落地后才清, 后发起的那次不能从 0 起播',
      );

      // 成功落地后记忆位置已经消费: 再播同一首从头开始
      await h.coordinator.playSong(song, explicit: true);
      await pumpEventQueue();
      expect(h.playback.startPositions.last, isNull);
    });

    test('恢复现场连点两次播放: 取链期间只发起一次起播', () async {
      final dir = (await Directory.systemTemp.createTemp('ncm-coord')).path;
      addTearDown(() => deleteTempPathQuietly(dir));

      final song = fakeSong(id: 7, name: '恢复曲', durationMs: 200000);
      await PlaybackStateStore(dir).save(
        SavedPlayback(
          songs: [song],
          index: 0,
          positionMs: 42000,
          mode: PlayMode.repeatAll,
          libraryTitle: '正在播放',
        ),
      );

      final h = _Harness(dataDir: dir);
      addTearDown(h.dispose);
      await h.coordinator.restoreFromDisk(dir);
      await pumpEventQueue();
      h.playback.current = PlayerView.empty;

      final gate = api.songUrlGates['7'] = Completer<void>();
      final first = h.coordinator.toggle();
      await pumpEventQueue();
      final second = h.coordinator.toggle();
      await pumpEventQueue();
      expect(
        api.songUrlCalls.where((id) => id == BigInt.from(7)).length,
        1,
        reason: '取链期间第二次 toggle 不应再发起取链(_resumeStarting 缺失会变 2)',
      );
      gate.complete();
      await Future.wait([first, second]);
      await pumpEventQueue();

      expect(h.playback.plays, hasLength(1), reason: '连点两次不能并发起播两次');
      expect(h.playback.startPositions.single, BigInt.from(42000));
    });

    test('暂停回包晚到且期间已换歌: 旧暂停快照不许覆盖新曲状态', () async {
      final h = _Harness(songs: [fakeSong(id: 1), fakeSong(id: 2)]);
      addTearDown(h.dispose);
      h.playback.current = _view(
        trackId: BigInt.one,
        playing: true,
        positionMs: 5000,
        durationMs: 200000,
      );
      h.coordinator.adoptPlayer(h.playback.current);

      final gate = h.playback.pauseGate = Completer<void>();
      final pendingPause = h.coordinator.toggle();
      await pumpEventQueue();

      // 暂停命令还没回来, 用户直接点了另一首
      await h.coordinator.playSong(fakeSong(id: 2), explicit: true);
      await pumpEventQueue();
      expect(h.coordinator.player!.trackId, BigInt.two);

      gate.complete();
      await pendingPause;
      await pumpEventQueue();
      expect(h.coordinator.player!.trackId, BigInt.two);
      expect(
        h.coordinator.player!.playing,
        isTrue,
        reason: '旧曲暂停回包不能把新曲播放态压成暂停',
      );
    });

    test('停止等待原生清空期间: 旧曲快照不回灌播放条, 但轮询心跳照跑', () async {
      var clock = DateTime(2026, 1, 1, 23, 0);
      final timer = SleepTimer(now: () => clock);
      var expired = 0;
      timer.onExpire = () => expired += 1;
      final h = _Harness(
        songs: [fakeSong(id: 1, name: '停止中')],
        sleepTimer: timer,
      );
      addTearDown(h.dispose);

      h.coordinator.adoptPlayer(
        _view(
          trackId: BigInt.one,
          playing: true,
          positionMs: 500,
          durationMs: 200000,
        ),
      );
      await h.coordinator.stopPlayback();
      expect(h.coordinator.player!.trackId, isNull);
      expect(h.playback.stopCalls, 1);

      // 原生还没清空(仍回旧曲快照): 播放条不许被复活, 但心跳照常走完
      h.playback.current = _view(
        trackId: BigInt.one,
        playing: true,
        positionMs: 600,
        durationMs: 200000,
      );
      timer.start(
        duration: const Duration(minutes: 15),
        mode: SleepTimerMode.immediate,
      );
      clock = clock.add(const Duration(minutes: 16));
      await h.coordinator.poll();
      expect(
        h.coordinator.player!.trackId,
        isNull,
        reason: '停止期间原生仍回旧 trackId, 旧曲快照不许把播放条复活',
      );
      expect(expired, 1, reason: '轮询心跳不能被整段跳过(睡眠定时到点立刻停要照常触发)');

      // 原生快照清空后 _expectStopped 收敛: 后续新曲正常回灌
      h.playback.current = PlayerView.empty;
      await h.coordinator.poll();
      h.playback.current = _view(
        trackId: BigInt.two,
        playing: true,
        positionMs: 100,
        durationMs: 200000,
      );
      await h.coordinator.poll();
      expect(
        h.coordinator.player!.trackId,
        BigInt.two,
        reason: '_expectStopped 必须在原生清空后收敛',
      );
    });

    test('换歌在途期间捕获的 playerEpoch 在换歌 adopt 后失效', () async {
      final h = _Harness(
        songs: [
          fakeSong(id: 1, name: '旧'),
          fakeSong(id: 2, name: '新'),
        ],
      );
      addTearDown(h.dispose);
      h.coordinator.adoptPlayer(
        _view(
          trackId: BigInt.one,
          playing: true,
          positionMs: 100,
          durationMs: 200000,
        ),
      );

      final gate = api.songUrlGates['2'] = Completer<void>();
      final pending = h.coordinator.playSong(
        fakeSong(id: 2, name: '新'),
        explicit: true,
      );
      await pumpEventQueue();
      // 换歌在途(playGeneration 已经抢过代际): 此刻发出的 seek 捕获旧 epoch
      final epochDuringSwap = h.coordinator.playerEpoch;

      gate.complete();
      await pending;
      await pumpEventQueue();
      expect(h.coordinator.player!.trackId, BigInt.two);
      expect(
        h.coordinator.playerEpoch,
        isNot(epochDuringSwap),
        reason: '新曲落地 adoptPlayer 必须 bump playerEpoch, 旧 seek 回包才能作废',
      );
    });

    test('并发 poll 乱序返回: 先发起的旧快照不覆盖后发起的新结果', () async {
      final h = _Harness(songs: [fakeSong(id: 1)]);
      addTearDown(h.dispose);

      h.playback.current = _view(
        trackId: BigInt.one,
        playing: true,
        positionMs: 100,
        durationMs: 200000,
      );
      final gate = Completer<void>();
      h.playback.stateGates.add(gate);
      final oldPoll = h.coordinator.poll();
      await pumpEventQueue();

      h.playback.current = _view(
        trackId: BigInt.one,
        playing: true,
        positionMs: 200,
        durationMs: 200000,
      );
      await h.coordinator.poll();
      expect(h.coordinator.player!.positionMs, BigInt.from(200));

      gate.complete();
      await oldPoll;
      expect(
        h.coordinator.player!.positionMs,
        BigInt.from(200),
        reason: '晚到的旧 poll 不许把位置倒回 100ms',
      );
    });

    test('在途 poll 跨越显式 adopt: 旧快照作废', () async {
      final h = _Harness(songs: [fakeSong(id: 1)]);
      addTearDown(h.dispose);

      h.playback.current = _view(
        trackId: BigInt.one,
        playing: true,
        positionMs: 100,
        durationMs: 200000,
      );
      final gate = Completer<void>();
      h.playback.stateGates.add(gate);
      final oldPoll = h.coordinator.poll();
      await pumpEventQueue();

      h.coordinator.adoptPlayer(
        _view(
          trackId: BigInt.one,
          playing: true,
          positionMs: 500,
          durationMs: 200000,
        ),
      );
      gate.complete();
      await oldPoll;
      expect(h.coordinator.player!.positionMs, BigInt.from(500));
    });

    test('手动起播取链期间旧曲播完: 不抢跑自动续播', () async {
      final h = _Harness(
        songs: [fakeSong(id: 1), fakeSong(id: 2), fakeSong(id: 3)],
      );
      addTearDown(h.dispose);

      h.coordinator.adoptPlayer(
        _view(
          trackId: BigInt.one,
          playing: true,
          positionMs: 990,
          durationMs: 1000,
        ),
      );
      h.playback.current = _view(
        trackId: BigInt.one,
        playing: false,
        positionMs: 1000,
        durationMs: 1000,
      );

      final gate = api.songUrlGates['3'] = Completer<void>();
      final pending = h.coordinator.playSong(fakeSong(id: 3), explicit: true);
      await pumpEventQueue();
      await h.coordinator.poll();
      expect(h.playback.plays, isEmpty);

      gate.complete();
      await pending;
      await pumpEventQueue();
      expect(h.playback.plays.map((p) => p.trackId), [
        BigInt.from(3),
      ], reason: '用户选的新曲不能被旧曲的自动下一首取代');
    });
  });
}

/// 有界轮询: 等 unawaited 的落盘真正完成(最多 2s, 每 10ms 复查一次)。
///
/// 固定 sleep 在全量并发跑时会偶尔早于 IO 完成 → 假红(2026-11-20 实测两次)。
Future<SavedPlayback?> _waitForPersistedState(String dir) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  for (;;) {
    final state = await PlaybackStateStore(dir).load();
    if (state != null || !DateTime.now().isBefore(deadline)) return state;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// 平台通道类错误的最小替身(不依赖 flutter/services, 只让 state() 抛一次)。
class PlatformExceptionLike implements Exception {
  PlatformExceptionLike(this.message);
  final String message;
  @override
  String toString() => 'PlatformExceptionLike($message)';
}
