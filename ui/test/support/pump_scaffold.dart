// 四象限夹具: 一次 pump 把「系统 inset × 字号」两个维度摊开。
//
// 为什么需要(回归考古 §3/§6, 见 .pi/plans/golden-line-20261213/REGRESSION-ARCHAEOLOGY.md):
//   · 艺人页 tab 头空白(2026-12-09 引入 / 12-12 修): 状态栏高度被 pinned SliverAppBar
//     与内层 ListView 各吃一次。当时**所有**夹具都是 `padding = 0`, 于是「多出来的一条
//     37dp 空白」在测试里几何上根本不存在 —— 夹具把「看不见」当成了「不存在」。
//   · golden 夹具把 CJK 字体只挂 theme、字号按 1.0 取景, 大字号下的换行/挤占同理测不到;
//     分页夹具则恒注入满页(§8), 判据被夹具钉成恒真。
//   所以判据不能只是「再加一条断言」, 而是同一页面必须在 (inset 0|37) × (字号 1.0|1.625)
//   四种组合下各被渲染一次, 用例再读几何值做正向断言(见 test/inset_quadrant_test.dart)。
//
// 口径与 golden_pages_test / narrow_width_audit_test 对齐:
//   · 字号走 MediaQuery.textScaler(而不是 platformDispatcher.textScaleFactorTestValue),
//     因为要把 push 出来的路由页也包进去;
//   · devicePixelRatio 固定 1.0(逻辑像素 == 物理像素), 断言里的数字就直接是 dp。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

/// 把 [child] 作为 `home` 铺到 [size] 的视口上, 并注入 [insets] 与 [textScaler]。
///
/// [insets] 同时写进 `padding` 与 `viewPadding`: 前者是 `SafeArea`/`Scaffold`/`AppBar`
/// 的取用口径, 后者是滚动体(`ScrollView.buildSlivers`)自动补 padding 的口径 —— 当年
/// 那条双算正是两条口径叠在一起。
///
/// 不调用 `pumpAndSettle`: 页面里有无限动画(长标题跑马灯/加载圈), settle 会超时;
/// 固定帧数推进同时保证每次运行落在同一动画相位。
Future<void> pumpScaffold(
  WidgetTester tester,
  Widget child, {
  EdgeInsets insets = EdgeInsets.zero,
  double textScaler = 1.0,
  Size size = const Size(360, 640),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      // 必须放 MaterialApp.builder(它包住 Navigator), 不能只包 home:
      // 只包 home 管不到 push 出来的路由页(歌单详情就是这么进去的), 那些页会退回
      // padding = 0 / 字号 1.0 —— 与 golden 夹具同一个坑。
      builder: (context, navigatorChild) => MediaQuery(
        data: MediaQueryData(
          size: size,
          padding: insets,
          viewPadding: insets,
          textScaler: TextScaler.linear(textScaler),
        ),
        child: navigatorChild!,
      ),
      home: child,
    ),
  );
  await pumpFrames(tester);
}

/// 有界推进若干帧(默认 600ms), 用于等路由转场/假 future 落位。
Future<void> pumpFrames(WidgetTester tester, {int frames = 12}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}
