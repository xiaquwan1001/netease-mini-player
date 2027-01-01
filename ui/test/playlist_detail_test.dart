// 歌单详情页的动作布局(2026-11-22 常驻搜索 → 2026-12-09 审计 c-ia P1/P3 收敛)。
//
// 口径见 lib/src/detail/playlist_detail_page.dart 的 _buildActions / _buildActionRow:
//   · AppBar(内嵌形态是顶部动作行)**只留 2 个**: 评论 + 更多▾;
//   · 更多▾ = 搜索本页 / 编辑歌单信息(本人)/ 删除歌单(本人)/ 分享;
//   · 头部卡片下沿的主行动区 = 播放全部 / 随机播放 / 收藏(本人歌单再加移出曲目);
//   · 点「搜索本页」仍把筛选条滚进视野并让筛选框拿到焦点(与改前同行为)。
//
// 2026-11-22 第四批反馈(F2/F3/F4)在这里补的用例:
//   · AppBar 不再显示歌单名(名称只在头部卡片里);
//   · 评论入口 icon 把末尾的内联评论区滚进视野(单列/双列右栏各一例);
//   · 头部「创建者」可点进他人主页, uid 为 0(官方歌单)时不可点。
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/comment/comment_thread.dart' show CommentThread;
import 'package:minincm/src/comment_stats_bar.dart';
import 'package:minincm/src/detail/playlist_detail_page.dart';
import 'package:minincm/src/layout.dart' show ContentWidthLimit;
import 'package:minincm/src/playback_bridge.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart' show RustLib, RustLibApi;
import 'package:minincm/src/song_actions.dart' show SongActionSource;
import 'package:minincm/src/song_tile.dart' show SongRow;
import 'package:minincm/src/user/user_page.dart' show UserPage;

import 'support/fakes.dart';

/// 详情里的创建者 uid(0 模拟官方/系统歌单: 不可点)
BigInt _creatorId = BigInt.from(999999999);

/// 歌单详情页只有命令式入口且数据直连 FFI, 这里垫最小一套(详情/曲目/评论/用户页)。
class _FakeRustApi implements RustLibApi {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('歌单详情测试未覆盖 ${invocation.memberName}');

  @override
  Future<BigInt> crateApiSocialMyUid() async => BigInt.from(1822714196);

  @override
  Future<rust.PlaylistDetail> crateApiDetailPlaylistDetail({
    required BigInt playlistId,
  }) async => rust.PlaylistDetail(
    id: playlistId,
    name: playlistName,
    coverUrl: null,
    description: '每日更新的华语流行精选。',
    creatorName: '云音乐编辑部',
    creatorId: _creatorId,
    trackCount: BigInt.from(20),
    playCount: BigInt.from(128000),
    subscribed: true,
    subscribedCount: BigInt.from(52000),
    shareCount: BigInt.from(340),
    commentCount: BigInt.from(88),
    tags: const <String>['华语', '流行'],
  );

