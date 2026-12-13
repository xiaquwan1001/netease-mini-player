/// 底部导航栏的「随滚动自动收起 / 上滑唤回」(2026-12-13 用户反馈 4)。
///
/// 用户原话:
/// > 我希望做成类似 Pili++ 那种: 只要用户在一个导航栏内容内往下滑动, 就把底部固定的
/// > 五个导航栏「搜索、推荐、关注、我的、设置」收起来, 给页面更大的空间; 用户上滑唤回。
///
/// 归属: 底栏由根壳层 `app_shell.dart` 的 `_PlayerBarChrome` 渲染(Navigator 之外),
/// 所以「听滚动、收 nav」这件事只能在这一层做; [content] 就是根 Navigator, 首页各 tab
/// 的列表通知会一路冒上来([NotificationListener] 只监听、不拦截, 返回 false)。
///
/// 边界(口径见 .pi/plans/feedback-20261213/PLAN.md §1.4):
///   · 只有 [nav] 参与收起; [bar](播放条)永远在场、高度不变;
///   · `nav == null`(二级页手机让位 / 键盘弹出 / 宽档左侧 Rail)时**零几何变化**;
///   · 方向判定只吃 [ScrollUpdateNotification.scrollDelta], 不新增 Timer/节流,
///     拖动、惯性、滚轮走同一条路径(惯性没有新的 Start 事件, 累计量照常延续);
///   · 只采信 `depth == 0` 的通知: 嵌套滚动(列表里的列表 / 页面里的面板)冒上来的
///     是别人那段内容的位移, 不该把本屏的底栏收走;
///   · 收起终态仍要在 nav 槽里留一条 `bottomChromeInset(viewPadding.bottom)` ——
///     nav 自己身上那份 SafeArea inset 随它一起被摘掉, 没人补就是三键导航机上
///     播放条被系统按钮压住。
library;

import 'package:material_ui/material_ui.dart';

import 'layout.dart' show bottomChromeInset;

/// 收起/唤回的累计位移阈值(dp)。
///
/// 一次滚动必须**同方向**累计到它才切换, 所以列表抖动(几 dp 的来回)不会把底栏
/// 抽来抽去; [kNavAutoHideTopSlack] 的「近顶」也用同一个 24 —— 与列表底部呼吸量
/// ([kListBottomBreathing]) 同量级, 不引入新的魔法数字。
const double kNavAutoHideThreshold = 24;

/// 距列表顶部多近算「近顶」(此时一律显示, 见 [navHiddenAfter])。
const double kNavAutoHideTopSlack = 24;

/// 收起/唤回的动画时长。
const Duration kNavAutoHideDuration = Duration(milliseconds: 180);

/// 方向状态机的唯一判定: 给定当前是否收起、同方向累计位移、是否近顶 ⇒ 目标状态。
///
/// 抽成纯函数是为了单测能直接钉住三条判据(下滑 ≥ 24 收起 / 上滑 ≥ 24 唤回 /
/// 近顶强制显示), 而不用去 pump 一棵滚动树; widget 里不许再写第二份判断。
bool navHiddenAfter({
  required bool currentHidden,
  required double accumulator,
  required bool nearTop,
}) {
  // 近顶一律显示: 列表已经到头了, 再往上拖也看不到新内容, 底栏该回来
  // (也顺带修掉「贴着顶部还留着收起态、整屏只剩内容」的观感)。
  if (nearTop) return false;
  if (accumulator >= kNavAutoHideThreshold) return true;
  if (accumulator <= -kNavAutoHideThreshold) return false;
  return currentHidden;
}

/// 把一次滚动位移并进同方向累计量: 反向的第一个位移从 0 重新起算。
///
/// 「反向」不清零而是从 0 起算, 是为了让「下滑 300 之后轻轻上滑 10」不至于立刻唤回
/// (必须先反向累计满阈值), 与 Material 的 AppBar 收起口径一致。
double advanceNavAccumulator(double current, double delta) {
  if (current == 0 || current.sign != delta.sign) return delta;
  return current + delta;
}

/// 内容区(通常是根 Navigator) + 常驻播放条 + **可收起**的底部导航。
///
/// 渲染: `Column(children: [Expanded(content), ?bar, 动画 nav])` ——
/// 与旧的 `Column(children: [content, ?bar, ?nav])` 上下顺序完全一致, 收起只是把
/// nav 那一条高度还给内容区。
class NavAutoHide extends StatefulWidget {
  const NavAutoHide({
    super.key,
    required this.content,
    this.bar,
    this.nav,
    this.resetKey,
  });

  /// 被 [Expanded] 包住的那一个(通常是根 Navigator)。
  final Widget content;

  /// 常驻播放条: 永远在场, 不参与收起。
  final Widget? bar;

  /// 底部导航: 可收起; null = 不渲染、不占位、也不监听滚动。
  final Widget? nav;

  /// 变化即复位为显示(换 tab 用; 投递方按 tab 缓存实例 ⇒ 只有真换 tab 才变)。
  final Object? resetKey;

  @override
  State<NavAutoHide> createState() => _NavAutoHideState();
}

