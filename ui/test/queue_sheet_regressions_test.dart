// 播放队列面板三条真机回归(2026-12-02, ELS-AN00 362x797dp 截图):
//
//  1. **内页切换被浮层盖住**: 队列面板/登录弹层开着时点播放条封面/歌词键,"画面不动"。
//     详情面是首页内换页(`_lyric` / `_detailFace`), 不是 route, 而浮层是 modal route
//     ⇒ 换页发生在它**底下**。播放条挂在根 Overlay(Navigator 之外), 浮层开着时仍可点。
//     口径: 播放条上这两下 = "我要看那个视图", 与切 tab 同一份实现
//     (`_revealHomeView`: 退全屏页 + `dismissAllPopups`)。
//  2. **拖拽条进状态栏**: 拖拽条是 route 自己画的(`BottomSheet` 在 builder 之外再包
//     一层 Stack + _DragHandle), builder 里的 `SafeArea` 管不到它。队列面板这条 route
//     开 `useSafeArea: true` 后 sheet 的可用区从 `padding.top` 下沿算起。
//  3. **面板高度写死**: 以前 `SizedBox(height: 0.6 屏高)` 是 Scaffold 的 body, Scaffold
//     按 `constraints.biggest` 撑满 bottom sheet 的 loose 约束 ⇒ sheet 整屏高、内容
//     478 顶对齐, 下方留一条空面板(截图里进度条上方那条黑带)。现在定高在 Scaffold
//     **外面**, 高度 = min(实际可用高度, AppMetrics.sheetHeightFor(...)) —— 2026-12-02
//     起这个值是**内容驱动**的(53 + 8 + 行数 × 行高), 长队列才退回 0.6 屏的比例上限,
//     列表跟着面板高度走。
//
// 面板与 controller 的交互语义由 queue_sheet_test / queue_sheet_controller_test 覆盖,
// 这里只盯上面三条几何/页面栈回归。
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/main.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/app_shell.dart'
    show
        NcmRouteObserver,
        dismissAllPopups,
        modalRouteOpen,
        openPopups,
        pageDepth,
        playerBarActions,
        playerBarSlot;
import 'package:minincm/src/home/queue_sheet_controller.dart';
import 'package:minincm/src/layout.dart' show kQueueRowExtent;
import 'package:minincm/src/play_queue_sheet.dart';
import 'package:minincm/src/queue.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;

import 'support/fakes.dart';
import 'support/nav_chrome.dart';

const Size _phone = Size(362, 797);

void _usePhone(WidgetTester tester, {double? height, double topPadding = 0}) {
  height ??= _phone.height;
  tester.view.physicalSize = Size(_phone.width, height);
  tester.view.devicePixelRatio = 1.0;
  tester.view.padding = FakeViewPadding(top: topPadding);
  addTearDown(tester.view.reset);
}

/// 压出真的队列面板 route(与生产同一条 `buildAppSheetRoute`), 返回宿主 State。
Future<QueueSheetHostState> _openQueueSheet(
  WidgetTester tester, {
  int count = 6,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      // 浮层登记表(openPopups/dismissAllPopups)挂在 NavigatorObserver 上,
      // 与生产的 MiniNcmApp 同一条装配
      navigatorObservers: [NcmRouteObserver()],
      home: QueueSheetHost(count: count),
    ),
  );
  final host = tester.state<QueueSheetHostState>(find.byType(QueueSheetHost));
  unawaited(host.controller.open());
  await tester.pumpAndSettle();
  return host;
}

/// 收起面板(route 的 pop 带动画, 必须 pump 完再换树, 否则用例之间有残留浮层)。
Future<void> _closeQueueSheet(
  WidgetTester tester,
  QueueSheetHostState host,
) async {
  host.controller.close();
  await tester.pumpAndSettle();
  expect(dismissAllPopups(), 0, reason: '收尾: 栈上不该再残留浮层');
}

rust.SongDto _song(int id) => fakeSong(id: id, name: '第$id首', artist: '艺人$id');

/// 队列面板的宿主: 真 PlayQueue + 真 controller(与 HomePage 的接线同形),
/// 面板经 `buildAppSheetRoute` 压出去 —— 量到的就是 route 上真实的几何。
class QueueSheetHost extends StatefulWidget {
  const QueueSheetHost({super.key, this.count = 6});

  final int count;

  @override
  State<QueueSheetHost> createState() => QueueSheetHostState();
}

class QueueSheetHostState extends State<QueueSheetHost> {
  late final PlayQueue<rust.SongDto> queue = PlayQueue<rust.SongDto>()
    ..setAll([for (var i = 0; i < widget.count; i++) _song(i + 1)], startAt: 0);

