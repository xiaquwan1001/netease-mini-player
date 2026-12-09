// S1 歌单详情页「正序 ⇄ 倒序」(audit/a-order.md §7 的 A2/A3/A5/A6)。
//
// 口径(P1b 之后): 排序仍是视图层状态(PLAN §2), 但倒序**不再本地翻转已加载列表** ——
// 切序 = 清空 + 从第 0 页按新 `descending` 重取(PLAN §2.1-1), 起播灌队列的 list 与
// index 同源; "定位正在播放" 跟着同一份 `_display` 走。
//
// 数据面与 test/playlist_detail_test.dart 同一套 fake Rust 注入范式(20 首, 奇偶分艺人),
// 额外的唯一起播入口是 `PlaybackBridge.debugOverride`。
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/detail/playlist_detail_page.dart';
import 'package:minincm/src/layout.dart' show ContentWidthLimit;
import 'package:minincm/src/playback_bridge.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart' show RustLib, RustLibApi;
import 'package:minincm/src/song_actions.dart' show SongActionSource;
import 'package:minincm/src/song_tile.dart' show SongRow;

import 'support/fakes.dart';

final BigInt _playlistId = BigInt.from(24381616);

/// 20 首: id 501..520, 名字「华语热歌N」, 奇偶分两个艺人(筛选用例靠它)
const int _songCount = 20;

String _songName(int i) => '华语热歌$i';

List<rust.SongDto> _songs() => <rust.SongDto>[
  for (var i = 1; i <= _songCount; i++)
    fakeSong(id: 500 + i, name: _songName(i), artist: i.isOdd ? '周杰伦' : '林俊杰'),
];

class _FakeRustApi implements RustLibApi {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('歌单倒序测试未覆盖 ${invocation.memberName}');

  @override
  Future<BigInt> crateApiSocialMyUid() async => BigInt.from(1822714196);

  @override
  Future<rust.PlaylistDetail> crateApiDetailPlaylistDetail({
    required BigInt playlistId,
  }) async => rust.PlaylistDetail(
    id: _playlistId,
    name: '华语流行精选',
    coverUrl: null,
    description: '每日更新的华语流行精选。',
    creatorName: '云音乐编辑部',
    creatorId: BigInt.from(999999999),
    trackCount: BigInt.from(_songCount),
    playCount: BigInt.from(128000),
    subscribed: true,
    subscribedCount: BigInt.from(52000),
    shareCount: BigInt.from(340),
    commentCount: BigInt.from(88),
    tags: const <String>['华语', '流行'],
  );

  /// 分页通道(P1b): `descending` 由服务端解释, offset/limit 都是展示序下标。
  @override
  Future<rust.PlaylistSongPageDto> crateApiLibraryPlaylistSongsPage({
    required BigInt playlistId,
    required int offset,
    required int limit,
    required bool descending,
  }) async {
    final ordered = descending ? _songs().reversed.toList() : _songs();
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
    resourceId: _playlistId,
    commentCount: BigInt.zero,
    commentCountDesc: '0',
    shareCount: BigInt.zero,
    likedCount: BigInt.zero,
    liked: false,
    musicianSaidCount: BigInt.zero,
    commentUpgraded: false,
  );
}

/// 起播记录: 队列内容 + 起始下标
class _Played {
  List<rust.SongDto>? songs;
  int? index;
  BigInt? playlistId;
}

late _Played _played;

class _RouteHost extends StatefulWidget {
  const _RouteHost();

  @override
  State<_RouteHost> createState() => _RouteHostState();
}

class _RouteHostState extends State<_RouteHost> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        showPlaylistDetail(
          context,
          playlistId: _playlistId,
          name: '华语流行精选',
          loggedIn: true,
          // 队列正是本歌单 + 正在播第 1 首 ⇒ 「定位正在播放」可用, 切排序给 toast
          currentTrackId: BigInt.from(501),
          currentPlaylistId: _playlistId,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => const Scaffold(body: SizedBox.shrink());
}