class _NavAutoHideState extends State<NavAutoHide>
    with SingleTickerProviderStateMixin {
  /// 1 = 完全显示, 0 = 完全收起(初始就是显示)。
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: kNavAutoHideDuration,
    value: 1,
  );

  bool _hidden = false;

  /// 同方向累计位移, 见 [advanceNavAccumulator]。
  double _accumulator = 0;

  /// [ScrollUpdateNotification.scrollDelta] 缺失时的兜底(用 pixels 差)。
  double? _lastPixels;

  @override
  void initState() {
    super.initState();
    // 动画跑完那一帧 value 已经落到 0, 但 Offstage 的切换还差一次重建:
    // 状态回调里补一次 setState, 保证收起终态真正把 64dp 还给内容区。
    _controller.addStatusListener((_) => _onAnimationStatus());
  }

  void _onAnimationStatus() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  void didUpdateWidget(covariant NavAutoHide oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 换 tab(投递实例变)或导航从无到有(二级页返回 / 键盘收起)都算新场景:
    // 收起态是「这一屏的内容位置」的属性, 不该跨场景继承。
    final navAppeared = oldWidget.nav == null && widget.nav != null;
    if (widget.resetKey == oldWidget.resetKey && !navAppeared) return;
    _accumulator = 0;
    _lastPixels = null;
    _hidden = false;
    _controller.value = 1;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _applyHidden(bool hidden) {
    if (hidden == _hidden) return;
    _accumulator = 0;
    setState(() => _hidden = hidden);
    _controller.animateTo(
      hidden ? 0 : 1,
      duration: kNavAutoHideDuration,
      curve: Curves.easeOutCubic,
    );
  }

  /// 只监听、不拦截: 返回 false 让通知继续往上冒(RefreshIndicator/嵌套滚动照旧)。
  bool _onScrollNotification(ScrollNotification notification) {
    // depth > 0 说明这份通知已经穿过至少一层别的 Viewport(上面挂着嵌套滚动).
    // 那是弹层/内嵌列表在滑, 不是本屏内容, 采信它会把背后的底栏收走。
    if (notification.depth != 0) return false;
    // **被 push 上来的弹层(sheet/dialog)里的滚动 depth 仍是 0**: Flutter 只数
    // 通知穿过几层 Viewport, 弹层是另一条 route 不是嵌套 Viewport(reviewer P2-1)。
    // 只采信"本屏页面 route"里的滚动: 弹层内容本身是 [PopupRoute](及其它非 current
    // 的 route), 否则在队列面板里下滑会把**面板背后**的底栏收走, 面板关掉后
    // 用户看到一条无端消失的导航栏。
    final origin = notification.context;
    final route = origin == null ? null : ModalRoute.of(origin);
    if (route is PopupRoute) return false;
    if (route != null && !route.isCurrent) return false;
    if (notification.metrics.axis != Axis.vertical) return false;
    final metrics = notification.metrics;
    final pixels = metrics.pixels;
    final nearTop = pixels <= metrics.minScrollExtent + kNavAutoHideTopSlack;

    if (notification is ScrollStartNotification) {
      // 惯性滚动不会有第二次 Start: 累计量必须跨 Start 保留, 否则
      // 「一次甩动」会被拆成两段、两段都不满 24 就永远收不起来。
      _lastPixels = pixels;
      return false;
    }
    if (notification is ScrollEndNotification) {
      _accumulator = 0;
      _lastPixels = pixels;
      return false;
    }
    if (notification is! ScrollUpdateNotification) return false;

    final double delta =
        notification.scrollDelta ?? (pixels - (_lastPixels ?? pixels));
    _lastPixels = pixels;
    if (delta == 0 || !delta.isFinite) {
      if (nearTop) _applyHidden(false);
      return false;
    }
    _accumulator = advanceNavAccumulator(_accumulator, delta);
    final hidden = navHiddenAfter(
      currentHidden: _hidden,
      accumulator: _accumulator,
      nearTop: nearTop,
    );
    _applyHidden(hidden);
    return false;
  }

  /// 收起的 nav: 动画期按 [Align.heightFactor] 剪高, 收完 [Offstage] 彻底不占位。
  ///
  /// 收起期间 `IgnorePointer` + `ExcludeSemantics`: 60dp 的 InkWells 还在子树里,
  /// 不加这两层就是「看不见但点得到 / 读屏还念得出」。
  Widget _buildNav(Widget nav) {
    final collapsed = _hidden && !_controller.isAnimating;
    return IgnorePointer(
      ignoring: _hidden,
      child: ExcludeSemantics(
        excluding: _hidden,
        child: Offstage(
          offstage: collapsed,
          child: ClipRect(
            child: Align(
              alignment: Alignment.topCenter,
              heightFactor: _controller.value,
              child: nav,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final nav = widget.nav;
    final bar = widget.bar;
    // 没有底部导航(二级页 / 键盘 / 宽档 Rail): 与旧壳层逐像素一致, 不监听滚动。
    if (nav == null) {
      if (bar == null) return widget.content;
      return Column(
        children: [
          Expanded(child: widget.content),
          bar,
        ],
      );
    }
    // nav 自己那份 SafeArea 让出的系统 inset(手势机 4 / 三键机 48)。收起后 nav
    // 整条不占位, inset 也跟着没了 —— 槽底补回同样一条, 否则屏底内容(播放条)
    // 就落到系统手势区/三键按钮底下。
    final systemInset = bottomChromeInset(
      MediaQuery.viewPaddingOf(context).bottom,
    );
    return Column(
      children: [
        Expanded(
          child: NotificationListener<ScrollNotification>(
            onNotification: _onScrollNotification,
            child: widget.content,
          ),
        ),
        ?bar,
        _buildNav(nav),
        // 高度随收起动画从 0 涨到 inset(与 nav 的 heightFactor 互补), 终态正好
        // 把系统 inset 那一条留在屏幕上。
        SizedBox(height: systemInset * (1 - _controller.value)),
      ],
    );
  }
}
