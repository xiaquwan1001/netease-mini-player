import 'package:material_ui/material_ui.dart';

import 'i18n/i18n.dart';

/// 长文本「3 行截断 + 展开/收起」(简介/描述通用)。
///
/// 收敛前 artist_page 与 detail_page 各有一份逐字相同的私有实现
/// (2026-11 去重); 现在两页 + 用户主页共用这一份。
///
/// 2026-11-28: 「展开」按钮只在**真的超过 [_maxLines] 行**时才渲染 —— 一句两行的
/// 简介下面原本永远空着一条按钮行(约 24dp)。是否超过按真实可用宽用 [TextPainter]
/// 量(不变量化文本的行数, 见 [_overflows]); 展开/收起的高度变化交给 [AnimatedSize]。
class ExpandableText extends StatefulWidget {
  const ExpandableText({super.key, required this.text, this.topPadding = 0});

  final String text;

  /// 需要与上文拉开距离时用(详情页给 8, 艺人页 0)。
  final double topPadding;

  @override
  State<ExpandableText> createState() => _ExpandableTextState();
}

class _ExpandableTextState extends State<ExpandableText> {
  /// 收起时最多显示的行数。
  static const int _maxLines = 3;

  /// 展开/收起时高度过渡的时长。
  static const Duration _resizeDuration = Duration(milliseconds: 150);

  bool _expanded = false;

  void _toggle() => setState(() => _expanded = !_expanded);

  /// 文本在 [maxWidth] 宽下是否超过 [_maxLines] 行 —— 决定「展开」按钮要不要出现。
  ///
  /// 量的是**完整文本**(painter 上不设 maxLines): 设了 maxLines 的 painter
  /// 只会排布被截断后的行, 行数永远停在 maxLines, 量不出「超过」。
  bool _overflows(String text, double maxWidth, TextStyle? style) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: maxWidth);
    // 本仓的 Flutter 只提供 computeLineMetrics()(computeLineCount 未合入),
    // 两者对「整段文本排了几行」是同一回事。
    final lines = painter.computeLineMetrics().length;
    painter.dispose();
    return lines > _maxLines;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall;
    final text = widget.text.trim();
    return Padding(
      padding: EdgeInsets.only(top: widget.topPadding),
      // 「是否超过 3 行」取决于真实可用宽, 只能量一次再排版。
      child: LayoutBuilder(
        builder: (context, box) {
          final width = box.maxWidth.isFinite
              ? box.maxWidth
              : MediaQuery.sizeOf(context).width;
          final expandable = _overflows(text, width, style);
          final expanded = _expanded && expandable;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 只包文本: 按钮是下一个 child ⇒ 它的纵向位置跟着文本高度动画一起平滑
              // 移动(包住整列就只能看盒子长高, 按钮会一步跳到底)。
              AnimatedSize(
                duration: _resizeDuration,
                alignment: Alignment.topCenter,
                child: GestureDetector(
                  // 不需要展开时点文本也不该有反应。
                  onTap: expandable ? _toggle : null,
                  child: Text(
                    text,
                    maxLines: expanded ? null : _maxLines,
                    overflow: expanded ? null : TextOverflow.ellipsis,
                    style: style,
                  ),
                ),
              ),
              if (expandable)
                Align(
                  alignment: Alignment.centerRight,
                  child: GestureDetector(
                    onTap: _toggle,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 2,
                      ),
                      child: Text(
                        expanded ? tr('收起') : tr('展开'),
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: theme.colorScheme.primary,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
