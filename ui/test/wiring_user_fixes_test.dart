// 接线回归 W1(A1 + B1, 2026-12-15):
//
// A1: 从用户/艺人主页、关注列表打开详情点赞后，卡片赞数与详情同步。
// B1: 用户主页打开歌单详情要走 PlaybackBridge 宿主(首页绑定的
//     AccountActions.openPlaylist), 由宿主带上当前队列来源 currentPlaylistId ——
//     否则歌单详情页的「定位正在播放」在用户主页入口永远不出现。
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/artist_page.dart';
import 'package:minincm/src/auth.dart';
import 'package:minincm/src/cover_row.dart' show CoverRow;
import 'package:minincm/src/detail_pane.dart';
import 'package:minincm/src/feed_view.dart';
import 'package:minincm/src/home/account_actions.dart';
import 'package:minincm/src/now_playing.dart' show nowPlayingSongId;
import 'package:minincm/src/playback_bridge.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart' show RustLib, RustLibApi;
import 'package:minincm/src/song_actions.dart' show SongActionSource;
import 'package:minincm/src/song_tile.dart' show SongRow;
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

rust.FeedEventDto _event({
  int likedCount = 17,
  int id = 1234,
  String? text,
  int comments = 3,
}) => rust.FeedEventDto(
  id: BigInt.from(id),
  threadId: 'A_EV_$id',
  userId: _profileUid,
  kind: 'text',
  userName: '小红',
  avatarUrl: null,
  text: text ?? '一条用于 W1 回归的动态正文',
  song: null,
  coverUrl: null,
  images: const <String>[],
  videoUrl: null,
  title: '',
  timeMs: BigInt.from(1700000000000),
  liked: false,
  likedCount: BigInt.from(likedCount),
  shareCount: BigInt.zero,
  commentCount: BigInt.from(comments),
);

/// Rust 侧最小替身: 动态详情(点赞/评论首屏) + 歌单详情(详情/曲目分页)。
class _FakeApi implements RustLibApi {
  final List<Map<String, Object>> likeCalls = <Map<String, Object>>[];
  Completer<bool>? likeGate;
  final commentWrites = <(String, BigInt, String)>[];
  Completer<bool>? commentGate;

