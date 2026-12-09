// 播客(电台)详情页内双列(方案 A · S2)的几何回归 —— 与歌单详情同构。
//
// 口径(见 lib/src/detail/podcast_detail_page.dart 的 _buildTwoColumnBody 与
// lib/src/layout.dart 的「页内双列」小节):
//   · 窗口 >= 900x560 ⇒ body 切成 左 300 / 间距 12 / 右 528, 两列各自滚动;
//   · 壳层 ContentWidthLimit 把 body 限宽到 840 并居中, 所以 1280 窗口下
//     左栏 left = (1280 - 840) / 2 = 220, 右栏右边界 = 220 + 840;
//   · 其余尺寸(840 及以下 / 高度不足 / 手机横屏)走**原来的单列分支**, 几何零变化。
//
// 断言的是实际渲染矩形(tester.getRect), 不是 widget 树形状。
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/detail/podcast_detail_page.dart';
import 'package:minincm/src/detail_pane.dart';
import 'package:minincm/src/layout.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart' show RustLib, RustLibApi;

import 'support/fakes.dart';

const Key _infoColumn = Key('podcast-detail-info-column');
const Key _programsColumn = Key('podcast-detail-programs-column');

final rust.PodcastRadio _radio = rust.PodcastRadio(
  id: BigInt.from(42666),
  name: '硬地电台',
  coverUrl: null,
  description: '独立音乐人的访谈与现场, 每周一期。',
  djName: '主播小林',
  djId: BigInt.zero,
  programCount: BigInt.from(8),
  playCount: BigInt.from(523000),
  subCount: BigInt.zero,
);

/// 播客详情页只有命令式入口且数据直连 FFI, 这里垫最小一套(节目列表 + 评论)。
class _FakeRustApi implements RustLibApi {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('双列测试未覆盖 ${invocation.memberName}');

  /// 有序分页(P1b): 一页装得下, `ascending` 决定正/倒序
  @override
  Future<List<rust.PodcastProgramDto>> crateApiPodcastPodcastProgramsOrdered({
    required BigInt radioId,
    required int limit,
    required int offset,
    required bool ascending,
  }) async {
    final all = <rust.PodcastProgramDto>[
      for (var i = 1; i <= 8; i++)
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
    // 入参顺序 = 服务端默认顺序(最新在前); ascending = true ⇒ 最早在前
    final ordered = ascending ? all.reversed.toList() : all;
    final end = (offset + limit).clamp(0, ordered.length);
    return offset >= ordered.length
        ? const <rust.PodcastProgramDto>[]
        : ordered.sublist(offset, end);
  }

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
  const _RouteHost({this.registerHost = false});

  /// true = 有右栏宿主(HomePage 那层): 宽档下 [openDetail] 会填右栏而不是 push。
  final bool registerHost;

  @override
  State<_RouteHost> createState() => _RouteHostState();
}

class _RouteHostState extends State<_RouteHost> {
  @override
  void initState() {
    super.initState();
    if (widget.registerHost) attachDetailPaneHost();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(showPodcastDetail(context, radio: _radio));
    });
  }

  @override
  void dispose() {
    if (widget.registerHost) detachDetailPaneHost();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.registerHost
      ? Scaffold(
          body: DetailPaneSplit(
            master: (context, _) => const SizedBox.expand(),
          ),
        )
      : const Scaffold(body: SizedBox.shrink());
}