Future<void> _pumpPage(WidgetTester tester) async {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) =>
          ContentWidthLimit(child: child ?? const SizedBox.shrink()),
      home: const _RouteHost(),
    ),
  );
  // 路由转场 300ms + 详情/曲目两次假 future 落位
  for (var i = 0; i < 24; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// 屏幕上已构建的曲目行, 顺序 = sliver 下标顺序
List<String> _rowNames(WidgetTester tester) => [
  for (final row in tester.widgetList<SongRow>(find.byType(SongRow)))
    row.song.name,
];

Future<void> _toggleOrder(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('order-toggle')));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() => RustLib.initMock(api: _FakeRustApi()));

  setUp(() {
    _played = _Played();
    PlaybackBridge.instance.debugOverride(
      playSongs:
          (
            List<rust.SongDto> songs,
            int index, {
            BigInt? playlistId,
            SongActionSource source = SongActionSource.other,
            LoadMoreSongs? loadMore,
          }) async {
            _played
              ..songs = songs
              ..index = index
              ..playlistId = playlistId;
          },
    );
  });

  tearDown(PlaybackBridge.instance.resetDebugOverride);

  testWidgets('A2: 切倒序后首行 = 原末行, 再切回来恢复', (tester) async {
    await _pumpPage(tester);
    expect(_rowNames(tester).first, _songName(1));
    expect(
      find.byTooltip('倒序排列'),
      findsOneWidget,
      reason: 'asc 时 tooltip 指向下一档',
    );

    await _toggleOrder(tester);

    expect(_rowNames(tester).first, _songName(_songCount));
    expect(
      find.byTooltip('正序排列'),
      findsOneWidget,
      reason: 'desc 时 tooltip 指向下一档',
    );

    await _toggleOrder(tester);
    expect(_rowNames(tester).first, _songName(1));
  });

  testWidgets('A2: 播放中切排序只提示一次「下次起播生效」', (tester) async {
    await _pumpPage(tester);
    expect(find.text('顺序已切换，下次起播生效'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('order-toggle')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('顺序已切换，下次起播生效'), findsOneWidget);
  });

  testWidgets('A3: 倒序后点首行, 起播收到倒序 list 且 index == 0', (tester) async {
    await _pumpPage(tester);
    await _toggleOrder(tester);

    await tester.tap(find.byType(SongRow).first);
    await tester.pump();

    final songs = _played.songs;
    expect(songs, isNotNull);
    final queue = songs!;
    expect(queue.length, _songCount, reason: '灌进队列的是整份展示列表');
    expect(
      queue.first.id,
      BigInt.from(500 + _songCount),
      reason: '队列第一首 = 原末行',
    );
    expect(
      [for (final s in queue) s.id],
      [for (var i = _songCount; i >= 1; i--) BigInt.from(500 + i)],
      reason: '队列顺序 = 展示顺序(整份倒过来)',
    );
    expect(_played.index, 0, reason: 'index 与 list 同源: 点的是第 0 行');
    expect(_played.playlistId, _playlistId, reason: '队列来源标记要跟着传');
  });

  testWidgets('A5: 筛选 + 倒序叠加, 先过滤再倒序', (tester) async {
    await _pumpPage(tester);

    await tester.enterText(find.byType(TextField), '周杰伦');
    await tester.pumpAndSettle();
    // 正序下奇数行(1/3/5…)属周杰伦
    expect(_rowNames(tester).take(3).toList(), [
      _songName(1),
      _songName(3),
      _songName(5),
    ]);

    await _toggleOrder(tester);

    final names = _rowNames(tester);
    expect(names.take(3).toList(), [
      _songName(19),
      _songName(17),
      _songName(15),
    ]);
    expect(names.any((n) => n.endsWith('2')), isFalse, reason: '林俊杰的歌不许混进来');
  });

  testWidgets('A6: 倒序后「定位正在播放」滚到 base + (n-1-i) × 行高', (tester) async {
    await _pumpPage(tester);

    // 记录列表起点(头部卡片 + 筛选条的高度): offset=0 时首行顶 − 视口顶
    final viewTop = tester.getRect(find.byType(CustomScrollView)).top;
    final base = tester.getRect(find.byType(SongRow).first).top - viewTop;
    final extent = tester
        .widget<SliverFixedExtentList>(find.byType(SliverFixedExtentList))
        .itemExtent;
    final scroll = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;

    await _toggleOrder(tester);
    // P1b: 评论区是懒挂载的(滚到底附近才挂), 所以"上限"要在点定位**之前**量 ——
    // 定位到底会顺手把评论区挂上, 之后的 maxScrollExtent 已经变大。
    final capBefore = scroll.position.maxScrollExtent;
    await tester.tap(find.byTooltip('定位正在播放'));
    await tester.pumpAndSettle();

    // 正在播放的是第 1 首(i=0), 倒序后落在展示下标 19
    final expected = (base + (_songCount - 1) * extent).clamp(0.0, capBefore);
    expect(scroll.offset, closeTo(expected, 1.0));
  });
}
