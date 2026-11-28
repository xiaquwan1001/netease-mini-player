import 'package:flutter/material.dart';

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
/// - [tileTheme]: ListTile 内容边距。外观/系统两页是 12(2026-11 布局审计 #1:
///   页面 12 + 行内 12 = 24), 其余页仍是 ListTile 默认 16 —— 差异照实保留。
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
    final theme = tileTheme;
    if (theme != null) {
      list = ListTileTheme(data: theme, child: list);
    }
    return list;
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
    required this.title,
    required this.subtitle,
    required this.segments,
    required this.selected,
    required this.onSelectionChanged,
  });

  final String title;
  final String subtitle;
  final List<ButtonSegment<T>> segments;
  final T selected;
  final ValueChanged<T> onSelectionChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // 外层 Card 的 Column 是交叉轴 center, 不给满宽就会整行被居中
    // (表现为「主题模式」这行相对上下 ListTile 缩进/不对齐)。
    return SizedBox(
      width: double.infinity,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: theme.textTheme.bodyLarge),
            const SizedBox(height: 2),
            Text(
              subtitle,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SegmentedButton<T>(
                showSelectedIcon: false,
                segments: segments,
                selected: {selected},
                onSelectionChanged: (value) => onSelectionChanged(value.first),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
