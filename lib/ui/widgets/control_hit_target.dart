import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Material-style input padding for compact, hand-painted controls.
///
/// Like ButtonStyleButton's input padding, this centers the painted child in an
/// invisible 48 px target and redirects hits in the padding to the child's
/// center. Put it outside the child's clipped Material/InkWell: neither ink nor
/// the painted control grows to fill the target.
class ControlHitTarget extends SingleChildRenderObjectWidget {
  const ControlHitTarget({
    super.key,
    required super.child,
    this.minSize = const Size(48, 48),
  });

  final Size minSize;

  /// The height of the control drawn inside the first [ControlHitTarget] at
  /// or under [node] (its child, after layout), or null when there is none:
  /// what a row of such controls placed by their outlines measures them by
  /// (`RecentlyCard`).
  static double? drawnHeightUnder(RenderObject node) {
    if (node is _RenderControlHitTarget) return node._drawnHeight;
    double? found;
    node.visitChildren((child) => found ??= drawnHeightUnder(child));
    return found;
  }

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderControlHitTarget(minSize);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderControlHitTarget).minSize = minSize;
}

class _RenderControlHitTarget extends RenderShiftedBox {
  _RenderControlHitTarget(this._minSize) : super(null);

  Size _minSize;
  Size get minSize => _minSize;
  set minSize(Size value) {
    if (_minSize == value) return;
    _minSize = value;
    markNeedsLayout();
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      math.max(child?.getMinIntrinsicWidth(height) ?? 0, minSize.width);

  @override
  double computeMaxIntrinsicWidth(double height) =>
      math.max(child?.getMaxIntrinsicWidth(height) ?? 0, minSize.width);

  @override
  double computeMinIntrinsicHeight(double width) =>
      math.max(child?.getMinIntrinsicHeight(width) ?? 0, minSize.height);

  @override
  double computeMaxIntrinsicHeight(double width) =>
      math.max(child?.getMaxIntrinsicHeight(width) ?? 0, minSize.height);

  Size _computeSize(BoxConstraints constraints, ChildLayouter layoutChild) {
    final childSize = child == null
        ? Size.zero
        : layoutChild(child!, constraints);
    return constraints.constrain(
      Size(
        math.max(childSize.width, minSize.width),
        math.max(childSize.height, minSize.height),
      ),
    );
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _computeSize(constraints, ChildLayoutHelper.dryLayoutChild);

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    if (child == null) return null;
    final result = child!.getDryBaseline(constraints, baseline);
    if (result == null) return null;
    final childSize = child!.getDryLayout(constraints);
    return result + (getDryLayout(constraints).height - childSize.height) / 2;
  }

  /// Its child's height as last laid out, kept here because only this
  /// render object may read that size ([ControlHitTarget.drawnHeightUnder]).
  double? _drawnHeight;

  @override
  void performLayout() {
    size = _computeSize(constraints, ChildLayoutHelper.layoutChild);
    _drawnHeight = child?.size.height;
    if (child != null) {
      final parentData = child!.parentData! as BoxParentData;
      parentData.offset = Offset(
        (size.width - child!.size.width) / 2,
        (size.height - child!.size.height) / 2,
      );
    }
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!size.contains(position) || child == null) return false;
    if (super.hitTest(result, position: position)) return true;
    final center = child!.size.center(Offset.zero);
    return result.addWithRawTransform(
      transform: MatrixUtils.forceToPoint(center),
      position: center,
      hitTest: (result, position) => child!.hitTest(result, position: center),
    );
  }
}