/// 按给定窗口尺寸渲染: 外面套真实壳层的 ContentWidthLimit(宽档把 body 限到 840)。
Future<void> _pumpPage(
  WidgetTester tester,
  Size size, {
  double textScale = 1.0,
  bool registerHost = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) {
        final limited = ContentWidthLimit(
          child: child ?? const SizedBox.shrink(),
        );
        if (textScale == 1.0) return limited;
        return MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: limited,
        );
      },
      home: _RouteHost(registerHost: registerHost),
    ),
  );
  // 路由转场 300ms + 节目/评论两次假 future 落位
  for (var i = 0; i < 24; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// 单列分支的唯一滚动容器(整个 body 一个 CustomScrollView)。
Rect _singleScrollRect(WidgetTester tester) {
  final finder = find.byType(CustomScrollView);
  expect(finder, findsOneWidget, reason: '单列分支应该只有 body 这一个 CustomScrollView');
  return tester.getRect(finder);
}

void main() {
  setUpAll(() => RustLib.initMock(api: _FakeRustApi()));

  setUp(() {
    detailPaneSlot.value = null;
  });

  testWidgets('1280x720: 左 300 / 间距 12 / 右 528, 且整体落在居中 840 内容区', (
    tester,
  ) async {
    await _pumpPage(tester, const Size(1280, 720));

    final left = tester.getRect(find.byKey(_infoColumn));
    final right = tester.getRect(find.byKey(_programsColumn));

    // 内容区左边 = (1280 - 840) / 2 = 220(壳层限宽居中)
    expect(left.left, (1280 - kContentMaxWidth) / 2);
    expect(left.width, kTwoColumnListWidth, reason: '左栏固定 300');
    expect(right.left - left.right, kTwoColumnGap, reason: '两栏间距 12');
    expect(
      right.width,
      kContentMaxWidth - kTwoColumnListWidth - kTwoColumnGap,
      reason: '右栏吃掉剩余宽(528)',
    );
    expect(right.right, left.left + kContentMaxWidth, reason: '两栏正好填满 840');
  });

  testWidgets('1280x720: 两列顶部对齐(AppBar 之下同一条线)', (tester) async {
    await _pumpPage(tester, const Size(1280, 720));
    final left = tester.getRect(find.byKey(_infoColumn));
    final right = tester.getRect(find.byKey(_programsColumn));
    expect(left.top, right.top, reason: '双列必须顶部对齐');
    expect(
      left.top,
      tester.getRect(find.byType(AppBar)).bottom,
      reason: '两列都从 AppBar 下沿开始',
    );
    // AppBar 仍整宽: 不跟着左栏缩
    expect(tester.getRect(find.byType(AppBar)).width, kContentMaxWidth);
  });

  testWidgets('840x800: 仍单列铺满(与改造前几何一致)', (tester) async {
    await _pumpPage(tester, const Size(840, 800));
    expect(find.byKey(_infoColumn), findsNothing);
    expect(find.byKey(_programsColumn), findsNothing);
    final rect = _singleScrollRect(tester);
    expect(rect.left, 0);
    expect(rect.width, kContentMaxWidth, reason: '单列必须铺满内容区');
  });

  testWidgets('900x560(双列下界)双列, 899x800 与 900x559 单列', (tester) async {
    await _pumpPage(tester, const Size(900, 560));
    expect(find.byKey(_infoColumn), findsOneWidget);
    expect(find.byKey(_programsColumn), findsOneWidget);

    await _pumpPage(tester, const Size(899, 800));
    expect(find.byKey(_infoColumn), findsNothing, reason: '宽度差 1 就走单列');

    await _pumpPage(tester, const Size(900, 559));
    expect(find.byKey(_infoColumn), findsNothing, reason: '高度差 1 就走单列');
  });

  testWidgets('780x360(手机横屏): 高度判据生效, 仍单列', (tester) async {
    await _pumpPage(tester, const Size(780, 360));
    expect(find.byKey(_infoColumn), findsNothing);
    final rect = _singleScrollRect(tester);
    expect(rect.left, 0);
    expect(rect.width, 780);
  });

  testWidgets('300x640 @1.25 字号: 仍单列且不竖溢', (tester) async {
    await _pumpPage(tester, const Size(300, 640), textScale: 1.25);
    expect(find.byKey(_infoColumn), findsNothing);
    final rect = _singleScrollRect(tester);
    expect(rect.width, 300);
    expect(tester.takeException(), isNull);
  });

  // ── embedded 闸门(2026-11-28 页面内相互作用审计 P2-11)─────────────────────
  // 内嵌形态(主从分栏右栏, 只 420 宽)与独立页的差别:
  //   · 不做双列切分: 按窗口 1280 判双列会切出 300 + 12 + 108, 节目列被压成 108;
  //   · 不做 AppBar: 右栏里一条“返回箭头退整页”是错语义, 动作挪到顶部一行;
  //   · 页面内容(头部卡片/筛选/节目/评论)一个不少。
  testWidgets('嵌入(宽档 + 有右栏宿主): 不双列、不 AppBar, 内容照旧', (tester) async {
    await _pumpPage(tester, const Size(1280, 720), registerHost: true);

    expect(detailPaneSlot.value, isNotNull, reason: '宽档 + 宿主 ⇒ 应该填右栏');
    expect(find.byType(DetailPaneSurface), findsOneWidget);
    expect(find.byType(AppBar), findsNothing, reason: '右栏不应有 AppBar');
    expect(find.byType(BackButton), findsNothing, reason: '右栏里不能出现返回箭头');
    expect(find.byKey(_infoColumn), findsNothing, reason: '嵌入形态强制单列');
    expect(find.byKey(_programsColumn), findsNothing, reason: '嵌入形态强制单列');
    // 内容与动作都在
    expect(find.text('硬地电台'), findsOneWidget);
    expect(find.text('第 1 期 · 独立音乐现场'), findsOneWidget);
    expect(find.text('筛选节目'), findsOneWidget);
    // 顶部一行 = 评论 + 更多▾; 主行动区 = 播放全部 / 随机播放 / 收藏播客
    expect(find.byTooltip('查看评论'), findsOneWidget);
    expect(find.byTooltip('更多'), findsOneWidget);
    expect(find.text('播放全部'), findsOneWidget);
    expect(find.text('收藏播客'), findsOneWidget);
    // 单列滚动区落在右栏之内
    final pane = tester.getRect(find.byType(DetailPaneSurface));
    expect(pane.width, kDetailPaneWidth);
    final scroll = _singleScrollRect(tester);
    expect(scroll.left, greaterThanOrEqualTo(pane.left));
    expect(scroll.right, lessThanOrEqualTo(pane.right + 0.01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('独立页(宽档 + 无右栏宿主): 仍双列 + AppBar, 几何零变化', (tester) async {
    await _pumpPage(tester, const Size(1280, 720));

    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byKey(_infoColumn), findsOneWidget, reason: '独立页才走双列');
    expect(find.byKey(_programsColumn), findsOneWidget);
    expect(tester.getRect(find.byKey(_infoColumn)).width, kTwoColumnListWidth);
  });
}
