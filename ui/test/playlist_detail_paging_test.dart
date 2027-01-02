// P1b 歌单详情分页(懒加载 / 换序重取 / total 漂移 / 移出乐观回滚 / 队列续页)。
//
// 口径见 .pi/plans/order-lazy-ia-20261209/BRIEF-P1b.md:
//   · 首屏只取第 0 页(100), 头部先出、曲目骨架 → 分段填充;
//   · 触底按**请求 limit** 前进 offset; 回包 total 漂移 ⇒ 整表 reset 一次;
//   · 切正/倒序 = 清空 + 从第 0 页按新 `descending` 重取;
//   · 移出曲目乐观(先删 + total--), 失败回滚并 toast;
//   · 从分页列表起播时注册续页闭包(队列播到队尾补一页)。
//
// 数据面与 test/playlist_detail_test.dart 同一套 fake Rust 注入范式。
import 'dart:async';

import 'package:flutter_rust_bridge/flutter_rust_bridge.dart' show Uint64List;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/detail/playlist_detail_page.dart';
import 'package:minincm/src/layout.dart' show ContentWidthLimit;
import 'package:minincm/src/now_playing.dart' show nowPlayingSongId;
import 'package:minincm/src/playback_bridge.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart' show RustLib, RustLibApi;
import 'package:minincm/src/song_actions.dart' show SongActionSource;
import 'package:minincm/src/song_tile.dart' show SongRow;

import 'support/fakes.dart';

final BigInt _playlistId = BigInt.from(24381616);

/// 每页 100 条(与页面 `_pageSize` 同口径); 250 首 = 3 页(100/100/50)
const int _pageSize = 100;
const int _totalSongs = 250;

String _songName(int i) => '华语热歌$i';

/// 记录页面发出的分页请求, 用例据此断言 offset 前进量与 descending。
class _Pages {
  final List<({int offset, int limit, bool descending})> calls = [];

  /// 第 0 页的 future 闸门(用例可以让它永不完成)
  Completer<void>? firstPageGate;

  /// 第 1 页的 future 闸门
  Completer<void>? secondPageGate;

  /// 强制回包的 total(模拟 total 漂移); null = 用真实总数
  int? totalOverride;
  final batches = <int>[];
  Completer<void>? batchGate;

  /// 第 2 页只回这么多条(模拟上游丢条目 / missing > 0)
  int? secondPageTake;

  /// 让 removeFromPlaylist 抛错(乐观回滚用例)
  Object? removeError;

  /// 让 removeFromPlaylist 返回 false
  bool removeReturnsFalse = false;

  void reset() {
    calls.clear();
    firstPageGate = null;
    secondPageGate = null;
    totalOverride = null;
    secondPageTake = null;
    removeError = null;
    removeReturnsFalse = false;
  }
}

late _Pages _pages;

