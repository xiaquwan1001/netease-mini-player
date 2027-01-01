// 底部导航「随滚动收起 / 上滑唤回」的回归(2026-12-13 用户反馈 4)。
//
// 口径见 lib/src/nav_autohide.dart 与 .pi/plans/feedback-20261213/PLAN.md §1.4:
//   · 内容同方向累计下滑 >= 24dp ⇒ 收起; 上滑 >= 24dp ⇒ 唤回; 近顶一律显示;
//   · 收起只吃掉 nav 那一条, 播放条不参与(高度不变);
//   · resetKey 变(换 tab)立即复位为显示; nav == null 时零几何变化;
//   · 只监听不拦截滚动通知: 一次点击不会把底栏顶掉。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_shell.dart';
import 'package:minincm/src/nav_autohide.dart';
import 'package:minincm/src/player_bar.dart';
import 'package:minincm/src/playback.dart';

/// 被测导航(真实壳层里是 NavigationBar, 这里用等高的小盒子: 收起的判据是几何,
/// 不是某个 Material 组件的内部结构)。
const double kStubNavHeight = 64;
const double kStubBarHeight = 56;
const Key navKey = Key('stub-nav');
const Key barKey = Key('stub-bar');

Widget _nav() => const SizedBox(
  key: navKey,
  height: kStubNavHeight,
  child: Center(child: Text('nav')),
);

Widget _bar() => const SizedBox(
  key: barKey,
  height: kStubBarHeight,
  child: Center(child: Text('bar')),
);

/// 200 行列表 = 可滚动的 content(与首页 tab 里的列表同形)。
Widget _list({ScrollController? controller}) => ListView.builder(
  controller: controller,
  itemExtent: 56,
  itemCount: 200,
  itemBuilder: (context, i) =>
      SizedBox(height: 56, child: Center(child: Text('行 $i'))),
);

Widget _host({
  Widget? nav,
  Widget? bar,
  Object? resetKey = 'tab-1',
  ScrollController? controller,
}) => MaterialApp(
  home: Scaffold(
    body: NavAutoHide(
      content: _list(controller: controller),
      bar: bar,
      nav: nav,
      resetKey: resetKey,
    ),
  ),
);

/// 收起态的 nav 落在 offstage 子树里, 默认 finder 会跳过它 ⇒ 判据一律 skipOffstage: false。
Finder _navAncestor(Finder matching) => find.ancestor(
  of: find.byKey(navKey, skipOffstage: false),
  matching: matching,
);

/// nav 是否处于收起终态(子树被 [Offstage] 摘掉, 高度真归 0)。
bool _navOffstage(WidgetTester tester) {
  final finder = _navAncestor(find.byType(Offstage, skipOffstage: false));
  expect(finder, findsWidgets, reason: '收起态必须用 Offstage 彻底不占位');
  return tester.widget<Offstage>(finder.first).offstage;
}

/// 内容区(列表)高度 = 屏幕高 - 仍然占位的底部条。
double _contentHeight(WidgetTester tester) =>
    tester.getSize(find.byType(ListView)).height;

/// 面板/内嵌列表: 外层是可滚列表, 第一项里再嵌一个纵向列表(它向上冒的通知
/// 会穿过外层 Viewport ⇒ `ScrollNotification.depth == 1`)。
const Key panelListKey = Key('panel-list');
const Key outerListKey = Key('outer-list');

Widget _nestedList() => ListView.builder(
  key: outerListKey,
  itemCount: 20,
  itemBuilder: (context, i) => i == 0
      ? SizedBox(
          height: 200,
          child: ListView.builder(
            key: panelListKey,
            itemExtent: 56,
            itemCount: 40,
            itemBuilder: (context, j) => Center(child: Text('面板行 $j')),
          ),
        )
      : SizedBox(height: 56, child: Center(child: Text('外层 $i'))),
);

