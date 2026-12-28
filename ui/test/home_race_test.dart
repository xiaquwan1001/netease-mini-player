// 首页异步回包代际守卫回归(race-audit-20261219 候选 2 / 3 / 18)。
//
// 用真实 HomePage + mock `ncm/player` 通道 + 可控 Completer 的 RustLib 替身,
// 把「A 发起点歌类操作 → 期间用户点了另一首歌(B) → A 的旧回包晚到」固定成
// 确定性时序, 断言旧回包:
// - 心动模式: 不把队列换成心动列表、不抢播、失败也不弹 toast; 连点只发一轮;
// - 联想单曲: 不把队列重置成 [A]、不抢播、取不到时也不弹 toast;
// - 私人 FM: 不整队覆盖用户刚点的歌。
import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated_io.dart'
    show Uint64List;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/app_shell.dart'
    show
        NcmRouteObserver,
        PlayerBarHost,
        modalRouteOpen,
        pageDepth,
        playerBarSlot;
import 'package:minincm/src/category_bar.dart';
import 'package:minincm/src/home/home_page.dart';
import 'package:minincm/src/platform_is.dart' show debugForceAndroid;
import 'package:minincm/src/playback.dart';
import 'package:minincm/src/playback_bridge.dart';
import 'package:minincm/src/recommend_view.dart' show RecommendView;
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart';
import 'package:minincm/src/update_checker.dart'
    show UpdateCheckHost, UpdateInfo;

import 'support/fakes.dart';
import 'support/nav_chrome.dart';

const MethodChannel _channel = MethodChannel('ncm/player');

/// 可精确挂起指定接口回包的 Rust 侧替身。
class _FakeApi implements RustLibApi {
  String dataDir = '';

  final List<BigInt> heartCalls = <BigInt>[];
  final Queue<Completer<List<rust.SongDto>>> heartQueue =
      Queue<Completer<List<rust.SongDto>>>();
  List<rust.SongDto> heartSongs = const <rust.SongDto>[];

  int fmCalls = 0;
  final Queue<Completer<List<rust.SongDto>>> fmQueue =
      Queue<Completer<List<rust.SongDto>>>();
  List<rust.SongDto> fmSongs = const <rust.SongDto>[];

  final List<BigInt> detailCalls = <BigInt>[];
  final Queue<Completer<rust.SongDto?>> detailQueue =
      Queue<Completer<rust.SongDto?>>();

  List<rust.SuggestItem> suggestions = const <rust.SuggestItem>[];
  final List<BigInt> lyricCalls = <BigInt>[];

