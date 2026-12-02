import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// 「时刻表版本 + 提示」与右侧按钮的两段式布局。
///
/// 两个子项放得下时并排，按钮贴右；放不下时按钮换到下一行，仍然贴右。
/// `Wrap` 的单子项行只能靠左，所以这里自己做一次布局。
class HeaderActionsLayout extends MultiChildRenderObjectWidget {
  const HeaderActionsLayout({
    super.key,
    required super.children,
    this.spacing = 12,
    this.runSpacing = 4,
  });

  /// 同一行时两块之间的间距。
  final double spacing;

  /// 换行后两块之间的竖直间距。
  final double runSpacing;

  @override
  RenderHeaderActionsLayout createRenderObject(BuildContext context) =>
      RenderHeaderActionsLayout(spacing, runSpacing);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderHeaderActionsLayout renderObject,
  ) {
    renderObject
      ..spacing = spacing
      ..runSpacing = runSpacing;
  }
}

class HeaderActionsParentData extends ContainerBoxParentData<RenderBox> {}

class RenderHeaderActionsLayout extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, HeaderActionsParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, HeaderActionsParentData> {
  RenderHeaderActionsLayout(this._spacing, this._runSpacing);

  double _spacing;
  set spacing(double value) {
    if (value == _spacing) return;
    _spacing = value;
    markNeedsLayout();
  }

  double _runSpacing;
  set runSpacing(double value) {
    if (value == _runSpacing) return;
    _runSpacing = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! HeaderActionsParentData) {
      child.parentData = HeaderActionsParentData();
    }
  }

  @override
  void performLayout() {
    final block = firstChild;
    if (block == null) {
      size = constraints.smallest;
      return;
    }
    final actions = childAfter(block);
    // 宽度不受限时按内容宽度摆放，避免出现无限大的 size。
    final available = constraints.hasBoundedWidth ? constraints.maxWidth : null;
    block.layout(
      available == null
          ? constraints.loosen()
          : BoxConstraints(maxWidth: available),
      parentUsesSize: true,
    );
    _position(block, Offset.zero);
    if (actions == null) {
      size = constraints.constrain(
        Size(available ?? block.size.width, block.size.height),
      );
      return;
    }
    actions.layout(constraints.loosen(), parentUsesSize: true);
    final total = block.size.width + _spacing + actions.size.width;
    final width = available ?? total;
    final fits = available == null || total <= available;
    if (fits) {
      _position(actions, Offset(width - actions.size.width, 0));
      size = constraints.constrain(
        Size(width, math.max(block.size.height, actions.size.height)),
      );
    } else {
      final top = block.size.height + _runSpacing;
      _position(actions, Offset(width - actions.size.width, top));
      size = constraints.constrain(Size(width, top + actions.size.height));
    }
  }

  void _position(RenderBox child, Offset offset) {
    (child.parentData! as HeaderActionsParentData).offset = offset;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    defaultPaint(context, offset);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return defaultHitTestChildren(result, position: position);
  }
}
