import 'package:material_ui/material_ui.dart';

/// Gives back the iOS back swipe to a page that asks before leaving, or that
/// has no route of its own to swipe (a tab whose Back returns to the page it
/// was opened from).
///
/// There a pushed page's back swipe follows the finger, and Flutter turns it
/// off for a route that may not pop (`PopScope(canPop: false)`), so the
/// swipe does nothing and the page's question never shows. While [enabled],
/// a swipe from the leading edge (the width the system swipe starts in)
/// calls [onSwipe], the page's own leave check, instead. Elsewhere (Android's
/// Back already asks through the PopScope; desktop pages have no swipe), and
/// while not [enabled], this adds nothing. Turning it on or off keeps the
/// page as it is (its scroll position, its fields).
class GuardedBackSwipe extends StatefulWidget {
  const GuardedBackSwipe({
    super.key,
    required this.enabled,
    required this.onSwipe,
    required this.child,
  });

  final bool enabled;
  final VoidCallback onSwipe;
  final Widget child;

  /// The edge the swipe starts in, as `CupertinoPageRoute`'s.
  static const edgeWidth = 20.0;

  /// How far, or how fast, a swipe goes before it asks.
  static const _distance = 48.0;
  static const _velocity = 300.0;

  @override
  State<GuardedBackSwipe> createState() => _GuardedBackSwipeState();
}

class _GuardedBackSwipeState extends State<GuardedBackSwipe> {
  var _dragged = 0.0;

  @override
  Widget build(BuildContext context) {
    final ios = Theme.of(context).platform == TargetPlatform.iOS;
    final on = widget.enabled && ios;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final padding = MediaQuery.paddingOf(context);
    // Towards the trailing edge: right in a left-to-right layout.
    double forward(double dx) => rtl ? -dx : dx;
    // The same Stack on or off, so the page keeps its element; the child
    // gets the constraints it would get alone.
    return Stack(
      fit: StackFit.passthrough,
      children: [
        widget.child,
        if (on)
          PositionedDirectional(
            start: 0,
            top: 0,
            bottom: 0,
            width:
                GuardedBackSwipe.edgeWidth +
                (rtl ? padding.right : padding.left),
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragStart: (_) => _dragged = 0,
              onHorizontalDragUpdate: (d) => _dragged += forward(d.delta.dx),
              onHorizontalDragEnd: (d) {
                final fast =
                    forward(d.primaryVelocity ?? 0) >
                    GuardedBackSwipe._velocity;
                if (fast || _dragged > GuardedBackSwipe._distance) {
                  widget.onSwipe();
                }
              },
            ),
          ),
      ],
    );
  }
}