  void reset() {
    heartCalls.clear();
    heartQueue.clear();
    heartSongs = const <rust.SongDto>[];
    fmCalls = 0;
    fmQueue.clear();
    fmSongs = const <rust.SongDto>[];
    detailCalls.clear();
    detailQueue.clear();
    suggestions = const <rust.SuggestItem>[];
    lyricCalls.clear();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');

  @override
  Future<rust.InitInfo> crateApiInit({String? dataDir}) async => rust.InitInfo(
    dataDir: dataDir ?? this.dataDir,
    deviceId: 'device',
    loggedIn: true,
    vip: false,
    providers: const <rust.ProviderInfo>[],
  );

  @override
  Future<rust.AccountDto> crateApiAccountAccountSyncActive() async =>
      rust.AccountDto(
        userId: BigInt.one,
        nickname: '测试账号',
        active: true,
        vip: false,
      );

  @override
  Future<Uint64List> crateApiLibraryLikedIds() async =>
      Uint64List.fromList(const <int>[]);

  @override
  Future<BigInt> crateApiSocialMyUid() async => BigInt.one;

  @override
  Future<List<rust.AccountDto>> crateApiAccountAccounts() async =>
      const <rust.AccountDto>[];

  @override
  Future<List<rust.Playlist>> crateApiLibraryMyPlaylists() async =>
      const <rust.Playlist>[];

  @override
  Future<List<rust.SongDto>> crateApiRecommendHeartModeSongs({
    required BigInt songId,
    required BigInt playlistId,
    required int count,
  }) {
    heartCalls.add(songId);
    if (heartQueue.isNotEmpty) return heartQueue.removeFirst().future;
    return Future<List<rust.SongDto>>.value(heartSongs);
  }

  @override
  Future<List<rust.SongDto>> crateApiRecommendPersonalFm({required int limit}) {
    fmCalls += 1;
    if (fmQueue.isNotEmpty) return fmQueue.removeFirst().future;
    return Future<List<rust.SongDto>>.value(fmSongs);
  }

  @override
  Future<rust.SongDto?> crateApiLibrarySongDetail({required BigInt songId}) {
    detailCalls.add(songId);
    if (detailQueue.isNotEmpty) return detailQueue.removeFirst().future;
    return Future<rust.SongDto?>.value(null);
  }

  @override
  Future<rust.StreamUrl> crateApiAccountSongUrl({
    required BigInt trackId,
    required String level,
    String? name,
    String? singer,
    String? albumName,
    BigInt? interval,
  }) async => rust.StreamUrl(
    url: 'http://m801.music.126.net/track.mp3',
    quality: level,
    isTrial: false,
  );

  @override
  String crateApiPlaybackPlaybackUserAgent() => 'MiniNCM-Test-UA';

  @override
  Future<rust.SearchBundleDto> crateApiSearchSearchAll({
    required String keywords,
    required int limit,
  }) async => rust.SearchBundleDto(
    songs: [
      for (var i = 0; i < (keywords == 'short' ? 1 : limit); i++)
        fakeSong(id: i + 1, name: '$keywords-$i'),
    ],
    songTotal: BigInt.from(keywords == 'short' ? 1 : limit),
    artists: const [],
    albums: const [],
    playlists: const [],
    podcasts: const [],
    users: const [],
    mvs: const [],
  );

  @override
  Future<List<String>> crateApiSearchRecordSearch({
    required String keyword,
  }) async => [keyword];

  @override
  Future<List<rust.SuggestItem>> crateApiSearchSearchSuggest({
    required String keywords,
  }) async => suggestions;

  @override
  Future<rust.SearchExact> crateApiSearchSearchExact({
    required String keywords,
  }) async => const rust.SearchExact(
    orders: <String>[],
    artists: <rust.Artist>[],
    playlists: <rust.Playlist>[],
    podcasts: <rust.PodcastRadio>[],
  );

  @override
  Future<List<String>> crateApiSearchSearchSuggestKeywords({
    required String keywords,
  }) async => const <String>[];

  @override
  Future<List<String>> crateApiSearchSearchHistory() async => const <String>[];

  @override
  Future<List<rust.HotSearchTerm>> crateApiSearchHotSearch() async =>
      const <rust.HotSearchTerm>[];

  @override
  Future<rust.DefaultSearch?> crateApiSearchDefaultSearch() async => null;

  @override
  Future<bool> crateApiSearchRememberPlay({required rust.SongDto song}) async =>
      true;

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
  Future<List<rust.SongDto>> crateApiRecommendDailyRecommendSongs() async =>
      const <rust.SongDto>[];

  @override
  Future<List<rust.Playlist>>
  crateApiRecommendDailyRecommendPlaylists() async => const <rust.Playlist>[];

  @override
  Future<List<rust.PodcastRadio>> crateApiPodcastPodcastHot({
    required int limit,
  }) async => const <rust.PodcastRadio>[];

  @override
  Future<List<rust.StyleTag>> crateApiMeStylePreference() async =>
      const <rust.StyleTag>[];

  @override
  Future<List<rust.SongDto>> crateApiRecommendNewSongs({
    required int limit,
  }) async => const <rust.SongDto>[];

  @override
  Future<List<rust.AlbumItem>> crateApiDiscoverNewAlbums({
    required int limit,
    required int offset,
  }) async => const <rust.AlbumItem>[];
}

/// 第 2 次读 [id] 时抛错, 其余次数正常。
///
/// 心跳/心动模式落地队列时在推荐循环里读第 1 次; 随后 `_coordinator.playSong`
/// 入口的 `isLocalAudioTrackId(song.id)` 是第 2 次 —— 用它在「队列/引导态已落地」
/// 之后注入一次确定性失败, 之后 UI 重建再读 id 不受影响。
class _FailSecondIdReadSong extends rust.SongDto {
  // ignore: use_super_parameters -- 需要保留 id 副本供计数 getter 返回
  _FailSecondIdReadSong({required BigInt id, required String name})
    : _id = id,
      super(
        id: id,
        name: name,
        artist: '艺人',
        artistId: BigInt.one,
        album: '专辑',
        albumId: BigInt.one,
        coverUrl: null,
        durationMs: BigInt.from(1000),
        fee: 0,
        vip: false,
        paid: false,
        playable: true,
      );

