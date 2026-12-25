import 'dart:math' as math;

import 'package:flutter/rendering.dart'
    show
        BoxHitTestResult,
        ChildLayoutHelper,
        ChildLayouter,
        ContainerBoxParentData,
        ContainerRenderObjectMixin,
        RenderBoxContainerDefaultsMixin;
import 'package:material_ui/material_ui.dart';

import '../tokens.dart';

/// The footer under a Chat reply or a Draw picture card that has versions:
/// its [actions] at the start and the ‹ 1/N › [pager] at the end, opposite
/// them. On one line, both centred on it, where they fit; otherwise the
/// pager takes a line of its own under the actions, still at the end, so its
/// › arrow ends where it ends on one line (owner, 2026-11-11, REG-247.8). A
/// [Wrap] would start that line at the left, under the first action.
/// Settings › General › Text size lays out Reset to default and its
/// Smaller text and Larger text buttons so too (owner, 2026-11-26).
class ActionsPagerFooter extends StatelessWidget {
  const ActionsPagerFooter({
    super.key,
    required this.actions,
    required this.pager,
    this.runSpacing = 0,
  });

  final Widget actions;
  final Widget pager;

  /// The gap above the pager when it has a line of its own.
  final double runSpacing;

  @override
  Widget build(BuildContext context) =>
      _FooterLayout(runSpacing: runSpacing, children: [actions, pager]);
}

class _FooterLayout extends MultiChildRenderObjectWidget {
  const _FooterLayout({required this.runSpacing, required super.children});

  final double runSpacing;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFooterLayout(Directionality.of(context), runSpacing);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderFooterLayout renderObject,
  ) => renderObject
    ..textDirection = Directionality.of(context)
    ..runSpacing = runSpacing;
}

class _FooterLayoutData extends ContainerBoxParentData<RenderBox> {}

class _RenderFooterLayout extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _FooterLayoutData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _FooterLayoutData> {
  _RenderFooterLayout(this._textDirection, this._runSpacing);

  /// The least gap between the actions and the pager on one line.
  static const _spacing = AppSpacing.sm;

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsLayout();
  }

  double _runSpacing;
  set runSpacing(double value) {
    if (value == _runSpacing) return;
    _runSpacing = value;
    markNeedsLayout();
  }

  RenderBox get _actions => firstChild!;
  RenderBox get _pager => lastChild!;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _FooterLayoutData) {
      child.parentData = _FooterLayoutData();
    }
  }

  /// Lays the two out by [layoutChild] within [constraints] and returns the
  /// size; with [place], also sets their offsets. One line is decided from
  /// the actions' laid-out width, not their intrinsic one: a [Wrap] of
  /// buttons whose targets reach past their boxes reports less than it
  /// takes, and given only that it would wrap its last action.
  Size _layout(
    BoxConstraints constraints,
    ChildLayouter layoutChild, {
    required bool place,
  }) {
    final width = constraints.maxWidth;
    final pager = layoutChild(_pager, BoxConstraints(maxWidth: width));
    final actions = layoutChild(_actions, BoxConstraints(maxWidth: width));
    final oneLine =
        !width.isFinite || actions.width + _spacing + pager.width <= width;
    final extent = width.isFinite
        ? width
        : actions.width + _spacing + pager.width;
    final height = oneLine
        ? math.max(actions.height, pager.height)
        : actions.height + _runSpacing + pager.height;
    if (place) {
      final rtl = _textDirection == TextDirection.rtl;
      void put(RenderBox child, double start, double y) =>
          (child.parentData! as _FooterLayoutData).offset = Offset(
            rtl ? extent - start - child.size.width : start,
            y,
          );
      if (oneLine) {
        put(_actions, 0, (height - actions.height) / 2);
        put(_pager, extent - pager.width, (height - pager.height) / 2);
      } else {
        put(_actions, 0, 0);
        put(_pager, extent - pager.width, actions.height + _runSpacing);
      }
    }
    return constraints.constrain(Size(extent, height));
  }

  @override
  double computeMinIntrinsicWidth(double height) => math.max(
    _actions.getMinIntrinsicWidth(double.infinity),
    _pager.getMinIntrinsicWidth(double.infinity),
  );

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _actions.getMaxIntrinsicWidth(double.infinity) +
      _spacing +
      _pager.getMaxIntrinsicWidth(double.infinity);

  @override
  double computeMinIntrinsicHeight(double width) => _layout(
    BoxConstraints(maxWidth: width),
    ChildLayoutHelper.dryLayoutChild,
    place: false,
  ).height;

  @override
  double computeMaxIntrinsicHeight(double width) =>
      computeMinIntrinsicHeight(width);

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) =>
      _layout(constraints, ChildLayoutHelper.dryLayoutChild, place: false);

  @override
  void performLayout() {
    size = _layout(constraints, ChildLayoutHelper.layoutChild, place: true);
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