void _useScreen(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  group('方向状态机(纯函数)', () {
    test('下滑累计 >= 24 收起, 上滑累计 >= 24 唤回, 中间抖动维持现状', () {
      expect(
        navHiddenAfter(currentHidden: false, accumulator: 24, nearTop: false),
        isTrue,
      );
      expect(
        navHiddenAfter(currentHidden: true, accumulator: 23.9, nearTop: false),
        isTrue,
        reason: '不到阈值的反向位移不该把底栏抽回来',
      );
      expect(
        navHiddenAfter(currentHidden: true, accumulator: -24, nearTop: false),
        isFalse,
      );
      expect(
        navHiddenAfter(currentHidden: false, accumulator: -100, nearTop: false),
        isFalse,
      );
    });

    test('近顶强制显示, 哪怕累计量早就过了收起阈值', () {
      expect(
        navHiddenAfter(currentHidden: true, accumulator: 500, nearTop: true),
        isFalse,
      );
    });

    test('反向位移从 0 重新起算(不吃上一次同方向的累计)', () {
      expect(advanceNavAccumulator(300, -5), -5);
      expect(advanceNavAccumulator(-30, 8), 8);
      expect(advanceNavAccumulator(10, 5), 15);
    });
  });

  group('顶部筛选与底部导航', () {
    const header = SizedBox(height: 48, child: Text('筛选'));
    Widget screen({
      required ScrollController controller,
      bool active = true,
      bool reduceMotion = false,
      int count = 100,
    }) => MaterialApp(
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(disableAnimations: reduceMotion),
          child: NavAutoHide(
            nav: _nav(),
            bar: _bar(),
            resetKey: active,
            content: TickerMode(
              enabled: active,
              child: AutoHideHeader(
                header: header,
                child: ListView.builder(
                  controller: controller,
                  itemExtent: 48,
                  itemCount: count,
                  itemBuilder: (_, i) => Text('行 $i'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    testWidgets('上下反向滑出, 每帧同时让出高度, 中途反向不卡顿', (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(screen(controller: controller));
      Rect listRect() => tester.getRect(find.byType(ListView));
      final before = listRect();
      controller.jumpTo(200);
      await tester.pump();
      await tester.pump(kNavAutoHideDuration ~/ 3);
      final during = listRect();
      expect(during.top, allOf(greaterThan(0), lessThan(before.top)));
      expect(during.bottom, greaterThan(before.bottom));
      expect(during.bottom, lessThan(before.bottom + kStubNavHeight));
      expect(
        (during.bottom - before.bottom) / kStubNavHeight,
        closeTo(1 - during.top / before.top, 0.001),
      );
      expect(tester.getTopLeft(find.byWidget(header)).dy, lessThan(0));
      expect(tester.getSize(find.byKey(barKey)).height, kStubBarHeight);
      controller.jumpTo(130);
      await tester.pumpAndSettle();
      expect(listRect(), before);
      expect(controller.offset, 130);
    });

    testWidgets('临界短列表收起后不再可滚: 不能把两端操作永久藏掉', (tester) async {
      _useScreen(tester, const Size(400, 600));
      final controller = ScrollController();
      addTearDown(controller.dispose);
      // 480 介于 432(初始视口) 与 544(完全收起后)之间。
      await tester.pumpWidget(screen(controller: controller, count: 10));
      final before = _contentHeight(tester);
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(_contentHeight(tester), before);
      expect(controller.position.extentAfter, 0, reason: '不能反复把末行推出视口');
      expect(find.byWidget(header), findsOneWidget);
      expect(_navOffstage(tester), isFalse);
    });

    testWidgets('窗口变高后列表不可滚, 无需额外手势就能找回上下栏', (tester) async {
      _useScreen(tester, const Size(400, 600));
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(screen(controller: controller, count: 16));
      controller.jumpTo(180);
      await tester.pumpAndSettle();
      expect(find.byWidget(header), findsNothing);
      expect(_navOffstage(tester), isTrue);
      tester.view.physicalSize = const Size(400, 1024);
      await tester.pumpAndSettle();
      expect(controller.position.maxScrollExtent, 0);
      expect(find.byWidget(header), findsOneWidget);
      expect(_navOffstage(tester), isFalse);
    });

    testWidgets('保持列表状态的后台 tab 不干扰前台导航, 回来时筛选可用', (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(screen(controller: controller));
      controller.jumpTo(150);
      await tester.pumpAndSettle();
      expect(find.byWidget(header), findsNothing);
      await tester.pumpWidget(screen(controller: controller, active: false));
      controller.jumpTo(300);
      await tester.pumpAndSettle();
      expect(_navOffstage(tester), isFalse);
      await tester.pumpWidget(screen(controller: controller));
      await tester.pumpAndSettle();
      expect(find.byWidget(header), findsOneWidget);
      expect(controller.offset, 300);
    });

    testWidgets('减少动态效果: 无中间帧, 一次 pump 让出两条高度', (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        screen(controller: controller, reduceMotion: true),
      );
      final initial = _contentHeight(tester);
      controller.jumpTo(120);
      await tester.pump();
      expect(_contentHeight(tester), initial + 48 + kStubNavHeight);
      controller.jumpTo(0);
      await tester.pump();
      expect(_contentHeight(tester), initial);
    });
  });

  group('NavAutoHide 几何', () {
    testWidgets('初始显示: 内容让出 nav 的高度', (tester) async {
      _useScreen(tester, const Size(400, 800));
      await tester.pumpWidget(_host(nav: _nav()));
      await tester.pumpAndSettle();
      expect(_contentHeight(tester), 800 - kStubNavHeight);
      expect(_navOffstage(tester), isFalse);
    });

    testWidgets('下滑 >= 24dp: nav 收起、高度归 0, 内容区变高', (tester) async {
      _useScreen(tester, const Size(400, 800));
      await tester.pumpWidget(_host(nav: _nav()));
      await tester.pumpAndSettle();

      await tester.drag(find.byType(ListView), const Offset(0, -120));
      await tester.pumpAndSettle();

      expect(_navOffstage(tester), isTrue, reason: '下滑后底栏必须收起');
      expect(_contentHeight(tester), 800, reason: '收起后要把 nav 那 64dp 还给内容区');
      // 看不见也不许点: 收起期间 InkWell 还在子树里
      final ignore = tester.widget<IgnorePointer>(
        _navAncestor(find.byType(IgnorePointer, skipOffstage: false)).first,
      );
      expect(ignore.ignoring, isTrue);
      final semantics = tester.widget<ExcludeSemantics>(
        _navAncestor(find.byType(ExcludeSemantics, skipOffstage: false)).first,
      );
      expect(semantics.excluding, isTrue);
    });

    testWidgets('小幅位移(< 24dp)不收起(阴性控制)', (tester) async {
      _useScreen(tester, const Size(400, 800));
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(_host(nav: _nav(), controller: controller));
      await tester.pumpAndSettle();

      // jumpTo 也走 ScrollUpdateNotification, 位移确定(不受 touch slop 干扰)
      controller.jumpTo(kNavAutoHideThreshold - 4);
      await tester.pumpAndSettle();
      expect(_navOffstage(tester), isFalse, reason: '不到 24dp 不该收起');
      expect(_contentHeight(tester), 800 - kStubNavHeight);
    });

    testWidgets('上滑 >= 24dp: nav 唤回, 内容区退回原高', (tester) async {
      _useScreen(tester, const Size(400, 800));
      await tester.pumpWidget(_host(nav: _nav()));
      await tester.pumpAndSettle();

      await tester.drag(find.byType(ListView), const Offset(0, -200));
      await tester.pumpAndSettle();
      expect(_navOffstage(tester), isTrue);

      await tester.drag(find.byType(ListView), const Offset(0, 120));
      await tester.pumpAndSettle();
      expect(_navOffstage(tester), isFalse, reason: '上滑必须唤回底栏');
      expect(_contentHeight(tester), 800 - kStubNavHeight);
    });

    testWidgets('回到列表顶部(pixels <= min + 24): 强制显示', (tester) async {
      _useScreen(tester, const Size(400, 800));
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(_host(nav: _nav(), controller: controller));
      await tester.pumpAndSettle();

      await tester.drag(find.byType(ListView), const Offset(0, -200));
      await tester.pumpAndSettle();
      expect(_navOffstage(tester), isTrue);

      // 拉回顶部: 近顶一票否决「收起」
      await tester.drag(find.byType(ListView), const Offset(0, 400));
      await tester.pumpAndSettle();
      expect(controller.offset, lessThanOrEqualTo(kNavAutoHideTopSlack));
      expect(_navOffstage(tester), isFalse, reason: '近顶必须强制显示');
    });

    testWidgets('只点击不滚动: nav 一直显示(阴性控制)', (tester) async {
      _useScreen(tester, const Size(400, 800));
      await tester.pumpWidget(_host(nav: _nav()));
      await tester.pumpAndSettle();

      await tester.tap(find.text('行 3'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(_navOffstage(tester), isFalse, reason: '一次 tap 不该收起底栏');
      expect(_contentHeight(tester), 800 - kStubNavHeight);
    });

    testWidgets('resetKey 变化(换 tab): 立即复位为显示', (tester) async {
      _useScreen(tester, const Size(400, 800));
      await tester.pumpWidget(_host(nav: _nav(), resetKey: 'tab-1'));
      await tester.pumpAndSettle();

      await tester.drag(find.byType(ListView), const Offset(0, -200));
      await tester.pumpAndSettle();
      expect(_navOffstage(tester), isTrue);

      await tester.pumpWidget(_host(nav: _nav(), resetKey: 'tab-2'));
      await tester.pump();
      expect(_navOffstage(tester), isFalse, reason: '换 tab 后底栏不该沿用收起态');
      expect(_contentHeight(tester), 800 - kStubNavHeight);
    });

    testWidgets('导航从无到有(二级页返回 / 键盘收起): 复位为显示', (tester) async {
      _useScreen(tester, const Size(400, 800));
      await tester.pumpWidget(_host(nav: _nav()));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView), const Offset(0, -200));
      await tester.pumpAndSettle();
      expect(_navOffstage(tester), isTrue);

      // 键盘弹出 / 二级页: 壳层传 nav == null
      await tester.pumpWidget(_host());
      await tester.pumpAndSettle();
      expect(_contentHeight(tester), 800);

      await tester.pumpWidget(_host(nav: _nav()));
      await tester.pumpAndSettle();
      expect(_navOffstage(tester), isFalse, reason: '回到有导航的屏不该沿用收起态');
      expect(_contentHeight(tester), 800 - kStubNavHeight);
    });

    testWidgets('播放条不参与收起: 收起前后高度/位置一致', (tester) async {
      _useScreen(tester, const Size(400, 800));
      await tester.pumpWidget(_host(nav: _nav(), bar: _bar()));
      await tester.pumpAndSettle();
      expect(_contentHeight(tester), 800 - kStubNavHeight - kStubBarHeight);

      await tester.drag(find.byType(ListView), const Offset(0, -200));
      await tester.pumpAndSettle();

      expect(_navOffstage(tester), isTrue);
      final bar = tester.getRect(find.byKey(barKey));
      expect(bar.height, kStubBarHeight, reason: '播放条不参与收起');
      expect(
        _contentHeight(tester),
        800 - kStubBarHeight,
        reason: '收起只把 nav 那条还给内容区',
      );
    });

    testWidgets('nav == null: 不占位、不监听(与旧 Column 几何一致)', (tester) async {
      _useScreen(tester, const Size(400, 800));
      // ListView 自己/框架内部本来就挂着滚动监听: 判据是「有 nav 时才多一层」
      int scrollListeners() => tester
          .widgetList(
            find.ancestor(
              of: find.byType(ListView),
              matching: find.byType(NotificationListener<ScrollNotification>),
            ),
          )
          .length;

      await tester.pumpWidget(_host());
      await tester.pumpAndSettle();
      expect(_contentHeight(tester), 800);
      final withoutNav = scrollListeners();

      await tester.pumpWidget(_host(nav: _nav()));
      await tester.pumpAndSettle();
      expect(
        scrollListeners(),
        withoutNav + 1,
        reason: '有 nav 才该挂收起用的滚动监听(判据自身能红)',
      );

      await tester.pumpWidget(_host());
      await tester.pumpAndSettle();
      expect(scrollListeners(), withoutNav, reason: '没有 nav 就不该为了收起去监听滚动');

      await tester.drag(find.byType(ListView), const Offset(0, -200));
      await tester.pumpAndSettle();
      expect(_contentHeight(tester), 800, reason: '没有 nav 就没有可收起的东西');
    });

    testWidgets('nav == null 但 bar 在场: 播放条仍贴着列底', (tester) async {
      _useScreen(tester, const Size(400, 800));
      await tester.pumpWidget(_host(bar: _bar()));
      await tester.pumpAndSettle();
      expect(_contentHeight(tester), 800 - kStubBarHeight);
      expect(tester.getRect(find.byKey(barKey)).bottom, 800);
    });
  });

  // 收起终态把 nav 整条摘掉, 它身上那份 SafeArea(viewPadding.bottom) 也一起没了;
  // 不补回来就是「三键导航机的播放条落到系统返回/主页按钮底下」(reviewer P1-2)。
  group('收起后的系统底部 inset', () {
    testWidgets('三键导航(inset=48): nav 消失, 但屏底仍让出 48dp', (tester) async {
      _useScreen(tester, const Size(400, 800));
      tester.view.viewPadding = const FakeViewPadding(bottom: 48);
      addTearDown(tester.view.resetViewPadding);
      await tester.pumpWidget(_host(nav: _nav(), bar: _bar()));
      await tester.pumpAndSettle();
      expect(_contentHeight(tester), 800 - kStubNavHeight - kStubBarHeight);

      await tester.drag(find.byType(ListView), const Offset(0, -200));
      await tester.pumpAndSettle();

      expect(_navOffstage(tester), isTrue, reason: '下滑仍然照常收起');
      expect(
        tester.getRect(find.byKey(barKey)).bottom,
        800 - 48,
        reason: '播放条底边必须让出整条 48dp 系统按钮区',
      );
      expect(
        _contentHeight(tester),
        800 - kStubBarHeight - 48,
        reason: '收起只吃掉 nav 的那 64dp, 系统 inset 那一条仍占位',
      );
    });

    testWidgets('手势机(inset=24): 收起后只让出 4dp', (tester) async {
      _useScreen(tester, const Size(400, 800));
      tester.view.viewPadding = const FakeViewPadding(bottom: 24);
      addTearDown(tester.view.resetViewPadding);
      await tester.pumpWidget(_host(nav: _nav(), bar: _bar()));
      await tester.pumpAndSettle();

      await tester.drag(find.byType(ListView), const Offset(0, -200));
      await tester.pumpAndSettle();

      expect(_navOffstage(tester), isTrue);
      expect(
        tester.getRect(find.byKey(barKey)).bottom,
        800 - 4,
        reason: '手势区只留 visual 呼吸量(bottomChromeInset 的口径)',
      );
    });

    testWidgets('还原 inset 后收起终态重新贴底(阴性控制)', (tester) async {
      _useScreen(tester, const Size(400, 800));
      await tester.pumpWidget(_host(nav: _nav(), bar: _bar()));
      await tester.pumpAndSettle();

      await tester.drag(find.byType(ListView), const Offset(0, -200));
      await tester.pumpAndSettle();

      expect(_navOffstage(tester), isTrue);
      expect(
        tester.getRect(find.byKey(barKey)).bottom,
        800,
        reason: '没有系统 inset 时收起态必须逐像素贴底(旧行为)',
      );
    });
  });

  // 弹层(队列面板/对话框里的列表)与嵌套滚动都冒同一个 NotificationListener;
  // 采信 depth > 0 的通知就会把**背后**那一屏的底栏收走(reviewer P2-1)。
  group('嵌套滚动(depth > 0)', () {
    testWidgets('面板内列表下滑: 背后的底栏不动', (tester) async {
      _useScreen(tester, const Size(400, 800));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NavAutoHide(
              content: _nestedList(),
              nav: _nav(),
              resetKey: 'tab-1',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byKey(outerListKey)).height,
        800 - kStubNavHeight,
      );

      await tester.drag(find.byKey(panelListKey), const Offset(0, -200));
      await tester.pumpAndSettle();

      expect(_navOffstage(tester), isFalse, reason: '面板(深度 1)里的滑动不该收掉背后的底栏');
      expect(
        tester.getSize(find.byKey(outerListKey)).height,
        800 - kStubNavHeight,
      );
    });

    testWidgets('同一屏的外层列表下滑: 照常收起(阴性控制)', (tester) async {
      _useScreen(tester, const Size(400, 800));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NavAutoHide(
              content: _nestedList(),
              nav: _nav(),
              resetKey: 'tab-1',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.drag(find.text('外层 1'), const Offset(0, -200));
      await tester.pumpAndSettle();

      expect(_navOffstage(tester), isTrue, reason: 'depth == 0 的本屏滚动必须照旧能收起');
    });
  });

  // 被 push 上来的弹层(sheet/dialog)不在本页 Viewport 之下 ⇒ 它里面的滚动
  // depth 仍是 0, 只能靠 route 判定隔离(reviewer P2-1 的真实场景: 队列面板)。
  // 注意: 测试必须复现**真实壳层结构** —— NavAutoHide 包的是 Navigator,
  // 弹层是 Navigator 内部的一条 route(所以通知会冒到监听器上)。
  group('独立 route 弹层', () {
    Widget shellHost(GlobalKey<NavigatorState> navigatorKey) => MaterialApp(
      home: Scaffold(
        body: NavAutoHide(
          content: Navigator(
            key: navigatorKey,
            onGenerateRoute: (_) =>
                MaterialPageRoute<void>(builder: (_) => _list()),
          ),
          nav: _nav(),
          resetKey: 'tab-1',
        ),
      ),
    );

    testWidgets('队列面板里下滑: 背后的底栏不动', (tester) async {
      _useScreen(tester, const Size(400, 800));
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(shellHost(navigatorKey));
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byKey(navKey)).height, kStubNavHeight);

      showModalBottomSheet<void>(
        context: navigatorKey.currentState!.overlay!.context,
        builder: (_) => SizedBox(
          height: 400,
          child: ListView.builder(
            key: panelListKey,
            itemExtent: 56,
            itemCount: 40,
            itemBuilder: (context, i) => Center(child: Text('面板行 $i')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.drag(find.byKey(panelListKey), const Offset(0, -200));
      await tester.pumpAndSettle();

      expect(
        _navOffstage(tester),
        isFalse,
        reason: '弹层(另一条 route)里的滑动不该收掉背后的底栏',
      );
      expect(
        tester.getSize(find.byKey(navKey, skipOffstage: false)).height,
        kStubNavHeight,
      );
    });

    testWidgets('弹层关闭后本页照旧可收起(阴性控制)', (tester) async {
      _useScreen(tester, const Size(400, 800));
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(shellHost(navigatorKey));
      await tester.pumpAndSettle();
      showModalBottomSheet<void>(
        context: navigatorKey.currentState!.overlay!.context,
        builder: (_) => const SizedBox(height: 200),
      );
      await tester.pumpAndSettle();
      navigatorKey.currentState!.pop();
      await tester.pumpAndSettle();

      await tester.drag(find.byType(ListView), const Offset(0, -200));
      await tester.pumpAndSettle();

      expect(_navOffstage(tester), isTrue);
    });
  });

  group('壳层接线(PlayerBarHost)', () {
    PlayerBarActions stubActions() => PlayerBarActions(
      onSeekStart: (_) {},
      onSeekChanging: (_) {},
      onSeekEnd: (_) {},
      onToggleLyrics: () {},
      onOpenDetail: () {},
      onToggleLike: () {},
      onCycleMode: () {},
      onOpenQueue: () {},
      onToggle: () {},
      onPrevious: () {},
      onNext: () {},
    );

    PlayerBarData stubData() => PlayerBarData(
      player: PlayerView.empty,
      current: null,
      liked: false,
      queueIndex: 1,
      queueLength: 1,
      dragMax: null,
      dragMs: null,
    );

    tearDown(() {
      playerBarSlot.value = null;
      playerBarData.value = null;
      playerBarActions.value = null;
    });

    testWidgets('根壳层: 下滑收起 NavigationBar, 播放条仍在原高', (tester) async {
      _useScreen(tester, const Size(400, 800));
      playerBarActions.value = stubActions();
      playerBarData.value = stubData();
      playerBarSlot.value = NavigationBar(
        selectedIndex: 1,
        onDestinationSelected: (_) {},
        destinations: const [
          NavigationDestination(icon: Icon(Icons.search), label: '搜索'),
          NavigationDestination(icon: Icon(Icons.explore), label: '推荐'),
          NavigationDestination(icon: Icon(Icons.person), label: '我的'),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) =>
              PlayerBarHost(content: child ?? const SizedBox.shrink()),
          home: Scaffold(body: _list()),
        ),
      );
      await tester.pumpAndSettle();

      final barHeight = tester.getSize(find.byType(MiniPlayerBar)).height;
      expect(find.byType(NavigationBar), findsOneWidget);

      await tester.drag(find.byType(ListView), const Offset(0, -200));
      await tester.pumpAndSettle();

      final navOffstage = tester
          .widgetList<Offstage>(
            find.ancestor(
              of: find.byType(NavigationBar, skipOffstage: false),
              matching: find.byType(Offstage, skipOffstage: false),
            ),
          )
          .any((o) => o.offstage);
      expect(navOffstage, isTrue, reason: '壳层必须把 nav 接入 NavAutoHide');
      expect(find.byType(MiniPlayerBar), findsOneWidget);
      expect(
        tester.getSize(find.byType(MiniPlayerBar)).height,
        barHeight,
        reason: '收起导航不该改变播放条高度',
      );
    });
  });
}
