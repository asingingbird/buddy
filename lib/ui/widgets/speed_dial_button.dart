import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icons.dart';
import '../tokens.dart';
import 'reduced_motion.dart';

/// Where the tooltip of an action [at] this offset from its
/// [SpeedDialButton]'s centre goes: on its side away from the button, above
/// the one straight up and beside the others, toward the page, so it covers
/// neither the other actions on the arc nor the ×; kept on screen
/// ([_onScreen]).
@visibleForTesting
Offset speedDialTooltipPosition(TooltipPositionContext c, Offset at) {
  const gap = AppSpacing.sm;
  final w = c.tooltipSize.width, h = c.tooltipSize.height;
  final halfW = c.targetSize.width / 2, halfH = c.targetSize.height / 2;
  final Offset topLeft;
  if (at.dx.abs() < at.dy.abs() / 2) {
    topLeft = Offset(c.target.dx - w / 2, c.target.dy - halfH - gap - h);
  } else if (at.dx < 0) {
    topLeft = Offset(c.target.dx - halfW - gap - w, c.target.dy - h / 2);
  } else {
    topLeft = Offset(c.target.dx + halfW + gap, c.target.dy - h / 2);
  }
  return _onScreen(c, topLeft);
}

/// Where the round button's own tooltip goes, its name while closed (New
/// agent) and Close while [open]: above it, centred on it and kept on screen
/// ([_onScreen]), clear of its circle (owner, 2026-11-24: Material's own sat
/// 24 px from the centre, over the circle's edge). Closed,
/// [SpeedDialButton.tooltipGap] above it. Open, between the × and the action
/// straight up, [SpeedDialButton.radius] out, with as much room each side:
/// [SpeedDialButton.tooltipGap] for a [SpeedDialButton.tooltipHeight] tooltip,
/// less for a taller one (a larger text), never under 2 px from the ×.
@visibleForTesting
Offset speedDialButtonTooltipPosition(
  TooltipPositionContext c, {
  required bool open,
}) {
  final w = c.tooltipSize.width, h = c.tooltipSize.height;
  final halfH = c.targetSize.height / 2;
  var gap = SpeedDialButton.tooltipGap;
  if (open) {
    final room =
        SpeedDialButton.radius - SpeedDialButton.actionSize / 2 - halfH;
    gap = ((room - h) / 2).clamp(2.0, SpeedDialButton.tooltipGap);
  }
  return _onScreen(
    c,
    Offset(c.target.dx - w / 2, c.target.dy - halfH - gap - h),
  );
}

/// [topLeft] moved onto the screen: [SpeedDialButton.tooltipMargin] in from
/// the window's edges, as the button keeps from them, so a tooltip clamped
/// at an edge ends where the button does (owner, 2026-11-24); only where
/// that margin would push the tooltip over its own button, right at the edge.
Offset _onScreen(TooltipPositionContext c, Offset topLeft) {
  final size = c.tooltipSize;
  Offset within(double margin) => Offset(
    topLeft.dx.clamp(
      margin,
      math.max(margin, c.overlaySize.width - margin - size.width),
    ),
    topLeft.dy.clamp(
      margin,
      math.max(margin, c.overlaySize.height - margin - size.height),
    ),
  );
  final target = Rect.fromCenter(
    center: c.target,
    width: c.targetSize.width,
    height: c.targetSize.height,
  );
  final inset = within(SpeedDialButton.tooltipMargin);
  return (inset & size).overlaps(target) ? within(0) : inset;
}

