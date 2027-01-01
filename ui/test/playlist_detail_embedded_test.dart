// 歌单详情的**内嵌形态**(embedded)回归: 主从分栏右栏专用。
//
// 口径(见 lib/src/detail/playlist_detail_page.dart 的 build):
//   · 右栏只有 420 宽 ⇒ 没有 AppBar、没有返回箭头(否则是"返回箭头退整页"的错语义),
//     双列判据让位(按窗口 1280 会切出 300+12+528 ⇒ 竖溢), 永远单列;
//   · 内容/滚动/四态/动作一个不少: AppBar 的 2 个动作(评论/更多▾)挪到顶部一行,
//     播放全部/随机/收藏/移出曲目在主行动区(与整页形态完全一致);
//   · push 出来的整页形态(窄/中档, 以及"从压上来的页里点详情")**零变化**。
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/detail/playlist_detail_page.dart';
import 'package:minincm/src/detail_pane.dart';
import 'package:minincm/src/layout.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart' show RustLib, RustLibApi;
import 'package:minincm/src/song_actions.dart' show AppActions, SongActionHost;

import 'support/fakes.dart';

const Key _infoColumn = Key('playlist-detail-info-column');
const Key _songsColumn = Key('playlist-detail-songs-column');

class _FakeRustApi implements RustLibApi {
  bool owned = false;
  final deletes = <BigInt>[];
  late Completer<bool> deletion;
  final subscriptions = <(BigInt, bool)>[];
  Completer<bool>? pendingSubscription;

  @override
  Future<bool> crateApiDetailSetPlaylistSubscribed({
    required BigInt playlistId,
    required bool subscribed,
  }) async {
    subscriptions.add((playlistId, subscribed));
    return pendingSubscription?.future ?? true;
  }

  @override
  Future<bool> crateApiLibraryDeletePlaylist({required BigInt playlistId}) {
    deletes.add(playlistId);
    return deletion.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('内嵌形态测试未覆盖 ${invocation.memberName}');

  @override
  Future<BigInt> crateApiSocialMyUid() async => BigInt.from(1822714196);

  @override
  Future<rust.PlaylistDetail> crateApiDetailPlaylistDetail({
    required BigInt playlistId,
  }) async => rust.PlaylistDetail(
    id: BigInt.from(24381616),
    name: '华语流行精选',
    coverUrl: null,
    description: '每日更新的华语流行精选。',
    creatorName: '云音乐编辑部',
    creatorId: BigInt.from(owned ? 1822714196 : 999999999),
    trackCount: BigInt.from(12),
    playCount: BigInt.from(128000),
    subscribed: true,
    subscribedCount: BigInt.from(52000),
    shareCount: BigInt.from(340),
    commentCount: BigInt.from(88),
    tags: const <String>['华语', '流行'],
  );

  /// 歌单曲目分页(P1b): 12 首一页装得下, hasMore = false
  @override
  Future<rust.PlaylistSongPageDto> crateApiLibraryPlaylistSongsPage({
    required BigInt playlistId,
    required int offset,
    required int limit,
    required bool descending,
  }) async {
    final ordered = <rust.SongDto>[
      for (var i = 1; i <= 12; i++)
        fakeSong(id: 500 + i, name: '华语热歌$i', artist: i.isOdd ? '周杰伦' : '林俊杰'),
    ];
    if (descending) ordered.setAll(0, ordered.reversed.toList());
    final end = (offset + limit).clamp(0, ordered.length);
    return rust.PlaylistSongPageDto(
      songs: offset >= ordered.length
          ? const <rust.SongDto>[]
          : ordered.sublist(offset, end),
      offset: offset,
      total: ordered.length,
      hasMore: end < ordered.length,
      missing: 0,
    );
  }

  @override
  Future<rust.CommentPage> crateApiDetailComments({
    required String kind,
    required BigInt resourceId,
    required int limit,
    required int offset,
  }) async => rust.CommentPage(
    threadId: 'A_PL_0_24381616',
    comments: <rust.Comment>[],
    total: BigInt.zero,
    hasMore: false,
  );

  @override
  Future<rust.CommentStats> crateApiDetailCommentStats({
    required String threadId,
  }) async => rust.CommentStats(
    threadId: threadId,
    resourceId: BigInt.from(24381616),
    commentCount: BigInt.zero,
    commentCountDesc: '0',
    shareCount: BigInt.zero,
    likedCount: BigInt.zero,
    liked: false,
    musicianSaidCount: BigInt.zero,
    commentUpgraded: false,
  );
}

/// 首帧后按**真实入口**打开歌单详情: [registerHost] = 是否有右栏宿主(HomePage 那层)。
class _Host extends StatefulWidget {
  const _Host({required this.registerHost});

