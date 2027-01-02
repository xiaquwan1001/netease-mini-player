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
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated_io.dart'
    show Uint64List;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/album_preview.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/app_shell.dart'
    show
        actionsHost,
        NcmRouteObserver,
        openPopups,
        playerBarActions,
        playerBarData,
        PlayerBarHost,
        modalRouteOpen,
        pageDepth,
        playerBarSlot;
import 'package:minincm/src/category_bar.dart';
import 'package:minincm/src/daily_cache.dart';
import 'package:minincm/src/daily_refresh.dart';
import 'package:minincm/src/detail/podcast_detail_page.dart';
import 'package:minincm/src/home/home_page.dart';
import 'package:minincm/src/i18n/i18n.dart';
import 'package:minincm/src/lyric.dart' show TimedLyricView;
import 'package:minincm/src/marquee_text.dart';
import 'package:minincm/src/platform_is.dart' show debugForceAndroid;
import 'package:minincm/src/play_queue_sheet.dart';
import 'package:minincm/src/playback.dart';
import 'package:minincm/src/playback_bridge.dart';
import 'package:minincm/src/playback_state.dart';
import 'package:minincm/src/queue.dart';
import 'package:minincm/src/ranking_view.dart' show PlayRankingView;
import 'package:minincm/src/recommend_view.dart' show RecommendView;
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart';
import 'package:minincm/src/section_header.dart';
import 'package:minincm/src/song_actions.dart';
import 'package:minincm/src/song_share.dart' show songShareUrl;
import 'package:minincm/src/song_tile.dart' show SongRow;
import 'package:minincm/src/update_checker.dart'
    show UpdateCheckHost, UpdateInfo;

import 'support/clipboard.dart';
import 'support/fakes.dart';
import 'support/nav_chrome.dart';

const MethodChannel _channel = MethodChannel('ncm/player');

/// 可精确挂起指定接口回包的 Rust 侧替身。
class _FakeApi implements RustLibApi {
  String dataDir = '';

  final programPages = <(int, bool)>[];
  final heartCalls = <(BigInt, BigInt)>[];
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

  List<rust.Artist> exactArtists = const [];
  final artistCalls = <BigInt>[];
  Completer<List<rust.SuggestItem>>? suggestGate;
  List<rust.SuggestItem> suggestions = const <rust.SuggestItem>[];
  List<rust.Playlist> playlists = const [];
  List<rust.SongDto> playlistSongs = const [];
  final removedTracks = <(BigInt, BigInt)>[];
  BigInt uid = BigInt.one;
  BigInt get notificationUid => uid;
  set notificationUid(BigInt value) => uid = value;
  List<int> initialLikes = const [];
  final likedReads = <BigInt>[];
  final likeWrites = <(BigInt, BigInt, bool)>[];
  final dislikes = <(BigInt, BigInt)>[];
  final trashed = <BigInt>[];
  bool dislikeOk = true;
  List<rust.SongDto> recentSongs = const [];
  List<rust.PlayRankEntryDto> weeklyRanking = const [];
  List<rust.AlbumItem> albums = const [];
  int albumListReads = 0;
  final albumDetailReads = <BigInt>[];
  final albumWrites = <(BigInt, BigInt, bool)>[];
  Completer<bool>? albumGate;
  final shares = <(BigInt, String, BigInt, String)>[];
  Completer<bool>? shareGate;
  final created = <(BigInt, String, int)>[];
  final added = <(BigInt, BigInt, BigInt)>[];
  Completer<BigInt>? createGate;
  Completer<bool>? addGate;
  Completer<void>? likeGate;
  Completer<void>? dislikeGate;
  Completer<Uint64List>? notificationLikes;
  Completer<void>? notificationSync;
  Completer<void>? notificationUrlGate;
  bool notificationUrlRequested = false;
  final liked = <BigInt>[];
  final List<BigInt> lyricCalls = <BigInt>[];

  void reset() {
    programPages.clear();
    heartCalls.clear();
    heartQueue.clear();
    heartSongs = const <rust.SongDto>[];
    fmCalls = 0;
    fmQueue.clear();
    fmSongs = const <rust.SongDto>[];
    detailCalls.clear();
    detailQueue.clear();
    exactArtists = const [];
    artistCalls.clear();
    suggestGate = null;
    suggestions = const <rust.SuggestItem>[];
    playlists = const [];
    playlistSongs = const [];
    removedTracks.clear();
    uid = BigInt.one;
    initialLikes = const [];
    likedReads.clear();
    likeWrites.clear();
    dislikes.clear();
    trashed.clear();
    dislikeOk = true;
    recentSongs = const [];
    weeklyRanking = const [];
    albums = const [];
    albumListReads = 0;
    albumDetailReads.clear();
    albumWrites.clear();
    albumGate = null;
    shares.clear();
    shareGate = null;
    created.clear();
    added.clear();
    createGate = null;
    addGate = null;
    likeGate = null;
    dislikeGate = null;
    liked.clear();
    notificationLikes = null;
    notificationSync = null;
    notificationUrlGate = null;
    notificationUrlRequested = false;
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
  Future<rust.AccountDto> crateApiAccountAccountSyncActive() async {
    if (notificationSync != null) await notificationSync!.future;
    return rust.AccountDto(
      userId: uid,
      nickname: '测试账号',
      active: true,
      vip: false,
    );
  }

  @override
  Future<Uint64List> crateApiLibraryLikedIds() async {
    likedReads.add(uid);
    if (notificationLikes != null) return notificationLikes!.future;
    return Uint64List.fromList(uid == BigInt.one ? initialLikes : const []);
  }

  @override
  Future<BigInt> crateApiSocialMyUid() async => uid;

  @override
  Future<List<rust.AccountDto>> crateApiAccountAccounts() async => [
    for (final id in [BigInt.one, BigInt.two])
      rust.AccountDto(
        userId: id,
        nickname: '账号$id',
        active: uid == id,
        vip: false,
      ),
  ];

  @override
  Future<bool> crateApiAccountLoginWithCookie({required String cookie}) async {
    uid = BigInt.two;
    return true;
  }

  @override
  Future<bool> crateApiAccountAccountSwitch({required BigInt userId}) async {
    uid = userId;
    return true;
  }

  @override
  Future<bool> crateApiLibraryDislikeRecommendSong({
    required BigInt songId,
  }) async {
    dislikes.add((uid, songId));
    if (dislikeGate != null) await dislikeGate!.future;
    return dislikeOk;
  }

  @override
  Future<bool> crateApiRecommendTrashFmSong({required BigInt songId}) async {
    trashed.add(songId);
    return dislikeOk;
  }

  @override
  Future<List<rust.PlayRankEntryDto>> crateApiMePlayRanking({
    required String period,
  }) async => period == 'week' ? weeklyRanking : const [];

  @override
  Future<List<rust.SongDto>> crateApiSearchRecentSongs({
    required int limit,
  }) async => recentSongs.take(limit).toList();

  @override
  Future<List<rust.AlbumItem>> crateApiDiscoverSubscribedAlbums({
    required int limit,
  }) async {
    albumListReads++;
    return albums;
  }

  @override
  Future<rust.AlbumDetailDto> crateApiDetailAlbumDetail({
    required BigInt albumId,
  }) async {
    albumDetailReads.add(albumId);
    return rust.AlbumDetailDto(
      id: albumId,
      name: '测试专辑',
      artist: '艺人',
      description: '',
      songs: [fakeSong(id: 27)],
    );
  }

  @override
  Future<bool> crateApiDiscoverSetAlbumSubscribed({
    required BigInt albumId,
    required bool subscribed,
  }) async {
    albumWrites.add((uid, albumId, subscribed));
    return albumGate?.future ?? Future.value(true);
  }

  @override
  Future<bool> crateApiDetailShareResource({
    required String kind,
    required BigInt resourceId,
    required String msg,
  }) async {
    shares.add((uid, kind, resourceId, msg));
    return shareGate?.future ?? Future.value(true);
  }

  @override
  Future<rust.CloudPage> crateApiCloudUserCloud({
    required int limit,
    required int offset,
  }) async => rust.CloudPage(
    songs: [
      for (final id in [1, 2])
        rust.CloudSong(
          id: BigInt.from(id), // 云盘条目 ID 只用于删除，不是播放 ID。
          songId: BigInt.from(100 + id),
          name: '云盘单曲$id',
          artist: '歌手',
          album: '专辑',
          size: BigInt.one,
          bitrate: BigInt.zero,
          addTime: BigInt.zero,
        ),
    ],
    count: BigInt.two,
    size: BigInt.two,
    maxSize: BigInt.from(10),
    more: false,
  );

  @override
  Future<List<rust.Playlist>> crateApiLibraryMyPlaylists() async => playlists;

  @override
  Future<rust.PlaylistDetail> crateApiDetailPlaylistDetail({
    required BigInt playlistId,
  }) async => rust.PlaylistDetail(
    id: playlistId,
    name: playlists.singleWhere((p) => p.id == playlistId).name,
    coverUrl: null,
    description: '',
    creatorName: '测试账号',
    creatorId: uid,
    trackCount: BigInt.from(playlistSongs.length),
    playCount: BigInt.zero,
    subscribed: false,
    subscribedCount: BigInt.zero,
    shareCount: BigInt.zero,
    commentCount: BigInt.zero,
    tags: const [],
  );

  @override
  Future<rust.PlaylistSongPageDto> crateApiLibraryPlaylistSongsPage({
    required BigInt playlistId,
    required int offset,
    required int limit,
    required bool descending,
  }) async => rust.PlaylistSongPageDto(
    songs: playlistSongs,
    offset: offset,
    total: playlistSongs.length,
    hasMore: false,
    missing: 0,
  );

  @override
  Future<bool> crateApiLibraryRemoveFromPlaylist({
    required BigInt playlistId,
    required BigInt trackId,
  }) async {
    removedTracks.add((playlistId, trackId));
    playlistSongs = playlistSongs.where((s) => s.id != trackId).toList();
    return true;
  }

  @override
  Future<BigInt> crateApiLibraryCreatePlaylist({
    required String name,
    required int privacy,
  }) async {
    created.add((uid, name, privacy));
    return createGate?.future ?? BigInt.from(760);
  }

  @override
  Future<bool> crateApiAccountAddToPlaylist({
    required BigInt playlistId,
    required BigInt trackId,
  }) async {
    added.add((uid, playlistId, trackId));
    return addGate?.future ?? true;
  }

  @override
  Future<bool> crateApiLibrarySetLiked({
    required BigInt trackId,
    required bool liked,
  }) async {
    likeWrites.add((uid, trackId, liked));
    if (likeGate != null) await likeGate!.future;
    if (liked) this.liked.add(trackId);
    return true;
  }

  @override
  Future<List<rust.SongDto>> crateApiRecommendHeartModeSongs({
    required BigInt songId,
    required BigInt playlistId,
    required int count,
  }) {
    heartCalls.add((songId, playlistId));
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
  }) async {
    if (trackId == BigInt.one && notificationUrlGate != null) {
      notificationUrlRequested = true;
      await notificationUrlGate!.future;
    }
    return rust.StreamUrl(
      url: 'https://example.invalid/fake.mp3',
      quality: level,
      isTrial: false,
    );
  }

  @override
  String crateApiPlaybackPlaybackUserAgent() => 'MiniNCM-Test-UA';

  @override
  Future<rust.SearchBundleDto> crateApiSearchSearchAll({
    required String keywords,
    required int limit,
  }) async => rust.SearchBundleDto(
    songs: [
      for (var i = 0; i < (keywords == 'short' ? 1 : limit); i++)
        fakeSong(
          id: i + 1,
          name: '$keywords-$i',
          playable: keywords != 'grey' || i > 0,
        ),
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
  }) async => suggestGate == null ? suggestions : await suggestGate!.future;

  @override
  Future<rust.SearchExact> crateApiSearchSearchExact({
    required String keywords,
  }) async => rust.SearchExact(
    orders: const [],
    artists: exactArtists,
    playlists: const [],
    podcasts: const [],
  );

  @override
  Future<rust.ArtistDetailDto> crateApiArtistArtistDetail({
    required BigInt artistId,
  }) async {
    artistCalls.add(artistId);
    return rust.ArtistDetailDto(
      id: artistId,
      name: '艺人$artistId',
      alias: const [],
      briefDesc: '主页简介$artistId',
      albumCount: BigInt.zero,
      musicCount: BigInt.one,
      fansCount: BigInt.zero,
      followed: false,
      eventCount: BigInt.zero,
      songs: [fakeSong()],
      albums: const [],
    );
  }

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
    return [
      if (trackId == BigInt.one)
        rust.LyricLineDto(timeMs: BigInt.zero, text: '云端歌词-$trackId'),
    ];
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
  Future<List<rust.PodcastProgramDto>> crateApiPodcastPodcastProgramsOrdered({
    required BigInt radioId,
    required int limit,
    required int offset,
    required bool ascending,
  }) async {
    programPages.add((offset, ascending));
    final programs = [
      for (var i = 1; i <= 205; i++)
        rust.PodcastProgramDto(
          id: BigInt.from(900 + i),
          name: '节目$i',
          durationMs: BigInt.from(200000),
          djName: '主播',
          radioId: radioId,
          radioName: '电台',
          description: '',
          song: i == 101 ? null : fakeSong(id: i, name: '音频$i'),
        ),
    ];
    return (ascending ? programs.reversed : programs)
        .skip(offset)
        .take(limit)
        .toList();
  }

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
      builder: (context, child) => ValueListenableBuilder<SongActionHost?>(
        valueListenable: actionsHost,
        builder: (_, host, inner) =>
            host == null ? inner! : AppActions(host: host, child: inner!),
        child: PlayerBarHost(content: child ?? const SizedBox.shrink()),
      ),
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

