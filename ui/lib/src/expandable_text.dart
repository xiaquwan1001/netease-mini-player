import 'package:material_ui/material_ui.dart';

import 'i18n/i18n.dart';

/// 长文本「3 行截断 + 展开/收起」。有封面时, 展开后按实际行边界绕排。
class ExpandableText extends StatefulWidget {
  const ExpandableText({
    super.key,
    required this.text,
    this.topPadding = 0,
    this.coverInset = EdgeInsets.zero,
    this.previewBelowCover = false,
  });

  final String text;
  final double topPadding;

  /// 封面占用的横向空间。纵向空间由头部布局通过 minHeight 传入。
  final EdgeInsetsGeometry coverInset;
  final bool previewBelowCover;

  @override
  State<ExpandableText> createState() => _ExpandableTextState();
}

class _ExpandableTextState extends State<ExpandableText> {
  static const int _maxLines = 3;
  bool _expanded = false;

  void _toggle() => setState(() => _expanded = !_expanded);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall;
    final text = widget.text.trim();
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.hasBoundedWidth
            ? box.maxWidth
            : MediaQuery.sizeOf(context).width;
        final inset = widget.coverInset;
        final remaining = inset.horizontal > 0 ? box.minHeight : 0.0;
        final beside =
            remaining > widget.topPadding && width > inset.horizontal;
        final previewBelow = widget.previewBelowCover || !beside;
        final previewWidth = previewBelow ? width : width - inset.horizontal;
        final painter = TextPainter(
          text: TextSpan(
            text: text,
            style: DefaultTextStyle.of(context).style.merge(style),
          ),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          locale: Localizations.maybeLocaleOf(context),
          maxLines: _maxLines,
        )..layout(maxWidth: previewWidth);
        final expandable = painter.didExceedMaxLines;
        final expanded = _expanded && expandable;
        final wrap = expanded && beside;
        final body = wrap
            ? _wrapCover(
                painter,
                text,
                style,
                width - inset.horizontal,
                remaining,
              )
            : Padding(
                padding: (previewBelow ? EdgeInsets.zero : inset).add(
                  EdgeInsets.only(
                    top: widget.topPadding + (previewBelow ? remaining : 0),
                  ),
                ),
                child: Text(
                  text,
                  maxLines: expanded ? null : _maxLines,
                  overflow: expanded ? null : TextOverflow.ellipsis,
                  style: style,
                ),
              );
        painter.dispose();
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 按钮跟随正文高度动画, 不一步跳到底。
            AnimatedSize(
              duration: const Duration(milliseconds: 150),
              alignment: AlignmentDirectional.topStart,
              child: GestureDetector(
                onTap: expandable ? _toggle : null,
                child: body,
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
    );
  }

  /// 取封面下第一行的起点, 不按字数估算或截断 emoji。两段都用原生 Text,
  /// 读屏仍只读一次完整简介。若恰好在硬换行处分段, 分栏本身已换行一次。
  Widget _wrapCover(
    TextPainter painter,
    String text,
    TextStyle? style,
    double width,
    double remaining,
  ) {
    painter
      ..maxLines = null
      ..layout(maxWidth: width);
    var split = text.length;
    var y = widget.topPadding;
    for (final line in painter.computeLineMetrics()) {
      if (y >= remaining) {
        final middle = Offset(
          line.left + line.width / 2,
          line.baseline - line.ascent / 2,
        );
        split = painter
            .getLineBoundary(painter.getPositionForOffset(middle))
            .start;
        break;
      }
      y += line.height;
    }
    final head = text.substring(0, split).replaceFirst(RegExp(r'\r?\n$'), '');
    return Semantics(
      label: text,
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(minHeight: remaining),
            child: Padding(
              padding: widget.coverInset.add(
                EdgeInsets.only(top: widget.topPadding),
              ),
              child: Text(head, style: style),
            ),
          ),
          if (split < text.length) Text(text.substring(split), style: style),
        ],
      ),
    );
  }
}
