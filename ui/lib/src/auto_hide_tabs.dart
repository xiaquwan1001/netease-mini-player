import 'package:material_ui/material_ui.dart';

import 'nav_autohide.dart';

/// AppBar 的 TabBar + TabBarView 的共用壳。
///
/// TabBar 放到 body 后仍由 [DefaultTabController] 管理原生指示器、横滑和联动；
/// 只把 TabBar 作为 [AutoHideHeader] 的 header，因此纵向列表滚动时不必改动各页。
/// TabBarView 中列表的纵向通知比普通列表多一层，故传 [scrollDepth] 为 1。
class AutoHideTabs extends StatelessWidget {
  const AutoHideTabs({super.key, required this.tabBar, required this.children});

  final TabBar tabBar;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => AutoHideTabHeader(
    scrollDepth: 1,
    // 移出 AppBar 后仍需避开横屏刘海。上下安全区由标题栏和各页正文负责。
    header: SafeArea(top: false, bottom: false, child: tabBar),
    child: TabBarView(children: children),
  );
}

/// 页签和页内筛选条都在换页时复位，保留正文的滚动位置和异步加载状态。
class AutoHideTabHeader extends StatelessWidget {
  const AutoHideTabHeader({
    super.key,
    required this.header,
    required this.child,
    this.resetKey,
    this.scrollDepth = 0,
  });

  final Widget header;
  final Widget child;
  final Object? resetKey;
  final int scrollDepth;

  @override
  Widget build(BuildContext context) {
    final controller = DefaultTabController.of(context);
    return ListenableBuilder(
      listenable: controller,
      child: child,
      builder: (context, child) => AutoHideHeader(
        resetKey: (controller.index, resetKey),
        scrollDepth: scrollDepth,
        header: header,
        child: child!,
      ),
    );
  }
}
