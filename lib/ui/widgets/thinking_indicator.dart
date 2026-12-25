import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../tokens.dart';
import 'reduced_motion.dart';

/// A lightweight "the model is thinking" indicator: three dots that rise and
/// fade in a staggered wave. Replaces a bare [CircularProgressIndicator] in the
/// Chat/Draw waiting states with something calmer and more intentional.
///
/// The animation stays within a fixed-height box so swapping it out for the
/// streamed content (Chat) or an arrived image (Draw) never reflows neighbours.
/// While the system asks for less motion the dots rest in a row at full
/// opacity (XC-70.16 A).
class ThinkingIndicator extends StatefulWidget {
  const ThinkingIndicator({
    super.key,
    this.dotSize = 7,
    this.color,
    this.gap = AppSpacing.xs,
  });

  /// Diameter of each dot.
  final double dotSize;

  /// Dot color; defaults to the app accent.
  final Color? color;

  /// Horizontal gap between dots.
  final double gap;

  @override
  State<ThinkingIndicator> createState() => _ThinkingIndicatorState();
}

class _ThinkingIndicatorState extends State<ThinkingIndicator>
    with
        SingleTickerProviderStateMixin,
        WidgetsBindingObserver,
        ReducedMotionLoop {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  @override
  AnimationController get loop => _c;

  // Phase offsets so the three dots animate as a travelling wave, not in unison.
  static const _phases = [0.0, 0.18, 0.36];

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? context.appAccent;
    final rise = widget.dotSize * 0.9; // vertical travel
    // Fixed box: dot + full rise + a little breathing room, so height is stable.
    final boxH = widget.dotSize + rise + 4;
    return SizedBox(
      height: boxH,
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) {
          return Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (var i = 0; i < _phases.length; i++) ...[
                if (i > 0) SizedBox(width: widget.gap),
                _dot(i, color, rise),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _dot(int i, Color color, double rise) {
    // A smooth 0..1..0 pulse via a raised sine, phase-shifted per dot.
    final t = (_c.value + _phases[i]) % 1.0;
    final wave = (math.sin(t * 2 * math.pi) + 1) / 2; // 0..1
    // At rest, in a row at full opacity.
    final lift = loopStill ? 0.0 : wave * rise;
    final opacity = loopStill ? 1.0 : 0.4 + wave * 0.6; // 0.4..1.0
    return Transform.translate(
      offset: Offset(0, -lift),
      child: Container(
        width: widget.dotSize,
        height: widget.dotSize,
        decoration: BoxDecoration(
          color: color.withValues(alpha: opacity),
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}

/// The Draw "generating an image" indicator: two soft dots using the theme's
/// secondary colour and app accent, gently orbiting a common centre. A calm,
/// minimal loop distinct from Chat's thinking dots. While the system asks
/// for less motion the two stand apart, side by side (XC-70.16 A).
class GeneratingIndicator extends StatefulWidget {
  const GeneratingIndicator({super.key, this.color});

  /// Accent color for the second dot; defaults to the app accent.
  final Color? color;

  @override
  State<GeneratingIndicator> createState() => _GeneratingIndicatorState();
}

class _GeneratingIndicatorState extends State<GeneratingIndicator>
    with
        SingleTickerProviderStateMixin,
        WidgetsBindingObserver,
        ReducedMotionLoop {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 3000),
  );

  /// At rest at 0, the dots stand apart, left and right of the centre.
  @override
  AnimationController get loop => _c;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = widget.color ?? context.appAccent;
    final secondary = Theme.of(context).colorScheme.secondary;
    return AnimatedBuilder(
      animation: _c,
      builder: (_, _) => CustomPaint(
        size: Size.infinite,
        painter: _TwinOrbitPainter(_c.value, secondary, accent),
      ),
    );
  }
}

class _TwinOrbitPainter extends CustomPainter {
  _TwinOrbitPainter(this.progress, this.c1, this.c2);
  final double progress;
  final Color c1;
  final Color c2;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    // Scale orbit + dot to the slot so it looks right at any thumbnail size.
    final r = size.shortestSide * 0.075;
    final dot = size.shortestSide * 0.05;
    final a1 = progress * math.pi * 2;
    final a2 = a1 + math.pi;
    final p1 = center + Offset(math.cos(a1) * r, math.sin(a1) * r);
    final p2 = center + Offset(math.cos(a2) * r, math.sin(a2) * r);
    canvas.drawCircle(p1, dot, Paint()..color = c1.withValues(alpha: 0.9));
    canvas.drawCircle(p2, dot, Paint()..color = c2.withValues(alpha: 0.9));
  }

  @override
  bool shouldRepaint(_TwinOrbitPainter old) =>
      old.progress != progress || old.c1 != c1 || old.c2 != c2;
}