  /// 分页通道(P1b): 20 首一页装得下, hasMore = false
  @override
  Future<rust.PlaylistSongPageDto> crateApiLibraryPlaylistSongsPage({
    required BigInt playlistId,
    required int offset,
    required int limit,
    required bool descending,
  }) async {
    final ordered = <rust.SongDto>[
      for (var i = 1; i <= 20; i++)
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

  final edits = <(BigInt, String)>[];
  bool renameOk = true;
  String playlistName = '华语流行精选';

  @override
  Future<bool> crateApiLibraryRenamePlaylist({
    required BigInt playlistId,
    required String name,
  }) async {
    edits.add((playlistId, name));
    if (renameOk) playlistName = name;
    return renameOk;
  }

  @override
  Future<bool> crateApiLibraryUpdatePlaylistDesc({
    required BigInt playlistId,
    required String desc,
  }) async {
    edits.add((playlistId, desc));
    return false;
  }

  /// 收藏歌单(A11 起收藏在主行动区)
  List<bool> subCalls = <bool>[];
  bool subOffline = false;

  @override
  Future<bool> crateApiDetailSetPlaylistSubscribed({
    required BigInt playlistId,
    required bool subscribed,
  }) async {
    subCalls.add(subscribed);
    if (subOffline) throw Exception('[network] timeout');
    return true;
  }

  /// 移出曲目(管理态入口的断言用)
  List<BigInt> removedCalls = <BigInt>[];

  @override
  Future<bool> crateApiLibraryRemoveFromPlaylist({
    required BigInt playlistId,
    required BigInt trackId,
  }) async {
    removedCalls.add(trackId);
    return true;
  }

  final commentWrites = <(String, BigInt, String)>[];

  @override
  Future<bool> crateApiSocialReplyComment({
    required String threadId,
    required BigInt commentId,
    required String content,
  }) async {
    commentWrites.add((threadId, commentId, content));
    return true;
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
    total: BigInt.from(88),
    hasMore: false,
  );

  @override
  Future<rust.CommentStats> crateApiDetailCommentStats({
    required String threadId,
  }) async => rust.CommentStats(
    threadId: threadId,
    resourceId: BigInt.from(24381616),
    commentCount: BigInt.from(88),
    commentCountDesc: '88',
    shareCount: BigInt.zero,
    likedCount: BigInt.zero,
    liked: false,
    musicianSaidCount: BigInt.zero,
    commentUpgraded: false,
  );

  // ---- 点创建者后压上来的他人主页(UserPage)所需的最小数据面 ----

  @override
  Future<rust.ProfileDetail> crateApiAccountUserProfile({
    required BigInt userId,
  }) async => rust.ProfileDetail(
    userId: userId,
    nickname: '云音乐编辑部',
    signature: '',
    vip: false,
    follows: BigInt.zero,
    followeds: BigInt.zero,
    level: BigInt.zero,
  );

  @override
  Future<List<rust.Playlist>> crateApiAccountUserPlaylistsOf({
    required BigInt userId,
    required int limit,
  }) async => <rust.Playlist>[];

  @override
  Future<List<rust.FeedEventDto>> crateApiSocialUserEvents({
    required BigInt uid,
    required int limit,
    required int lastTime,
  }) async => <rust.FeedEventDto>[];
}

/// 首帧后 push 歌单详情(与真实入口一致: 页面画在 Navigator 里)。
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
          playlistId: BigInt.from(24381616),
          name: '华语流行精选',
          loggedIn: true,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => const Scaffold(body: SizedBox.shrink());
}

Future<void> _pumpPage(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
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

/// 筛选框当前是否拿到了焦点(焦点在 TextField 自己的 FocusNode 上)
bool _filterFocused(WidgetTester tester) {
  final field = tester.widget<TextField>(find.byType(TextField));
  return field.focusNode?.hasFocus ?? false;
}

/// 有界推进若干帧(头部 MarqueeText 在文字溢出时是常驻动画, 不能用 pumpAndSettle)
Future<void> _pumpFrames(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// 搜索按钮的 tooltip 现在在「更多▾」菜单里(不再常驻 AppBar)
Future<void> _openMore(WidgetTester tester) async {
  await tester.tap(find.byTooltip('更多'));
  await tester.pumpAndSettle();
}

void main() {
  final api = _FakeRustApi();
  setUpAll(() => RustLib.initMock(api: api));

  setUp(() {
    _creatorId = BigInt.from(999999999);
    api.subCalls = <bool>[];
    api.subOffline = false;
    api.removedCalls = <BigInt>[];
    api.commentWrites.clear();
    api.edits.clear();
    api.playlistName = '华语流行精选';
    api.renameOk = true;
    PlaybackBridge.instance.resetDebugOverride();
  });

  // 审计 c-ia P1: AppBar 从 5 个图标收敛到 2 个(评论 + 更多▾), 300dp 才不再顶到
  // 只剩 4dp; 收藏/搜索本页/分享 全部有等价入口(前者在主行动区, 后两者在更多里)。
  testWidgets('AppBar 只有 评论 + 更多 两个图标, 滚到曲目中段后仍在', (tester) async {
    await _pumpPage(tester, const Size(360, 800));

    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byType(IconButton),
      ),
      findsNWidgets(3),
      reason: 'AppBar 只有 返回键 + 评论 + 更多(改前是 返回键 + 5 个动作)',
    );
    expect(
      find.descendant(of: find.byType(AppBar), matching: find.byTooltip('更多')),
      findsOneWidget,
    );
    // 被收走的动作不在 AppBar 上留第二份入口
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byIcon(Icons.favorite_border),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byIcon(Icons.search),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byIcon(Icons.share_outlined),
      ),
      findsNothing,
    );

    // 往下滚过筛选条(曲目很长), 两个动作仍在 AppBar 里
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: find.byType(AppBar), matching: find.byTooltip('更多')),
      findsOneWidget,
    );
  });

  testWidgets('更多▾ 里有 搜索本页 / 分享(非本人歌单没有编辑与删除)', (tester) async {
    await _pumpPage(tester, const Size(360, 800));
    await _openMore(tester);

    expect(find.text('搜索本页'), findsOneWidget);
    expect(find.text('分享'), findsOneWidget);
    expect(find.text('编辑歌单信息'), findsNothing);
    expect(find.text('删除歌单'), findsNothing);
    expect(find.text('移出曲目'), findsNothing, reason: '移出曲目在主行动区, 不在菜单里');
  });

  testWidgets('单列: 更多▾ → 搜索本页 把筛选条滚回来并让筛选框获得焦点', (tester) async {
    await _pumpPage(tester, const Size(360, 800));

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
    await tester.pumpAndSettle();
    // 筛选条已经滚出视野(sliver 不再构建它) —— 这正是需要菜单入口的场景
    expect(find.byType(TextField), findsNothing);

    await _openMore(tester);
    await tester.tap(find.text('搜索本页'));
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsOneWidget);
    expect(_filterFocused(tester), isTrue);
    // 筛选框重新落在视口内(ensureVisible 的效果)
    final fieldRect = tester.getRect(find.byType(TextField));
    expect(fieldRect.top, greaterThanOrEqualTo(0));
    expect(fieldRect.bottom, lessThanOrEqualTo(800));
  });

  testWidgets('双列: 右栏筛选框同样由 更多▾ → 搜索本页 聚焦', (tester) async {
    await _pumpPage(tester, const Size(1280, 720));

    await tester.drag(
      find.byKey(const Key('playlist-detail-songs-column')),
      const Offset(0, -600),
    );
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing, reason: '右栏筛选条已滚出视野');

    await _openMore(tester);
    await tester.tap(find.text('搜索本页'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(_filterFocused(tester), isTrue);
  });

  testWidgets('AppBar 不再显示歌单名(名称只在头部卡片里)', (tester) async {
    await _pumpPage(tester, const Size(360, 800));

    expect(
      find.descendant(of: find.byType(AppBar), matching: find.text('华语流行精选')),
      findsNothing,
    );
    // 名称没丢: 头部卡片的标题还在
    expect(find.text('华语流行精选'), findsOneWidget);
  });

  // 头部信息行的播放量走 format.dart 的量级口径(128000 → 12w+),
  // 不再把 BigInt 原样铺出来「播放 128000 次」。
  testWidgets('头部信息行: 播放量按量级显示, 首数保持精确', (tester) async {
    await _pumpPage(tester, const Size(360, 800));

    expect(find.text('20 首 · 播放 12w+ 次'), findsOneWidget);
    expect(find.text('20 首 · 播放 128000 次'), findsNothing);
  });

  testWidgets('单列: 点评论入口把内联评论区滚进视野', (tester) async {
    await _pumpPage(tester, const Size(360, 800));

    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byTooltip('查看评论(88)'),
      ),
      findsOneWidget,
    );
    expect(find.byType(CommentThread), findsNothing, reason: '评论区在 20 首曲目之后');

    await tester.tap(find.byTooltip('查看评论(88)'));
    await tester.pumpAndSettle();

    // 评论区整块落进视口(假数据列表为空, 评论区到头了, 会被
    // maxScrollExtent 夹在视口底部 —— 真实数据下则是顶部对齐视口顶)
    final rect = tester.getRect(find.byType(CommentThread));
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.bottom, lessThanOrEqualTo(800));
  });

  testWidgets('内联评论发表成功: 统计尚未刷新时也同步右上角提示与统计条', (tester) async {
    await _pumpPage(tester, const Size(360, 800));
    await tester.tap(find.byTooltip('查看评论(88)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('写评论…'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '我的评论');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '发送'));
    await tester.pumpAndSettle();
    expect(api.commentWrites, [('A_PL_0_24381616', BigInt.zero, '我的评论')]);
    expect(find.byTooltip('查看评论(89)'), findsOneWidget);
    final bar = tester.widget<CommentStatsBar>(find.byType(CommentStatsBar));
    expect(bar.view.commentCount, 89);
    expect(find.byType(Badge), findsNothing);
  });

  testWidgets('双列: 点评论入口滚动的是右栏', (tester) async {
    await _pumpPage(tester, const Size(1280, 720));

    expect(find.byType(CommentThread), findsNothing);
    await tester.tap(find.byTooltip('查看评论(88)'));
    await tester.pumpAndSettle();

    final rect = tester.getRect(find.byType(CommentThread));
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.bottom, lessThanOrEqualTo(720));
  });

  testWidgets('头部「创建者」可点进他人主页', (tester) async {
    await _pumpPage(tester, const Size(360, 800));
    expect(find.byType(UserPage), findsNothing);

    await tester.tap(find.text('创建者: 云音乐编辑部'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(UserPage), findsOneWidget);
  });

  testWidgets('创建者 uid 为 0(官方歌单)时不可点', (tester) async {
    _creatorId = BigInt.zero;
    await _pumpPage(tester, const Size(360, 800));

    await tester.tap(find.text('创建者: 云音乐编辑部'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(UserPage), findsNothing);
  });

  // 2026-12-03 用户口径: 歌单/专辑的评论数**不再**用右上角红色数字徽标(红色角标
  // 只用于与用户直接相关的沟通信息); 计数改由 tooltip 承载, 信息不丢。
  // 量的是按钮右边界与右邻居左边界的关系(徽标是否越界这一族问题一并失效)。
  testWidgets('评论入口不挂计数徽标, 计数只在 tooltip, 不压右边的更多按钮', (tester) async {
    // 字号放大值必须自己清: view.reset() 不覆盖 platformDispatcher 的 textScale,
    // 漏清会让后续用例都跑在 1.625(头部标题溢出 ⇒ MarqueeText 常驻动画)。
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final scale in const [1.0, 1.3, 1.625]) {
      tester.view.platformDispatcher.textScaleFactorTestValue = scale;
      await _pumpPage(tester, const Size(360, 800));
      final tag = '评论入口 scale=$scale';

      expect(
        find.descendant(of: find.byType(AppBar), matching: find.byType(Badge)),
        findsNothing,
        reason: '$tag 不许再出现评论数角标',
      );
      expect(find.byTooltip('查看评论(88)'), findsOneWidget, reason: '$tag 计数不丢');
      expect(
        tester.getRect(find.byTooltip('查看评论(88)')).right,
        lessThanOrEqualTo(tester.getRect(find.byTooltip('更多')).left),
        reason: '$tag 评论按钮整块不压邻居',
      );

      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
  // ── 主行动区(审计 c-ia P1: 三个核心动作必须外露)────────────────────────────
  testWidgets('主行动区: 播放全部 / 随机播放 / 收藏 三键同一行且在第一屏', (tester) async {
    await _pumpPage(tester, const Size(360, 800));

    // 假数据的歌单已收藏(subscribed: true) ⇒ 收藏键文案是「取消收藏」
    for (final label in const ['播放全部', '随机播放', '取消收藏']) {
      expect(find.text(label), findsOneWidget, reason: '主行动区缺「$label」');
      expect(
        tester.getRect(find.text(label)).bottom,
        lessThanOrEqualTo(800),
        reason: '「$label」要在第一屏(不必滚动就能点)',
      );
    }

    // 2026-12-13 用户反馈「三个按钮占两行」: 紧凑尺寸后 360dp 下三键同一行,
    // 中心 y 必须相等(改前默认尺寸在这里换行 ⇒ 本断言红)。
    final centers = [
      for (final label in const ['播放全部', '随机播放', '取消收藏'])
        tester.getCenter(find.text(label)).dy,
    ];
    expect(centers.toSet().length, 1, reason: '三键同一行: $centers');
  });

  testWidgets('播放全部: 队列 = 当前展示列表, startAt = 0, 带续页闭包', (tester) async {
    List<rust.SongDto>? played;
    int? playedIndex;
    BigInt? playedPlaylistId;
    LoadMoreSongs? playedLoadMore;
    PlaybackBridge.instance.debugOverride(
      playSongs:
          (
            songs,
            index, {
            playlistId,
            source = SongActionSource.other,
            loadMore,
          }) async {
            played = songs;
            playedIndex = index;
            playedPlaylistId = playlistId;
            playedLoadMore = loadMore;
          },
    );
    await _pumpPage(tester, const Size(360, 800));

    await tester.tap(find.text('播放全部'));
    await tester.pump();

    expect(played?.length, 20);
    expect(playedIndex, 0);
    expect(playedPlaylistId, BigInt.from(24381616), reason: '队列来源标记 = 本歌单');
    expect(playedLoadMore, isNotNull, reason: '未筛选时续页闭包必须在(与点行同源)');
    expect(played!.first.name, '华语热歌1', reason: '从展示列表第一首开始');
  });

  testWidgets('播放全部: 倒序后从倒序的第一首开始(顺序来自 _display)', (tester) async {
    List<rust.SongDto>? played;
    PlaybackBridge.instance.debugOverride(
      playSongs: (
        songs,
        index, {
        playlistId,
        source = SongActionSource.other,
        loadMore,
      }) async => played = songs,
    );
    await _pumpPage(tester, const Size(360, 800));

    await tester.tap(find.byTooltip('倒序排列'));
    await _pumpFrames(tester);
    await tester.tap(find.text('播放全部'));
    await _pumpFrames(tester);

    expect(played?.first.name, '华语热歌20', reason: '倒序的第一首');
  });

  testWidgets('随机播放: 同一批曲目的排列(多重集相等), startAt = 0, 不注册续页', (tester) async {
    List<rust.SongDto>? played;
    int? playedIndex;
    LoadMoreSongs? playedLoadMore;
    PlaybackBridge.instance.debugOverride(
      playSongs:
          (
            songs,
            index, {
            playlistId,
            source = SongActionSource.other,
            loadMore,
          }) async {
            played = songs;
            playedIndex = index;
            playedLoadMore = loadMore;
          },
    );
    await _pumpPage(tester, const Size(360, 800));

    await tester.tap(find.text('随机播放'));
    await _pumpFrames(tester);

    expect(playedIndex, 0);
    expect(playedLoadMore, isNull, reason: '续页按原序追加, 与随机矛盾');
    expect(played?.length, 20, reason: '只随机已加载的那 20 首');
    expect(played!.map((s) => s.id).toSet(), {
      for (var i = 1; i <= 20; i++) BigInt.from(500 + i),
    }, reason: '多重集不变: 随机是同一批曲目的排列, 不增不减');
    // 口径提示: "仅已加载"要讲清楚, 否则会被当成整个歌单都打乱了
    expect(find.text('仅随机已加载的 20 首'), findsOneWidget);
  });

  for (final renamed in [false, true]) {
    testWidgets('写入契约: 编辑歌单拒绝时停止后续写入并刷新已成功的部分，改名=$renamed', (tester) async {
      api.renameOk = renamed;
      _creatorId = BigInt.from(1822714196);
      await _pumpPage(tester, const Size(400, 900));
      await _openMore(tester);
      await tester.tap(find.text('编辑歌单信息'));
      await tester.pumpAndSettle();
      final fields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(fields.first, '  新歌单名  ');
      await tester.enterText(fields.last, '新简介');
      await tester.tap(find.text('保存'));
      await _pumpFrames(tester);
      expect(tester.takeException(), isNull);
      final id = BigInt.from(24381616);
      expect(api.edits, [(id, '新歌单名'), if (renamed) (id, '新简介')]);
      expect(find.text('已保存'), findsNothing);
      expect(find.textContaining('操作未生效'), findsOneWidget);
      expect(find.text(renamed ? '新歌单名' : '华语流行精选'), findsWidgets);
    });
  }

  testWidgets('写入契约: 取消收藏歌单断网只回滚，不重放也不声称已重试', (tester) async {
    api.subOffline = true;
    await _pumpPage(tester, const Size(360, 800));
    await tester.tap(find.text('取消收藏'));
    await _pumpFrames(tester);
    expect(api.subCalls, [false]);
    expect(find.text('取消收藏'), findsOneWidget);
    expect(find.textContaining('网络不稳定'), findsOneWidget);
    expect(find.textContaining('自动重试'), findsNothing);
  });

  testWidgets('收藏在主行动区(调 FFI 并按结果切换文案)', (tester) async {
    await _pumpPage(tester, const Size(360, 800));

    // 假数据是已收藏 ⇒ 主行动区显示「取消收藏」, 点它走同一个 _toggleSubscribe
    await tester.tap(find.text('取消收藏'));
    await _pumpFrames(tester);

    expect(api.subCalls, <bool>[false]);
    expect(find.text('收藏歌单'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byType(IconButton),
      ),
      findsNWidgets(3),
      reason: '收藏不在 AppBar(不留两份入口): 还是 返回键 + 评论 + 更多',
    );
  });

  // 审计 c-ia P3: 「移出曲目」从更多菜单第 2 项改成主行动区的显式入口,
  // 进入之后的语义(横幅 + 点行 = 移出 + 「完成」退出)与改前一致。
  testWidgets('本人歌单: 管理态入口在主行动区, 进入后点行 = 移出, 完成后恢复起播', (tester) async {
    _creatorId = BigInt.from(1822714196);
    List<rust.SongDto>? played;
    PlaybackBridge.instance.debugOverride(
      playSongs: (
        songs,
        index, {
        playlistId,
        source = SongActionSource.other,
        loadMore,
      }) async => played = songs,
    );
    await _pumpPage(tester, const Size(360, 800));

    expect(find.text('移出曲目'), findsOneWidget, reason: '显式入口在主行动区');
    expect(find.text('移出曲目模式: 点击曲目即可移出歌单'), findsNothing);

    await tester.tap(find.text('移出曲目'));
    await _pumpFrames(tester);
    expect(find.text('移出曲目模式: 点击曲目即可移出歌单'), findsOneWidget);
    expect(find.text('结束移出曲目'), findsOneWidget);

    // 点行 = 移出歌单(不进播放队列)
    await tester.tap(find.byType(SongRow).first);
    await _pumpFrames(tester);
    await tester.tap(find.text('移出'));
    await _pumpFrames(tester);
    expect(api.removedCalls, <BigInt>[BigInt.from(501)]);
    expect(played, isNull, reason: '移出模式点行不许起播');

    // 「完成」退出后点行恢复起播语义
    await tester.tap(find.text('完成'));
    await _pumpFrames(tester);
    expect(find.text('移出曲目模式: 点击曲目即可移出歌单'), findsNothing);
    await tester.tap(find.byType(SongRow).first);
    await _pumpFrames(tester);
    expect(played, isNotNull, reason: '退出管理态后点行恢复起播');
  });
  // 审计 c-ia P1 的硬约束: 300dp 下 AppBar 只有 2 个动作 + 主行动区不溢出。
  // 1.25 与 1.625 两档都量(本文件其它用例在 360 上跑, 这里专打最窄档)。
  //
  // 2026-12-13 第 2 批(P2-4): 300dp 内宽只有 276, 长文案三键 ≈306 会折行 ⇒ 宽 < 340dp
  // 切短文案(播放/随机/已收藏), 完整文案留在 tooltip; 三键必须仍是一行。
  testWidgets('300dp @1.25 / @1.625: 短文案三键一行(AppBar 2 个动作)', (tester) async {
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final scale in const [1.25, 1.625]) {
      tester.view.platformDispatcher.textScaleFactorTestValue = scale;
      await _pumpPage(tester, const Size(300, 640));
      final tag = 'playlist_detail 300dp s=$scale';

      expect(tester.takeException(), isNull, reason: tag);
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byType(IconButton),
        ),
        findsNWidgets(3),
        reason: '$tag AppBar = 返回键 + 评论 + 更多',
      );
      // 极窄屏走短文案(假数据已收藏 ⇒ 短版是「已收藏」), 长文案不进可见文字
      for (final short in const ['播放', '随机', '已收藏']) {
        expect(find.text(short), findsOneWidget, reason: '$tag 缺短文案「$short」');
        final rect = tester.getRect(find.text(short));
        expect(rect.left, greaterThanOrEqualTo(0), reason: '$tag「$short」左出屏');
        expect(rect.right, lessThanOrEqualTo(300), reason: '$tag「$short」右出屏');
      }
      for (final full in const ['播放全部', '随机播放', '取消收藏']) {
        expect(find.text(full), findsNothing, reason: '$tag 短文案模式下不再显示长文案');
        expect(
          find.byTooltip(full),
          findsOneWidget,
          reason: '$tag 长文案要留在 tooltip 里',
        );
      }
      // 三键同一行(中心 y 唯一): 改前紧凑尺寸下 300dp 会折成两行
      final centers = [
        for (final short in const ['播放', '随机', '已收藏'])
          tester.getCenter(find.text(short)).dy,
      ];
      expect(centers.toSet().length, 1, reason: '$tag 三键同一行: $centers');
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  // P2-2 / 2026-12-13 第 2 批裁定: 紧凑尺寸只压视觉高, 但必须显式钉住
  // `tapTargetSize: padded`(不许 shrinkWrap)。实测几何(Flutter 3.50):
  //   · 外框(padded 命中区) = 48 + visualDensity.baseSizeAdjustment = 40;
  //   · 视觉高(Material/InkWell 本体) = M3 minSize 40 + (−8) = 32;
  //   ⇒ 命中区 = 视觉高 + 8。M3 建议的 48 在 compact 下拿不到: 要 48 就得取消
  //   compact ⇒ 动作行外框 48 + 上边距 8 = 56 > 48, 会打破 album_preview_test
  //   的 rowHeight ≤ 48 与 golden —— 裁定为残留(与 reviewer P2-2「不 <40 = 通过」同口径)。
  testWidgets('主行动区: 窄屏命中区 ≥ 40dp 且 padded 不被 shrinkWrap 取代', (tester) async {
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view.platformDispatcher.textScaleFactorTestValue = 1.25;
    await _pumpPage(tester, const Size(300, 640));
    const tag = 'playlist_detail 300dp s=1.25';

    for (final full in const ['播放全部', '随机播放', '取消收藏']) {
      final button = find.byTooltip(full);
      expect(button, findsOneWidget, reason: '$tag 缺「$full」');
      final style = tester
          .widget<ButtonStyleButton>(
            find.descendant(
              of: button,
              matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
            ),
          )
          .style;
      expect(
        style?.tapTargetSize,
        MaterialTapTargetSize.padded,
        reason: '$tag「$full」不许用 shrinkWrap(命中区会掉到视觉高)',
      );
      final hitHeight = tester.getSize(button).height;
      final visualHeight = tester
          .getSize(
            find.descendant(of: button, matching: find.byType(Material)).first,
          )
          .height;
      // padded 兜住命中区: 不 < 40(reviewer P2-2 的硬指标)
      expect(
        hitHeight,
        greaterThanOrEqualTo(40),
        reason: '$tag「$full」命中区不 <40',
      );
      // padded 生效的证据: 命中区比视觉高多 8dp(= density 调整量); shrinkWrap 时为 0
      expect(
        hitHeight - visualHeight,
        closeTo(8, 0.01),
        reason: '$tag「$full」padded 必须比视觉高多出 8dp(density 调整)',
      );
    }
  });
}