  @override
  Future<bool> crateApiSocialReplyComment({
    required String threadId,
    required BigInt commentId,
    required String content,
  }) async {
    commentWrites.add((threadId, commentId, content));
    return commentGate?.future ?? true;
  }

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
    return likeGate?.future ?? true;
  }

  @override
  Future<rust.CommentPage> crateApiSocialEventComments({
    required String threadId,
    required int limit,
    required int offset,
  }) async => rust.CommentPage(
    threadId: threadId,
    comments: const <rust.Comment>[],
    total: BigInt.from(3),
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

  final playlistSongRequests = <BigInt>[];

  @override
  Future<rust.PlaylistSongPageDto> crateApiLibraryPlaylistSongsPage({
    required BigInt playlistId,
    required int offset,
    required int limit,
    required bool descending,
  }) async {
    playlistSongRequests.add(playlistId);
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
Future<AccountActions> _pumpUserPageWithHost(
  WidgetTester tester, {
  required BigInt? queuePlaylistId,
  required List<rust.Playlist> playlists,
}) async {
  tester.view.physicalSize = const Size(420, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final previous = nowPlayingSongId.value;
  addTearDown(() => nowPlayingSongId.value = previous);
  nowPlayingSongId.value = BigInt.from(501);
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
    currentTrackIdOf: () => nowPlayingSongId.value,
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
    }) async => fail('浏览歌单不应起播'),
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
  return actions;
}

List<BigInt> _highlighted(WidgetTester tester) => [
  for (final row in tester.widgetList<SongRow>(
    find.ancestor(
      of: find.byIcon(Icons.volume_up),
      matching: find.byType(SongRow),
    ),
  ))
    row.song.id,
];

void main() {
  final api = _FakeApi();
  setUpAll(() => RustLib.initMock(api: api));

  setUp(() {
    api.likeCalls.clear();
    api.likeGate = null;
    api.commentWrites.clear();
    api.commentGate = null;
    api.playlistSongRequests.clear();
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

  testWidgets('艺人主页动态: 详情点赞返回更新计数, 重进可取消且只写同一条', (tester) async {
    final requests = <BigInt>[];
    await tester.pumpWidget(
      MaterialApp(
        home: ArtistDetailPage(
          artistId: BigInt.from(92),
          loadArtist: (id) async => rust.ArtistDetailDto(
            id: id,
            userId: _profileUid,
            name: '小红',
            alias: const [],
            briefDesc: '',
            albumCount: BigInt.zero,
            musicCount: BigInt.zero,
            fansCount: BigInt.zero,
            followed: false,
            eventCount: BigInt.one,
            songs: const [],
            albums: const [],
          ),
          loadSimilar: (_) async => const [],
          loadSongsPage: (_, _) async =>
              const rust.ArtistSongPageDto(songs: [], hasMore: false),
          loadMvsPage: (_, _) async =>
              const rust.ArtistMvPageDto(mvs: [], hasMore: false),
          loadDynamics: (uid) async {
            requests.add(uid);
            return List.unmodifiable([_event(text: '艺人正文')]);
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('动态').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('17 赞'), findsOneWidget);
    for (final target in [true, false]) {
      await tester.tap(find.text('艺人正文'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byIcon(target ? Icons.favorite_border : Icons.favorite),
      );
      await tester.pumpAndSettle();
      expect(api.likeCalls.last, {'threadId': 'A_EV_1234', 'liked': target});
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.textContaining(target ? '18 赞' : '17 赞'), findsOneWidget);
    }
    expect(api.likeCalls, hasLength(2));
    expect(requests, [_profileUid]);
  });

  testWidgets('用户动态: 只刷出新帖时保留历史点赞, 再刷到原帖接受服务端新计数', (tester) async {
    var loads = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: UserPage(
          userId: _profileUid,
          loadProfile: (_) async => _profile(),
          loadPlaylists: (_) async => const [],
          loadEvents: (_) async => switch (++loads) {
            1 => [_event(text: '旧帖')],
            2 => [_event(id: 888, text: '新帖', likedCount: 1)],
            _ => [_event(text: '旧帖', likedCount: 24)],
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('旧帖'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.favorite_border));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.textContaining('赞 18'), findsOneWidget);
    for (final count in [18, 24]) {
      await tester.fling(
        find.byType(ListView).first,
        const Offset(0, 400),
        1200,
      );
      await tester.pumpAndSettle();
      expect(find.text('新帖'), findsOneWidget);
      expect(find.text('旧帖'), findsOneWidget);
      expect(find.textContaining('赞 $count'), findsOneWidget);
    }
    expect(api.likeCalls, hasLength(1));
  });

  Future<void> pumpFeed(
    WidgetTester tester, {
    Future<List<rust.FeedEventDto>> Function()? load,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FeedView(
            loggedIn: true,
            onLogin: () {},
            onOpenUrl: (_) async {},
            loadFeed: load ?? () async => [_event(text: '关注流正文')],
            loadArtistEvents:
                ({required uid, required lastTime, required limit}) async =>
                    rust.FeedPageDto(
                      events: [_event(text: '艺人流正文')],
                      lastTime: 0,
                      more: false,
                    ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('发表评论还在途：刷新已带回新计数，完成后不要叠加两次', (tester) async {
    final sent = api.commentGate = Completer<bool>();
    var reads = 0;
    await pumpFeed(
      tester,
      load: () async => [_event(text: '关注流正文', comments: ++reads == 1 ? 3 : 4)],
    );
    await tester.tap(find.text('关注流正文'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.mode_comment_outlined));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '新评论');
    await tester.pump();
    await tester.tap(find.text('发送'));
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.fling(find.byType(ListView).last, const Offset(0, 400), 1200);
    await tester.pumpAndSettle();
    expect(reads, 2);
    sent.complete(true);
    await tester.pumpAndSettle();
    expect(api.commentWrites, hasLength(1));
    expect(find.text('4'), findsOneWidget);
    expect(find.text('5'), findsNothing);
  });

  for (final leaveDetail in [false, true]) {
    testWidgets('动态评论提交时${leaveDetail ? "已返回列表" : "停留详情"}：仅成功后回写一次，点赞失败不撤销评论', (
      tester,
    ) async {
      final sent = api.commentGate = Completer<bool>();
      final liked = api.likeGate = Completer<bool>();
      await pumpFeed(tester);
      await tester.tap(find.text('关注流正文'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.favorite_border));
      await tester.pump();
      await tester.tap(find.byIcon(Icons.mode_comment_outlined));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '我来评论');
      await tester.pump();
      await tester.tap(find.text('发送'));
      await tester.pump();
      expect(api.commentWrites, [('A_EV_1234', BigInt.zero, '我来评论')]);
      if (leaveDetail) {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.text('3'), findsOneWidget);
      }
      sent.complete(true);
      await tester.pumpAndSettle();
      liked.complete(false);
      await tester.pumpAndSettle();
      if (!leaveDetail) {
        expect(find.text('4'), findsNWidgets(2), reason: '详情动作栏和评论区');
        await tester.pageBack();
        await tester.pumpAndSettle();
      }
      expect(find.text('17'), findsOneWidget);
      expect(find.text('4'), findsOneWidget);
      expect(find.text('3'), findsNothing);
      expect(api.commentWrites, hasLength(1));
    });
  }

  testWidgets('关注列表的点赞还在途: 详情不能重复写, 失败两处一起回滚', (tester) async {
    final gate = api.likeGate = Completer<bool>();
    await pumpFeed(tester);
    await tester.tap(find.byIcon(Icons.favorite_border));
    await tester.pump();
    await tester.tap(find.text('关注流正文'));
    await tester.pumpAndSettle();
    expect(find.text('18'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.favorite));
    await tester.pump();
    expect(api.likeCalls, hasLength(1));
    gate.completeError(StateError('拒绝'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.favorite_border), findsOneWidget);
    expect(find.text('17'), findsOneWidget);
    expect(find.textContaining('点赞失败'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('17'), findsOneWidget);
  });

  testWidgets('艺人流详情点赞后立即返回: 只改赞数, 不拿艺人流整条覆盖关注流', (tester) async {
    final gate = api.likeGate = Completer<bool>();
    await pumpFeed(tester);
    await tester.tap(find.text('小红').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('艺人流正文'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.favorite_border));
    await tester.pump();
    await tester.pageBack();
    await tester.pumpAndSettle();
    gate.complete(true);
    await tester.pumpAndSettle();
    expect(find.text('18'), findsOneWidget);
    await tester.tap(find.text('全部'));
    await tester.pumpAndSettle();
    expect(find.text('关注流正文'), findsOneWidget);
    expect(find.text('艺人流正文'), findsNothing);
    expect(find.text('18'), findsOneWidget);
    expect(find.byIcon(Icons.favorite), findsOneWidget);
    expect(api.likeCalls, hasLength(1));
  });

  for (final duringWrite in [true, false]) {
    testWidgets('刷新回包晚于详情打开: ${duringWrite ? "不能盖掉刚完成的写" : "详情跟随最新赞数"}', (
      tester,
    ) async {
      final refresh = Completer<List<rust.FeedEventDto>>();
      var loads = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FeedView(
              loggedIn: true,
              onLogin: () {},
              onOpenUrl: (_) async {},
              loadFeed: () async =>
                  ++loads == 1 ? [_event(text: '旧正文')] : refresh.future,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final gate = api.likeGate = Completer<bool>();
      if (duringWrite) {
        await tester.tap(find.byIcon(Icons.favorite_border));
        await tester.pump();
      }
      await tester.fling(
        find.byType(ListView).last,
        const Offset(0, 400),
        1200,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(loads, 2);
      await tester.tap(find.text('旧正文'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      gate.complete(true);
      await tester.pump();
      refresh.complete([_event(text: '新正文', likedCount: 24)]);
      await tester.pumpAndSettle();
      expect(find.text(duringWrite ? '18' : '24'), findsOneWidget);
      expect(api.likeCalls, hasLength(duringWrite ? 1 : 0));
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('新正文'), findsOneWidget);
      expect(find.text(duringWrite ? '18' : '24'), findsOneWidget);
    });
  }

  for (final rows in [1, 2]) {
    testWidgets('用户主页 $rows 排歌单：横滑到末张能进详情，返回保留位置和原队列', (tester) async {
      final settings = AppSettings.instance;
      final previous = settings.coverRows;
      addTearDown(() => settings.coverRows = previous);
      settings.coverRows = rows;
      final actions = await _pumpUserPageWithHost(
        tester,
        queuePlaylistId: BigInt.from(7),
        playlists: [
          fakePlaylist(id: 99, name: '单列的喜欢', special: true),
          for (var i = 1; i <= 49; i++) fakePlaylist(id: i, name: '公开歌单$i'),
        ],
      );
      expect(find.text('49 个'), findsOneWidget);
      expect(find.text('单列的喜欢'), findsNothing);
      expect(find.text('公开歌单1').hitTestable(), findsOneWidget);
      final strips = find.descendant(
        of: find.byType(CoverRow),
        matching: find.byType(ListView),
      );
      expect(strips, findsNWidgets(rows));
      // 滑到底：单排的全部 49 张，或双排的下排末尾。
      await tester.drag(strips.last, const Offset(-7000, 0));
      await tester.pumpAndSettle();
      final last = find.text('公开歌单49').hitTestable();
      expect(last, findsOneWidget);
      await tester.tap(last);
      await tester.pumpAndSettle();
      expect(api.playlistSongRequests, [BigInt.from(49)]);
      expect(find.text('第二首').hitTestable(), findsOneWidget);
      expect(find.byTooltip('定位正在播放'), findsNothing);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(last, findsOneWidget);
      expect(actions.queuePlaylistId, BigInt.from(7));
      expect(nowPlayingSongId.value, BigInt.from(501));
    });
  }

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

  testWidgets('用户主页 → 歌单保持打开：切歌只亮新行，同曲换队列收回定位，清空不复活旧行', (tester) async {
    final actions = await _pumpUserPageWithHost(
      tester,
      queuePlaylistId: BigInt.from(7),
      playlists: [fakePlaylist(id: 7, name: '队列歌单')],
    );
    await tester.tap(find.text('队列歌单'));
    await tester.pumpAndSettle();
    expect(_highlighted(tester), [BigInt.from(501)]);
    nowPlayingSongId.value = BigInt.from(502);
    await tester.pump();
    expect(_highlighted(tester), [BigInt.from(502)]);
    expect(find.byTooltip('定位正在播放'), findsOneWidget);

    actions.applyPlaybackStarted(null, SongActionSource.search);
    await tester.pump();
    expect(find.byTooltip('定位正在播放'), findsNothing);
    expect(_highlighted(tester), [BigInt.from(502)]);
    actions.applyPlaybackStarted(BigInt.from(7), SongActionSource.playlist);
    await tester.pump();
    expect(find.byTooltip('定位正在播放'), findsOneWidget);
    nowPlayingSongId.value = null;
    await tester.pump();
    expect(_highlighted(tester), isEmpty);
    expect(find.byTooltip('定位正在播放'), findsNothing);
  });

  testWidgets('从别的队列点播歌单第二首，立即获得定位；随后切回第一首只亮一行', (tester) async {
    final actions = await _pumpUserPageWithHost(
      tester,
      queuePlaylistId: BigInt.from(8),
      playlists: [fakePlaylist(id: 7, name: '队列歌单')],
    );
    final starts = <(BigInt?, BigInt)>[];
    PlaybackBridge.instance.debugOverride(
      playSongs:
          (
            songs,
            index, {
            playlistId,
            source = SongActionSource.other,
            loadMore,
          }) async {
            final track = songs[index].id;
            starts.add((playlistId, track));
            nowPlayingSongId.value = track;
            actions.applyPlaybackStarted(playlistId, source);
          },
    );
    await tester.tap(find.text('队列歌单'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('定位正在播放'), findsNothing);
    await tester.tap(find.byType(SongRow).last);
    await tester.pump();
    expect(starts, [(BigInt.from(7), BigInt.from(502))]);
    expect(find.byTooltip('定位正在播放'), findsOneWidget);
    expect(_highlighted(tester), [BigInt.from(502)]);
    nowPlayingSongId.value = BigInt.from(501);
    await tester.pump();
    expect(_highlighted(tester), [BigInt.from(501)]);
    expect(starts, hasLength(1));
  });

  testWidgets('跨歌单搜索只追加第二首，不切歌、不高亮追加项、不冒出定位', (tester) async {
    final settings = AppSettings.instance;
    final previous = settings.librarySearchPlayAction;
    addTearDown(() => settings.librarySearchPlayAction = previous);
    settings.librarySearchPlayAction = LibrarySearchPlayAction.appendCurrent;
    await _pumpUserPageWithHost(
      tester,
      queuePlaylistId: BigInt.from(8),
      playlists: [fakePlaylist(id: 7, name: '队列歌单')],
    );
    final appended = <BigInt>[];
    PlaybackBridge.instance.debugOverride(
      appendNext: (song) async => appended.add(song.id),
      playSongs:
          (
            _,
            _, {
            playlistId,
            source = SongActionSource.other,
            loadMore,
          }) async {
            fail('只追加不换队列');
          },
    );
    await tester.tap(find.text('队列歌单'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '第二首');
    await tester.pumpAndSettle();
    await tester.tap(find.byType(SongRow));
    await tester.pump();
    expect(appended, [BigInt.from(502)]);
    expect(_highlighted(tester), isEmpty);
    expect(find.byTooltip('定位正在播放'), findsNothing);
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    expect(_highlighted(tester), [BigInt.from(501)]);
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