  late final QueueSheetController controller = QueueSheetController(
    contextOf: () => context,
    isMounted: () => mounted,
    queue: queue,
    toast: (_) {},
    playSong: (_, {bool explicit = false}) async {},
    stopPlayback: () async {},
    clearSavedState: () async {},
    setUserStopped: (_) {},
    leaveHeartMode: () {},
    syncActionState: () async {},
  );

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const Scaffold(body: SizedBox.shrink());
}

/// 根壳(与生产同一条装配): 观察者 + Navigator 之外的播放条/导航栏。
///
/// bootstrap 会打平台通道/Rust 并起轮询 Timer, 所以只 pump 固定时长。
Future<void> _pumpHomeShell(
  WidgetTester tester, {
  double topPadding = 0,
}) async {
  _usePhone(tester, topPadding: topPadding);
  await tester.pumpWidget(
    MaterialApp(
      navigatorObservers: [NcmRouteObserver()],
      builder: (context, child) =>
          PlayerBarHost(content: child ?? const SizedBox.shrink()),
      home: const HomePage(),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
}

/// 真的还挂在栈上的浮层(排除随宿主销毁的旧 route)。
List<Route<dynamic>> _livePopups() =>
    openPopups.where((r) => r.isActive).cast<Route<dynamic>>().toList();

void main() {
  setUp(() {
    // 面板首次展开的「左滑移除」提示只弹一次, 预置"已确认"免得多点一次
    AppSettings.instance.queueSwipeHintDismissed = true;
    // 详情面记忆面: 每个用例从「歌词」起, onOpenDetail 必须把它翻成「封面」
    AppSettings.instance.detailFace = 'lyrics';
    // 壳层的栈计数是进程级静态量, 换树时 didPop 不会来 ⇒ 逐用例清零
    pageDepth.value = 0;
    modalRouteOpen.value = false;
    addTearDown(() => playerBarSlot.value = null);
  });

  group('面板高度(回归 3: 内容写死 478 ⇒ sheet 整屏 + 下方黑带)', () {
    testWidgets('route 上面板与 sheet 同高: 列表吃满面板, 不再"sheet 整屏 + 内容顶对齐"', (
      tester,
    ) async {
      _usePhone(tester);
      final host = await _openQueueSheet(tester);

      final sheet = tester.getRect(find.byType(BottomSheet));
      final panel = tester.getRect(find.byType(PlayQueueSheet));
      final list = tester.getRect(find.byType(ReorderableListView));
      // 6 首的内容高 = 标题区 53 + 列表底部 8 + 6 × 48 = 349(2026-12-02 起内容驱动;
      // 以前是死板的 0.6 屏高 478, 多出的 129dp 就是截图里那条黑带)
      expect(
        panel.height,
        closeTo(53 + 8 + 6 * kQueueRowExtent, 0.5),
        reason: '面板高由内容决定(短队列不再吃满 0.6 屏高)',
      );
      expect(
        panel.top,
        greaterThan(_phone.height * 0.3),
        reason: '内容顶对齐到屏幕顶部是回归: 面板必须整块待在下方',
      );
      // sheet = 拖拽条(48) + 面板, 不是整屏(回归前: sheet 797, 内容 478)
      expect(
        sheet.height,
        closeTo(panel.height + 48, 0.5),
        reason: 'sheet 高度必须由面板高度决定, 否则 route 把内容顶到屏幕最上, 下方留空面板',
      );
      expect(sheet.bottom, closeTo(_phone.height, 0.5), reason: '面板贴底');
      expect(
        list.bottom,
        closeTo(panel.bottom, 0.5),
        reason: '列表要吃到面板底边(截图里进度条上方那条黑带 = 列表没长满面板)',
      );
      await _closeQueueSheet(tester, host);
    });

    testWidgets('可用高度变大时列表跟着变高(不再是定死的 478)', (tester) async {
      _usePhone(tester, height: 600);
      // 34 首: 内容远超比例上限 ⇒ 面板高度由 0.6 屏高决定, 视口长高面板就长高
      final host = await _openQueueSheet(tester, count: 34);
      final shortList = tester.getSize(find.byType(ReorderableListView)).height;

      // 同一块区域长高 197: 面板上限跟着 0.6 屏高从 360 → 478, 列表必须一起长
      tester.view.physicalSize = Size(_phone.width, _phone.height);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final tallList = tester.getSize(find.byType(ReorderableListView)).height;

      expect(
        tallList - shortList,
        closeTo((_phone.height - 600) * 0.6, 0.5),
        reason: '面板长高多少, 列表(Expanded)就要长多少; 差值为 0 = 内容高度被写死',
      );
      expect(
        tester.getRect(find.byType(ReorderableListView)).bottom,
        closeTo(tester.getRect(find.byType(PlayQueueSheet)).bottom, 0.5),
        reason: '列表贴着面板底边',
      );
      await _closeQueueSheet(tester, host);
    });
  });

  group('拖拽条安全区(回归 2: 拖拽条顶到状态栏/前摄像头)', () {
    testWidgets('队列面板 route 开了 route 级安全区(其它面板不动)', (tester) async {
      _usePhone(tester);
      final host = await _openQueueSheet(tester);

      final route = openPopups.where((r) => r.isActive).last;
      expect(route, isA<ModalBottomSheetRoute<void>>());
      expect(
        (route as ModalBottomSheetRoute<void>).useSafeArea,
        isTrue,
        reason:
            '拖拽条由 route 自己画, builder 里的 SafeArea 管不到它 —— '
            '只有 route 级安全区能让它停在 padding.top 之下',
      );
      await _closeQueueSheet(tester, host);
    });

    testWidgets('padding.top=44: route 画的拖拽条不落进状态栏安全区', (tester) async {
      const topPadding = 44.0;
      _usePhone(tester, topPadding: topPadding);
      final host = await _openQueueSheet(tester);

      final sheet = tester.getRect(find.byType(BottomSheet));
      final panel = tester.getRect(find.byType(PlayQueueSheet));
      expect(
        sheet.top,
        greaterThanOrEqualTo(topPadding),
        reason: 'sheet 顶边(= 拖拽条所在的 48dp 条)压在状态栏下是回归',
      );
      expect(
        panel.top,
        greaterThanOrEqualTo(topPadding + 48),
        reason: '拖拽条(48)与面板内容都不许进入 padding.top',
      );
      // 面板仍然贴底、行高照旧(安全区只让顶部让位, 不动内部几何)
      expect(sheet.bottom, closeTo(_phone.height, 0.5));
      expect(
        tester.getSize(find.byType(ListTile).first).height,
        kQueueRowExtent,
      );
      await _closeQueueSheet(tester, host);
    });
  });

  group('内页切换先收浮层(回归 1: 队列面板开着时点封面/歌词键, 画面不动)', () {
    testWidgets('播放条封面: 浮层先被收起, 详情面才换页', (tester) async {
      await _pumpHomeShell(tester);
      // 浮层代表"队列面板/登录弹层"这类 modal route(它压着首页内换页)
      unawaited(
        showDialog<void>(
          context: tester.element(find.byType(HomePage)),
          builder: (_) => const AlertDialog(title: Text('占位浮层')),
        ),
      );
      await tester.pumpAndSettle();
      expect(_livePopups(), isNotEmpty, reason: '前置: 浮层确实压在上面');
      expect(find.text('占位浮层'), findsOneWidget);

      playerBarActions.value!.onOpenDetail();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(_livePopups(), isEmpty, reason: '换页前必须先收掉所有浮层');
      expect(
        find.text('占位浮层'),
        findsNothing,
        reason: '浮层还开着 ⇒ 用户看到的就是"点封面画面不动"',
      );
      expect(
        AppSettings.instance.detailFace,
        'cover',
        reason: '详情面真的翻了一面(歌词 → 封面), 不是被浮层挡住的空动作',
      );

      await _disposeTree(tester);
    });

    testWidgets('播放条歌词键: 浮层先被收起, 歌词页才展开', (tester) async {
      await _pumpHomeShell(tester);
      // 搜索 tab 有搜索框: 歌词页展开后它整条消失, 用它当"内页真的换了"的观测点
      await tester.tap(
        find.descendant(of: navChromeFinder, matching: find.text('搜索')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(find.byType(TextField), findsWidgets);

      unawaited(
        showDialog<void>(
          context: tester.element(find.byType(HomePage)),
          builder: (_) => const AlertDialog(title: Text('占位浮层')),
        ),
      );
      await tester.pumpAndSettle();
      expect(_livePopups(), isNotEmpty);

      playerBarActions.value?.onToggleLyrics();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(_livePopups(), isEmpty, reason: '展开歌词前必须先收掉所有浮层');
      expect(find.text('占位浮层'), findsNothing);
      expect(
        find.byType(TextField),
        findsNothing,
        reason: '歌词页展开了 ⇒ 首页内视图真的换了(搜索框让位)',
      );

      await _disposeTree(tester);
    });
  });
}

/// 换掉整棵树让 HomePage 走 dispose(歌词页展开期有 120ms ticker, 不能留到用例结束)。
Future<void> _disposeTree(WidgetTester tester) async {
  try {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  } catch (_) {}
  expect(dismissAllPopups(), 0, reason: '收尾: 栈上不该再残留浮层');
}
