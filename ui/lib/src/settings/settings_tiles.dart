import 'package:material_ui/material_ui.dart';

import '../app_settings.dart';

/// 设置二级页统一骨架: Scaffold + AppBar(标题) + (可选)页面级设置域订阅 +
/// 统一 padding 的 ListView(手势区留白, 审查 P1-7.15)。
///
/// 收敛前六个二级页各写一遍 Scaffold/AppBar/ListView padding(以及一部分页的
/// AppSettingsScopedBuilder/ListTileTheme)。页与页的真实差异保留为参数, 不藏:
/// - [domains]: 页面级订阅哪些设置域(外观={appearance}, 播放={playback},
///   系统={platform,search,update}); null = 本页没有整页订阅(关于/账号/诊断
///   内容自管刷新: 各开关用局部 ScopedBuilder 或自己的 StatefulWidget,
///   且空集合会被 AppSettingsScopedBuilder 断言拦下, 所以用 null 表达)。
/// - [tileTheme]: ListTile 内容边距。默认 [kSettingsTileTheme](左右 12: 页面 12 +
///   行内 12 = 距屏 24), 全仓设置二级页同一口径; 只有确需另调时才显式传入。
/// - [children] 是 builder: 域订阅触发重建时必须重读 [AppSettings.instance],
///   预构建好的 List 会把旧值钉在树上。
class SettingsPageList extends StatelessWidget {
  const SettingsPageList({
    super.key,
    required this.title,
    this.domains,
    this.tileTheme,
    required this.children,
  });

  final String title;

  /// null = 本页不整页订阅设置变化(见类注释)。
  final Set<AppSettingsDomain>? domains;

  /// null = 不包 ListTileTheme(保持 ListTile 默认内容边距)。
  final ListTileThemeData? tileTheme;

  /// 列表内容; 每次域变化重调, 保证读到最新设置。
  final List<Widget> Function(BuildContext context) children;

  @override
  Widget build(BuildContext context) {
    final scoped = domains;
    final body = scoped == null
        ? _list(context)
        : AppSettingsScopedBuilder(domains: scoped, builder: _list);
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: body,
    );
  }

  Widget _list(BuildContext context) {
    Widget list = ListView(
      padding: EdgeInsets.fromLTRB(
        12,
        8,
        12,
        24 + MediaQuery.viewPaddingOf(context).bottom,
      ),
      children: children(context),
    );
    // 全页统一行留白: 不传 = 用 [kSettingsTileTheme](不再落到 ListTile 默认 16)。
    list = ListTileTheme(data: tileTheme ?? kSettingsTileTheme, child: list);
    return list;
  }
}

/// 设置页统一的 ListTile 行留白: 页面已有 12dp 横向留白, 行内再吃 12 ⇒ 距屏 24
/// (2026-11 布局审计 #1 的口径)。
///
/// **所有设置二级页共用这一份**(`SettingsPageList` 默认套它) —— 以前只有「外观」
/// 与「通知与系统」两页手写 12, 其余页是 ListTile 默认 16, 同一套设置里行首缩进
/// 相差 4dp(2026-12-01 用户反馈「视觉不统一」)。
const ListTileThemeData kSettingsTileTheme = ListTileThemeData(
  contentPadding: EdgeInsets.symmetric(horizontal: 12),
);

/// 带自定义控件(分段选择 / 滑块 / 色点 / 图表)的设置行。
///
/// 上半是标准 [ListTile](前置图标 + 标题 + 副标题), 下半是控件本体。
///
/// 为什么控件不塞进 `ListTile.trailing`: 窄屏 + 大字号下分段控件会把 trailing
/// 吃满整行, ListTile 直接抛 "Trailing widget consumes the entire tile width"
/// (见 [SegmentedSettingTile])。
/// 为什么不像以前那样自写 `Padding` 标题: 那样会造出第二种行样式(标题字号/
/// 缩进/图标规则都不等于 ListTile), 同一页里“有图标的一行”与“光秃秃一栏”混排
/// 就是这样来的(2026-12-01 用户反馈)。
class SettingsCustomTile extends StatelessWidget {
  const SettingsCustomTile({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    required this.child,
    this.controlPadding = const EdgeInsets.fromLTRB(12, 0, 12, 12),
  });

  final IconData icon;
  final String title;
  final String? subtitle;

  /// 控件本体(分段选择/滑块/图表等)。
  final Widget child;

  /// 控件相对卡片边缘的留白(默认左右 12、下 12, 与行内文字对齐)。
  final EdgeInsetsGeometry controlPadding;

  @override
  Widget build(BuildContext context) {
    final text = subtitle;
    // 交叉轴 stretch: 外层 Card 的 Column 是 center, 不铺满会被居中(表现为
    // 这一行比上下行多缩进一截)。
    return SizedBox(
      width: double.infinity,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            leading: Icon(icon),
            title: Text(title),
            subtitle: text == null
                ? null
                : Text(text, maxLines: 3, overflow: TextOverflow.ellipsis),
          ),
          Padding(padding: controlPadding, child: child),
        ],
      ),
    );
  }
}

/// 带分段选择器的设置行(主题模式 / 关闭主窗口时 共用).
///
/// 之前用 `ListTile(trailing: SegmentedButton(...))`: 窄屏 + 大字号下(例如
/// vivo 真机 1440x3168 @ density 768 ⇒ 300dp 宽, 系统字号 1.25)trailing 被要求
/// 吃掉整行宽度, ListTile 直接抛
/// "Trailing widget consumes the entire tile width", 该 ListTile 及其后的
/// render box 都不再布局 ⇒ 文案竖排、内容越界。
/// 所以分段控件单独占一行, 宽度跟着内容走, 极端字号下退化为横向滚动。
class SegmentedSettingTile<T> extends StatelessWidget {
  const SegmentedSettingTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.segments,
    required this.selected,
    required this.onSelectionChanged,
  });

  /// 行前置图标(与同页 ListTile 同一位置口径; 必填, 免得再出现“无图标的一栏”).
  final IconData icon;
  final String title;
  final String subtitle;
  final List<ButtonSegment<T>> segments;
  final T selected;
  final ValueChanged<T> onSelectionChanged;

  @override
  Widget build(BuildContext context) {
    return SettingsCustomTile(
      icon: icon,
      title: title,
      subtitle: subtitle,
      controlPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SegmentedButton<T>(
          showSelectedIcon: false,
          segments: segments,
          selected: {selected},
          onSelectionChanged: (value) => onSelectionChanged(value.first),
        ),
      ),
    );
  }
}