  final bool registerHost;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  @override
  void initState() {
    super.initState();
    if (widget.registerHost) attachDetailPaneHost();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        showPlaylistDetail(
          context,
          playlistId: BigInt.from(24381616),
          name: '华语流行精选',
          loggedIn: true,
          currentTrackId: BigInt.from(501),
          currentPlaylistId: BigInt.from(24381616),
        ),
      );
    });
  }

  @override
  void dispose() {
    if (widget.registerHost) detachDetailPaneHost();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: widget.registerHost
        ? DetailPaneSplit(master: (context, _) => const SizedBox.expand())
        // 没有右栏宿主: 详情会 push 成一整页, 这里只需一个空壳
        : const SizedBox.shrink(),
  );
}

Future<void> _pump(
  WidgetTester tester, {
  required Size size,
  required bool registerHost,
  ValueNotifier<int>? session,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) {
        final content = ContentWidthLimit(child: child!);
        if (session == null) return content;
        // 与 app_shell 一样在 Navigator 上方换宿主，旧宿主的会话随即失效。
        return ValueListenableBuilder<int>(
          valueListenable: session,
          builder: (_, epoch, child) => AppActions(
            host: SongActionHost(
              loggedIn: true,
              isCurrentSession: () => epoch == session.value,
              isLiked: (_) => false,
              toggleLike: (_) async {},
              playNext: (_) async {},
              addToPlaylist: (_) async {},
              share: (_) async {},
              comments: (_) async {},
              openArtist: (_) async {},
              openAlbum: (_) async {},
              download: (_) async {},
            ),
            child: child!,
          ),
          child: content,
        );
      },
      home: _Host(registerHost: registerHost),
    ),
  );
  // 帧后 push/填槽 + 详情/曲目两次假 future 落位
  for (var i = 0; i < 24; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  final api = _FakeRustApi();
  setUpAll(() => RustLib.initMock(api: api));

  setUp(() {
    detailPaneSlot.value = null;
    api.owned = false;
    api.deletes.clear();
    api.subscriptions.clear();
    api.pendingSubscription = null;
  });

  final id = BigInt.from(24381616);
  for (final switched in [false, true]) {
    testWidgets('写入契约: 右栏取消收藏歌单后只能为原账号撤销，切号=$switched', (tester) async {
      final session = ValueNotifier(1);
      addTearDown(session.dispose);
      await _pump(
        tester,
        size: const Size(1280, 720),
        registerHost: true,
        session: session,
      );
      await tester.tap(find.text('取消收藏'));
      await tester.pumpAndSettle();
      expect(api.subscriptions, [(id, false)]);
      expect(find.text('已取消收藏歌单'), findsOneWidget);
      if (switched) session.value++;
      await tester.pump();
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(api.subscriptions, [(id, false), if (!switched) (id, true)]);
      expect(find.text('已收藏歌单'), switched ? findsNothing : findsOneWidget);
      expect(find.text('取消收藏'), findsOneWidget);
      expect(find.byType(DetailPaneSurface), findsOneWidget);
    });
  }

  for (final applied in [false, true]) {
    testWidgets('写入契约: 切号时在途的取消收藏歌单不能留下乐观态或提示，确认=$applied', (tester) async {
      final session = ValueNotifier(1);
      addTearDown(session.dispose);
      api.pendingSubscription = Completer<bool>();
      await _pump(
        tester,
        size: const Size(1280, 720),
        registerHost: true,
        session: session,
      );
      await tester.tap(find.text('取消收藏'));
      await tester.pump();
      expect(find.text('收藏歌单'), findsOneWidget);
      await tester.tap(find.text('收藏歌单'));
      expect(api.subscriptions, [(id, false)], reason: '在途按钮不能反向重复提交');
      session.value++;
      await tester.pump();
      api.pendingSubscription!.complete(applied);
      await tester.pumpAndSettle();
      expect(api.subscriptions, [(id, false)]);
      expect(find.byType(SnackBar), findsNothing);
      expect(find.text('取消收藏'), findsOneWidget);
    });
  }

  Future<void> startDelete(
    WidgetTester tester, {
    required bool embedded,
  }) async {
    api.owned = true;
    api.deletion = Completer<bool>();
    await _pump(tester, size: const Size(1280, 720), registerHost: embedded);
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除歌单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(api.deletes, [BigInt.from(24381616)]);
  }

  testWidgets('写入契约: 删除内嵌歌单只关闭右栏，保留根页面', (tester) async {
    await startDelete(tester, embedded: true);
    api.deletion.complete(true);
    await tester.pumpAndSettle();
    expect(detailPaneOpen, isFalse);
    expect(find.byType(_Host), findsOneWidget);
    expect(find.byType(DetailPaneSurface), findsNothing);
  });

  testWidgets('写入契约: 歌单删除 false 不退出、不报成功', (tester) async {
    await startDelete(tester, embedded: false);
    api.deletion.complete(false);
    await tester.pumpAndSettle();
    expect(find.text('华语热歌1'), findsOneWidget);
    expect(find.text('歌单已删除'), findsNothing);
    expect(find.textContaining('操作未生效'), findsOneWidget);
  });

  testWidgets('写入契约: 删除回包只移除原详情，不弹掉后来打开的页面', (tester) async {
    await startDelete(tester, embedded: false);
    final nav = Navigator.of(tester.element(find.byTooltip('更多')));
    unawaited(
      nav.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('另一个页面')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    api.deletion.complete(true);
    await tester.pumpAndSettle();
    expect(find.text('另一个页面'), findsOneWidget);
    nav.pop();
    await tester.pumpAndSettle();
    expect(find.byType(_Host), findsOneWidget);
    expect(nav.canPop(), isFalse);
  });

  testWidgets('1280x720 右栏形态: 无 AppBar / 无返回箭头, 内容与滚动照旧', (tester) async {
    await _pump(tester, size: const Size(1280, 720), registerHost: true);

    expect(detailPaneSlot.value, isNotNull, reason: '宽档 + 宿主 ⇒ 应该填右栏');
    expect(find.byType(DetailPaneSurface), findsOneWidget);
    expect(find.byType(AppBar), findsNothing, reason: '右栏没有 AppBar');
    expect(
      find.byType(BackButton),
      findsNothing,
      reason: '右栏不能出现"返回箭头退整页"的错语义',
    );
    // 内容照旧: 头部卡片(创建者) + 曲目行 + 筛选条
    expect(find.text('创建者: 云音乐编辑部'), findsOneWidget);
    expect(find.text('华语热歌1'), findsOneWidget);
    expect(find.text('筛选本页曲目'), findsOneWidget);
    // 动作一个不少: 顶部一行 = 评论 + 更多▾(整页形态的 AppBar 内容)
    expect(find.byTooltip('查看评论(88)'), findsOneWidget);
    expect(find.byTooltip('更多'), findsOneWidget);
    // 主行动区(头部卡片下沿): 播放全部 / 随机 / 收藏(假数据已收藏 ⇒ 取消收藏)
    expect(find.text('播放全部'), findsOneWidget);
    expect(find.text('随机播放'), findsOneWidget);
    expect(find.text('取消收藏'), findsOneWidget);
    // 滚动容器仍只有曲目那一个 CustomScrollView; 双列分支让位(右栏 420 宽)
    expect(find.byType(CustomScrollView), findsOneWidget);
    expect(find.byKey(_infoColumn), findsNothing, reason: '内嵌形态永远单列');
    expect(tester.takeException(), isNull);
  });

  testWidgets('1280x720 右栏形态: 右栏只有 kDetailPaneWidth 宽, 不溢出', (tester) async {
    await _pump(tester, size: const Size(1280, 720), registerHost: true);
    final pane = tester.getRect(find.byType(DetailPaneSurface));
    expect(pane.width, kDetailPaneWidth);
    // 曲目滚动区落在右栏之内(左右都不越界)
    final scroll = tester.getRect(find.byType(CustomScrollView));
    expect(scroll.left, greaterThanOrEqualTo(pane.left));
    expect(scroll.right, lessThanOrEqualTo(pane.right + 0.01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('1280x720 无宿主 ⇒ 仍 push 整页形态(AppBar + 双列, 零变化)', (tester) async {
    await _pump(tester, size: const Size(1280, 720), registerHost: false);

    expect(detailPaneSlot.value, isNull);
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byType(BackButton), findsOneWidget);
    // push 形态沿用既有双列(左 300 / 右 528): 这才是 S1 锁住的几何
    expect(find.byKey(_infoColumn), findsOneWidget);
    expect(find.byKey(_songsColumn), findsOneWidget);
    expect(tester.getRect(find.byKey(_infoColumn)).width, kTwoColumnListWidth);
  });
}
