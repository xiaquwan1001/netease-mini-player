/// 顶部分类/筛选与底部导航共用滚动判定和高度动画。每条只监听自己负责的内容:
/// 底部是根 Navigator, 顶部通常是同页列表, 也可以是 TabBarView 内的列表。
/// 两者互不依赖: 宽屏左侧 Rail、手机二级页、键盘在场都没有底栏, 顶栏仍可收起。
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
class NavAutoHide extends StatelessWidget {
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

  /// 变化即复位为显示。由首页在切换 tab 或更换搜索结果时更新。
  final Object? resetKey;

  @override
  Widget build(BuildContext context) {
    final navigation = nav;
    if (navigation == null) {
      if (bar == null) return content;
      return Column(
        children: [
          Expanded(child: content),
          ?bar,
        ],
      );
    }
    return _ScrollChrome(
      strip: navigation,
      bottom: true,
      bar: bar,
      resetKey: resetKey,
      child: content,
    );
  }
}

/// 固定在列表上方的筛选条。仅 [child] 中的纵向滚动可收起它, 横滑 [header]
/// 不影响列表。等价于 Column(header, Expanded(child)), 须有确定的可用高度。
class AutoHideHeader extends StatelessWidget {
  const AutoHideHeader({
    super.key,
    required this.header,
    required this.child,
    this.resetKey,
    this.scrollDepth = 0,
  });

  final Widget header;
  final Widget child;

  /// 换内容立即显示, 不因普通重建或追加分页而复位。
  final Object? resetKey;

  /// 普通列表为 0; TabBarView 的横向 Viewport 会让里面的列表多一层。
  final int scrollDepth;

  @override
  Widget build(BuildContext context) => _ScrollChrome(
    strip: header,
    resetKey: resetKey,
    scrollDepth: scrollDepth,
    child: child,
  );
}

class _ScrollChrome extends StatefulWidget {
  const _ScrollChrome({
    required this.strip,
    required this.child,
    required this.resetKey,
    this.bottom = false,
    this.bar,
    this.scrollDepth = 0,
  });

  final Widget strip;
  final Widget child;
  final Object? resetKey;
  final bool bottom;
  final Widget? bar;
  final int scrollDepth;

  @override
  State<_ScrollChrome> createState() => _ScrollChromeState();
}

