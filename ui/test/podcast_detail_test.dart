// 播客(电台)详情页的动作布局(2026-11-22 常驻搜索 → 2026-12-09 审计 c-ia P1 收敛)。
//
// 口径见 lib/src/detail/podcast_detail_page.dart 的 _buildActions / _buildActionRow:
//   · AppBar 只留 2 个: 评论 + 更多▾(搜索本页 / 分享);
//   · 主行动区(头部卡片下沿): 播放全部 / 随机播放 / 收藏播客;
//   · 「搜索本页」仍把筛选条滚进视野并让筛选框获得焦点(单列与双列右栏都生效)。
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/detail/podcast_detail_page.dart';
import 'package:minincm/src/layout.dart' show ContentWidthLimit;
import 'package:minincm/src/playback_bridge.dart';
import 'package:minincm/src/podcast.dart' show ProgramDetailSheet;
import 'package:minincm/src/song_actions.dart' show SongActionSource;
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart' show RustLib, RustLibApi;

import 'support/fakes.dart';

final rust.PodcastRadio _radio = rust.PodcastRadio(
  id: BigInt.from(42666),
  name: '硬地电台',
  coverUrl: null,
  description: '独立音乐人的访谈与现场, 每周一期。',
  djName: '主播小林',
  djId: BigInt.from(9001),
  programCount: BigInt.from(20),
  playCount: BigInt.from(523000),
  subCount: BigInt.from(4321),
);

/// 播客详情页只有命令式入口且数据直连 FFI, 这里垫最小一套(节目列表 + 评论)。
class _FakeRustApi implements RustLibApi {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('播客详情搜索入口测试未覆盖 ${invocation.memberName}');

  /// 有序分页通道(P1b): 20 期一页装得下, `ascending` 决定正/倒序
  @override
  Future<List<rust.PodcastProgramDto>> crateApiPodcastPodcastProgramsOrdered({
    required BigInt radioId,
    required int limit,
    required int offset,
    required bool ascending,
  }) async {
    final all = <rust.PodcastProgramDto>[
      for (var i = 1; i <= 20; i++)
        rust.PodcastProgramDto(
          id: BigInt.from(900 + i),
          name: '第 $i 期 · 独立音乐现场',
          coverUrl: null,
          durationMs: BigInt.from(1800000),
          djName: '主播小林',
          radioId: radioId,
          radioName: '硬地电台',
          description: '本期聊独立音乐。',
          song: fakeSong(id: 700 + i, name: '第 $i 期 · 独立音乐现场'),
        ),
    ];
    // `ascending = false` = 服务端默认顺序(最新在前, 即入参顺序); true = 最早在前
    final ordered = ascending ? all.reversed.toList() : all;
    final end = (offset + limit).clamp(0, ordered.length);
    return offset >= ordered.length
        ? const <rust.PodcastProgramDto>[]
        : ordered.sublist(offset, end);
  }

  /// 单集详情弹层会自己再拉一次(ProgramDetailSheet → podcast_program)
  @override
  Future<rust.PodcastProgramDto> crateApiPodcastPodcastProgram({
    required BigInt programId,
  }) async => rust.PodcastProgramDto(
    id: programId,
    name: '第 1 期 · 独立音乐现场',
    coverUrl: null,
    durationMs: BigInt.from(1800000),
    djName: '主播小林',
    radioId: BigInt.from(42666),
    radioName: '硬地电台',
    description: '本期聊独立音乐。',
    song: fakeSong(id: 701, name: '第 1 期 · 独立音乐现场'),
  );

  @override
  Future<rust.CommentPage> crateApiDetailComments({
    required String kind,
    required BigInt resourceId,
    required int limit,
    required int offset,
  }) async => rust.CommentPage(
    threadId: 'A_DJ_0_42666',
    comments: <rust.Comment>[],
    total: BigInt.zero,
    hasMore: false,
  );

  @override
  Future<rust.CommentStats> crateApiDetailCommentStats({
    required String threadId,
  }) async => rust.CommentStats(
    threadId: threadId,
    resourceId: BigInt.from(42666),
    commentCount: BigInt.zero,
    commentCountDesc: '0',
    shareCount: BigInt.zero,
    likedCount: BigInt.zero,
    liked: false,
    musicianSaidCount: BigInt.zero,
    commentUpgraded: false,
  );
}