  final BigInt _id;
  int _idReads = 0;

  @override
  BigInt get id {
    _idReads += 1;
    if (_idReads == 2) throw StateError('心动起播失败');
    return _id;
  }
}

Map<String, Object?> _stateMap({
  int? trackId,
  bool playing = false,
  int positionMs = 0,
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
  tester.view.physicalSize = const Size(420, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  pageDepth.value = 0;
  modalRouteOpen.value = false;
  addTearDown(() {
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
  // bootstrap 里的 AppSettings.load / restoreFromDisk 是真实文件 IO, 给事件循环
  // 真实窗口让它们跑完; 直到 RecommendView 收到 InitInfo(loggedIn) 再返回。
  for (var i = 0; i < 30; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
    final rv = find.byType(RecommendView);
    if (rv.evaluate().isNotEmpty &&
        tester.widget<RecommendView>(rv.first).loggedIn) {
      break;
    }
  }
  await tester.pump(const Duration(milliseconds: 16));
}

Future<void> _teardownHome(WidgetTester tester) async {
  // 放掉启动后台更新检查的 3s 延时定时器(避免测试结束残留 timer)
  await tester.pump(const Duration(seconds: 4));
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, null);
  PlaybackBridge.instance.resetDebugOverride();
}

/// 等待若干帧(让 channel/rust 假 Future 的微任务都落地), 不等待真实时钟。
Future<void> _settle(WidgetTester tester, {int frames = 10}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final api = _FakeApi();
  RustLib.initMock(api: api);

  final settings = AppSettings.instance;
  late bool loudnessNormalize;
  late bool skipVipSongs;
  late int cacheLimitMb;
  late String dir;
  late Future<UpdateInfo?> Function(String) checkOverride;

  setUp(() async {
    api.reset();
    dir = (await Directory.systemTemp.createTemp('ncm-home-race')).path;
    api.dataDir = dir;
    loudnessNormalize = settings.loudnessNormalize;
    skipVipSongs = settings.skipVipSongs;
    cacheLimitMb = settings.cacheLimitMb;
    settings.loudnessNormalize = false;
    settings.skipVipSongs = false;
    settings.cacheLimitMb = 0;
    debugForceAndroid = true;
    Playback.debugResetActionStateCache();
    Playback.debugResetUserAgentCache();
    checkOverride = UpdateCheckHost.check;
    UpdateCheckHost.check = (_) async => null;
  });

  tearDown(() async {
    settings.loudnessNormalize = loudnessNormalize;
    settings.skipVipSongs = skipVipSongs;
    settings.cacheLimitMb = cacheLimitMb;
    settings.notifyListeners();
    debugForceAndroid = false;
    Playback.debugResetActionStateCache();
    Playback.debugResetUserAgentCache();
    UpdateCheckHost.check = checkOverride;
    try {
      await Directory(dir).delete(recursive: true);
    } catch (_) {}
  });

  /// 播放条通道替身: 记录每次 `play` 的曲目 id; `state` 返回最后一次 play 的状态。
  ({_Handler handler, List<int> plays}) makeChannel() {
    final plays = <int>[];
    var state = _stateMap();
    Future<Object?> handler(MethodCall call) async {
      switch (call.method) {
        case 'dataDir':
          return dir;
        case 'state':
          return state;
        case 'play':
          final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
          final trackId = (args['trackId'] as num).toInt();
          plays.add(trackId);
          state = _stateMap(trackId: trackId, playing: true);
          return state;
        case 'pause':
          state = <String, Object?>{...state, 'playing': false};
          return state;
        case 'resume':
          state = <String, Object?>{...state, 'playing': true};
          return state;
        case 'seek':
          final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
          state = <String, Object?>{...state, 'positionMs': args['positionMs']};
          return state;
        case 'stop':
          state = _stateMap();
          return state;
        case 'configure':
          return <String, Object?>{'ok': true};
        default:
          return null;
      }
    }

    return (handler: handler, plays: plays);
  }

  testWidgets('心动模式旧回包晚到: 不改队列也不抢播用户在取数期间点的歌', (tester) async {
    final ch = makeChannel();
    await _pumpHome(tester, ch.handler);
    addTearDown(() => _teardownHome(tester));

    // seed 当前曲目 + 队列
    unawaited(
      PlaybackBridge.instance.playSongs([fakeSong(id: 1, name: '种子')], 0),
    );
    await _settle(tester);
    expect(ch.plays, [1]);

    final heartGate = Completer<List<rust.SongDto>>();
    api.heartQueue.add(heartGate);
    await tester.tap(find.text('心动模式'));
    await _settle(tester, frames: 4);
    expect(api.heartCalls, hasLength(1), reason: '应发起心动模式取数');

    // 取数在飞: 用户从列表点了另一首 B(队列/起播已换代)
    unawaited(
      PlaybackBridge.instance.playSongs([fakeSong(id: 2, name: 'B')], 0),
    );
    await _settle(tester);
    expect(ch.plays, [1, 2]);

    // 旧回包晚到(心动推荐 101/102): 必须作废, 不整队覆盖/不抢播
    heartGate.complete([
      fakeSong(id: 101, name: '心动1'),
      fakeSong(id: 102, name: '心动2'),
    ]);
    await _settle(tester);
    expect(ch.plays, [1, 2], reason: '旧心动回包不许把用户刚点的歌抢播掉(才会出现额外 track)');
  });

  testWidgets('心动模式取数失败晚到: 旧回的失败 toast 不盖新操作', (tester) async {
    final ch = makeChannel();
    await _pumpHome(tester, ch.handler);
    addTearDown(() => _teardownHome(tester));
    unawaited(
      PlaybackBridge.instance.playSongs([fakeSong(id: 1, name: '种子')], 0),
    );
    await _settle(tester);

    final heartGate = Completer<List<rust.SongDto>>();
    api.heartQueue.add(heartGate);
    await tester.tap(find.text('心动模式'));
    await _settle(tester, frames: 4);
    expect(api.heartCalls, hasLength(1));

    unawaited(
      PlaybackBridge.instance.playSongs([fakeSong(id: 2, name: 'B')], 0),
    );
    await _settle(tester);
    heartGate.completeError(Exception('boom'));
    await _settle(tester);
    expect(
      find.byType(SnackBar),
      findsNothing,
      reason: '被取代的旧心动失败不许再弹 toast 盖住用户新操作',
    );
  });

  testWidgets('心动模式连点: 忙锁只发一轮请求', (tester) async {
    final ch = makeChannel();
    await _pumpHome(tester, ch.handler);
    addTearDown(() => _teardownHome(tester));
    unawaited(
      PlaybackBridge.instance.playSongs([fakeSong(id: 1, name: '种子')], 0),
    );
    await _settle(tester);

    final heartGate = Completer<List<rust.SongDto>>();
    api.heartQueue.add(heartGate);
    await tester.tap(find.text('心动模式'));
    await _settle(tester, frames: 4);
    await tester.tap(find.text('心动模式'));
    await _settle(tester, frames: 4);
    expect(api.heartCalls, hasLength(1), reason: '连点只应发一轮心动取数');
    heartGate.complete(const <rust.SongDto>[]);
    await _settle(tester);
  });

  testWidgets('私人FM旧回包晚到: 不整队覆盖用户在取数期间点的歌', (tester) async {
    final ch = makeChannel();
    await _pumpHome(tester, ch.handler);
    addTearDown(() => _teardownHome(tester));

    unawaited(
      PlaybackBridge.instance.playSongs([fakeSong(id: 2, name: 'B')], 0),
    );
    await _settle(tester);
    expect(ch.plays, [2]);

    final fmGate = Completer<List<rust.SongDto>>();
    api.fmQueue.add(fmGate);
    await tester.tap(find.text('私人FM'));
    await _settle(tester, frames: 4);
    expect(api.fmCalls, greaterThanOrEqualTo(1), reason: '已登录应发起 FM 取数');

    // FM 取数在飞: 用户又点了另一首 C
    unawaited(
      PlaybackBridge.instance.playSongs([fakeSong(id: 3, name: 'C')], 0),
    );
    await _settle(tester);
    expect(ch.plays, [2, 3]);

    fmGate.complete([
      fakeSong(id: 201, name: 'FM1'),
      fakeSong(id: 202, name: 'FM2'),
    ]);
    await _settle(tester);
    expect(ch.plays, [2, 3], reason: '旧 FM 回包不许把用户后来点的 C 替换掉');
  });

  testWidgets('搜索结果下翻后提交新搜索: 短列表也能同时找回分类和底栏', (tester) async {
    await _pumpHome(tester, makeChannel().handler);
    addTearDown(() => _teardownHome(tester));
    await tester.tap(
      find.descendant(of: navChromeFinder, matching: find.text('搜索')),
    );
    await _settle(tester);
    final field = find.byType(TextField).first;
    Future<void> search(String q) async {
      await tester.enterText(field, q);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await _settle(tester, frames: 20);
    }

    await search('long');
    final fieldRect = tester.getRect(field);
    expect(find.byType(CategoryBar), findsOneWidget);
    await tester.drag(find.text('long-6'), const Offset(0, -200));
    await _settle(tester, frames: 20);
    expect(find.byType(CategoryBar), findsNothing);
    expect(navChromeFinder, findsNothing);
    expect(tester.getRect(field), fieldRect);
    await search('short');
    expect(find.text('short-0'), findsOneWidget);
    expect(find.byType(CategoryBar), findsOneWidget);
    expect(navChromeFinder, findsOneWidget);
  });

  testWidgets('联想单曲取详情晚到: 用户期间点了别的歌则不重置队列/不抢播', (tester) async {
    final ch = makeChannel();
    api.suggestions = <rust.SuggestItem>[
      rust.SuggestItem(
        kind: 'song',
        id: BigInt.from(42),
        title: '联想歌',
        subtitle: '艺人',
      ),
    ];
    await _pumpHome(tester, ch.handler);
    addTearDown(() => _teardownHome(tester));

    // 切到搜索 tab, 输入关键词触发联想
    await tester.tap(
      find.descendant(of: navChromeFinder, matching: find.text('搜索')),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.enterText(find.byType(TextField).first, '周杰伦');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await _settle(tester, frames: 4);
    expect(find.text('联想歌'), findsOneWidget);

    final detailGate = Completer<rust.SongDto?>();
    api.detailQueue.add(detailGate);
    await tester.tap(find.text('联想歌'));
    await _settle(tester, frames: 4);
    expect(api.detailCalls, [BigInt.from(42)]);

    // 详情在飞: 用户点了另一首 B
    unawaited(
      PlaybackBridge.instance.playSongs([fakeSong(id: 2, name: 'B')], 0),
    );
    await _settle(tester);
    expect(ch.plays, [2]);

    // 旧联想回包晚到: 不许 queue.setAll([A]) 再 playSong(A)
    detailGate.complete(fakeSong(id: 42, name: '联想歌'));
    await _settle(tester);
    expect(ch.plays, [2], reason: '旧联想回包不许把用户后来点的歌覆盖抢播');
  });

  testWidgets('联想单曲正常路径: 详情返回后真的起播这一首', (tester) async {
    final ch = makeChannel();
    api.suggestions = <rust.SuggestItem>[
      rust.SuggestItem(
        kind: 'song',
        id: BigInt.from(42),
        title: '联想歌',
        subtitle: '艺人',
      ),
    ];
    await _pumpHome(tester, ch.handler);
    addTearDown(() => _teardownHome(tester));

    await tester.tap(
      find.descendant(of: navChromeFinder, matching: find.text('搜索')),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.enterText(find.byType(TextField).first, '周杰伦');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await _settle(tester, frames: 4);
    expect(find.text('联想歌'), findsOneWidget);

    final detailGate = Completer<rust.SongDto?>();
    api.detailQueue.add(detailGate);
    await tester.tap(find.text('联想歌'));
    await _settle(tester, frames: 4);
    expect(api.detailCalls, [BigInt.from(42)]);
    expect(ch.plays, isEmpty);

    // 详情正常返回: enqueue 重拍队列快照后 play 闭包不许被自己的 setAll 判 stale,
    // 必须真的把 42 交给协调器起播。
    detailGate.complete(fakeSong(id: 42, name: '联想歌'));
    await _settle(tester);
    expect(ch.plays, [42], reason: '点击联想单曲应真的起播, 不能只改队列');
  });

  testWidgets('心动模式已落地后起播抛错: 失败提示不被自身 stale 吞掉', (tester) async {
    final ch = makeChannel();
    await _pumpHome(tester, ch.handler);
    addTearDown(() => _teardownHome(tester));

    unawaited(
      PlaybackBridge.instance.playSongs([fakeSong(id: 1, name: '种子')], 0),
    );
    await _settle(tester);
    expect(ch.plays, [1]);

    final heartGate = Completer<List<rust.SongDto>>();
    api.heartQueue.add(heartGate);
    await tester.tap(find.text('心动模式'));
    await _settle(tester, frames: 4);
    expect(api.heartCalls, hasLength(1));

    heartGate.complete([
      _FailSecondIdReadSong(id: BigInt.from(101), name: '心动1'),
    ]);
    await _settle(tester);
    // 队列/引导态已落地后 playSong 抛错: committed 后 stale() 已因自身 setAll/enterGuide
    // 变真, 但这不是「旧回包被外部新操作取代」, 失败提示必须照常弹出。
    expect(find.textContaining('心动起播失败'), findsOneWidget);
  });

  testWidgets('联想单曲取不到晚到: 旧 toast 不盖新操作', (tester) async {
    final ch = makeChannel();
    api.suggestions = <rust.SuggestItem>[
      rust.SuggestItem(
        kind: 'song',
        id: BigInt.from(42),
        title: '联想歌',
        subtitle: '艺人',
      ),
    ];
    await _pumpHome(tester, ch.handler);
    addTearDown(() => _teardownHome(tester));

    await tester.tap(
      find.descendant(of: navChromeFinder, matching: find.text('搜索')),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.enterText(find.byType(TextField).first, '周杰伦');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await _settle(tester, frames: 4);

    final detailGate = Completer<rust.SongDto?>();
    api.detailQueue.add(detailGate);
    await tester.tap(find.text('联想歌'));
    await _settle(tester, frames: 4);

    unawaited(
      PlaybackBridge.instance.playSongs([fakeSong(id: 2, name: 'B')], 0),
    );
    await _settle(tester);
    detailGate.complete(null);
    await _settle(tester);
    expect(
      find.text('找不到这首歌'),
      findsNothing,
      reason: '被取代的旧联想「找不到」toast 不许压在新操作上',
    );
  });
}