class _ScrollChromeState extends State<_ScrollChrome>
    with SingleTickerProviderStateMixin {
  late final _visibility = AnimationController(
    vsync: this,
    duration: kNavAutoHideDuration,
    value: 1,
  );

  final _stripKey = GlobalKey();
  bool _hidden = false;
  double _accumulator = 0;
  double? _lastPixels;
  bool _reduceMotion = false;
  // 根壳层下可能同时有多张列表。只跟踪收起栏的视口, 不持有已销毁的页面。
  WeakReference<BuildContext>? _source;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    // IndexedStack 保留未选页及其滚动位置; 回来时筛选条应重新可用。
    if (!TickerMode.valuesOf(context).enabled) _reset();
  }

  @override
  void didUpdateWidget(_ScrollChrome oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.resetKey != oldWidget.resetKey) _reset();
  }

  void _reset() {
    _lastPixels = null;
    _accumulator = 0;
    _source = null;
    _hidden = false;
    _visibility.value = 1;
  }

  @override
  void dispose() {
    _visibility.dispose();
    super.dispose();
  }

  void _applyHidden(bool hidden, BuildContext? source) {
    if (hidden == _hidden) return;
    _hidden = hidden;
    _source = hidden && source != null ? WeakReference(source) : null;
    _accumulator = 0;
    _visibility.animateTo(
      hidden ? 0 : 1,
      duration: _reduceMotion ? Duration.zero : kNavAutoHideDuration,
      curve: Curves.easeOutCubic,
    );
  }

  // 弹层是独立 route 而非嵌套 Viewport, depth 也可能为 0。不要让面板内的滚动
  // 或未选中页面的惯性动画改变背后/当前页的导航。
  bool _accept(int depth, ScrollMetrics metrics, BuildContext? origin) {
    if (depth != widget.scrollDepth || metrics.axis != Axis.vertical) {
      return false;
    }
    if (origin == null) return true;
    if (!TickerMode.getValuesNotifier(origin).value.enabled) return false;
    final route = ModalRoute.of(origin);
    return route is! PopupRoute && (route == null || route.isCurrent);
  }

  // 同一列表可能同时收起两条(分类 + 底栏, 或页签 + 地区)。只在即将收起时
  // 合计实际还占用的高度。否则短列表会被新视口挤回顶部, 重新展开又遮住末行。
  bool _hasRoom(ScrollNotification n) {
    var remaining = n.metrics.maxScrollExtent - n.metrics.minScrollExtent;
    var strip = n.context?.findAncestorStateOfType<_ScrollChromeState>();
    while (strip != null) {
      final height = strip._stripKey.currentContext?.size?.height ?? 0;
      final inset = strip.widget.bottom
          ? bottomChromeInset(MediaQuery.viewPaddingOf(strip.context).bottom)
          : 0.0;
      remaining -= (height - inset).clamp(0.0, height);
      // TabBarView 里冒出的通知深度为 1, 不再由根部 depth 0 的底栏处理。
      if (strip.widget.scrollDepth > 0) break;
      strip = strip.context.findAncestorStateOfType<_ScrollChromeState>();
    }
    return remaining > kNavAutoHideTopSlack;
  }

  bool _onMetrics(ScrollMetricsNotification n) {
    // 窗口变高、内容缩短或列表被替换(如从历史日推返回日期列表)后,
    // 可能再也收不到反向滚动。原视口还在时, 忽略旁边列表的尺寸通知。
    final source = _source?.target;
    if (_hidden &&
        (source == null || !source.mounted || identical(source, n.context)) &&
        n.metrics.extentBefore <= kNavAutoHideTopSlack &&
        _accept(n.depth, n.metrics, n.context)) {
      _applyHidden(false, null);
    }
    return false;
  }

  // 只监听、不拦截: 刷新、触底分页与外层底栏照常接收通知。
  bool _onScroll(ScrollNotification n) {
    if (!_accept(n.depth, n.metrics, n.context)) return false;
    final metrics = n.metrics;
    final pixels = metrics.pixels;
    final previous = _lastPixels;
    if (n is ScrollStartNotification || n is ScrollEndNotification) {
      _lastPixels = pixels;
      if (n is ScrollEndNotification) _accumulator = 0;
      return false;
    }
    if (n is! ScrollUpdateNotification) return false;
    _lastPixels = pixels;
    final delta = n.scrollDelta ?? (pixels - (previous ?? pixels));
    if (delta.isFinite && delta != 0) {
      _accumulator = advanceNavAccumulator(_accumulator, delta);
    }
    final hidden = navHiddenAfter(
      currentHidden: _hidden,
      accumulator: _accumulator,
      nearTop: metrics.extentBefore <= kNavAutoHideTopSlack,
    );
    if (hidden && !_hidden && !_hasRoom(n)) return false;
    _applyHidden(hidden, n.context);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    // 底栏收起时仍然给手势区/三键按钮让位。播放条不参与裁切。
    final inset = widget.bottom
        ? bottomChromeInset(MediaQuery.viewPaddingOf(context).bottom)
        : 0.0;
    return AnimatedBuilder(
      animation: _visibility,
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: _onMetrics,
        child: NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          child: widget.child,
        ),
      ),
      builder: (context, content) {
        final factor = _visibility.value;
        final strip = IgnorePointer(
          key: _stripKey,
          ignoring: _hidden,
          child: ExcludeFocus(
            excluding: _hidden,
            child: ExcludeSemantics(
              excluding: _hidden,
              child: Offstage(
                offstage: factor == 0,
                child: ClipRect(
                  child: Align(
                    alignment: widget.bottom
                        ? Alignment.topCenter
                        : Alignment.bottomCenter,
                    heightFactor: factor,
                    child: widget.strip,
                  ),
                ),
              ),
            ),
          ),
        );
        return Column(
          children: [
            if (!widget.bottom) strip,
            Expanded(child: content!),
            ?widget.bar,
            if (widget.bottom) ...[
              strip,
              SizedBox(height: inset * (1 - factor)),
            ],
          ],
        );
      },
    );
  }
}