  var clickId = 0;
  Map<String, int> likeTarget(int track, {int uid = 1}) => {
    'trackId': track,
    'accountId': uid,
    'clickId': ++clickId,
    'atMs': DateTime.now().millisecondsSinceEpoch,
  };

  Future<void> notifyLike([Object? target]) async {
    final data = const StandardMethodCodec().encodeMethodCall(
      MethodCall('toggleLike', target),
    );
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(_channel.name, data, (_) {});
  }

  testWidgets('通知红心: 搜索切歌取链时不能写到新歌，放行后不重放', (tester) async {
    final ch = makeChannel();
    await _pumpHome(tester, ch.handler);
    addTearDown(() => _teardownHome(tester));
    await PlaybackBridge.instance.playSongs([fakeSong(id: 77)], 0);
    await _settle(tester);
    final gate = api.notificationUrlGate = Completer<void>();
    await tester.tap(
      find.descendant(of: navChromeFinder, matching: find.text('搜索')),
    );
    await _settle(tester);
    await tester.enterText(find.byType(TextField).first, 'short');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await _settle(tester, frames: 20);
    await tester.tap(find.text('short-0'));
    await _settle(tester);
    expect(ch.plays, [77]);
    expect(api.notificationUrlRequested, isTrue);
    await notifyLike();
    await notifyLike(likeTarget(77));
    final wrongTarget = likeTarget(1);
    await notifyLike(wrongTarget);
    await _settle(tester);
    final duringFetch = api.likeWrites.toList();
    gate.complete();
    await _settle(tester);
    expect(ch.plays, [77, 1]);
    expect(duringFetch, isEmpty);
    await notifyLike(wrongTarget);
    await _settle(tester);
    expect(api.likeWrites, isEmpty);
    await notifyLike(likeTarget(1));
    await _settle(tester);
    expect(api.likeWrites, [(BigInt.one, BigInt.one, true)]);
  });

  Future<void> restoreNotificationSong(
    WidgetTester tester,
    _Handler handler,
  ) async {
    final song = fakeSong(id: 77);
    await tester.runAsync(
      () => PlaybackStateStore(dir).save(
        SavedPlayback(
          songs: [song],
          index: 0,
          positionMs: 200,
          mode: PlayMode.repeatAll,
          libraryTitle: '正在播放',
        ),
      ),
    );
    playerBarData.value = null;
    await _pumpHome(tester, handler);
    addTearDown(() => _teardownHome(tester));
    for (
      var i = 0;
      i < 30 && playerBarData.value?.current?.id != song.id;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await _settle(tester);
    }
    expect(playerBarData.value?.current?.id, song.id);
  }

  for (final early in [false, true]) {
    testWidgets('通知红心: ${early ? '首次握手' : '现场恢复后'}点击只写一次恢复曲目，不起播', (
      tester,
    ) async {
      final ch = makeChannel();
      var sent = false;
      await restoreNotificationSong(tester, (call) async {
        if (early && !sent && call.method == 'actionHandlersReady') {
          sent = true;
          await notifyLike();
        }
        return ch.handler(call);
      });
      if (!early) {
        sent = true;
        await notifyLike();
      }
      await _settle(tester, frames: 50);
      expect(sent, isTrue);
      expect(api.likeWrites, [(BigInt.one, BigInt.from(77), true)]);
      expect(playerBarData.value!.liked, isTrue);
      expect(ch.plays, isEmpty);
    });
  }

  testWidgets('通知红心: 启动点击等红心加载，已有红心只取消一次', (tester) async {
    final ch = makeChannel();
    final gate = api.notificationLikes = Completer<Uint64List>();
    final click = likeTarget(77);
    var sent = false;
    await restoreNotificationSong(tester, (call) async {
      if (!sent && call.method == 'actionHandlersReady') {
        sent = true;
        await notifyLike(click);
        await notifyLike(click); // 同一点击被再次投递，也只能消费一次
      }
      return ch.handler(call);
    });
    expect(sent, isTrue);
    expect(api.likeWrites, isEmpty);
    gate.complete(Uint64List.fromList([77]));
    await _settle(tester);
    expect(api.likeWrites, [(BigInt.one, BigInt.from(77), false)]);
    expect(playerBarData.value!.liked, isFalse);
    expect(ch.plays, isEmpty);
  });

  testWidgets('通知红心: 等身份同步时换人，不能把旧红心列表交给新账号', (tester) async {
    final gate = api.notificationSync = Completer<void>();
    await restoreNotificationSong(tester, makeChannel().handler);
    await notifyLike();
    await _settle(tester);
    expect(api.likeWrites, isEmpty);
    api.notificationUid = BigInt.two;
    gate.complete();
    await _settle(tester);
    await notifyLike(likeTarget(77, uid: 2));
    await _settle(tester);
    expect(api.likeWrites, isEmpty);
  });

  testWidgets('通知红心: 加载失败不能把状态未知当成未喜欢', (tester) async {
    final gate = api.notificationLikes = Completer<Uint64List>();
    await restoreNotificationSong(tester, makeChannel().handler);
    await notifyLike(likeTarget(77));
    gate.completeError(StateError('liked ids unavailable'));
    await _settle(tester);
    expect(api.likeWrites, isEmpty);
  });

  testWidgets('通知红心: 等待期间切走又切回，旧动作作废，新动作仍有效', (tester) async {
    final ch = makeChannel();
    final gate = api.notificationLikes = Completer<Uint64List>();
    await restoreNotificationSong(tester, ch.handler);
    await notifyLike(likeTarget(77));
    for (final id in [1, 77]) {
      await PlaybackBridge.instance.playSongs([fakeSong(id: id)], 0);
      await _settle(tester);
    }
    gate.complete(Uint64List(0));
    await _settle(tester);
    expect(ch.plays, [1, 77]);
    expect(api.likeWrites, isEmpty);
    await notifyLike(likeTarget(77));
    await _settle(tester);
    expect(api.likeWrites, [(BigInt.one, BigInt.from(77), true)]);
  });

  testWidgets('通知红心: 旧曲、跨账号或身份尚未同步均不写，匹配的点击正常写入', (tester) async {
    final ch = makeChannel();
    final states = <Map>[];
    await restoreNotificationSong(tester, (call) async {
      if (call.method == 'setActionState') states.add(call.arguments as Map);
      return ch.handler(call);
    });
    await _settle(tester);
    expect(states.last['trackId'], 77);
    expect(states.last['accountId'], 1);
    await notifyLike(likeTarget(1));
    await notifyLike(likeTarget(77, uid: 2));
    await _settle(tester);
    expect(api.likeWrites, isEmpty);
    // Rust 已切号而 UI 代际还未更新，或暂时没有可验证的 uid。
    for (final uid in [BigInt.two, BigInt.zero]) {
      api.notificationUid = uid;
      await notifyLike(likeTarget(77));
      await _settle(tester);
      expect(api.likeWrites, isEmpty);
    }
    api.notificationUid = BigInt.one;
    await notifyLike(likeTarget(77));
    await _settle(tester);
    expect(api.likeWrites, [(BigInt.one, BigInt.from(77), true)]);
    expect(states.last['liked'], isTrue);
    expect(ch.plays, isEmpty);
  });

