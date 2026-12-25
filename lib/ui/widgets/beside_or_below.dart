import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../tokens.dart';

/// [lead] with [trail] beside it at the row's end, centred on it, while
/// [lead] keeps [longestWord]'s width there; otherwise [trail] goes under
/// [lead] at the row's start, [belowGap] below, so no word of [lead] is
/// split (DATA-45): Backup's history picker's Text only, and Add and Edit
/// model's Auto-detect under Capabilities (owner, 2026-11-25, SET-49 line
/// 11 B).
///
/// Under [lead], [trail] starts [belowStart] from the row's start: a
/// negative one draws it that far into the room before the row, as a
/// button whose padding comes first lines its icon up with [lead]'s text,
/// and taps there reach it.
class BesideOrBelow extends MultiChildRenderObjectWidget {
  BesideOrBelow({
    super.key,
    required this.longestWord,
    required Widget lead,
    required Widget trail,
    this.gap = AppSpacing.sm,
    double? belowGap,
    this.belowStart = 0,
  }) : belowGap = belowGap ?? gap,
       super(children: [lead, trail]);

  final double longestWord;

  /// The room between [lead] and [trail] beside it.
  final double gap;

  /// The room between [lead] and [trail] under it.
  final double belowGap;
  final double belowStart;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderBesideOrBelow(
    longestWord: longestWord,
    gap: gap,
    belowGap: belowGap,
    belowStart: belowStart,
    textDirection: Directionality.of(context),
  );

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderBesideOrBelow)
        ..longestWord = longestWord
        ..gap = gap
        ..belowGap = belowGap
        ..belowStart = belowStart
        ..textDirection = Directionality.of(context);
}

class _BesideOrBelowData extends ContainerBoxParentData<RenderBox> {}

class _RenderBesideOrBelow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _BesideOrBelowData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _BesideOrBelowData> {
  _RenderBesideOrBelow({
    required this._longestWord,
    required this._gap,
    required this._belowGap,
    required this._belowStart,
    required this._textDirection,
  });

  double _longestWord;
  set longestWord(double value) {
    if (value == _longestWord) return;
    _longestWord = value;
    markNeedsLayout();
  }

  double _gap;
  set gap(double value) {
    if (value == _gap) return;
    _gap = value;
    markNeedsLayout();
  }

  double _belowGap;
  set belowGap(double value) {
    if (value == _belowGap) return;
    _belowGap = value;
    markNeedsLayout();
  }

  double _belowStart;
  set belowStart(double value) {
    if (value == _belowStart) return;
    _belowStart = value;
    markNeedsLayout();
  }

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsLayout();
  }

  /// Whether the last layout put the trail under the lead.
  bool _below = false;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _BesideOrBelowData) {
      child.parentData = _BesideOrBelowData();
    }
  }

  /// Lays both children out (or measures them, [dry]) and returns the size
  /// with each child's offset, before right-to-left mirroring, and whether
  /// the trail is under the lead.
  (Size, Offset, Offset, bool) _arrange(BoxConstraints constraints, bool dry) {
    final lead = firstChild!;
    final trail = childAfter(lead)!;
    final width = constraints.maxWidth;
    Size layout(RenderBox child, BoxConstraints c) {
      if (dry) return child.getDryLayout(c);
      child.layout(c, parentUsesSize: true);
      return child.size;
    }

    final trailSize = layout(trail, BoxConstraints(maxWidth: width));
    final beside = width - trailSize.width - _gap;
    if (beside >= _longestWord) {
      final leadSize = layout(lead, BoxConstraints.tightFor(width: beside));
      final height = leadSize.height > trailSize.height
          ? leadSize.height
          : trailSize.height;
      return (
        constraints.constrain(Size(width, height)),
        Offset(0, (height - leadSize.height) / 2),
        Offset(width - trailSize.width, (height - trailSize.height) / 2),
        false,
      );
    }
    final leadSize = layout(lead, BoxConstraints.tightFor(width: width));
    return (
      constraints.constrain(
        Size(width, leadSize.height + _belowGap + trailSize.height),
      ),
      Offset.zero,
      Offset(_belowStart, leadSize.height + _belowGap),
      true,
    );
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) =>
      _arrange(constraints, true).$1;

  @override
  void performLayout() {
    final (size, leadAt, trailAt, below) = _arrange(constraints, false);
    this.size = size;
    _below = below;
    final lead = firstChild!;
    final trail = childAfter(lead)!;
    final rtl = _textDirection == TextDirection.rtl;
    for (final (child, at) in [(lead, leadAt), (trail, trailAt)]) {
      (child.parentData! as _BesideOrBelowData).offset = rtl
          ? Offset(size.width - at.dx - child.size.width, at.dy)
          : at;
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  /// Also takes taps in the room before the start that a trail under the
  /// lead with a negative [BesideOrBelow.belowStart] is drawn in: a hit
  /// outside a box never reaches its children.
  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final overhang = _below && _belowStart < 0 ? -_belowStart : 0.0;
    final rtl = _textDirection == TextDirection.rtl;
    final area = Rect.fromLTRB(
      rtl ? 0 : -overhang,
      0,
      size.width + (rtl ? overhang : 0),
      size.height,
    );
    if (!area.contains(position)) return false;
    if (hitTestChildren(result, position: position) || hitTestSelf(position)) {
      result.add(BoxHitTestEntry(this, position));
      return true;
    }
    return false;
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
