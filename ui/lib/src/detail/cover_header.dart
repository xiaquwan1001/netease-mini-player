import 'dart:math' show max;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../cover_art.dart';
import '../expandable_text.dart';

/// 标题/艺人/标签始终避开封面。简介展开时, 只让封面旁的几行避开它。
/// 专辑保留右侧三行预览, 歌单和播客保留封面下方的通栏预览。
class CoverHeader extends MultiChildRenderObjectWidget {
  factory CoverHeader({
    Key? key,
    required CoverArt cover,
    required Widget metadata,
    required String description,
    required double gap,
    double descriptionGap = 0,
    bool coverAtEnd = false,
  }) {
    final inset = EdgeInsetsDirectional.only(
      start: coverAtEnd ? 0 : cover.size + gap,
      end: coverAtEnd ? cover.size + gap : 0,
    );
    return CoverHeader._(
      key: key,
      children: [
        Align(
          alignment: coverAtEnd
              ? AlignmentDirectional.topEnd
              : AlignmentDirectional.topStart,
          child: cover,
        ),
        Padding(padding: inset, child: metadata),
        if (description.trim().isNotEmpty)
          ExpandableText(
            text: description,
            topPadding: descriptionGap,
            coverInset: inset,
            previewBelowCover: coverAtEnd,
          ),
      ],
    );
  }

  const CoverHeader._({super.key, required super.children});

  @override
  RenderBox createRenderObject(BuildContext context) => _RenderCoverHeader();
}

class _HeaderData extends ContainerBoxParentData<RenderBox> {}

/// 先排标题区, 把封面剩余高度作为简介的最小高度。同一帧内完成,
/// 不需要猜测字号、标签行数, 也不用等首帧结束再移动正文。
class _RenderCoverHeader extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _HeaderData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _HeaderData> {
  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _HeaderData) child.parentData = _HeaderData();
  }

  @override
  void performLayout() {
    final full = BoxConstraints.tightFor(width: constraints.maxWidth);
    final cover = firstChild!..layout(full, parentUsesSize: true);
    final metadata = childAfter(cover)!..layout(full, parentUsesSize: true);
    final description = childAfter(metadata);
    final top = metadata.size.height;
    final remaining = max(0.0, cover.size.height - top);
    if (description != null) {
      description.layout(
        full.copyWith(minHeight: remaining),
        parentUsesSize: true,
      );
      (description.parentData! as _HeaderData).offset = Offset(0, top);
    }
    size = constraints.constrain(
      Size(full.maxWidth, top + (description?.size.height ?? remaining)),
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