class _FakeRustApi implements RustLibApi {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('歌单分页测试未覆盖 ${invocation.memberName}');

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
    // 创建者 = 当前 uid ⇒ 出「管理」菜单(移出曲目用例要点它)
    creatorId: BigInt.from(1822714196),
    trackCount: BigInt.from(_totalSongs),
    playCount: BigInt.from(128000),
    subscribed: true,
    subscribedCount: BigInt.from(52000),
    shareCount: BigInt.from(340),
    commentCount: BigInt.from(88),
    tags: const <String>['华语', '流行'],
  );

  @override
  Future<rust.PlaylistSongPageDto> crateApiLibraryPlaylistSongsPage({
    required BigInt playlistId,
    required int offset,
    required int limit,
    required bool descending,
  }) async {
    _pages.calls.add((offset: offset, limit: limit, descending: descending));
    if (offset == 0) await _pages.firstPageGate?.future;
    if (offset == _pageSize) await _pages.secondPageGate?.future;
    final total = _pages.totalOverride ?? _totalSongs;
    final ordered = <rust.SongDto>[
      for (var i = 1; i <= total; i++)
        fakeSong(id: 500 + i, name: _songName(i)),
    ];
    if (descending) ordered.setAll(0, ordered.reversed.toList());
    final end = (offset + limit).clamp(0, ordered.length);
    var slice = offset >= ordered.length
        ? const <rust.SongDto>[]
        : ordered.sublist(offset, end);
    final take = offset == _pageSize ? _pages.secondPageTake : null;
    if (take != null) slice = slice.take(take).toList();
    return rust.PlaylistSongPageDto(
      songs: slice,
      offset: offset,
      total: total,
      // hasMore 只看 trackIds 的边界(与 missing 无关): 上游丢条目也可能还有下一页
      hasMore: end < ordered.length,
      missing: take == null ? 0 : (end - offset) - take,
    );
  }

  @override
  Future<rust.PlaylistSearchSource> crateApiLibraryPlaylistSearchSource({
    required BigInt playlistId,
    required bool special,
  }) async => rust.PlaylistSearchSource(
    ids: Uint64List.fromList([
      for (var i = 1; i <= (_pages.totalOverride ?? _totalSongs); i++) 500 + i,
    ]),
    songs: const [],
  );

  @override
  Future<List<rust.SongDto>> crateApiLibraryPlaylistSearchBatch({
    required Uint64List ids,
  }) async {
    _pages.batches.add(ids.length);
    await _pages.batchGate?.future;
    return [
      for (final id in ids.reversed)
        fakeSong(id: id.toInt(), name: _songName(id.toInt() - 500)),
    ];
  }

  @override
  Future<bool> crateApiLibraryRemoveFromPlaylist({
    required BigInt playlistId,
    required BigInt trackId,
  }) async {
    final error = _pages.removeError;
    if (error != null) throw error;
    return !_pages.removeReturnsFalse;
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

/// 起播记录(含续页闭包)
class _Played {
  List<rust.SongDto>? songs;
  int? index;
  BigInt? playlistId;
  LoadMoreSongs? loadMore;
}

late _Played _played;

class _RouteHost extends StatefulWidget {
  const _RouteHost({this.currentTrackId});

  /// 父层传入的"正在播放"曲目(定位用例)
  final BigInt? currentTrackId;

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
          currentTrackId: widget.currentTrackId,
          currentPlaylistId: widget.currentTrackId == null ? null : _playlistId,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => const Scaffold(body: SizedBox.shrink());
}

Future<void> _pumpPage(WidgetTester tester, {BigInt? currentTrackId}) async {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) =>
          ContentWidthLimit(child: child ?? const SizedBox.shrink()),
      home: _RouteHost(currentTrackId: currentTrackId),
    ),
  );
  // 路由转场 300ms + 详情/第一页两次假 future 落位
  for (var i = 0; i < 24; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// 已构建到树上的行(定高列表按视口懒构建, 只能看到一部分)
List<String> _builtRowNames(WidgetTester tester) => [
  for (final row in tester.widgetList<SongRow>(find.byType(SongRow)))
    row.song.name,
];

ScrollController _scrollOf(WidgetTester tester) =>
    tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;

/// 滚到底(触发触底预取)。用 jumpTo 而不是 drag: 一次拖拽的惯性会连续触发多次
/// "到底"通知, 请求次数就不可断言了; 也不用 pumpAndSettle —— 用例里可能有一个
/// **永不完成**的翻页, 尾部的 loading spinner 会让 settle 永远等下去。
Future<void> _scrollToBottom(WidgetTester tester) async {
  final scroll = _scrollOf(tester);
  scroll.jumpTo(scroll.position.maxScrollExtent);
  await _pumpFrames(tester);
}

Future<void> _scrollToTop(WidgetTester tester) async {
  _scrollOf(tester).jumpTo(0);
  await _pumpFrames(tester);
}

Future<void> _pumpFrames(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUpAll(() => RustLib.initMock(api: _FakeRustApi()));

  setUp(() {
    _pages = _Pages();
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
              ..playlistId = playlistId
              ..loadMore = loadMore;
          },
    );
  });

  tearDown(PlaybackBridge.instance.resetDebugOverride);

  testWidgets('首屏: 只请求第 0 页(100), 第 2 页永不完成也能渲染与起播', (tester) async {
    _pages.secondPageGate = Completer<void>();
    await _pumpPage(tester);

    expect(_pages.calls.length, 1, reason: '首屏只取第一页');
    expect(_pages.calls.single.offset, 0);
    expect(_pages.calls.single.limit, _pageSize);
    expect(_builtRowNames(tester).first, _songName(1));

    // 触底: 触发第 2 页(永不完成) —— 已加载的 100 行照样在, 点行照样起播
    await _scrollToBottom(tester);
    expect(_pages.calls.length, 2, reason: '触底预取第 2 页');
    expect(_pages.calls.last.offset, _pageSize);
    expect(_builtRowNames(tester), isNotEmpty);

    // 回到顶部再点行(点行 = 起播整份已加载列表)
    await _scrollToTop(tester);
    await tester.tap(find.byType(SongRow).first);
    await tester.pump();
    expect(_played.songs, isNotNull, reason: '第 2 页没回来也能起播');
    expect(_played.songs!.length, _pageSize, reason: '队列 = 已加载的那一页');
    expect(_played.loadMore, isNotNull, reason: '分页队列要注册续页闭包');
  });

  testWidgets('点行后提前滚动两页，队列仍逐页续播，不跳过第 101 首或重复请求', (tester) async {
    await _pumpPage(tester);
    await tester.tap(find.byType(SongRow).first);
    await tester.pump();
    expect(_played.playlistId, _playlistId);
    expect(_played.songs!.last.id, BigInt.from(600));
    final next = _played.loadMore!;
    await _scrollToBottom(tester);
    await _scrollToBottom(tester);
    expect(_pages.calls.map((c) => c.offset), [0, 100, 200]);

    final second = await next();
    expect(second, hasLength(100));
    expect(second.first.id, BigInt.from(601));
    expect(second.last.id, BigInt.from(700));
    final third = await next();
    expect(third, hasLength(50));
    expect(third.first.id, BigInt.from(701));
    expect(await next(), isEmpty);
    expect(_pages.calls, hasLength(3));
  });

  testWidgets('播放全部后切倒序：旧队列不能取倒序页，新点播可正常接续', (tester) async {
    await _pumpPage(tester);
    await tester.tap(find.text('播放全部'));
    await tester.pump();
    final old = _played.loadMore!;
    await tester.tap(find.byKey(const ValueKey('order-toggle')));
    await tester.pumpAndSettle();
    expect(await old(), isEmpty);
    expect(_pages.calls.map((c) => c.offset), [0, 0]);

    await tester.tap(find.byType(SongRow).first);
    await tester.pump();
    expect(_played.songs!.last.id, BigInt.from(651));
    final more = await _played.loadMore!();
    expect(more.first.id, BigInt.from(650));
    expect(_pages.calls.last.descending, isTrue);
    expect(_pages.calls.map((c) => c.offset), [0, 0, 100]);
  });

  testWidgets('队尾和滚动同时要第二页：共用请求，换序时迟到的页作废', (tester) async {
    final gate = _pages.secondPageGate = Completer<void>();
    await _pumpPage(tester);
    await tester.tap(find.byType(SongRow).first);
    await tester.pump();
    await _scrollToBottom(tester);
    final pending = _played.loadMore!();
    await _scrollToTop(tester);
    await tester.tap(find.byKey(const ValueKey('order-toggle')));
    await _pumpFrames(tester);
    gate.complete();
    expect(await pending, isEmpty);
    await _pumpFrames(tester);
    expect(_builtRowNames(tester).first, _songName(_totalSongs));
    expect(_pages.calls.map((c) => c.offset), [0, 100, 0]);
  });

  testWidgets('1407 首自动搜到最后一首，不滚动翻页，按原序起播', (tester) async {
    _pages.totalOverride = 1407;
    await _pumpPage(tester);
    await tester.enterText(find.byType(TextField), _songName(1407));
    await tester.pump();
    expect(find.textContaining('没有匹配'), findsNothing);
    expect(_pages.batches, isEmpty);
    await _pumpFrames(tester);
    expect(_pages.calls.length, 1);
    expect(_pages.batches, [500, 500, 307]);
    expect(_builtRowNames(tester), [_songName(1407)]);
    await tester.tap(find.byType(SongRow).first);
    await tester.pump();
    expect(_played.songs!.length, 1407);
    expect(_played.index, 1406);
    await tester.enterText(find.byType(TextField), _songName(1406));
    await tester.pump();
    expect(_builtRowNames(tester), [_songName(1406)]);
    expect(_pages.batches.length, 3);
  });

  testWidgets('清空搜索停止派发，两批迟到不覆盖分页也不推进游标', (tester) async {
    _pages.totalOverride = 1407;
    _pages.batchGate = Completer<void>();
    await _pumpPage(tester);
    await tester.enterText(find.byType(TextField), _songName(1407));
    await _pumpFrames(tester);
    expect(_pages.batches, [500, 500]);
    await tester.enterText(find.byType(TextField), '');
    _pages.batchGate!.complete();
    await _pumpFrames(tester);
    expect(_pages.batches, [500, 500]);
    expect(_builtRowNames(tester).first, _songName(1));
    await _scrollToBottom(tester);
    expect(_pages.calls.last.offset, 100);
  });

  testWidgets('offset 前进量 = 请求 limit(即使回包条数更少)', (tester) async {
    // 第 2 页只回 60 条(上游丢了 40 首): offset 仍按**请求的 limit** 前进
    _pages.secondPageTake = 60;
    await _pumpPage(tester);
    await _scrollToBottom(tester);

    expect(
      [for (final c in _pages.calls) c.offset],
      <int>[0, _pageSize, _pageSize * 2],
      reason: '下一次请求 = 上次 offset + 请求 limit(100), 不是 + 回包条数(60)',
    );
    // 没凑满一屏且 hasMore ⇒ 自动补拉了一页, 所以列表共 100 + 60 + 50 首
    await _scrollToBottom(tester);
    expect(find.text('已加载全部 210 首'), findsOneWidget, reason: '到底文案');
    // hasMore 已 false: 再触底不再请求
    expect(_pages.calls.length, 3);
  });

  testWidgets('切倒序: 重新请求第 0 页且 descending = true, 列表重置不拼接', (tester) async {
    await _pumpPage(tester);
    await _scrollToBottom(tester);
    expect(_pages.calls.length, 2);

    // 排序键在头部的筛选条里: 滚回顶部才点得到
    await _scrollToTop(tester);
    await tester.tap(find.byKey(const ValueKey('order-toggle')));
    await tester.pumpAndSettle();

    final last = _pages.calls.last;
    expect(last.offset, 0, reason: '换序 = 从第 0 页重取');
    expect(last.descending, isTrue, reason: '倒序随请求下发, 不是本地翻转');
    // 列表被重置: 只剩倒序的第一页, 首行 = 原末首
    expect(_builtRowNames(tester).first, _songName(_totalSongs));
    expect(_pages.calls.length, 3, reason: '换序只发一次第 0 页请求');
  });

  testWidgets('定位正在播放: 当前曲不在已加载页时顺序补拉(不是 toast 了事)', (tester) async {
    // 第 150 首在第 2 页; 首屏只加载了第 1 页
    await _pumpPage(tester, currentTrackId: BigInt.from(500 + 150));
    expect(_pages.calls.length, 1);

    await tester.tap(find.byTooltip('定位正在播放'));
    await tester.pumpAndSettle();

    expect(
      [for (final c in _pages.calls) c.offset],
      <int>[0, _pageSize],
      reason: '按顺序补拉一页就找到了',
    );
    expect(find.text('正在播放的曲目不在当前列表里'), findsNothing);
    expect(
      _builtRowNames(tester).contains(_songName(150)),
      isTrue,
      reason: '滚到第 150 首附近',
    );
  });

  testWidgets('定位补页失败不循环重取，也不误报曲目缺失；再次点击可以重试', (tester) async {
    final gate = _pages.secondPageGate = Completer<void>();
    await _pumpPage(tester, currentTrackId: BigInt.from(650));
    await tester.tap(find.byTooltip('定位正在播放'));
    await tester.pump();
    gate.completeError(
      const rust.FfiError(
        kind: 'forbidden',
        retryable: false,
        detail: '暂时无法查看该页',
      ),
    );
    await tester.pumpAndSettle();
    expect(_pages.calls.map((c) => c.offset), [0, _pageSize]);
    expect(find.text('正在播放的曲目不在当前列表里'), findsNothing);
    expect(find.text('暂时无法查看该页'), findsOneWidget);
    expect(_scrollOf(tester).offset, 0);

    _pages.secondPageGate = null;
    await tester.tap(find.byTooltip('定位正在播放'));
    await tester.pumpAndSettle();
    expect(_pages.calls.map((c) => c.offset), [0, _pageSize, _pageSize]);
    expect(_builtRowNames(tester), contains(_songName(150)));
  });

  testWidgets('定位补页时切歌：迟到的页不再滚到旧曲，下一次定位按新曲滚动', (tester) async {
    final before = nowPlayingSongId.value;
    addTearDown(() => nowPlayingSongId.value = before);
    nowPlayingSongId.value = BigInt.from(650);
    final gate = _pages.secondPageGate = Completer<void>();
    await _pumpPage(tester, currentTrackId: nowPlayingSongId.value);
    await tester.tap(find.byTooltip('定位正在播放'));
    await tester.pump();
    expect(_pages.calls.map((c) => c.offset), [0, _pageSize]);
    nowPlayingSongId.value = BigInt.from(550);
    await tester.pump();
    gate.complete();
    await tester.pumpAndSettle();
    expect(_scrollOf(tester).offset, 0);
    expect(find.text('正在播放的曲目不在当前列表里'), findsNothing);
    await tester.tap(find.byTooltip('定位正在播放'));
    await tester.pumpAndSettle();
    expect(_builtRowNames(tester), contains(_songName(50)));
    expect(_pages.calls, hasLength(2));
  });

  testWidgets('total 漂移: 整表 reset 一次, 不出现重复 key/拼接', (tester) async {
    await _pumpPage(tester);
    // 上游在这期间少了一批(250 → 240): 第 2 页回包的 total 与本地记录不同
    _pages.totalOverride = 240;
    await _scrollToBottom(tester);

    // reset = 再取一次第 0 页(offset 0), 之后列表 = 240 首的第 0 页
    expect(_pages.calls.first.offset, 0);
    expect(
      _pages.calls.where((c) => c.offset == 0).length,
      2,
      reason: '漂移后从第 0 页重取一次',
    );
    final names = _builtRowNames(tester);
    expect(names.toSet().length, names.length, reason: '不许出现重复行');
    await _scrollToTop(tester);
    expect(_builtRowNames(tester).first, _songName(1), reason: '列表回到顶部');
  });

  testWidgets('移出曲目失败: 行恢复 + toast; 成功: 行数 -1 且重新取第 0 页', (tester) async {
    _pages.removeError = StateError('network down');
    await _pumpPage(tester);
    await _enterRemoveMode(tester);

    final before = _builtRowNames(tester);
    expect(before.first, _songName(1));

    await tester.tap(find.byType(SongRow).first);
    await tester.pump();
    // 确认弹层
    await tester.tap(find.text('移出'));
    await tester.pumpAndSettle();

    expect(find.text(_songName(1)), findsWidgets, reason: '失败的乐观删除要回滚');
    expect(find.textContaining('移出失败'), findsOneWidget, reason: '失败给 toast');

    // 成功路径: 让请求成功, 再移出一次
    _pages.removeError = null;
    final callsBefore = _pages.calls.length;
    await tester.tap(find.byType(SongRow).first);
    await tester.pump();
    await tester.tap(find.text('移出'));
    await tester.pumpAndSettle();

    expect(_pages.calls.length, greaterThan(callsBefore), reason: '成功后重取第 0 页');
    expect(_pages.calls.last.offset, 0);
    expect(find.textContaining('已移出'), findsOneWidget);
  });
}

/// 开「移出曲目」模式(自己的歌单才有这个显式入口: 审计 c-ia P3 起它在主行动区,
/// 不再藏在更多菜单的第二项)
Future<void> _enterRemoveMode(WidgetTester tester) async {
  await tester.tap(find.text('移出曲目'));
  await tester.pumpAndSettle();
}
