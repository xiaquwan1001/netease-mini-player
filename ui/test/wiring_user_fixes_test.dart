// 接线回归 W1(A1 + B1, 2026-12-15):
//
// A1: 用户主页/我的页的动态摘要卡打开详情点赞后, 回来的卡片赞数必须更新
//     (showFeedDetail 的 onLikeChanged 要接上, 与关注流 _FeedCard 同构)。
// B1: 用户主页打开歌单详情要走 PlaybackBridge 宿主(首页绑定的
//     AccountActions.openPlaylist), 由宿主带上当前队列来源 currentPlaylistId ——
//     否则歌单详情页的「定位正在播放」在用户主页入口永远不出现。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/auth.dart';
import 'package:minincm/src/detail_pane.dart';
import 'package:minincm/src/home/account_actions.dart';
import 'package:minincm/src/playback_bridge.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart' show RustLib, RustLibApi;
import 'package:minincm/src/song_actions.dart' show SongActionSource;
import 'package:minincm/src/user/user_page.dart' show UserPage;

import 'support/fakes.dart';

final BigInt _profileUid = BigInt.from(1822714196);

rust.ProfileDetail _profile() => rust.ProfileDetail(
  userId: _profileUid,
  nickname: '小红',
  avatarUrl: null,
  backgroundUrl: null,
  signature: '',
  vip: false,
  follows: BigInt.from(3),
  followeds: BigInt.from(2),
  level: BigInt.from(5),
);

rust.FeedEventDto _event({int likedCount = 17}) => rust.FeedEventDto(
  id: BigInt.from(1234),
  threadId: 'A_EV_1234',
  userId: _profileUid,
  kind: 'text',
  userName: '小红',
  avatarUrl: null,
  text: '一条用于 W1 回归的动态正文',
  song: null,
  coverUrl: null,
  images: const <String>[],
  videoUrl: null,
  title: '',
  timeMs: BigInt.from(1700000000000),
  liked: false,
  likedCount: BigInt.from(likedCount),
  shareCount: BigInt.zero,
  commentCount: BigInt.from(3),
);

/// Rust 侧最小替身: 动态详情(点赞/评论首屏) + 歌单详情(详情/曲目分页)。
class _FakeApi implements RustLibApi {
  final List<Map<String, Object>> likeCalls = <Map<String, Object>>[];

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('W1 测试未覆盖 ${invocation.memberName}');

  @override
  bool crateApiAccountLoggedIn() => false;

  @override
  Future<BigInt> crateApiSocialMyUid() async => BigInt.zero;

  @override
  Future<bool> crateApiSocialLikeEvent({
    required String threadId,
    required bool liked,
  }) async {
    likeCalls.add(<String, Object>{'threadId': threadId, 'liked': liked});
    return true;
  }

  @override
  Future<rust.CommentPage> crateApiSocialEventComments({
    required String threadId,
    required int limit,
    required int offset,
  }) async => rust.CommentPage(
    threadId: threadId,
    comments: const <rust.Comment>[],
    total: BigInt.zero,
    hasMore: false,
  );

  @override
  Future<rust.PlaylistDetail> crateApiDetailPlaylistDetail({
    required BigInt playlistId,
  }) async => rust.PlaylistDetail(
    id: playlistId,
    name: '队列歌单',
    coverUrl: null,
    description: '',
    creatorName: '小红',
    creatorId: _profileUid,
    trackCount: BigInt.from(2),
    playCount: BigInt.zero,
    subscribed: false,
    subscribedCount: BigInt.zero,
    shareCount: BigInt.zero,
    commentCount: BigInt.zero,
    tags: const <String>[],
  );

  @override
  Future<rust.PlaylistSongPageDto> crateApiLibraryPlaylistSongsPage({
    required BigInt playlistId,
    required int offset,
    required int limit,
    required bool descending,
  }) async {
    final all = <rust.SongDto>[
      fakeSong(id: 501, name: '正在播的那首'),
      fakeSong(id: 502, name: '第二首'),
    ];
    final end = (offset + limit).clamp(0, all.length);
    return rust.PlaylistSongPageDto(
      songs: offset >= all.length
          ? const <rust.SongDto>[]
          : all.sublist(offset, end),
      offset: offset,
      total: all.length,
      hasMore: end < all.length,
      missing: 0,
    );
  }
}