  testWidgets('心动模式首批和续播都用起播歌单，返回搜索不丢来源，退出后不沿用', (tester) async {
    final ch = makeChannel();
    final modes = <String>[];
    await _pumpHome(tester, (call) async {
      if (call.method == 'setActionState') {
        modes.add((call.arguments as Map)['modeIcon'] as String);
      }
      return ch.handler(call);
    });
    addTearDown(() => _teardownHome(tester));
    final clearOnSwitch = settings.clearSearchOnTabSwitch;
    settings.clearSearchOnTabSwitch = true;
    addTearDown(() => settings.clearSearchOnTabSwitch = clearOnSwitch);
    final playlist = BigInt.from(761);
    await PlaybackBridge.instance.playSongs(
      [fakeSong(id: 1)],
      0,
      playlistId: playlist,
    );
    await _settle(tester);
    api.heartSongs = [fakeSong(id: 2)];
    await tester.tap(find.text('心动模式'));
    await _settle(tester);
    expect(ch.plays, [1, 2]);
    expect(playerBarData.value!.heartActive, isTrue);
    expect(modes.last, 'heart');

    await tester.tap(
      find.descendant(of: navChromeFinder, matching: find.text('搜索')),
    );
    await _settle(tester);
    // 切到搜索会退出歌单浏览态，但不改变正在续播的队列。
    expect(find.byTooltip('返回搜索'), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    api.heartSongs = [fakeSong(id: 3)];
    await tester.tap(find.byTooltip('下一首').last);
    await _settle(tester);
    expect(ch.plays, [1, 2, 3]);
    expect(api.heartCalls, [(BigInt.one, playlist), (BigInt.two, playlist)]);

    await tester.tap(find.byTooltip('心动模式(点击返回列表循环)'));
    await _settle(tester);
    expect(playerBarData.value!.heartActive, isFalse);
    expect(modes.last, 'repeat');
    await tester.tap(
      find.descendant(of: navChromeFinder, matching: find.text('推荐')),
    );
    await _settle(tester);
    api.heartSongs = [fakeSong(id: 4)];
    await tester.tap(find.text('心动模式'));
    await _settle(tester);
    expect(api.heartCalls.last, (BigInt.from(3), BigInt.zero));
    expect(ch.plays, [1, 2, 3, 4]);
  });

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
    expect(api.fmCalls, 1, reason: '首批回包已过期，不应继续请求下一批');
  });

  testWidgets('FM 后从搜索结果换队列: 留在搜索页, 下一首不再续 FM', (tester) async {
    final ch = makeChannel();
    await _pumpHome(tester, ch.handler);
    addTearDown(() => _teardownHome(tester));
    await PlaybackBridge.instance.playSongs(
      [fakeSong(id: 77)],
      0,
      source: SongActionSource.personalFm,
    );
    await _settle(tester);
    expect(playerBarData.value!.fmActive, isTrue);
    await tester.tap(
      find.descendant(of: navChromeFinder, matching: find.text('搜索')),
    );
    await _settle(tester);
    await tester.enterText(find.byType(TextField).first, 'short');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await _settle(tester, frames: 20);
    await tester.tap(find.text('short-0'));
    await _settle(tester);
    expect(ch.plays, [77, 1]);
    expect(playerBarData.value!.fmActive, isFalse);
    expect(find.byType(CategoryBar), findsOneWidget);
    final calls = api.fmCalls;
    playerBarActions.value!.onNext();
    await _settle(tester);
    expect(api.fmCalls, calls);
    expect(ch.plays, [77, 1, 1]);
  });

  testWidgets('搜索结果点已收藏的无版权歌只提示, 不替换队列误播下一首', (tester) async {
    final ch = makeChannel();
    await _pumpHome(tester, ch.handler);
    addTearDown(() => _teardownHome(tester));
    await PlaybackBridge.instance.playSongs([fakeSong(id: 77)], 0);
    await _settle(tester);
    await actionsHost.value!.toggleLike(fakeSong(id: 1));
    await tester.tap(
      find.descendant(of: navChromeFinder, matching: find.text('搜索')),
    );
    await _settle(tester);
    await tester.enterText(find.byType(TextField).first, 'grey');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await _settle(tester, frames: 20);
    await tester.tap(find.text('grey-0'));
    await _settle(tester);
    expect(find.textContaining('暂无版权, 无法播放'), findsOneWidget);
    expect(ch.plays, [77]);
    expect(playerBarData.value!.queueLength, 1);
  });

  testWidgets('英文搜索结果放大字号后仍能看见并点中无版权歌名，不误播或取消喜欢', (tester) async {
    I18n.debugSetLanguage('en');
    addTearDown(() => I18n.debugSetLanguage(null));
    final ch = makeChannel();
    await _pumpHome(tester, ch.handler);
    addTearDown(() => _teardownHome(tester));
    await PlaybackBridge.instance.playSongs([fakeSong(id: 77)], 0);
    await _settle(tester);
    await actionsHost.value!.toggleLike(fakeSong(id: 1));
    await tester.tap(
      find.descendant(of: navChromeFinder, matching: find.text('Search')),
    );
    await _settle(tester);
    await tester.enterText(find.byType(TextField).first, 'grey');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await _settle(tester, frames: 20);

    final title = find.widgetWithText(MarqueeText, 'grey-0');
    final badge = find.text('Unavailable');
    expect(title.hitTestable(), findsOneWidget);
    expect(badge, findsOneWidget);
    tester.view.physicalSize = const Size(300, 900);
    final platform = tester.view.platformDispatcher;
    addTearDown(platform.clearTextScaleFactorTestValue);
    platform.textScaleFactorTestValue = 1.625;
    await _settle(tester);
    expect(tester.takeException(), isNull);
    final nameRect = tester.getRect(title);
    final badgeRect = tester.getRect(badge);
    final like = find.descendant(
      of: find.ancestor(of: title, matching: find.byType(ListTile)),
      matching: find.byTooltip('Unlike'),
    );
    expect(nameRect.width, greaterThan(badgeRect.width));
    expect(nameRect.right, lessThanOrEqualTo(badgeRect.left));
    expect(badgeRect.right, lessThanOrEqualTo(tester.getRect(like).left));
    expect(badge.hitTestable(), findsOneWidget);
    await tester.tap(title);
    await _settle(tester);
    expect(find.textContaining('"grey-0" is not licensed'), findsOneWidget);
    expect(ch.plays, [77]);
    expect(playerBarData.value!.queueLength, 1);
    expect(api.likeWrites, hasLength(1));
  });

  testWidgets('宽屏专辑署名与歌曲菜单选第二位艺人进入同一主页，返回只退一层', (tester) async {
    final ch = makeChannel();
    await _pumpHome(tester, ch.handler);
    addTearDown(() => _teardownHome(tester));
    tester.view.physicalSize = const Size(1280, 800);
    await _settle(tester);
    final target = BigInt.from(72);
    api.exactArtists = [rust.Artist(id: target, name: '艺人72')];
    unawaited(
      showAlbumPreview(
        tester.element(find.byType(HomePage)),
        albumId: BigInt.one,
        loadAlbum: (id) async => rust.AlbumDetailDto(
          id: id,
          name: '合唱专辑',
          artist: '艺人72',
          description: '',
          songs: [fakeSong(artist: '艺人31 / 艺人72', artistId: 31)],
        ),
      ),
    );
    await _settle(tester, frames: 30);
    // 换树不会触发 didPop，只断言当前宿主仍活跃的弹层。
    Iterable<Route<dynamic>> livePopups() =>
        openPopups.where((route) => route.isActive);
    for (final viaMenu in [true, false]) {
      if (viaMenu) {
        await tester.tap(find.byType(SongOverflowButton));
        await _settle(tester, frames: 30);
        await tester.ensureVisible(find.text('艺人信息'));
        await tester.tap(find.text('艺人信息'));
        await _settle(tester, frames: 30);
        expect(find.text('选择艺人'), findsOneWidget);
        expect(livePopups(), hasLength(1));
        await tester.tap(find.widgetWithText(SimpleDialogOption, '艺人72'));
      } else {
        await tester.tap(find.text('艺人72'));
      }
      await _settle(tester, frames: 30);
      expect(api.artistCalls, viaMenu ? [target] : [target, target]);
      expect(find.text('主页简介72'), findsOneWidget);
      expect(pageDepth.value, 3);
      await tester.pageBack();
      await _settle(tester, frames: 30);
      expect(pageDepth.value, 2);
      expect(livePopups(), isEmpty);
      expect(find.text('艺人72').hitTestable(), findsOneWidget);
      expect(ch.plays, isEmpty);
    }
  });

  Future<void> searchSongs(WidgetTester tester, String query) async {
    await tester.tap(
      find.descendant(of: navChromeFinder, matching: find.text('搜索')),
    );
    await _settle(tester);
    await tester.enterText(find.byType(TextField).first, query);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await _settle(tester, frames: 20);
  }

  Future<void> playNextFromRow(
    WidgetTester tester,
    String title,
    String gesture, {
    Type rowType = ListTile,
  }) async {
    final target = find.text(title);
    final before = playerBarData.value!.queueLength;
    switch (gesture) {
      case '长按':
        await tester.longPress(target);
      case '右键':
        final mouse = await tester.startGesture(
          tester.getCenter(target),
          buttons: kSecondaryButton,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await mouse.up();
      case '行尾菜单':
        await tester.tap(
          find.descendant(
            of: find.widgetWithText(rowType, title),
            matching: find.byTooltip('更多操作'),
          ),
        );
    }
    await _settle(tester, frames: 30);
    expect(find.text('下一首播放'), findsOneWidget);
    expect(
      find.descendant(of: find.byType(BottomSheet), matching: target),
      findsOneWidget,
    );
    expect(playerBarData.value!.queueLength, before);
    await tester.tap(find.text('下一首播放'));
    await _settle(tester, frames: 30);
    expect(find.text('下一首播放'), findsNothing);
  }

  for (final full in [false, true]) {
    testWidgets('听歌排行 · ${full ? '查看全部' : '预览'}：点灰行提示原因，可播行按过滤后的下标起播', (
      tester,
    ) async {
      api.weeklyRanking = [
        for (var i = 1; i <= 6; i++)
          rust.PlayRankEntryDto(
            song: fakeSong(id: 10 + i, name: '周榜$i', playable: i != 2),
            playCount: BigInt.from(100 - i),
            score: BigInt.zero,
          ),
      ];
      final ch = makeChannel();
      await _pumpHome(tester, ch.handler);
      addTearDown(() => _teardownHome(tester));
      await PlaybackBridge.instance.playSongs([
        fakeSong(id: 77),
        fakeSong(id: 88),
      ], 0);
      await _settle(tester);
      await tester.tap(
        find.descendant(of: navChromeFinder, matching: find.text('我的')),
      );
      await _settle(tester, frames: 30);
      final ranking = find.byType(PlayRankingView);
      await tester.ensureVisible(ranking);
      await _settle(tester);
      await tester.tap(find.text('当周'));
      await _settle(tester);
      await tester.ensureVisible(ranking);
      await _settle(tester);
      expect(find.text('周榜6'), findsNothing);
      if (full) {
        await tester.tap(
          find.descendant(of: ranking, matching: find.text('查看全部')),
        );
        await _settle(tester, frames: 30);
        expect(find.widgetWithText(AppBar, '听歌排行'), findsOneWidget);
      }

      final badge = find.descendant(
        of: find.widgetWithText(ListTile, '周榜2'),
        matching: find.text('无版权'),
      );
      expect(badge.hitTestable(), findsOneWidget);
      await tester.tap(find.text('周榜2').hitTestable());
      await _settle(tester, frames: 25);
      expect(ch.plays, [77]);
      expect(playerBarData.value!.current!.id, BigInt.from(77));
      expect(playerBarData.value!.queueLength, 2);
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('《周榜2》暂无版权, 无法播放').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('下一首').hitTestable());
      await _settle(tester);
      expect(ch.plays, [77, 88]);

      // 预览只展示前五首，点播仍应把整张周榜中可播的五首放入队列。
      final rank = full ? 6 : 3;
      await tester.tap(find.text('周榜$rank').hitTestable());
      await _settle(tester);
      expect(ch.plays, [77, 88, 10 + rank]);
      expect(playerBarData.value!.queueIndex, rank - 1);
      expect(playerBarData.value!.queueLength, 5);
      final current = find.widgetWithText(ListTile, '周榜$rank');
      expect(tester.widget<ListTile>(current).selected, isTrue);
      expect(api.likeWrites, isEmpty);
    });
  }

  Future<void> openMixedPlaylist(
    WidgetTester tester,
    _Handler handler, {
    bool emptyQueue = false,
  }) async {
    api.initialLikes = [52];
    api.playlists = [fakePlaylist(id: 761, name: '混合歌单')];
    api.playlistSongs = [
      fakeSong(id: 51, name: '其他曲目'),
      fakeSong(id: 52, name: '命中灰曲', playable: false),
      fakeSong(id: 53, name: '命中可播曲'),
    ];
    await _pumpHome(tester, handler);
    addTearDown(() => _teardownHome(tester));
    if (!emptyQueue) {
      await PlaybackBridge.instance.playSongs([
        fakeSong(id: 77),
        fakeSong(id: 88),
      ], 0);
      await _settle(tester);
    }
    await tester.tap(
      find.descendant(of: navChromeFinder, matching: find.text('我的')),
    );
    await _settle(tester, frames: 30);
    final card = find.text('混合歌单');
    await tester.ensureVisible(card);
    await _settle(tester);
    await tester.tap(card);
    await _settle(tester, frames: 30);
    expect(find.text('命中灰曲').hitTestable(), findsOneWidget);
    expect(playerBarData.value?.queueLength ?? 0, emptyQueue ? 0 : 2);
  }

  for (final (entry, action, empty) in [
    ('未筛选', null, false),
    ('搜索切到完整列表', LibrarySearchPlayAction.fullList, false),
    ('搜索只追加', LibrarySearchPlayAction.appendCurrent, false),
    ('搜索只追加到空队列', LibrarySearchPlayAction.appendCurrent, true),
  ]) {
    testWidgets('歌单灰行 · $entry：只提示，不入队或跳播，可播行仍按设置执行', (tester) async {
      final ch = makeChannel();
      await openMixedPlaylist(tester, ch.handler, emptyQueue: empty);
      if (action != null) {
        final previous = settings.librarySearchPlayAction;
        addTearDown(() => settings.librarySearchPlayAction = previous);
        settings.librarySearchPlayAction = action;
        await tester.enterText(find.byType(TextField), '命中');
        await _settle(tester);
        expect(find.text('其他曲目'), findsNothing);
      }
      await tester.tap(find.text('命中灰曲'));
      await _settle(tester, frames: 25);
      expect(ch.plays, [if (!empty) 77]);
      expect(playerBarData.value?.queueLength ?? 0, empty ? 0 : 2);
      expect(playerBarData.value?.current?.id, empty ? null : BigInt.from(77));
      expect(find.byTooltip('定位正在播放'), findsNothing);
      expect(find.text('《命中灰曲》暂无版权, 无法播放').hitTestable(), findsOneWidget);
      expect(find.text('已添加到播放队列'), findsNothing);
      expect(find.byType(BottomSheet), findsNothing);
      expect(api.likeWrites, isEmpty);
      expect(api.removedTracks, isEmpty);

      await tester.tap(find.text('命中可播曲'));
      await _settle(tester, frames: 35);
      if (empty) {
        expect(ch.plays, [53]);
        expect(playerBarData.value!.queueLength, 1);
      } else if (action == LibrarySearchPlayAction.appendCurrent) {
        expect(ch.plays, [77]);
        expect(playerBarData.value!.queueLength, 3);
        expect(find.text('已添加到播放队列'), findsOneWidget);
        for (var i = 0; i < 2; i++) {
          playerBarActions.value!.onNext();
          await _settle(tester);
        }
        expect(ch.plays, [77, 88, 53]);
      } else {
        expect(ch.plays, [77, 53]);
        expect(playerBarData.value!.queueLength, 3);
        expect(playerBarData.value!.queueIndex, 3);
        expect(find.byTooltip('定位正在播放'), findsOneWidget);
      }
    });
  }

  testWidgets('歌单灰行 · 移出模式仍能移出所选灰曲，不影响队列或红心', (tester) async {
    final ch = makeChannel();
    await openMixedPlaylist(tester, ch.handler);
    await tester.tap(find.text('移出曲目'));
    await _settle(tester);
    await tester.tap(find.text('命中灰曲'));
    await _settle(tester, frames: 25);
    await tester.tap(find.text('移出'));
    await _settle(tester, frames: 35);
    expect(api.removedTracks, [(BigInt.from(761), BigInt.from(52))]);
    expect(find.text('命中灰曲'), findsNothing);
    expect(find.text('命中可播曲'), findsOneWidget);
    expect(api.likeWrites, isEmpty);
    expect(ch.plays, [77]);
    expect(playerBarData.value!.queueLength, 2);
    playerBarActions.value!.onNext();
    await _settle(tester);
    expect(ch.plays, [77, 88]);
  });

  for (final entry in ['查看全部', '预览']) {
    testWidgets('最近听过 · $entry：点灰行不换队列，长按仍操作该曲，可播行按原下标起播', (tester) async {
      api.recentSongs = [
        fakeSong(id: 11, name: '不可播记录', playable: false),
        for (var id = 12; id <= 16; id++) fakeSong(id: id, name: '历史$id'),
      ];
      final ch = makeChannel();
      await _pumpHome(tester, ch.handler);
      addTearDown(() => _teardownHome(tester));
      await PlaybackBridge.instance.playSongs([
        fakeSong(id: 77),
        fakeSong(id: 88),
      ], 0);
      await _settle(tester);
      await tester.tap(
        find.descendant(of: navChromeFinder, matching: find.text('我的')),
      );
      await _settle(tester, frames: 30);
      final all = find.descendant(
        of: find.widgetWithText(SectionHeader, '最近听过'),
        matching: find.text('查看全部'),
      );
      await tester.ensureVisible(all);
      await _settle(tester);
      if (entry == '查看全部') {
        await tester.tap(all);
        await _settle(tester, frames: 30);
        expect(find.widgetWithText(AppBar, '最近听过'), findsOneWidget);
      }

      final grey = find.text('不可播记录');
      expect(grey.hitTestable(), findsOneWidget);
      await tester.tap(grey);
      await _settle(tester);
      expect(ch.plays, [77]);
      expect(playerBarData.value!.current!.id, BigInt.from(77));
      expect(playerBarData.value!.queueLength, 2);
      expect(find.byType(BottomSheet), findsNothing);

      await playNextFromRow(tester, '不可播记录', '长按');
      expect(find.text('《不可播记录》暂无版权, 无法播放'), findsOneWidget);
      expect(playerBarData.value!.queueLength, 2);
      expect(api.likeWrites, isEmpty);
      playerBarActions.value!.onNext();
      await _settle(tester);
      expect(ch.plays, [77, 88]);

      await tester.tap(find.text('历史13'));
      await _settle(tester);
      expect(ch.plays, [77, 88, 13]);
      expect(playerBarData.value!.queueIndex, 3);
      expect(playerBarData.value!.queueLength, 6);
    });
  }

  for (final gesture in ['长按', '右键', '行尾菜单']) {
    testWidgets('歌单灰行 · $gesture：下一首播放只提示所选歌曲不可播', (tester) async {
      final ch = makeChannel();
      await openMixedPlaylist(tester, ch.handler);
      await playNextFromRow(tester, '命中灰曲', gesture, rowType: SongRow);
      expect(find.text('《命中灰曲》暂无版权, 无法播放').hitTestable(), findsOneWidget);
      expect(find.text('已添加到下一首播放'), findsNothing);
      expect(playerBarData.value!.queueLength, 2);
      expect(playerBarData.value!.current!.id, BigInt.from(77));
      expect(ch.plays, [77]);
      expect(api.likeWrites, isEmpty);
      expect(api.removedTracks, isEmpty);
      playerBarActions.value!.onNext();
      await _settle(tester);
      expect(ch.plays, [77, 88]);
    });

    testWidgets('搜索行 · $gesture：无版权歌不能插队，可播歌排到下一首', (tester) async {
      api.initialLikes = [1];
      final ch = makeChannel();
      await _pumpHome(tester, ch.handler);
      addTearDown(() => _teardownHome(tester));
      await PlaybackBridge.instance.playSongs([
        fakeSong(id: 77),
        fakeSong(id: 88),
      ], 0);
      await _settle(tester);
      await searchSongs(tester, 'grey');

      await playNextFromRow(tester, 'grey-0', gesture);
      expect(playerBarData.value!.queueLength, 2);
      expect(playerBarData.value!.current!.id, BigInt.from(77));
      expect(ch.plays, [77]);
      expect(api.likeWrites, isEmpty);
      expect(find.text('《grey-0》暂无版权, 无法播放'), findsOneWidget);
      expect(find.text('已添加到下一首播放'), findsNothing);

      await playNextFromRow(tester, 'grey-1', gesture);
      expect(find.text('已添加到下一首播放'), findsOneWidget);
      expect(playerBarData.value!.queueLength, 3);
      expect(ch.plays, [77]);
      playerBarActions.value!.onNext();
      await _settle(tester);
      expect(ch.plays, [77, 2]);
    });

    testWidgets('云盘行 · $gesture：下一首播放用所选歌曲 ID，不打断当前曲', (tester) async {
      final ch = makeChannel();
      await _pumpHome(tester, ch.handler);
      addTearDown(() => _teardownHome(tester));
      await tester.tap(
        find.descendant(of: navChromeFinder, matching: find.text('我的')),
      );
      await _settle(tester, frames: 30);
      final cloud = find.text('音乐云盘');
      await tester.ensureVisible(cloud);
      await _settle(tester);
      await tester.tap(cloud);
      await _settle(tester, frames: 30);
      await tester.tap(find.text('云盘单曲1'));
      await _settle(tester);
      expect(ch.plays, [101]);

      expect(playerBarData.value!.queueLength, 1);
      await playNextFromRow(tester, '云盘单曲2', gesture);
      expect(ch.plays, [101]);
      expect(playerBarData.value!.queueLength, 2);
      playerBarActions.value!.onNext();
      await _settle(tester);
      expect(ch.plays, [101, 102]);
    });
  }

  testWidgets('搜索行 · 同 ID 的在队项不可播时不重排或误报已添加', (tester) async {
    final ch = makeChannel();
    await _pumpHome(tester, ch.handler);
    addTearDown(() => _teardownHome(tester));
    await PlaybackBridge.instance.playSongs([
      fakeSong(id: 77),
      fakeSong(id: 88, name: '原定下一首'),
      fakeSong(id: 1, name: '旧版本', playable: false),
    ], 0);
    await _settle(tester);
    await searchSongs(tester, 'short');
    await playNextFromRow(tester, 'short-0', '行尾菜单');
    expect(find.text('《short-0》暂无版权, 无法播放'), findsOneWidget);
    expect(find.text('已添加到下一首播放'), findsNothing);
    expect(playerBarData.value!.queueLength, 3);
    expect(ch.plays, [77]);
    final hint = settings.queueSwipeHintDismissed;
    settings.queueSwipeHintDismissed = true;
    addTearDown(() => settings.queueSwipeHintDismissed = hint);
    playerBarActions.value!.onOpenQueue();
    await _settle(tester, frames: 30);
    expect(
      tester.getTopLeft(find.text('旧版本')).dy,
      greaterThan(tester.getTopLeft(find.text('原定下一首')).dy),
    );
  });

  testWidgets('队列菜单的下一首播放立即重排面板, 同 ID 的不同版本不重复入队', (tester) async {
    final ch = makeChannel();
    await _pumpHome(tester, ch.handler);
    addTearDown(() => _teardownHome(tester));
    final hint = settings.queueSwipeHintDismissed;
    settings.queueSwipeHintDismissed = true;
    addTearDown(() => settings.queueSwipeHintDismissed = hint);
    await PlaybackBridge.instance.playSongs(
      [for (var i = 1; i <= 3; i++) fakeSong(id: i, name: '队列歌曲$i')],
      0,
      source: SongActionSource.dailyRecommend,
    );
    await _settle(tester);
    playerBarActions.value!.onOpenQueue();
    await _settle(tester, frames: 30);
    Finder row(int i) => find.descendant(
      of: find.byType(PlayQueueSheet),
      matching: find.text('队列歌曲$i'),
    );
    await tester.longPress(row(3));
    await _settle(tester, frames: 30);
    expect(find.text('不感兴趣'), findsOneWidget);
    await tester.tap(find.text('下一首播放'));
    await _settle(tester, frames: 30);
    expect(
      tester.getTopLeft(row(3)).dy,
      lessThan(tester.getTopLeft(row(2)).dy),
    );
    await actionsHost.value!.playNext(fakeSong(id: 3, name: '同曲异名'));
    await PlaybackBridge.instance.appendNext(fakeSong(id: 2, name: '另一版本'));
    await _settle(tester);
    expect(playerBarData.value!.queueLength, 3);
    expect(playerBarData.value!.current!.id, BigInt.one);
    expect(ch.plays, [1]);
    await actionsHost.value!.playNext(fakeSong(id: 4, name: '队列歌曲4'));
    await _settle(tester, frames: 30);
    await tester.tap(row(4), buttons: kSecondaryButton);
    await _settle(tester, frames: 30);
    expect(find.text('歌曲操作'), findsOneWidget);
    expect(find.text('不感兴趣'), findsNothing, reason: '手动插队不算日推');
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

  testWidgets('提交搜索后同词联想晚到: 不能再遮住结果', (tester) async {
    final gate = api.suggestGate = Completer<List<rust.SuggestItem>>();
    await _pumpHome(tester, makeChannel().handler);
    addTearDown(() => _teardownHome(tester));
    await tester.tap(
      find.descendant(of: navChromeFinder, matching: find.text('搜索')),
    );
    await _settle(tester);
    await tester.enterText(find.byType(TextField).first, 'short');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await _settle(tester);
    gate.complete([
      rust.SuggestItem(
        kind: 'song',
        id: BigInt.one,
        title: '旧候选',
        subtitle: '',
      ),
    ]);
    await _settle(tester);
    expect(find.text('旧候选'), findsNothing);
    expect(find.text('short-0').hitTestable(), findsOneWidget);
  });

  testWidgets('桌面右键联想行: 按下和抬起跨帧仍能打开菜单, 不起播', (tester) async {
    final ch = makeChannel();
    api.suggestions = [
      rust.SuggestItem(
        kind: 'song',
        id: BigInt.one,
        title: '候选单曲',
        subtitle: '',
      ),
    ];
    final gate = Completer<rust.SongDto?>();
    api.detailQueue.add(gate);
    await _pumpHome(tester, ch.handler);
    addTearDown(() => _teardownHome(tester));
    await tester.tap(
      find.descendant(of: navChromeFinder, matching: find.text('搜索')),
    );
    await _settle(tester);
    await tester.enterText(find.byType(TextField).first, '候选');
    await tester.pump(const Duration(milliseconds: 350));
    await _settle(tester);
    final mouse = await tester.startGesture(
      tester.getCenter(find.text('候选单曲')),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await mouse.up();
    await _settle(tester);
    expect(api.detailCalls, [BigInt.one]);
    gate.complete(fakeSong(id: 1, name: '已取回详情'));
    await _settle(tester, frames: 30);
    expect(find.text('已取回详情'), findsOneWidget);
    expect(find.text('歌曲操作'), findsOneWidget);
    expect(ch.plays, isEmpty);
  });

  final accountSong = fakeSong(id: 27);

  Future<List<bool>> playAccountSong(
    WidgetTester tester, {
    SongActionSource source = SongActionSource.other,
  }) async {
    final ch = makeChannel();
    final states = <bool>[];
    await _pumpHome(tester, (call) async {
      if (call.method == 'setActionState') {
        states.add((call.arguments as Map)['liked'] as bool);
      }
      return ch.handler(call);
    });
    addTearDown(() => _teardownHome(tester));
    await PlaybackBridge.instance.playSongs([accountSong], 0, source: source);
    await _settle(tester);
    expect(ch.plays, [27]);
    return states;
  }

  Future<void> openAccountPage(WidgetTester tester) async {
    await tester.tap(
      find.descendant(of: navChromeFinder, matching: find.text('设置')),
    );
    await _settle(tester, frames: 30);
    await tester.tap(find.text('账号与同步'));
    await _settle(tester, frames: 30);
  }

  Future<void> startSwitchToB(WidgetTester tester) async {
    await openAccountPage(tester);
    await tester.tap(find.text('账号2').last);
    await _settle(tester, frames: 30);
    expect(api.uid, BigInt.two);
  }

  Future<void> switchToB(WidgetTester tester) async {
    await startSwitchToB(tester);
    expect(api.likedReads.last, BigInt.two);
    expect(actionsHost.value!.isLiked(accountSong.id), isFalse);
    expect(playerBarData.value!.liked, isFalse);
  }

  testWidgets('心动模式切号后可立即重开，不借用旧歌单，旧错误不打断新推荐', (tester) async {
    final ch = makeChannel();
    await _pumpHome(tester, ch.handler);
    addTearDown(() => _teardownHome(tester));
    final playlist = BigInt.from(761);
    await PlaybackBridge.instance.playSongs(
      [accountSong],
      0,
      playlistId: playlist,
    );
    await _settle(tester);
    final old = Completer<List<rust.SongDto>>();
    api.heartQueue.add(old);
    await tester.tap(find.text('心动模式'));
    await _settle(tester);
    expect(api.heartCalls, [(accountSong.id, playlist)]);
    await switchToB(tester);
    await tester.binding.handlePopRoute();
    await _settle(tester, frames: 40);
    await tester.tap(
      find.descendant(of: navChromeFinder, matching: find.text('推荐')),
    );
    await _settle(tester);
    api.heartSongs = [fakeSong(id: 82)];
    await tester.tap(find.text('心动模式'));
    await _settle(tester);
    expect(api.heartCalls.last, (accountSong.id, BigInt.zero));
    expect(ch.plays, [27, 82]);
    old.completeError(Exception('上个账号的心动请求失败'));
    await _settle(tester);
    expect(find.textContaining('上个账号的心动请求失败'), findsNothing);
    expect(playerBarData.value!.current!.id, BigInt.from(82));
    expect(playerBarData.value!.heartActive, isTrue);
    expect(api.heartCalls, hasLength(2));
  });

  for (final mode in ['心动模式', '私人FM']) {
    testWidgets('$mode 换歌后可立即重开，旧请求结束不释放新请求的连点锁', (tester) async {
      final ch = makeChannel();
      await _pumpHome(tester, ch.handler);
      addTearDown(() => _teardownHome(tester));
      final old = Completer<List<rust.SongDto>>();
      final fresh = Completer<List<rust.SongDto>>();
      final fm = mode == '私人FM';
      (fm ? api.fmQueue : api.heartQueue).addAll([old, fresh]);
      int calls() => fm ? api.fmCalls : api.heartCalls.length;
      for (final id in [1, 2]) {
        await PlaybackBridge.instance.playSongs([fakeSong(id: id)], 0);
        await _settle(tester);
        await tester.tap(find.text(mode));
        await _settle(tester);
        expect(calls(), id);
      }
      old.complete([fakeSong(id: 81)]);
      await _settle(tester);
      await tester.tap(find.text(mode));
      await _settle(tester);
      expect(calls(), 2);
      expect(ch.plays, [1, 2]);
      fresh.complete([fakeSong(id: 82)]);
      await _settle(tester);
      expect(ch.plays, [1, 2, 82]);
      expect(calls(), fm ? 3 : 2);
      expect(playerBarData.value!.heartActive, !fm);
      expect(playerBarData.value!.fmActive, fm);
    });

    for (final retry in [false, true]) {
      testWidgets('$mode 首批切号同步中：丢弃旧结果，不跨账号${retry ? '重试' : '补批'}', (
        tester,
      ) async {
        final ch = makeChannel();
        await _pumpHome(tester, ch.handler);
        addTearDown(() => _teardownHome(tester));
        await PlaybackBridge.instance.playSongs([accountSong], 0);
        await _settle(tester);
        final gate = Completer<List<rust.SongDto>>();
        final fm = mode == '私人FM';
        (fm ? api.fmQueue : api.heartQueue).add(gate);
        int calls() => fm ? api.fmCalls : api.heartCalls.length;
        await tester.tap(find.text(mode));
        await _settle(tester);
        expect(calls(), 1);
        final sync = api.notificationSync = Completer<void>();
        await startSwitchToB(tester);
        expect(api.likedReads, [BigInt.one]);
        if (retry) {
          gate.completeError(Exception('[network] offline'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 600));
        } else {
          gate.complete([fakeSong(id: 81)]);
        }
        await _settle(tester);
        sync.complete();
        await _settle(tester);
        expect(ch.plays, [27]);
        expect(calls(), 1);
        expect(playerBarData.value!.queueLength, 1);
        expect(playerBarData.value!.heartActive, isFalse);
        expect(playerBarData.value!.fmActive, isFalse);
        expect(find.textContaining('暂时没有'), findsNothing);
      });
    }
  }

  void expectHeart(List<bool> states, bool liked) {
    expect(actionsHost.value!.isLiked(accountSong.id), liked);
    expect(playerBarData.value!.liked, liked);
    expect(states.last, liked);
  }

  testWidgets('暂停时切号立即清掉旧红心，身份同步和新红心返回前各入口都不能翻转', (tester) async {
    api.initialLikes = [27];
    final states = await playAccountSong(tester);
    await tester.tap(find.byTooltip('暂停').last);
    await _settle(tester, frames: 40);
    expectHeart(states, true);
    final oldHost = actionsHost.value!;
    final sync = api.notificationSync = Completer<void>();
    final likes = api.notificationLikes = Completer<Uint64List>();
    await startSwitchToB(tester);
    expect(api.likedReads, [BigInt.one]);
    for (final syncing in [true, false]) {
      expectHeart(states, false);
      expect(find.byTooltip('取消喜欢'), findsNothing);
      await tester.tap(find.byTooltip('喜欢').last);
      await actionsHost.value!.toggleLike(accountSong);
      await notifyLike(likeTarget(27, uid: 2));
      await _settle(tester);
      expect(api.likeWrites, isEmpty);
      if (syncing) {
        sync.complete();
        await _settle(tester);
        expect(api.likedReads, [BigInt.one, BigInt.two]);
      }
    }
    likes.complete(Uint64List.fromList([27]));
    await _settle(tester, frames: 30);
    expectHeart(states, true);
    await oldHost.toggleLike(accountSong);
    expect(api.likeWrites, isEmpty);
    await tester.tap(find.byTooltip('取消喜欢').last);
    await _settle(tester);
    expect(api.likeWrites, [(BigInt.two, accountSong.id, false)]);
    expectHeart(states, false);
  });

  testWidgets('切号后虽拿到红心但身份未落定，播放条仍不能翻转', (tester) async {
    final states = await playAccountSong(tester);
    final sync = api.notificationSync = Completer<void>();
    await startSwitchToB(tester);
    api.uid = BigInt.zero;
    sync.complete();
    await _settle(tester, frames: 30);
    expect(api.likedReads.last, BigInt.zero);
    await tester.tap(find.byTooltip('喜欢').last);
    await _settle(tester);
    expect(api.likeWrites, isEmpty);
    expectHeart(states, false);
  });

  testWidgets('切号后读取失败仍不能把未知红心当成未喜欢', (tester) async {
    api.initialLikes = [27];
    final states = await playAccountSong(tester);
    final likes = api.notificationLikes = Completer<Uint64List>();
    await startSwitchToB(tester);
    likes.completeError(StateError('读取失败'));
    await _settle(tester, frames: 30);
    await tester.tap(find.byTooltip('喜欢').last);
    await _settle(tester);
    expect(api.likeWrites, isEmpty);
    expectHeart(states, false);
  });

  for (final readFirst in [true, false]) {
    testWidgets('冷启动旧读取只合并未写的歌，播放条与通知接力取消: 读先返回=$readFirst', (tester) async {
      final read = api.notificationLikes = Completer<Uint64List>();
      final write = api.likeGate = Completer<void>();
      final ch = makeChannel();
      final states = <Map>[];
      await restoreNotificationSong(tester, (call) async {
        if (call.method == 'setActionState') states.add(call.arguments as Map);
        return ch.handler(call);
      });
      expect(api.likedReads, [BigInt.one]);
      await tester.tap(find.byTooltip('喜欢').last);
      await _settle(tester);
      expect(api.likeWrites, [(BigInt.one, BigInt.from(77), true)]);
      for (final finishRead in [readFirst, !readFirst]) {
        if (finishRead) {
          read.complete(Uint64List.fromList([28]));
        } else {
          write.complete();
        }
        await _settle(tester, frames: 30);
        expect(playerBarData.value!.liked, isTrue);
        expect(actionsHost.value!.isLiked(BigInt.from(77)), isTrue);
      }
      expect(actionsHost.value!.isLiked(BigInt.from(28)), isTrue);
      expect(states.last, containsPair('accountId', 1));
      expect(states.last, containsPair('liked', true));
      await notifyLike(likeTarget(77));
      await _settle(tester);
      expect(api.likeWrites.last, (BigInt.one, BigInt.from(77), false));
      expect(playerBarData.value!.liked, isFalse);
      expect(states.last, containsPair('liked', false));
    });
  }

  for (final readFirst in [true, false]) {
    testWidgets('冷启动显式喜欢失败时用读到的真实红心对账: 读先返回=$readFirst', (tester) async {
      final read = api.notificationLikes = Completer<Uint64List>();
      final write = api.likeGate = Completer<void>();
      await restoreNotificationSong(tester, makeChannel().handler);
      await tester.tap(find.byTooltip('喜欢').last);
      await _settle(tester);
      expect(api.likeWrites, [(BigInt.one, BigInt.from(77), true)]);
      for (final finishRead in [readFirst, !readFirst]) {
        if (finishRead) {
          read.complete(Uint64List.fromList([77]));
        } else {
          write.completeError(StateError('写入失败'));
        }
        await _settle(tester);
      }
      expect(actionsHost.value!.isLiked(BigInt.from(77)), isTrue);
      expect(playerBarData.value!.liked, isTrue);
    });
  }

  for (final firstSucceeds in [true, false]) {
    for (final reversed in [true, false]) {
      testWidgets('连续喜欢、取消失败只回滚到最后确认值: 首笔成功=$firstSucceeds, 乱序=$reversed', (
        tester,
      ) async {
        final states = await playAccountSong(tester);
        final first = api.likeGate = Completer<void>();
        await tester.tap(find.byTooltip('喜欢').last);
        await _settle(tester);
        final second = api.likeGate = Completer<void>();
        await tester.tap(find.byTooltip('取消喜欢').last);
        await _settle(tester);
        expect(api.likeWrites, [
          (BigInt.one, accountSong.id, true),
          (BigInt.one, accountSong.id, false),
        ]);
        for (final gate in reversed ? [second, first] : [first, second]) {
          if (gate == first && firstSucceeds) {
            gate.complete();
          } else {
            gate.completeError(StateError('写入失败'));
          }
          await _settle(tester);
          if (!second.isCompleted) expectHeart(states, false);
        }
        expectHeart(states, firstSucceeds);
        expect(find.textContaining('收藏失败:'), findsOneWidget);
      });
    }
  }

  Future<void> openSongShare(WidgetTester tester) async {
    playerBarActions.value!.onMenu!();
    await _settle(tester, frames: 30);
    await tester.tap(find.text('分享').last);
    await _settle(tester, frames: 30);
    expect(find.text('分享到动态'), findsOneWidget);
  }

  Future<Completer<String>> startAddAccount(WidgetTester tester) async {
    final login = Completer<String>();
    const channel = MethodChannel('ncm/auth');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'loginWeb' ? login.future : null,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await openAccountPage(tester);
    await tester.ensureVisible(find.text('添加账号'));
    await _settle(tester);
    await tester.tap(find.text('添加账号'));
    await _settle(tester);
    return login;
  }

  for (final applied in [false, true]) {
    for (final delayed in [false, true]) {
      testWidgets('专辑收藏: 切号隔离旧确认和错误，成功=$applied，迟到=$delayed', (tester) async {
        await playAccountSong(tester);
        final login = await startAddAccount(tester);
        playerBarActions.value!.onMenu!();
        await _settle(tester, frames: 30);
        await tester.ensureVisible(find.text('专辑信息'));
        await _settle(tester);
        await tester.tap(find.text('专辑信息'));
        await _settle(tester, frames: 30);

        final save = find.text('收藏专辑');
        final remove = find.text('取消收藏');
        final error = find.textContaining('操作未生效');
        final first = api.albumGate = Completer<bool>();
        await tester.tap(save);
        await tester.tap(save);
        await _settle(tester);
        expect(api.albumWrites, [(BigInt.one, accountSong.albumId, true)]);
        expect(remove, findsNothing);
        if (!delayed) {
          first.complete(applied);
          await _settle(tester);
          expect(applied ? remove : error, findsOneWidget);
        }
        login.complete('synthetic');
        await _settle(tester, frames: 30);
        expect(api.likedReads, [BigInt.one, BigInt.two]);
        if (delayed) first.complete(applied);
        await _settle(tester);
        expect(error, findsNothing);
        expect(remove, findsNothing);

        api.albumGate = null;
        await tester.tap(save);
        await _settle(tester);
        expect(api.albumWrites, [
          (BigInt.one, accountSong.albumId, true),
          (BigInt.two, accountSong.albumId, true),
        ]);
        expect(remove, findsOneWidget);
        expect(api.likeWrites, isEmpty);
      });
    }
  }

  // 从「我的」预览打开 B → 查看全部也应 B 在前；再打开 A 返回，
  // 整页和预览都应就地把 A 提到首位，不重取、不改收藏、不打断当前曲。
  testWidgets('收藏专辑：查看全部沿用预览顺序，详情返回只退一层并同步最近交互', (tester) async {
    api.albums = [
      for (final id in [601, 602])
        rust.AlbumItem(
          id: BigInt.from(id),
          name: '收藏专辑$id',
          artist: '艺人',
          trackCount: BigInt.one,
        ),
    ];
    final ch = makeChannel();
    await _pumpHome(tester, ch.handler);
    addTearDown(() => _teardownHome(tester));
    await PlaybackBridge.instance.playSongs([fakeSong(id: 77)], 0);
    await _settle(tester);
    await tester.tap(
      find.descendant(of: navChromeFinder, matching: find.text('我的')),
    );
    await _settle(tester, frames: 30);
    final all = find.descendant(
      of: find.widgetWithText(SectionHeader, '收藏的专辑'),
      matching: find.text('查看全部'),
    );
    final a = find.text('收藏专辑601');
    final b = find.text('收藏专辑602');
    await tester.ensureVisible(all);
    await _settle(tester);
    expect(tester.getCenter(a).dx, lessThan(tester.getCenter(b).dx));

    Future<void> openAndReturn(Finder target, int depth) async {
      await tester.tap(target);
      await _settle(tester, frames: 30);
      expect(pageDepth.value, depth);
      expect(find.text('取消收藏').hitTestable(), findsOneWidget);
      await tester.pageBack();
      await _settle(tester, frames: 30);
      expect(pageDepth.value, depth - 1);
    }

    await openAndReturn(b, 2);
    expect(tester.getCenter(b).dx, lessThan(tester.getCenter(a).dx));
    await tester.tap(all);
    await _settle(tester, frames: 30);
    expect(find.widgetWithText(AppBar, '收藏的专辑'), findsOneWidget);
    expect(tester.getCenter(b).dy, lessThan(tester.getCenter(a).dy));
    await openAndReturn(a, 3);
    expect(tester.getCenter(a).dy, lessThan(tester.getCenter(b).dy));
    expect(a.hitTestable(), findsOneWidget);
    await tester.pageBack();
    await _settle(tester, frames: 30);
    expect(all.hitTestable(), findsOneWidget);
    expect(tester.getCenter(a).dx, lessThan(tester.getCenter(b).dx));
    expect(api.albumDetailReads, [BigInt.from(602), BigInt.from(601)]);
    expect(api.albumListReads, 2);
    expect(api.albumWrites, isEmpty);
    expect(ch.plays, [77]);
    expect(playerBarData.value!.current!.id, BigInt.from(77));
  });

  testWidgets('专辑收藏: 我的收藏初值和在途取消只属于原账号，旧回包不能解锁新写入', (tester) async {
    await playAccountSong(tester);
    final home = tester.element(find.byType(HomePage));
    final login = await startAddAccount(tester);
    final id = BigInt.from(91);
    unawaited(showAlbumPreview(home, albumId: id, initiallySubscribed: true));
    await _settle(tester, frames: 30);
    final first = api.albumGate = Completer<bool>();
    await tester.tap(find.text('取消收藏'));
    await _settle(tester);
    expect(api.albumWrites, [(BigInt.one, id, false)]);
    login.complete('synthetic');
    await _settle(tester, frames: 30);
    expect(api.likedReads, [BigInt.one, BigInt.two]);
    final second = api.albumGate = Completer<bool>();
    final save = find.text('收藏专辑');
    expect(save, findsOneWidget);
    await tester.tap(save);
    await _settle(tester);
    expect(api.albumWrites, [(BigInt.one, id, false), (BigInt.two, id, true)]);
    first.complete(false);
    await _settle(tester);
    expect(find.textContaining('操作未生效'), findsNothing);
    await tester.tap(save);
    expect(api.albumWrites, hasLength(2));
    second.complete(true);
    await _settle(tester);
    expect(find.text('取消收藏'), findsOneWidget);
  });

  testWidgets('写入契约: 点分享到动态只发布所选歌曲一次', (tester) async {
    await playAccountSong(tester);
    await openSongShare(tester);
    await tester.tap(find.text('分享到动态'));
    await _settle(tester, frames: 30);
    expect(api.shares, [
      (BigInt.one, 'song', accountSong.id, accountSong.name),
    ]);
    expect(find.text('已分享到动态'), findsOneWidget);
  });

  testWidgets('写入契约: 分享面板打开期间添加账号登录完成，点发布不写入新账号', (tester) async {
    await playAccountSong(tester);
    final login = await startAddAccount(tester);
    await openSongShare(tester);
    login.complete('synthetic');
    await _settle(tester, frames: 30);
    expect(api.likedReads, [BigInt.one, BigInt.two]);
    await tester.tap(find.text('分享到动态'));
    await _settle(tester, frames: 30);
    expect(api.shares, isEmpty);
    expect(find.text('已分享到动态'), findsNothing);
  });

  testWidgets('写入契约: 歌曲菜单和分享卡复制同一链接，不发布动态', (tester) async {
    await playAccountSong(tester);
    final clipboard = trackClipboard(tester);
    await openSongShare(tester);
    await tester.tap(find.text('复制链接'));
    await _settle(tester, frames: 30);
    expect(clipboard, [songShareUrl(accountSong.id)]);
    expect(api.shares, isEmpty);
    expect(find.text('链接已复制'), findsOneWidget);
  });

  testWidgets('写入契约: 切号后旧菜单不再打开歌曲分享', (tester) async {
    await playAccountSong(tester);
    final oldHost = actionsHost.value!;
    await switchToB(tester);
    unawaited(oldHost.share(accountSong));
    await _settle(tester, frames: 30);
    expect(find.text('分享到动态'), findsNothing);
    expect(api.shares, isEmpty);
  });

  for (final switched in [false, true]) {
    testWidgets('写入契约: 分享动态只写一次，未生效不报成功，切号后不提示=$switched', (tester) async {
      await playAccountSong(tester);
      final share = api.shareGate = Completer<bool>();
      await openSongShare(tester);
      await tester.tap(find.text('分享到动态'));
      await _settle(tester, frames: 30);
      expect(api.shares, [
        (BigInt.one, 'song', accountSong.id, accountSong.name),
      ]);
      if (switched) await switchToB(tester);
      share.complete(false);
      await _settle(tester, frames: 20);
      expect(find.text('已分享到动态'), findsNothing);
      expect(
        find.textContaining('分享未生效'),
        switched ? findsNothing : findsOneWidget,
      );
      expect(api.shares, hasLength(1));
    });
  }

  for (final source in [
    SongActionSource.dailyRecommend,
    SongActionSource.personalFm,
  ]) {
    testWidgets('写入契约: $source 不感兴趣 false 不报成功、不刷新日推', (tester) async {
      api.dislikeOk = false;
      await playAccountSong(tester, source: source);
      final tick = DailyRefresh.tick.value;
      playerBarActions.value!.onMenu!();
      await _settle(tester, frames: 30);
      await tester.ensureVisible(find.text('不感兴趣'));
      await _settle(tester);
      await tester.tap(find.text('不感兴趣'));
      await _settle(tester, frames: 30);
      final daily = source == SongActionSource.dailyRecommend;
      expect(api.dislikes, [if (daily) (BigInt.one, accountSong.id)]);
      expect(api.trashed, [if (!daily) accountSong.id]);
      expect(DailyRefresh.tick.value, tick);
      expect(find.textContaining('操作未生效'), findsOneWidget);
    });
  }

  Future<void> openAddToPlaylist(WidgetTester tester) async {
    playerBarActions.value!.onMenu!();
    await _settle(tester, frames: 30);
    await tester.tap(find.text('收藏到歌单').last);
    await _settle(tester, frames: 30);
  }

  for (final switched in [false, true]) {
    testWidgets('写入契约: 加入已有歌单失败不重试，只在发起账号提示，切号=$switched', (tester) async {
      await playAccountSong(tester);
      final list = fakePlaylist(id: 761, name: '账号一的歌单');
      api.playlists = [list];
      final add = api.addGate = Completer<bool>();
      await openAddToPlaylist(tester);
      await tester.tap(find.text(list.name));
      await _settle(tester, frames: 30);
      expect(api.added, [(BigInt.one, list.id, accountSong.id)]);
      if (switched) await switchToB(tester);
      add.completeError(Exception('[network] timeout'));
      await _settle(tester, frames: 30);
      expect(api.added, hasLength(1));
      expect(
        find.textContaining('网络不稳定'),
        switched ? findsNothing : findsOneWidget,
      );
      expect(find.textContaining('自动重试'), findsNothing);
      expect(find.textContaining('已收藏到'), findsNothing);
    });
  }

  Future<void> openCreateDialog(WidgetTester tester) async {
    await openAddToPlaylist(tester);
    await tester.tap(find.text('新建歌单').last);
    await _settle(tester, frames: 30);
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      '  账号一的新歌单  ',
    );
  }

  testWidgets('写入契约: 新建歌单已成功，加歌异常不能提示创建失败', (tester) async {
    await playAccountSong(tester);
    final add = api.addGate = Completer<bool>();
    await openCreateDialog(tester);
    await tester.tap(find.text('创建').last);
    await _settle(tester, frames: 35);
    expect(api.created, [(BigInt.one, '账号一的新歌单', 0)]);
    expect(api.added, [(BigInt.one, BigInt.from(760), accountSong.id)]);
    add.completeError(Exception('[network] timeout'));
    await _settle(tester, frames: 30);
    expect(find.textContaining('新建歌单失败'), findsNothing);
    expect(find.textContaining('歌单已建'), findsOneWidget);
    expect(find.textContaining('网络不稳定'), findsOneWidget);
  });

  testWidgets('添加账号登录在输入歌单名期间完成，点创建不发第一笔写入', (tester) async {
    api.initialLikes = [27];
    final states = await playAccountSong(tester);
    expectHeart(states, true);
    final login = await startAddAccount(tester);
    await openCreateDialog(tester);
    final likes = api.notificationLikes = Completer<Uint64List>();
    login.complete('synthetic');
    await _settle(tester);
    expect(api.likedReads, [BigInt.one, BigInt.two]);
    likes.completeError(StateError('读取失败'));
    await _settle(tester, frames: 30);
    expectHeart(states, false);
    await tester.tap(find.text('创建').last);
    await _settle(tester, frames: 35);
    expect(api.created, isEmpty);
    expect(api.added, isEmpty);
  });

  for (final cancel in [true, false]) {
    testWidgets('新建歌单输入框仍聚焦时直接点${cancel ? "取消" : "创建"}', (tester) async {
      await playAccountSong(tester);
      await openCreateDialog(tester);
      await tester.tap(find.text(cancel ? '取消' : '创建').last);
      await _settle(tester, frames: 35);
      expect(tester.takeException(), isNull);
      expect(find.byType(AlertDialog), findsNothing);
      expect(api.created, [if (!cancel) (BigInt.one, '账号一的新歌单', 0)]);
      expect(api.added, [
        if (!cancel) (BigInt.one, BigInt.from(760), accountSong.id),
      ]);
      expect(
        find.text('已新建《账号一的新歌单》并收藏'),
        cancel ? findsNothing : findsOneWidget,
      );
    });
  }

  for (final duringCreate in [true, false]) {
    for (final fail in [true, false]) {
      testWidgets('新歌单${duringCreate ? "创建" : "加歌"}期间换人不再写入或提示: 失败=$fail', (
        tester,
      ) async {
        await playAccountSong(tester);
        await openCreateDialog(tester);
        final create = api.createGate = Completer<BigInt>();
        final add = api.addGate = Completer<bool>();
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await _settle(tester, frames: 25);
        await tester.tap(find.text('创建').last);
        await _settle(tester, frames: 35);
        expect(api.created, [(BigInt.one, '账号一的新歌单', 0)]);
        if (!duringCreate) {
          create.complete(BigInt.from(760));
          await _settle(tester);
          expect(api.added, [(BigInt.one, BigInt.from(760), accountSong.id)]);
        }
        await switchToB(tester);
        if (fail) {
          (duringCreate ? create : add).completeError(StateError('旧账号写入失败'));
        } else if (duringCreate) {
          create.complete(BigInt.from(760));
        } else {
          add.complete(true);
        }
        await _settle(tester, frames: 30);
        expect(api.added, [
          if (!duringCreate) (BigInt.one, BigInt.from(760), accountSong.id),
        ]);
        expect(find.textContaining('已新建《'), findsNothing);
        expect(find.textContaining('新建歌单失败:'), findsNothing);
      });
    }
  }

  Future<void> openQueueMenu(WidgetTester tester) async {
    final hint = settings.queueSwipeHintDismissed;
    settings.queueSwipeHintDismissed = true;
    addTearDown(() => settings.queueSwipeHintDismissed = hint);
    playerBarActions.value!.onOpenQueue();
    await _settle(tester, frames: 30);
    await tester.longPress(
      find
          .descendant(
            of: find.byType(PlayQueueSheet),
            matching: find.text(accountSong.name),
          )
          .first,
    );
    await _settle(tester, frames: 30);
    expect(find.text('歌曲操作'), findsOneWidget);
  }

  testWidgets('切号后旧日推队列不再显示不感兴趣，旧菜单也不能对新账号写入', (tester) async {
    await playAccountSong(tester, source: SongActionSource.dailyRecommend);
    final oldHost = actionsHost.value!;
    await switchToB(tester);
    await tester.binding.handlePopRoute();
    await _settle(tester, frames: 40);
    final before = DailyRefresh.tick.value;
    await openQueueMenu(tester);
    expect(find.text('不感兴趣'), findsNothing);
    // 挂住意外发出的请求，断言写入次数，不让缓存 IO 阻塞测试的虚拟时钟。
    api.dislikeGate = Completer<void>();
    for (final host in [oldHost, actionsHost.value!]) {
      unawaited(host.dislike!(accountSong, SongActionSource.dailyRecommend));
      await _settle(tester);
    }
    expect(api.dislikes, isEmpty);
    expect(DailyRefresh.tick.value, before);
  });

  testWidgets('日推菜单开着时跨天，点击不感兴趣不写入；再开播放条菜单已隐藏', (tester) async {
    final today = DateTime.now();
    DailyRefresh.checkNow(today);
    addTearDown(DailyRefresh.stop);
    await playAccountSong(tester, source: SongActionSource.dailyRecommend);
    await openQueueMenu(tester);
    await tester.ensureVisible(find.text('不感兴趣'));
    await _settle(tester);
    DailyRefresh.checkNow(DateTime(today.year, today.month, today.day + 1));
    final before = DailyRefresh.tick.value;
    await tester.tap(find.text('不感兴趣'));
    await _settle(tester, frames: 30);
    expect(api.dislikes, isEmpty);
    expect(DailyRefresh.tick.value, before);
    playerBarActions.value!.onMenu!();
    await _settle(tester, frames: 30);
    expect(find.text('歌曲操作'), findsOneWidget);
    expect(find.text('不感兴趣'), findsNothing);
  });

  Future<void> chooseFavorites(WidgetTester tester) async {
    api.playlists = [fakePlaylist(special: true)];
    unawaited(actionsHost.value!.addToPlaylist(accountSong));
    await _settle(tester, frames: 30);
    await tester.tap(find.text('我喜欢的音乐').last);
    await _settle(tester, frames: 30);
    expect(api.likeWrites, [(BigInt.one, accountSong.id, true)]);
  }

  for (final switched in [false, true]) {
    testWidgets('加入我喜欢成功只同步发起账号的宿主、播放条和通知: 切号=$switched', (tester) async {
      final gate = api.likeGate = Completer<void>();
      final states = await playAccountSong(tester);
      await chooseFavorites(tester);
      if (switched) await switchToB(tester);
      gate.complete();
      await _settle(tester, frames: 30);
      expect(api.liked, [accountSong.id]);
      expect(actionsHost.value!.isLiked(accountSong.id), !switched);
      expect(playerBarData.value!.liked, !switched);
      expect(states.last, !switched);
      if (switched) {
        expect(states, isNot(contains(true)));
        expect(find.text('已加入我喜欢的音乐'), findsNothing);
      }
    });

    testWidgets('通知取消喜欢失败只在原账号回滚并提示: 切号=$switched', (tester) async {
      api.initialLikes = [27];
      final gate = api.likeGate = Completer<void>();
      final states = await playAccountSong(tester);
      expect(playerBarData.value!.liked, isTrue);
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            _channel.name,
            const StandardMethodCodec().encodeMethodCall(
              const MethodCall('toggleLike'),
            ),
            (_) {},
          );
      await _settle(tester);
      expect(api.likeWrites, [(BigInt.one, accountSong.id, false)]);
      expect(playerBarData.value!.liked, isFalse);
      if (switched) await switchToB(tester);
      final before = states.length;
      gate.completeError(StateError('取消失败'));
      await _settle(tester, frames: 30);
      expect(playerBarData.value!.liked, !switched);
      expect(actionsHost.value!.isLiked(accountSong.id), !switched);
      expect(states.last, !switched);
      if (switched) expect(states, hasLength(before));
      expect(
        find.textContaining('收藏失败:'),
        switched ? findsNothing : findsOneWidget,
      );
    });

    testWidgets('队列日推不感兴趣只改发起账号的当天缓存和刷新信号: 切号=$switched', (tester) async {
      final gate = api.dislikeGate = Completer<void>();
      await playAccountSong(tester, source: SongActionSource.dailyRecommend);
      await openQueueMenu(tester);
      await tester.ensureVisible(find.text('不感兴趣'));
      await _settle(tester);
      await tester.tap(find.text('不感兴趣'));
      await _settle(tester, frames: 30);
      expect(api.dislikes, [(BigInt.one, accountSong.id)]);
      if (find.byType(PlayQueueSheet).evaluate().isNotEmpty) {
        await tester.binding.handlePopRoute();
        await _settle(tester, frames: 30);
      }
      if (switched) await switchToB(tester);
      final cache = DailySongsCache(
        dataDir: dir,
        accountKey: DailySongsCache.accountKeyFor(api.uid),
      );
      final ids = [for (var i = 27; i <= 36; i++) i];
      Future<List<int>> cached() async => [
        for (final day in await cache.days())
          for (final song in day.songs) song.id.toInt(),
      ];
      await tester.runAsync(
        () => cache.loadSongs(
          keepDays: 7,
          force: true,
          fetchSongs: () async => [for (final id in ids) fakeSong(id: id)],
        ),
      );
      expect(await tester.runAsync(cached), ids);
      final before = DailyRefresh.tick.value;
      gate.complete();
      // 文件读写在真实事件循环, 不能只泵虚拟帧。
      for (var i = 0; i < 30 && DailyRefresh.tick.value == before; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await _settle(tester);
      expect(await tester.runAsync(cached), switched ? ids : ids.skip(1));
      expect(DailyRefresh.tick.value - before, switched ? 0 : 1);
      if (switched) expect(find.textContaining('已减少《'), findsNothing);
    });
  }

  testWidgets('同账号较早的加入我喜欢成功不能覆盖同曲后续取消', (tester) async {
    final gate = api.likeGate = Completer<void>();
    final states = await playAccountSong(tester);
    await chooseFavorites(tester);
    api.likeGate = null;
    await actionsHost.value!.toggleLike(accountSong);
    await actionsHost.value!.toggleLike(accountSong);
    await _settle(tester);
    expect(api.likeWrites.last, (BigInt.one, accountSong.id, false));
    expect(states.last, isFalse);
    gate.complete();
    await _settle(tester, frames: 30);
    expect(actionsHost.value!.isLiked(accountSong.id), isFalse);
    expect(playerBarData.value!.liked, isFalse);
    expect(states.last, isFalse);
    expect(find.text('已加入我喜欢的音乐'), findsNothing);
  });

  testWidgets('联想面板切走后，右键详情晚到不能在新页弹出歌曲菜单', (tester) async {
    api.suggestions = [
      rust.SuggestItem(
        kind: 'song',
        id: BigInt.one,
        title: '旧候选',
        subtitle: '歌手',
      ),
    ];
    final gate = Completer<rust.SongDto?>();
    api.detailQueue.add(gate);
    await _pumpHome(tester, makeChannel().handler);
    addTearDown(() => _teardownHome(tester));
    await tester.tap(
      find.descendant(of: navChromeFinder, matching: find.text('搜索')),
    );
    await _settle(tester);
    await tester.enterText(find.byType(TextField).first, '旧候选');
    await tester.pump(const Duration(milliseconds: 350));
    await _settle(tester);
    await tester.tap(find.text('旧候选').last, buttons: kSecondaryButton);
    await _settle(tester);
    expect(api.detailCalls, [BigInt.one]);
    await tester.tap(
      find.descendant(of: navChromeFinder, matching: find.text('推荐')),
    );
    await _settle(tester);
    gate.complete(fakeSong(id: 1));
    await _settle(tester, frames: 30);
    expect(find.text('歌曲操作'), findsNothing);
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

    // 入队与起播交给协调器一次完成, 必须真的播出 42。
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

  Future<void> deliver(String method, [Object? arguments]) async {
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          _channel.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, arguments),
          ),
          (_) {},
        );
  }

  for (final event in ['trackEnded', 'skipNext', '切走再切回', '切歌回执', '回执前松手']) {
    testWidgets('拖动进度条与 $event：只允许主动切歌，松手不定位到新播放', (tester) async {
      final ch = makeChannel();
      final releaseFirst = event == '回执前松手';
      final opening = event == '切歌回执' || releaseFirst
          ? Completer<void>()
          : null;
      final seeks = <(int, int)>[];
      final notifications = <int>[];
      await _pumpHome(tester, (call) async {
        if (opening != null && !opening.isCompleted) {
          if (call.method == 'play' &&
              (call.arguments as Map)['trackId'] == 72) {
            // 平台已接收新曲，但起播回执和播放器轮询都还没有追上。
            final reply = await ch.handler(call);
            await opening.future;
            return reply;
          }
          if (call.method == 'state' && ch.plays.isNotEmpty) {
            return _stateMap(trackId: 71, playing: true);
          }
        }
        if (call.method == 'seek') {
          final position = (call.arguments as Map)['positionMs'] as int;
          seeks.add((ch.plays.last, position));
        }
        if (call.method == 'setActionState') {
          final id = (call.arguments as Map)['trackId'] as int?;
          if (id != null) notifications.add(id);
        }
        return ch.handler(call);
      });
      addTearDown(() => _teardownHome(tester));
      await PlaybackBridge.instance.playSongs([
        fakeSong(id: 71),
        fakeSong(id: 72),
      ], 0);
      await _settle(tester);
      if (opening != null) {
        await deliver('skipNext');
        await _settle(tester);
        expect(playerBarData.value!.current!.id, BigInt.from(72));
        expect(playerBarData.value!.player.trackId, BigInt.from(71));
      }
      final slider = find.byType(Slider);
      final drag = await tester.startGesture(tester.getCenter(slider));
      await tester.pump();
      await drag.moveBy(const Offset(-60, 0));
      await _settle(tester);
      final target = tester.widget<Slider>(slider).value.round();
      if (opening == null) {
        expect(target, inExclusiveRange(0, 100000));
      } else {
        expect(target, 0, reason: '平台与播放条目标尚未一致，不预览错误的定位');
      }
      final ended = event == 'trackEnded';
      final switchedBack = event == '切走再切回';
      if (opening != null) {
        if (!releaseFirst) opening.complete();
      } else {
        await deliver(ended ? 'trackEnded' : 'skipNext');
      }
      await _settle(tester);
      if (switchedBack) {
        await deliver('skipPrevious');
        await _settle(tester);
      }
      expect(seeks, isEmpty);
      expect(tester.widget<Slider>(slider).value.round(), ended ? target : 0);
      await drag.up();
      await _settle(tester);
      if (releaseFirst) {
        opening!.complete();
        await _settle(tester);
      }
      expect(seeks, [if (ended) (71, target)]);
      expect(playerBarData.value!.dragMs, isNull);
      expect(playerBarData.value!.dragMax, isNull);
      if (ended) {
        expect(ch.plays, [71]);
        expect(notifications, isNot(contains(72)));
        expect(playerBarData.value!.queueIndex, 1);
        expect(playerBarData.value!.current!.id, BigInt.from(71));
        expect(tester.widget<Slider>(slider).value.round(), target);
        await deliver('trackEnded');
        await _settle(tester);
      }
      expect(ch.plays, [71, 72, if (switchedBack) 71]);
      expect(notifications.last, ch.plays.last);
      expect(playerBarData.value!.queueIndex, switchedBack ? 1 : 2);
      expect(playerBarData.value!.current!.id, BigInt.from(ch.plays.last));
      expect(playerBarData.value!.player.trackId, BigInt.from(ch.plays.last));
      expect(tester.widget<Slider>(slider).value, 0);
    });
  }

  for (final mode in ['心动模式', '私人FM']) {
    testWidgets('$mode 账号同步时收到通知栏下一首，不跨账号补批，同步后可重试', (tester) async {
      final ch = makeChannel();
      await _pumpHome(tester, ch.handler);
      addTearDown(() => _teardownHome(tester));
      final fm = mode == '私人FM';
      final playlist = BigInt.from(761);
      await PlaybackBridge.instance.playSongs(
        [accountSong],
        0,
        playlistId: playlist,
      );
      await _settle(tester);
      api.fmSongs = api.heartSongs = [fakeSong(id: 81)];
      await tester.tap(find.text(mode));
      await _settle(tester);
      expect(ch.plays, [27, 81]);
      int calls() => fm ? api.fmCalls : api.heartCalls.length;
      final before = calls();
      final sync = api.notificationSync = Completer<void>();
      await startSwitchToB(tester);
      api.fmSongs = api.heartSongs = [fakeSong(id: 82)];
      await deliver('skipNext');
      await _settle(tester);
      expect(calls(), before);
      expect(ch.plays, [27, 81]);
      sync.complete();
      await _settle(tester, frames: 30);
      expect(api.likedReads.last, BigInt.two);
      await deliver('skipNext');
      await _settle(tester);
      expect(ch.plays, [27, 81, 82]);
      if (!fm) expect(api.heartCalls.last, (BigInt.from(81), BigInt.zero));
    });
  }

  for (final action in ['直接续播', '先滚动', '先倒序']) {
    testWidgets('播客顺序播放到队尾，$action：不跳页、不混入新排序', (tester) async {
      final ch = makeChannel();
      await _pumpHome(tester, ch.handler);
      addTearDown(() => _teardownHome(tester));
      final radio = fakeRadio(programCount: 205);
      unawaited(
        showPodcastDetail(
          tester.element(find.byType(HomePage)),
          radio: radio,
          loadRadioDetail: (_) async => radio,
        ),
      );
      await _settle(tester, frames: 30);
      await tester.tap(find.text(action == '先滚动' ? '节目1' : '播放全部'));
      await _settle(tester);
      await deliver('cycleMode');
      await deliver('cycleMode');
      await deliver('skipPrevious');
      await _settle(tester);
      expect(playerBarData.value!.mode, PlayMode.sequence);
      expect(playerBarData.value!.queueIndex, 100);
      expect(ch.plays, [1, 100]);
      if (action == '先倒序') {
        await tester.tap(find.byKey(const ValueKey('order-toggle')));
      } else if (action == '先滚动') {
        final scroll = tester.widget<CustomScrollView>(
          find.byType(CustomScrollView),
        );
        scroll.controller!.jumpTo(scroll.controller!.position.maxScrollExtent);
      }
      await _settle(tester);
      final reversed = action == '先倒序';
      if (action == '先滚动') expect(api.programPages, [(0, false), (100, false)]);
      await deliver('trackEnded');
      await _settle(tester);
      expect(ch.plays, [1, 100, if (!reversed) 102]);
      expect(api.programPages, [(0, false), (reversed ? 0 : 100, reversed)]);
      final bar = playerBarData.value!;
      expect(bar.queueLength, reversed ? 100 : 199);
      expect(bar.queueIndex, reversed ? 100 : 101);
      expect(bar.player.trackId, BigInt.from(ch.plays.last));
      expect(bar.current!.id, bar.player.trackId);
    });
  }

  testWidgets('队列面板 · 点无版权歌曲只在面板内提示，下一首仍跳过灰行，可播行正常跳播', (tester) async {
    final ch = makeChannel();
    final states = <Map>[];
    final interruptions = <String>[];
    await _pumpHome(tester, (call) async {
      if (call.method == 'setActionState') states.add(call.arguments as Map);
      if (call.method == 'pause' || call.method == 'stop') {
        interruptions.add(call.method);
      }
      return ch.handler(call);
    });
    addTearDown(() => _teardownHome(tester));
    final hint = settings.queueSwipeHintDismissed;
    settings.queueSwipeHintDismissed = true;
    addTearDown(() => settings.queueSwipeHintDismissed = hint);
    settings.skipVipSongs = true;
    await PlaybackBridge.instance.playSongs(
      [
        fakeSong(id: 71, name: '原曲'),
        fakeSong(id: 72, name: '灰曲', playable: false),
        fakeSong(id: 73, name: '续播曲'),
        fakeSong(id: 74, name: '点播曲', vip: true),
      ],
      0,
      source: SongActionSource.dailyRecommend,
    );
    await _settle(tester);
    await tester.tap(find.byTooltip('播放队列'));
    await _settle(tester, frames: 30);
    final sheet = find.byType(PlayQueueSheet);
    Finder row(String title) => find.descendant(
      of: sheet,
      matching: find.widgetWithText(ListTile, title),
    );
    expect(tester.widget<ListTile>(row('原曲')).selected, isTrue);
    await tester.tap(row('灰曲'));
    await _settle(tester, frames: 30);
    expect(ch.plays, [71]);
    expect(interruptions, isEmpty);
    expect(states.last['trackId'], 71);
    expect(playerBarData.value!.current!.id, BigInt.from(71));
    expect(playerBarData.value!.queueIndex, 1);
    expect(playerBarData.value!.queueLength, 4);
    expect(tester.widget<ListTile>(row('原曲')).selected, isTrue);
    expect(tester.widget<ListTile>(row('灰曲')).selected, isFalse);
    expect(
      find.descendant(of: sheet, matching: find.text('《灰曲》暂无版权, 无法播放')),
      findsOneWidget,
    );

    await deliver('skipNext');
    await _settle(tester);
    expect(ch.plays, [71, 73]);
    expect(states.last['trackId'], 73);
    expect(playerBarData.value!.queueIndex, 3);
    expect(tester.widget<ListTile>(row('续播曲')).selected, isTrue);
    await tester.pump(const Duration(seconds: 3));
    await _settle(tester, frames: 30);
    await tester.longPress(row('灰曲'));
    await _settle(tester, frames: 30);
    expect(find.text('不感兴趣'), findsOneWidget, reason: '灰行仍保留日推菜单');
    await tester.binding.handlePopRoute();
    await _settle(tester, frames: 30);
    await tester.tap(row('点播曲'));
    await _settle(tester, frames: 30);
    expect(sheet, findsNothing);
    expect(ch.plays, [71, 73, 74]);
    expect(states.last['trackId'], 74);
    expect(playerBarData.value!.queueIndex, 4);
    expect(api.dislikes, isEmpty);
    expect(api.likeWrites, isEmpty);
  });

  for (final clear in [true, false]) {
    for (final change in ['打开本地文件', '打开本地文件尚未重绘', 'FM 队内切歌']) {
      final action = clear ? '确认清空' : '撤销滑删';
      final replace = change != 'FM 队内切歌';
      final beforeFrame = change == '打开本地文件尚未重绘';
      testWidgets('队列面板 · $change：$action只对原队列生效', (tester) async {
        final ch = makeChannel();
        var stops = 0;
        await _pumpHome(tester, (call) async {
          if (call.method == 'stop') stops++;
          return ch.handler(call);
        });
        addTearDown(() => _teardownHome(tester));
        final hint = settings.queueSwipeHintDismissed;
        settings.queueSwipeHintDismissed = true;
        addTearDown(() => settings.queueSwipeHintDismissed = hint);
        await PlaybackBridge.instance.playSongs(
          [for (var i = 1; i <= 3; i++) fakeSong(id: i, name: '原歌曲$i')],
          0,
          source: SongActionSource.personalFm,
        );
        await _settle(tester);
        playerBarActions.value!.onOpenQueue();
        await _settle(tester, frames: 30);
        final sheet = find.byType(PlayQueueSheet);
        Finder row(String title) =>
            find.descendant(of: sheet, matching: find.text(title));
        if (clear) {
          await tester.tap(find.byTooltip('清空队列'));
        } else {
          await tester.drag(row('原歌曲3'), const Offset(-500, 0));
        }
        await _settle(tester, frames: 50);
        final button = clear
            ? find.widgetWithText(TextButton, '清空')
            : find.text('撤销');
        expect(button.hitTestable(), findsOneWidget);
        if (!clear) expect(row('原歌曲3'), findsNothing);

        if (replace) {
          await deliver('openLocalAudio', {
            'path': '/synthetic/new.mp3',
            'title': '新文件',
          });
        } else {
          await deliver('skipNext');
        }
        if (!beforeFrame) await _settle(tester, frames: 30);
        final plays = [1, replace ? -1 : 2];
        expect(ch.plays, plays);
        expect(stops, 0);
        if (!replace || beforeFrame) {
          await tester.tap(button);
          await _settle(tester, frames: 30);
        }
        expect(button, findsNothing);
        expect(sheet, findsOneWidget);
        expect(ch.plays, plays, reason: '清空和撤销都不能触发额外起播');
        expect(stops, clear && !replace ? 1 : 0);
        if (clear && !replace) {
          expect(find.textContaining('播放队列是空的'), findsOneWidget);
          return;
        }
        final bar = playerBarData.value!;
        expect(bar.fmActive, !replace);
        expect(bar.queueLength, replace ? 1 : 3);
        expect(bar.current!.id, BigInt.from(plays.last));
        expect(bar.player.trackId, bar.current!.id);
        expect(bar.player.playing, isTrue);
        expect(row('原歌曲3'), replace ? findsNothing : findsOneWidget);
        expect(row(replace ? '新文件' : '原歌曲2'), findsOneWidget);
      });
    }
  }

  testWidgets('混合队列保持歌词页展开: 云端 → 本地 → 云端，歌词跟随实际起播', (tester) async {
    final ch = makeChannel();
    await _pumpHome(tester, ch.handler);
    addTearDown(() => _teardownHome(tester));
    await deliver('openLocalAudio', {
      'path': '/synthetic/test.mp3',
      'title': '本地',
    });
    await _settle(tester);
    expect(ch.plays, [-1]);
    await searchSongs(tester, 'short');
    await tester.longPress(find.text('short-0'));
    await _settle(tester, frames: 30);
    await tester.tap(find.text('下一首播放'));
    await _settle(tester, frames: 30);
    await deliver('skipNext');
    await _settle(tester);
    expect(ch.plays, [-1, 1]);
    playerBarActions.value!.onToggleLyrics();
    await _settle(tester, frames: 30);
    final timed = find.byType(TimedLyricView);
    expect(find.byTooltip('收起歌词'), findsOneWidget);
    expect(tester.widget<TimedLyricView>(timed).lines.single.text, '云端歌词-1');
    await tester.longPress(find.text('云端歌词-1'));
    await _settle(tester);
    expect(find.byTooltip('分享所选歌词'), findsOneWidget);
    final calls = api.lyricCalls.toList();
    expect(calls, isNotEmpty);
    expect(calls, everyElement(BigInt.one));

    await deliver('skipPrevious');
    await _settle(tester, frames: 40);
    expect(ch.plays, [-1, 1, -1]);
    expect(playerBarData.value!.current!.id, BigInt.from(-1));
    expect(find.byTooltip('收起歌词'), findsOneWidget);
    expect(timed, findsNothing);
    expect(find.byTooltip('分享所选歌词'), findsNothing);
    expect(find.text('暂无歌词'), findsOneWidget);
    await deliver('skipNext');
    await _settle(tester);
    expect(ch.plays, [-1, 1, -1, 1]);
    expect(tester.widget<TimedLyricView>(timed).lines.single.text, '云端歌词-1');
    expect(api.lyricCalls, calls, reason: '本地不查云端，切回云端命中缓存');
  });

  testWidgets('搜索切歌取链期间暂停并退出: 重启仍从已确认的 77 续播，不把 45s 交给 1', (tester) async {
    final ch = makeChannel();
    await _pumpHome(tester, (call) async {
      final result = await ch.handler(call);
      if (call.method == 'pause') {
        return {...(result as Map), 'positionMs': 45000};
      }
      if (call.method == 'play') {
        return {...(result as Map), 'positionMs': 12000};
      }
      return result;
    });
    addTearDown(() => _teardownHome(tester));
    await PlaybackBridge.instance.playSongs([
      fakeSong(id: 77, durationMs: 200000),
    ], 0);
    await _settle(tester);
    final gate = api.notificationUrlGate = Completer<void>();
    await searchSongs(tester, 'short');
    await tester.tap(find.text('short-0'));
    await _settle(tester);
    expect(api.notificationUrlRequested, isTrue);
    await tester.tap(find.byTooltip('暂停').last);
    await _settle(tester);
    expect(ch.plays, [77]);
    expect(playerBarData.value!.player.playing, isFalse);
    expect(playerBarData.value!.player.trackId, BigInt.from(77));
    await _teardownHome(tester);
    gate.complete();
    await _settle(tester);
    expect(ch.plays, [77], reason: '已退出首页，旧取链不得再起播');

    // 等真实文件 IO 完成再重启，不能只走虚拟时钟。
    SavedPlayback? disk;
    for (var i = 0; i < 50 && disk == null; i++) {
      disk = await tester.runAsync<SavedPlayback?>(() async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        return PlaybackStateStore(dir).load();
      });
      await tester.pump();
    }
    expect(disk?.current.id, BigInt.from(77));
    final restart = makeChannel();
    final positions = <int?>[];
    playerBarData.value = null;
    await _pumpHome(tester, (call) async {
      if (call.method == 'play') {
        positions.add((call.arguments as Map)['positionMs'] as int?);
      }
      return restart.handler(call);
    });
    for (var i = 0; i < 50 && playerBarData.value?.current == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await _settle(tester);
    }
    final saved = await tester.runAsync(PlaybackStateStore(dir).load);
    expect(saved!.current.id, BigInt.from(77));
    expect(saved.positionMs, 12000);
    expect(playerBarData.value!.current!.id, saved.current.id);
    expect(playerBarData.value!.player.positionMs.toInt(), saved.positionMs);
    expect(restart.plays, isEmpty);
    await tester.tap(find.byTooltip('播放').last);
    await _settle(tester);
    expect(restart.plays, [77]);
    expect(positions, [saved.positionMs]);
  });

  Future<List<int>> startFm(
    WidgetTester tester, {
    bool vip = true,
    List<Map>? states,
  }) async {
    final ch = makeChannel();
    await _pumpHome(tester, (call) async {
      if (call.method == 'setActionState') states?.add(call.arguments as Map);
      return ch.handler(call);
    });
    addTearDown(() => _teardownHome(tester));
    settings.skipVipSongs = true;
    api.fmSongs = [
      fakeSong(id: 71, name: 'FM71'),
      if (vip) fakeSong(id: 72, name: 'FM72', vip: true),
    ];
    await tester.tap(find.text('私人FM'));
    await _settle(tester, frames: 25);
    expect(ch.plays, [71]);
    expect(playerBarData.value!.fmActive, isTrue);
    expect(playerBarData.value!.queueLength, vip ? 2 : 1);
    return ch.plays;
  }

  for (final result in ['空批', '达到上限', '续播成功']) {
    testWidgets('私人 FM 跳过 VIP $result: 队列高亮、播放条、通知和红心写入与实际播放一致', (
      tester,
    ) async {
      final states = <Map>[];
      final plays = await startFm(tester, states: states);
      final success = result == '续播成功';
      final capped = result == '达到上限';
      api.fmSongs = [if (success) fakeSong(id: 73, name: 'FM73')];
      if (capped) {
        for (var i = 73; i <= 111; i++) {
          api.fmQueue.add(
            Completer<List<rust.SongDto>>()
              ..complete([fakeSong(id: i, vip: true)]),
          );
        }
      }
      final before = api.fmCalls;
      final hint = settings.queueSwipeHintDismissed;
      settings.queueSwipeHintDismissed = true;
      addTearDown(() => settings.queueSwipeHintDismissed = hint);
      if (success) {
        // 保持面板展开，从系统通道续播，验证高亮实时更新。
        playerBarActions.value!.onOpenQueue();
        await _settle(tester, frames: 30);
        await deliver('skipNext');
      } else {
        await tester.tap(find.byTooltip('下一首').last);
        await _settle(tester, frames: 40);
        playerBarActions.value!.onOpenQueue();
      }
      await _settle(tester, frames: 40);
      expect(api.fmCalls - before, capped ? 32 : (success ? 2 : 1));
      expect(plays, [71, if (success) 73]);
      final id = plays.last;
      final track = BigInt.from(id);
      final data = playerBarData.value!;
      expect(data.current!.id, track);
      expect(data.player.trackId, track);
      expect(data.queueIndex, success ? 3 : 1);
      expect(data.queueLength, success ? 3 : 2);
      final tile = find.descendant(
        of: find.byType(PlayQueueSheet),
        matching: find.widgetWithText(ListTile, 'FM$id'),
      );
      expect(tester.widget<ListTile>(tile).selected, isTrue);
      expect(states.last['trackId'], id);
      await tester.binding.handlePopRoute();
      await _settle(tester, frames: 30);
      await notifyLike(likeTarget(id));
      await _settle(tester);
      expect(api.likeWrites, [(BigInt.one, track, true)]);
      expect(states.last['liked'], isTrue);
      await tester.tap(find.byTooltip('取消喜欢').last);
      await _settle(tester);
      expect(api.likeWrites, [
        (BigInt.one, track, true),
        (BigInt.one, track, false),
      ]);
      expect(states.last['trackId'], id);
      expect(states.last['liked'], isFalse);
      expect(
        playerBarData.value!.current!.id,
        playerBarData.value!.player.trackId,
      );
      if (capped) {
        // 达到上限的坏批次不能困住下一次手动重试。
        api.fmQueue.clear();
        api.fmSongs = [fakeSong(id: 120)];
        await tester.tap(find.byTooltip('下一首').last);
        await _settle(tester);
        expect(plays, [71, 120]);
      }
    });
  }

  for (final action in ['暂停', '切号', '换歌', '自然结束补批后暂停', '切号同步中']) {
    testWidgets('私人 FM 补批在途$action: 不抢播、不追加、不再拉第二批', (tester) async {
      final ended = action == '自然结束补批后暂停';
      final plays = await startFm(tester, vip: !ended);
      final gate = Completer<List<rust.SongDto>>();
      api.fmQueue.add(gate);
      final before = api.fmCalls;
      if (ended) {
        await deliver('trackEnded');
      } else {
        await tester.tap(find.byTooltip('下一首').last);
      }
      await _settle(tester, frames: 25);
      expect(api.fmCalls, before + 1);
      expect(api.fmQueue, isEmpty);
      expect(playerBarData.value!.current!.id, BigInt.from(71));
      Completer<void>? sync;
      if (action == '切号同步中') {
        sync = api.notificationSync = Completer<void>();
        await tester.tap(
          find.descendant(of: navChromeFinder, matching: find.text('设置')),
        );
        await _settle(tester, frames: 30);
        await tester.tap(find.text('账号与同步'));
        await _settle(tester, frames: 30);
        await tester.tap(find.text('账号2').last);
        await _settle(tester, frames: 30);
        expect(api.uid, BigInt.two);
        expect(api.likedReads, [BigInt.one], reason: '已切号，尚未完成新账号同步');
      } else if (action == '换歌') {
        await PlaybackBridge.instance.playSongs([fakeSong(id: 88)], 0);
      } else if (action == '切号') {
        await switchToB(tester);
      } else {
        await tester.tap(find.byTooltip('暂停').last);
      }
      await _settle(tester);
      api.fmSongs = [fakeSong(id: 74)];
      gate.complete([fakeSong(id: 73)]);
      await _settle(tester, frames: 40);
      expect(plays, [71, if (action == '换歌') 88]);
      expect(api.fmCalls, before + 1);
      final data = playerBarData.value!;
      expect(data.current!.id, BigInt.from(plays.last));
      expect(data.player.trackId, data.current!.id);
      expect(data.queueLength, ended || action == '换歌' ? 1 : 2);
      if (action.endsWith('暂停')) expect(data.player.playing, isFalse);
      sync?.complete();
      await _settle(tester);
    });
  }
}