/// One of a [SpeedDialButton]'s actions: a small round button with [icon],
/// named [label] by its tooltip and to a screen reader.
@immutable
class SpeedDialAction {
  const SpeedDialAction({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
}

/// A round + button that opens its [actions] around itself: small round
/// buttons that pop out of it on a quarter circle towards the page (up, then
/// round to the side away from the edge it sits on), over a dimmed page
/// (owner, 2026-11-21: Settings' Agents, Skills and MCP servers, "Import",
/// "Workshop", "From scratch"). The + turns into a ×, which closes them, as
/// a tap on the page, Escape or Back do. Choosing one closes them and runs
/// it. With the system's reduced motion (Android's Remove animations, iOS's
/// Reduce Motion: [reducedMotion]), they appear at once.
///
/// Flat, as Buddy's other round buttons are (owner, 2026-11-22): the + a
/// plain accent circle, its actions the accent's light tint, none raised by
/// a shadow. An action's tooltip sits on its side away from the button, so
/// it covers neither the other actions nor the ×; the button's own, New … or
/// Close, sits above it, clear of its circle; each keeps the button's margin
/// from the window's edges (owner, 2026-11-24).
class SpeedDialButton extends StatefulWidget {
  const SpeedDialButton({
    super.key,
    required this.tooltip,
    required this.actions,
  });

  /// The + button's name: what it makes ("New agent").
  final String tooltip;

  /// In order: the first straight up, the last to the side.
  final List<SpeedDialAction> actions;

  /// How far each action's centre is from the button's.
  static const double radius = 84;

  /// An action's diameter: Material's small FAB, a full touch target.
  static const double actionSize = 48;

  /// The main button's diameter: Material's FAB.
  static const double size = 56;

  /// How far the main button's tooltip keeps from its circle.
  static const double tooltipGap = AppSpacing.xs;

  /// The least height of every tooltip of the dial, on every platform: open,
  /// the main button's fits between the × and the action straight up with
  /// [tooltipGap] each side (a phone's own least, 32 px, did not), and the
  /// actions' match it (XC-69 line 3 A).
  static const double tooltipHeight =
      radius - actionSize / 2 - size / 2 - 2 * tooltipGap;

  /// The padding of every tooltip of the dial, on every platform: a
  /// computer's, whose 8 px sides keep Close narrow enough to stay clear of
  /// the way beside the one straight up (a phone's 16 px sides did not).
  static const EdgeInsets tooltipPadding = EdgeInsets.symmetric(
    horizontal: AppSpacing.sm,
    vertical: AppSpacing.xs,
  );

  /// How far a tooltip keeps from the window's edges: the button's own
  /// margin from them (a [Scaffold]'s floating button margin).
  static const double tooltipMargin = AppSpacing.md;

  @override
  State<SpeedDialButton> createState() => _SpeedDialButtonState();
}

class _SpeedDialButtonState extends State<SpeedDialButton>
    with
        SingleTickerProviderStateMixin,
        WidgetsBindingObserver,
        ReducedMotionRebuild {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
    reverseDuration: const Duration(milliseconds: 160),
  );
  final _portal = OverlayPortalController();

  /// The + in the page, where the ways open around: measured in the
  /// overlay, rather than followed through a layer, so a way's tooltip can
  /// find its button (a follower's transform is only known as it paints,
  /// and the tooltips threw).
  final _anchor = GlobalKey(debugLabel: 'speed dial button');
  Offset? _centre;
  final _firstAction = FocusNode(debugLabel: 'speed dial first action');

  bool get _open => _portal.isShowing;

  @override
  void dispose() {
    _controller.dispose();
    _firstAction.dispose();
    super.dispose();
  }

  void _show() {
    _portal.show();
    setState(() {});
    _controller.forward();
    // Keyboard and switch users land on the first action.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _open) _firstAction.requestFocus();
    });
  }

  Future<void> _close() async {
    if (!_open) return;
    await _controller.reverse();
    if (!mounted) return;
    _portal.hide();
    setState(() {});
  }

  /// Closes at once, then runs [action]: what it opens comes up over a page
  /// already back to normal.
  void _choose(SpeedDialAction action) {
    _controller.value = 0;
    _portal.hide();
    setState(() {});
    action.onPressed();
  }

  /// Where action [i] of [n] sits, from the button's centre: on a quarter
  /// circle from straight up to the side the page is on.
  Offset _offset(int i, int n, TextDirection direction) {
    final turn = n == 1 ? 0.5 : i / (n - 1);
    final angle = math.pi / 2 + turn * math.pi / 2;
    final towardPage = direction == TextDirection.ltr ? 1.0 : -1.0;
    return Offset(
      math.cos(angle) * SpeedDialButton.radius * towardPage,
      -math.sin(angle) * SpeedDialButton.radius,
    );
  }

  Widget _mainButton({required bool closing}) {
    final localizations = MaterialLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    // Its own tooltip rather than the button's, which Material puts 24 px
    // from the centre: over the circle's edge. One node with the button, as
    // the button's own is.
    return MergeSemantics(
      child: Tooltip(
        message: closing ? localizations.closeButtonTooltip : widget.tooltip,
        positionDelegate: (c) =>
            speedDialButtonTooltipPosition(c, open: closing),
        constraints: const BoxConstraints(
          minHeight: SpeedDialButton.tooltipHeight,
        ),
        padding: SpeedDialButton.tooltipPadding,
        child: FloatingActionButton(
          heroTag: null,
          shape: const CircleBorder(),
          backgroundColor: scheme.primary,
          foregroundColor: scheme.onPrimary,
          elevation: 0,
          focusElevation: 0,
          hoverElevation: 0,
          highlightElevation: 0,
          disabledElevation: 0,
          onPressed: closing ? _close : _show,
          // The + turns an eighth into a ×.
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, child) => Transform.rotate(
              angle:
                  Curves.easeOutCubic.transform(_controller.value) *
                  math.pi /
                  4,
              child: child,
            ),
            child: const Icon(AppIcons.newItem),
          ),
        ),
      ),
    );
  }

  /// The + button's centre in the overlay the ways show in ([context] is
  /// theirs), or the last one measured while the page lays out again.
  Offset? _centreIn(BuildContext context) {
    final button = _anchor.currentContext?.findRenderObject();
    final overlay = Overlay.maybeOf(context)?.context.findRenderObject();
    if (button is RenderBox &&
        button.attached &&
        button.hasSize &&
        overlay is RenderBox &&
        overlay.hasSize) {
      _centre = button.localToGlobal(
        button.size.center(Offset.zero),
        ancestor: overlay,
      );
    }
    return _centre;
  }

  Widget _overlay(BuildContext context) {
    final theme = Theme.of(context);
    final direction = Directionality.of(context);
    final n = widget.actions.length;
    // Room for every action round the button's centre.
    const extent = SpeedDialButton.radius + SpeedDialButton.actionSize;
    // A window resized while they are open moves the button: built again.
    MediaQuery.sizeOf(context);
    final centre = _centreIn(context);
    // That build reads the page as last laid out, before the new size: once
    // the frame has laid it out again, follow the + if it moved.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_open || !context.mounted) return;
      if (_centreIn(context) != centre) setState(() {});
    });
    // The focus stays in the open dial, as in a menu: Tab and Shift+Tab go
    // round the ways and the × only, never to the dimmed page under them
    // (owner, 2026-11-25, APP-30.2 A). A scope, not a ModalBarrier, so a
    // screen reader still reaches the ways.
    return FocusScope(
      debugLabel: 'speed dial',
      child: Focus(
        // Not a stop of its own: it only hears Escape from the ways.
        skipTraversal: true,
        // Escape closes, as a tap on the page does.
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape) {
            _close();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Stack(
          children: [
            // The dimmed page, which closes them. Not a ModalBarrier: its
            // BlockSemantics would hide these buttons from a screen reader too,
            // as an overlay's are read as part of the page under it.
            Positioned.fill(
              child: FadeTransition(
                opacity: _controller,
                child: Semantics(
                  label: MaterialLocalizations.of(
                    context,
                  ).modalBarrierDismissLabel,
                  onTap: _close,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _close,
                    child: ColoredBox(
                      color: theme.colorScheme.scrim.withValues(alpha: 0.32),
                    ),
                  ),
                ),
              ),
            ),
            if (centre != null)
              Positioned(
                left: centre.dx - extent,
                top: centre.dy - extent,
                child: SizedBox.square(
                  dimension: extent * 2,
                  // Tab goes round them in their order, then to the ×, and
                  // from the × back to the first.
                  child: FocusTraversalGroup(
                    policy: OrderedTraversalPolicy(),
                    child: Stack(
                      clipBehavior: Clip.none,
                      alignment: Alignment.center,
                      children: [
                        for (final (i, action) in widget.actions.indexed)
                          _actionButton(
                            action,
                            _offset(i, n, direction),
                            // Each one a little after the one before.
                            Interval(
                              0.12 * i / math.max(1, n - 1),
                              math.min(1, 0.76 + 0.12 * i / math.max(1, n - 1)),
                              curve: Curves.easeOutBack,
                            ),
                            order: i,
                            focusNode: i == 0 ? _firstAction : null,
                          ),
                        // The button above the dimmed page, now a ×.
                        FocusTraversalOrder(
                          order: NumericFocusOrder(n.toDouble()),
                          child: _mainButton(closing: true),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _actionButton(
    SpeedDialAction action,
    Offset at,
    Curve curve, {
    required int order,
    FocusNode? focusNode,
  }) {
    final theme = Theme.of(context);
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final progress = curve.transform(_controller.value);
        return Transform.translate(
          offset: at * progress,
          child: Transform.scale(
            scale: progress.clamp(0, 1.2),
            child: Opacity(opacity: _controller.value, child: child),
          ),
        );
      },
      child: FocusTraversalOrder(
        order: NumericFocusOrder(order.toDouble()),
        // The main button's size and sides, on a phone too, so every
        // tooltip of the open dial is one size (owner, 2026-11-24, XC-69
        // line 3 A): Close has to keep them to fit.
        child: Tooltip(
          message: action.label,
          positionDelegate: (context) => speedDialTooltipPosition(context, at),
          constraints: const BoxConstraints(
            minHeight: SpeedDialButton.tooltipHeight,
          ),
          padding: SpeedDialButton.tooltipPadding,
          child: Semantics(
            button: true,
            child: SizedBox.square(
              dimension: SpeedDialButton.actionSize,
              child: Material(
                // The accent's light tint, opaque over the dimmed page.
                color: Color.alphaBlend(
                  theme.colorScheme.primary.withValues(alpha: 0.15),
                  theme.colorScheme.surface,
                ),
                shape: const CircleBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  focusNode: focusNode,
                  customBorder: const CircleBorder(),
                  onTap: () => _choose(action),
                  child: Icon(
                    action.icon,
                    size: 22,
                    color: theme.colorScheme.primary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final still = reducedMotion(context);
    _controller.duration = still
        ? Duration.zero
        : const Duration(milliseconds: 260);
    _controller.reverseDuration = still
        ? Duration.zero
        : const Duration(milliseconds: 160);
    return PopScope(
      // Back closes them first.
      canPop: !_open,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: OverlayPortal(
        controller: _portal,
        overlayChildBuilder: _overlay,
        child: KeyedSubtree(
          key: _anchor,
          // One node: the button, its name and whether it is open.
          child: MergeSemantics(
            child: Semantics(
              expanded: _open,
              child: _mainButton(closing: false),
            ),
          ),
        ),
      ),
    );
  }
}