/// 搭一套「首页已绑定 PlaybackBridge 宿主」的测试环境, 打开用户主页歌单 tab,
/// 队列来源歌单 = [queuePlaylistId], 当前曲目 id = 501。
Future<void> _pumpUserPageWithHost(
  WidgetTester tester, {
  required BigInt? queuePlaylistId,
  required List<rust.Playlist> playlists,
}) async {
  tester.view.physicalSize = const Size(420, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  late BuildContext hostContext;
  final actions = AccountActions(
    contextOf: () => hostContext,
    isMounted: () => true,
    auth: Auth(),
    infoOf: () => rust.InitInfo(
      dataDir: '',
      deviceId: 'device',
      loggedIn: false,
      vip: false,
      providers: const <rust.ProviderInfo>[],
    ),
    setInfo: (_) {},
    dataDirOf: () async => null,
    toast: (_) {},
    toastError: (_) {},
    likedOf: () => const <BigInt>{},
    markLiked: (_, _) {},
    setLiked: (_) {},
    clearLiked: () {},
    rebuildActionsHost: () {},
    setSearchBusy: (_) {},
    currentTrackIdOf: () => BigInt.from(501),
    touchInteraction: (_, _) {},
  );
  addTearDown(actions.dispose);
  actions.applyPlaybackStarted(queuePlaylistId, SongActionSource.playlist);

  PlaybackBridge.instance.debugOverride(
    playSongs: (
      songs,
      index, {
      playlistId,
      source = SongActionSource.other,
      loadMore,
    }) async {},
    openPlaylist: actions.openPlaylist,
  );
  addTearDown(PlaybackBridge.instance.resetDebugOverride);

  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) {
          hostContext = context;
          return UserPage(
            userId: _profileUid,
            loadProfile: (_) async => _profile(),
            loadPlaylists: (_) async => playlists,
            loadEvents: (_) async => const <rust.FeedEventDto>[],
            loggedIn: false,
            initialTab: '歌单',
          );
        },
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  final api = _FakeApi();
  setUpAll(() => RustLib.initMock(api: api));

  setUp(() {
    api.likeCalls.clear();
    PlaybackBridge.instance.resetDebugOverride();
    detailPaneSlot.value = null;
  });

  testWidgets('A1: 用户动态卡进详情点赞, 返回后卡片赞数 +1', (tester) async {
    tester.view.physicalSize = const Size(420, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: UserPage(
          userId: _profileUid,
          loadProfile: (_) async => _profile(),
          loadPlaylists: (_) async => const <rust.Playlist>[],
          loadEvents: (_) async => <rust.FeedEventDto>[_event(likedCount: 17)],
          loggedIn: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('赞 17'), findsOneWidget);

    await tester.tap(find.text('一条用于 W1 回归的动态正文'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();

    // 详情页的点赞按钮(列表卡被路由盖住, 默认 skipOffstage 只命中详情页)
    expect(find.byIcon(Icons.favorite_border), findsOneWidget);
    await tester.tap(find.byIcon(Icons.favorite_border));
    await tester.pump();
    await tester.pump();

    expect(api.likeCalls, hasLength(1));
    expect(api.likeCalls.single['threadId'], 'A_EV_1234');
    expect(api.likeCalls.single['liked'], isTrue);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.textContaining('赞 18'), findsOneWidget);
    expect(find.textContaining('赞 17'), findsNothing);
  });

  testWidgets('B1: 用户主页打开当前队列歌单详情, 显示「定位正在播放」', (tester) async {
    await _pumpUserPageWithHost(
      tester,
      queuePlaylistId: BigInt.from(7),
      playlists: <rust.Playlist>[fakePlaylist(id: 7, name: '队列歌单')],
    );
    expect(find.text('队列歌单'), findsOneWidget);

    await tester.tap(find.text('队列歌单'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();

    // currentPlaylistId(=7) == 打开的 playlistId(7) 且当前曲目非空 → 定位入口出现
    expect(find.byTooltip('定位正在播放'), findsOneWidget);
  });

  testWidgets('B1 反例: 队列来自别的歌单时, 用户主页入口不显示定位', (tester) async {
    await _pumpUserPageWithHost(
      tester,
      queuePlaylistId: BigInt.from(8),
      playlists: <rust.Playlist>[fakePlaylist(id: 7, name: '队列歌单')],
    );

    await tester.tap(find.text('队列歌单'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();

    expect(find.byTooltip('定位正在播放'), findsNothing);
  });
}
