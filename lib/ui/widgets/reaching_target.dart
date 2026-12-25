import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// A control drawn smaller than its 48 px touch target and laid out at the
/// size it is drawn, whose target reaches past its box into the gaps around
/// it, centred on it: Lookup's Look up and Weather's Get weather, 36 px
/// circles beside the 36 px search box (owner, 2026-12-01, BD-SEARCH-HEIGHT
/// C), the clear × in their boxes, the find bar's steps and Browse's Show
/// all in the box. A minimum
/// 48 px hit/semantic target is not a 48 px painted control (DESIGN.md §2),
/// and here it is not a 48 px box either, so the box beside it and the
/// layer rule's gaps around them stay where they are drawn (§4), as Weather's
/// Retry's target reaches into the gaps around its line (TOOLS-50.4 A).
///
/// A tap in the target, in the box or past it, reaches the child's centre,
/// as `ControlHitTarget`'s padding does; a screen reader reads the control
/// as one node the target's size. Past the box, a tap reaches it through
/// the nearest [ReachScope] above it, which holds the gaps; without one the
/// target ends at the box. [maxReach] caps how far it reaches on each side,
/// where another target stands in the gap.
class ReachingTarget extends SingleChildRenderObjectWidget {
  const ReachingTarget({
    super.key,
    required super.child,
    this.minSize = const Size.square(48),
    this.maxReach,
  });

  /// The target's least size, centred on the box.
  final Size minSize;

  /// How far past the box the target may reach on each side, at most.
  final EdgeInsets? maxReach;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      RenderReachingTarget(minSize, maxReach);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderReachingTarget renderObject,
  ) {
    renderObject
      ..minSize = minSize
      ..maxReach = maxReach;
  }
}

/// [ReachingTarget]'s render object.
class RenderReachingTarget extends RenderProxyBox {
  RenderReachingTarget(this._minSize, this._maxReach);

  Size _minSize;
  set minSize(Size value) {
    if (value == _minSize) return;
    _minSize = value;
    markNeedsSemanticsUpdate();
  }

  EdgeInsets? _maxReach;
  set maxReach(EdgeInsets? value) {
    if (value == _maxReach) return;
    _maxReach = value;
    markNeedsSemanticsUpdate();
  }

  _RenderReachScope? _scope;

  /// How far the target reaches past the box on each side.
  EdgeInsets get reach {
    if (!hasSize) return EdgeInsets.zero;
    final x = math.max(0.0, (_minSize.width - size.width) / 2);
    final y = math.max(0.0, (_minSize.height - size.height) / 2);
    final most = _maxReach;
    if (most == null) return EdgeInsets.symmetric(horizontal: x, vertical: y);
    return EdgeInsets.fromLTRB(
      math.min(x, most.left),
      math.min(y, most.top),
      math.min(x, most.right),
      math.min(y, most.bottom),
    );
  }

  /// The target, in this box's coordinates.
  Rect get target => reach.inflateRect(Offset.zero & size);

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    for (var node = parent; node != null; node = node.parent) {
      if (node is _RenderReachScope) {
        _scope = node.._targets.add(this);
        break;
      }
    }
  }

  @override
  void detach() {
    _scope?._targets.remove(this);
    _scope = null;
    super.detach();
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (child == null || !target.contains(position)) return false;
    if (size.contains(position) && super.hitTest(result, position: position)) {
      return true;
    }
    // In the target, off the drawn control: its centre.
    final centre = child!.size.center(Offset.zero);
    final hit = result.addWithRawTransform(
      transform: MatrixUtils.forceToPoint(centre),
      position: centre,
      hitTest: (result, _) => child!.hitTest(result, position: centre),
    );
    if (hit) result.add(BoxHitTestEntry(this, position));
    return hit;
  }

  // One node the target's size, as a padded Material button is read.
  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config
      ..isSemanticBoundary = true
      ..isMergingSemanticsOfDescendants = true;
  }

  @override
  Rect get semanticBounds => target;
}

/// The part of a page whose gaps the [ReachingTarget]s in it reach into: a
/// tap there, outside every other box, reaches the target first, as a tap
/// on a padded button's margin does. Put it round what holds the gaps (a
/// page's body, a sheet), under anything drawn over that page.
class ReachScope extends SingleChildRenderObjectWidget {
  const ReachScope({super.key, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderReachScope();
}

class _RenderReachScope extends RenderProxyBox {
  final _targets = <RenderReachingTarget>[];

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!size.contains(position)) return false;
    for (final target in _targets.reversed) {
      if (!target.attached || !target.hasSize) continue;
      final transform = target.getTransformTo(this);
      final inverse = Matrix4.tryInvert(transform);
      if (inverse == null) continue;
      final local = MatrixUtils.transformPoint(inverse, position);
      // In the box the page reaches it itself.
      if (target.size.contains(local) || !target.target.contains(local)) {
        continue;
      }
      final hit = result.addWithPaintTransform(
        transform: transform,
        position: position,
        hitTest: (result, position) =>
            target.hitTest(result, position: position),
      );
      if (hit) {
        result.add(BoxHitTestEntry(this, position));
        return true;
      }
    }
    return super.hitTest(result, position: position);
  }
}