/// 首帧后 push 播客详情(与真实入口一致: 页面画在 Navigator 里)。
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
      unawaited(showPodcastDetail(context, radio: _radio));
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
  // 路由转场 300ms + 节目/评论两次假 future 落位
  for (var i = 0; i < 24; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// 打开 AppBar 的更多▾(搜索本页 / 分享 都在里面)
Future<void> _openMore(WidgetTester tester) async {
  await tester.tap(find.byTooltip('更多'));
  await tester.pumpAndSettle();
}

/// 筛选框当前是否拿到了焦点(焦点在 TextField 自己的 FocusNode 上)
bool _filterFocused(WidgetTester tester) {
  final field = tester.widget<TextField>(find.byType(TextField));
  return field.focusNode?.hasFocus ?? false;
}

/// 起播探针: 截获页面内的 PlaybackBridge.playSongs
class _Played {
  List<rust.SongDto>? songs;
  int? index;
  LoadMoreSongs? loadMore;
}

void main() {
  setUpAll(() => RustLib.initMock(api: _FakeRustApi()));

  setUp(PlaybackBridge.instance.resetDebugOverride);

  testWidgets('AppBar 只有 评论 + 更多 两个图标, 滚到节目中段后仍在', (tester) async {
    await _pumpPage(tester, const Size(360, 800));

    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byType(IconButton),
      ),
      findsNWidgets(3),
      reason: 'AppBar 只有 返回键 + 评论 + 更多(改前是 返回键 + 4 个动作)',
    );

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: find.byType(AppBar), matching: find.byTooltip('更多')),
      findsOneWidget,
    );
  });

  testWidgets('更多▾ 里有 搜索本页 与 分享', (tester) async {
    await _pumpPage(tester, const Size(360, 800));
    await _openMore(tester);

    expect(find.text('搜索本页'), findsOneWidget);
    expect(find.text('分享'), findsOneWidget);
  });

  testWidgets('单列: 点搜索按钮把筛选条滚回来并让筛选框获得焦点', (tester) async {
    await _pumpPage(tester, const Size(360, 800));

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
    await tester.pumpAndSettle();
    // 筛选条已经滚出视野(sliver 不再构建它) —— 这正是需要常驻搜索按钮的场景
    expect(find.byType(TextField), findsNothing);

    await _openMore(tester);
    await tester.tap(find.text('搜索本页'));
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsOneWidget);
    expect(_filterFocused(tester), isTrue);
    final fieldRect = tester.getRect(find.byType(TextField));
    expect(fieldRect.top, greaterThanOrEqualTo(0));
    expect(fieldRect.bottom, lessThanOrEqualTo(800));
  });

  testWidgets('双列: 右栏筛选框同样由 AppBar 搜索按钮聚焦', (tester) async {
    await _pumpPage(tester, const Size(1280, 720));

    await tester.drag(
      find.byKey(const Key('podcast-detail-programs-column')),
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
  // 审计 c-ia P1: 300dp @1.25/@1.625 下 AppBar 只 2 个动作、主行动区不溢出。
  // 2026-12-13 第 2 批(P2-4): 300dp 宽 < 340 ⇒ 切短文案(播放/随机/收藏), 完整文案
  // 留在 tooltip; 三键必须仍是一行(长文案会折成两行)。
  testWidgets('300dp @1.25 / @1.625: 短文案三键一行(AppBar 2 个动作)', (tester) async {
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final scale in const [1.25, 1.625]) {
      tester.view.platformDispatcher.textScaleFactorTestValue = scale;
      await _pumpPage(tester, const Size(300, 640));
      final tag = 'podcast_detail 300dp s=$scale';

      expect(tester.takeException(), isNull, reason: tag);
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byType(IconButton),
        ),
        findsNWidgets(3),
        reason: '$tag AppBar = 返回键 + 评论 + 更多',
      );
      for (final short in const ['播放', '随机', '收藏']) {
        expect(find.text(short), findsOneWidget, reason: '$tag 缺短文案「$short」');
        expect(
          tester.getRect(find.text(short)).right,
          lessThanOrEqualTo(300),
          reason: '$tag 主行动区不出屏',
        );
      }
      for (final full in const ['播放全部', '随机播放', '收藏播客']) {
        expect(find.text(full), findsNothing, reason: '$tag 短文案模式下不再显示长文案');
        expect(
          find.byTooltip(full),
          findsOneWidget,
          reason: '$tag 长文案要留在 tooltip 里',
        );
      }
      final centers = [
        for (final short in const ['播放', '随机', '收藏'])
          tester.getCenter(find.text(short)).dy,
      ];
      expect(centers.toSet().length, 1, reason: '$tag 三键同一行: $centers');
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
  // ── 主行动区(审计 c-ia P1/P5: 播客页也必须能"播放全部")─────────────────────
  testWidgets('主行动区: 播放全部 / 随机播放 / 收藏播客 三键同一行且在第一屏', (tester) async {
    await _pumpPage(tester, const Size(360, 800));

    for (final label in const ['播放全部', '随机播放', '收藏播客']) {
      expect(find.text(label), findsOneWidget, reason: '主行动区缺「$label」');
      expect(
        tester.getRect(find.text(label)).bottom,
        lessThanOrEqualTo(800),
        reason: '「$label」要在第一屏',
      );
    }

    // 与专辑页同一个 PlaylistActionRow: 紧凑尺寸后 360dp 下三键同一行
    final centers = [
      for (final label in const ['播放全部', '随机播放', '收藏播客'])
        tester.getCenter(find.text(label)).dy,
    ];
    expect(centers.toSet().length, 1, reason: '三键同一行: $centers');
  });

  testWidgets('播放全部: 队列 = 展示列表里的曲目, startAt = 0, 带续页闭包', (tester) async {
    final played = _Played();
    PlaybackBridge.instance.debugOverride(
      playSongs:
          (
            songs,
            index, {
            playlistId,
            source = SongActionSource.other,
            loadMore,
          }) async {
            played
              ..songs = songs
              ..index = index
              ..loadMore = loadMore;
          },
    );
    await _pumpPage(tester, const Size(360, 800));

    await tester.tap(find.text('播放全部'));
    await tester.pump();

    expect(played.index, 0);
    expect(played.songs?.length, 20);
    expect(played.songs?.first.name, '第 1 期 · 独立音乐现场');
    expect(played.loadMore, isNotNull, reason: '未筛选时续页闭包必须在');
  });

  testWidgets('随机播放: 同一批曲目的排列(多重集相等), 不注册续页', (tester) async {
    final played = _Played();
    PlaybackBridge.instance.debugOverride(
      playSongs:
          (
            songs,
            index, {
            playlistId,
            source = SongActionSource.other,
            loadMore,
          }) async {
            played
              ..songs = songs
              ..index = index
              ..loadMore = loadMore;
          },
    );
    await _pumpPage(tester, const Size(360, 800));

    await tester.tap(find.text('随机播放'));
    await tester.pump();

    expect(played.index, 0);
    expect(played.loadMore, isNull);
    expect(played.songs!.map((s) => s.id).toSet(), {
      for (var i = 1; i <= 20; i++) BigInt.from(700 + i),
    }, reason: '随机是同一批曲目的排列, 不增不减');
    expect(find.text('仅随机已加载的 20 首'), findsOneWidget);
  });

  // 审计 c-ia P5: 行尾只留 "..." —— 行内不再常驻 info 图标, 单集详情进 "..." 首项。
  testWidgets('节目行: 行尾只有 "...", 首项打开单集详情弹层', (tester) async {
    await _pumpPage(tester, const Size(360, 800));

    expect(find.byIcon(Icons.info_outline), findsNothing, reason: 'info 不常驻行尾');
    final rowMenu = find.byTooltip('更多操作');
    expect(rowMenu, findsWidgets);

    await tester.tap(rowMenu.first);
    await tester.pumpAndSettle();
    expect(find.text('节目详情'), findsOneWidget);
    await tester.tap(find.text('节目详情'));
    await tester.pumpAndSettle();

    expect(find.byType(ProgramDetailSheet), findsOneWidget);
  });
}
