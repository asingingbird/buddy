import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../tokens.dart';

/// A page's field row under its top bar (Lookup's word field, Weather's city
/// field): [AppSpacing.sm] under the bar, by the layer rule (DESIGN.md §4),
/// and nothing under it, what comes below keeping its own 16 px.
///
/// Where an on-screen keyboard leaves the page shorter than that, as on a
/// phone on its side, the row keeps its height instead of overflowing: the
/// 8 px above it gives way first, then the field shows whole at the room's
/// foot while the room can hold it, and in less room its middle, its
/// caret's line, centred and clipped (r86: the row overflowed and cut the
/// field you type in). With room for it nothing moves, and nothing is
/// clipped: a button's target reaching past the row into the gaps around
/// it (`ReachingTarget`) is read whole there.
class FieldRowUnderBar extends StatelessWidget {
  const FieldRowUnderBar({
    super.key,
    required this.maxHeight,
    required this.child,
  });

  /// The room the page has for the row, the page's height.
  final double maxHeight;

  /// The row, with no padding above or below it.
  final Widget child;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(maxHeight: maxHeight),
    child: _GapGivesWay(
      gap: AppSpacing.sm,
      child: Padding(
        padding: const EdgeInsets.only(top: AppSpacing.sm),
        child: child,
      ),
    ),
  );
}

/// Its child (a [gap] and the row under it) at its own height, placed in
/// the room it is given: whole where it fits; else the gap goes first, then
/// the row is centred, clipped to the room.
class _GapGivesWay extends SingleChildRenderObjectWidget {
  const _GapGivesWay({required this.gap, required super.child});

  final double gap;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderGapGivesWay(gap);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderGapGivesWay renderObject,
  ) => renderObject.gap = gap;
}

class _RenderGapGivesWay extends RenderShiftedBox {
  _RenderGapGivesWay(this._gap) : super(null);

  double _gap;
  set gap(double value) {
    if (value == _gap) return;
    _gap = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(
      constraints.copyWith(minHeight: 0, maxHeight: double.infinity),
      parentUsesSize: true,
    );
    size = constraints.constrain(child.size);
    final room = size.height;
    final whole = child.size.height;
    final row = whole - _gap;
    final double dy;
    if (room >= whole) {
      dy = 0;
    } else if (room >= row) {
      // The gap gives way; the row ends at the room's foot.
      dy = room - whole;
    } else {
      // The row's middle in the middle of the room.
      dy = (room - row) / 2 - _gap;
    }
    (child.parentData! as BoxParentData).offset = Offset(0, dy);
    _clipped = whole > room;
  }

  /// Whether the row is taller than its room, and so clipped to it.
  bool _clipped = false;

  final _clip = LayerHandle<ClipRectLayer>();

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_clipped) {
      _clip.layer = null;
      super.paint(context, offset);
      return;
    }
    _clip.layer = context.pushClipRect(
      needsCompositing,
      offset,
      Offset.zero & size,
      super.paint,
      oldLayer: _clip.layer,
    );
  }

  @override
  Rect? describeApproximatePaintClip(RenderObject child) =>
      _clipped ? Offset.zero & size : null;

  @override
  void dispose() {
    _clip.layer = null;
    super.dispose();
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final child = this.child;
    if (child == null) return constraints.smallest;
    return constraints.constrain(
      child.getDryLayout(
        constraints.copyWith(minHeight: 0, maxHeight: double.infinity),
      ),
    );
  }
}
