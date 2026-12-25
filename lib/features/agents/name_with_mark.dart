import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../ui/tokens.dart';

enum NameWithMarkSlot { name, mark }

/// An agent's name with its small Chat or Draw mark after its last word, on
/// that word's line (owner, 2026-11-30, AGT-59.4 A).
///
/// [name] (a `WholeWordsText`: it wraps between words, and a word too wide
/// for the row is drawn smaller, never split) wraps in the room less the
/// mark's, so the mark always has room after the last line: it sits there,
/// [AppSpacing.xs] after the last character, centred on that line. Glued to
/// a word otherwise only inside a `WidgetSpan`, the mark would let the line
/// break before it and stand alone on a line of its own; this keeps the
/// name's own [Text] whole.
class NameWithMark
    extends SlottedMultiChildRenderObjectWidget<NameWithMarkSlot, RenderBox> {
  const NameWithMark({super.key, required this.name, required this.mark});

  final Widget name;
  final Widget mark;

  @override
  Iterable<NameWithMarkSlot> get slots => NameWithMarkSlot.values;

  @override
  Widget? childForSlot(NameWithMarkSlot slot) => switch (slot) {
    NameWithMarkSlot.name => name,
    NameWithMarkSlot.mark => mark,
  };

  @override
  RenderNameWithMark createRenderObject(BuildContext context) =>
      RenderNameWithMark(Directionality.of(context));

  @override
  void updateRenderObject(
    BuildContext context,
    RenderNameWithMark renderObject,
  ) {
    renderObject.textDirection = Directionality.of(context);
  }
}

/// [NameWithMark]'s box.
class RenderNameWithMark extends RenderBox
    with SlottedContainerRenderObjectMixin<NameWithMarkSlot, RenderBox> {
  RenderNameWithMark(this._textDirection);

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (_textDirection == value) return;
    _textDirection = value;
    markNeedsLayout();
  }

  static const _gap = AppSpacing.xs;

  RenderBox get _name => childForSlot(NameWithMarkSlot.name)!;
  RenderBox get _mark => childForSlot(NameWithMarkSlot.mark)!;

  /// The mark and the gap before it.
  double get _markRoom => _gap + _mark.getMaxIntrinsicWidth(double.infinity);

  double _nameWidth(double width) => math.max(0, width - _markRoom);

  BoxConstraints _nameConstraints(BoxConstraints constraints) =>
      BoxConstraints(maxWidth: _nameWidth(constraints.maxWidth));

  @override
  double computeMinIntrinsicWidth(double height) =>
      _name.getMinIntrinsicWidth(height) + _markRoom;

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _name.getMaxIntrinsicWidth(height) + _markRoom;

  @override
  double computeMinIntrinsicHeight(double width) => math.max(
    _name.getMinIntrinsicHeight(_nameWidth(width)),
    _mark.getMinIntrinsicHeight(double.infinity),
  );

  @override
  double computeMaxIntrinsicHeight(double width) => math.max(
    _name.getMaxIntrinsicHeight(_nameWidth(width)),
    _mark.getMaxIntrinsicHeight(double.infinity),
  );

  Size _sizeFor(BoxConstraints constraints, Size name, Size mark) =>
      constraints.constrain(
        Size(
          name.width + _gap + mark.width,
          math.max(name.height, mark.height),
        ),
      );

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) => _sizeFor(
    constraints,
    _name.getDryLayout(_nameConstraints(constraints)),
    _mark.getDryLayout(const BoxConstraints()),
  );

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) => _name.getDryBaseline(_nameConstraints(constraints), baseline);

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) {
    final distance = _name.getDistanceToActualBaseline(baseline);
    return distance == null
        ? null
        : distance + (_name.parentData! as BoxParentData).offset.dy;
  }

  @override
  void performLayout() {
    _name.layout(_nameConstraints(constraints), parentUsesSize: true);
    _mark.layout(const BoxConstraints(), parentUsesSize: true);
    size = _sizeFor(constraints, _name.size, _mark.size);
    final ltr = _textDirection == TextDirection.ltr;
    (_name.parentData! as BoxParentData).offset = Offset(
      ltr ? 0 : size.width - _name.size.width,
      0,
    );
    final end = _lastLineEnd();
    (_mark.parentData! as BoxParentData).offset = Offset(
      ltr ? end.x + _gap : end.x - _gap - _mark.size.width,
      (end.top + end.bottom - _mark.size.height) / 2,
    );
  }

  /// Where the name's last line ends, in this box: after its last
  /// character, as its caret stands there, the name's scale included.
  ({double x, double top, double bottom}) _lastLineEnd() {
    final name = _name;
    final offset = (name.parentData! as BoxParentData).offset;
    final paragraph = _paragraphIn(name);
    if (paragraph == null) {
      final ltr = _textDirection == TextDirection.ltr;
      return (
        x: ltr ? offset.dx + name.size.width : offset.dx,
        top: offset.dy,
        bottom: offset.dy + name.size.height,
      );
    }
    final position = TextPosition(
      offset: paragraph.text.toPlainText(includeSemanticsLabels: false).length,
      affinity: TextAffinity.upstream,
    );
    final caret = paragraph.getOffsetForCaret(position, Rect.zero);
    final height = paragraph.getFullHeightForCaret(position);
    final toThis = paragraph.getTransformTo(this);
    final top = MatrixUtils.transformPoint(toThis, caret);
    final bottom = MatrixUtils.transformPoint(
      toThis,
      caret.translate(0, height),
    );
    return (x: top.dx, top: top.dy, bottom: bottom.dy);
  }

  static RenderParagraph? _paragraphIn(RenderObject node) {
    if (node is RenderParagraph) return node;
    RenderParagraph? found;
    node.visitChildren((child) => found ??= _paragraphIn(child));
    return found;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    for (final child in [_name, _mark]) {
      context.paintChild(
        child,
        (child.parentData! as BoxParentData).offset + offset,
      );
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    for (final child in [_mark, _name]) {
      final hit = result.addWithPaintOffset(
        offset: (child.parentData! as BoxParentData).offset,
        position: position,
        hitTest: (result, transformed) =>
            child.hitTest(result, position: transformed),
      );
      if (hit) return true;
    }
    return false;
  }
}
