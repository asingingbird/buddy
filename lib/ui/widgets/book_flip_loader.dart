import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../tokens.dart';
import 'reduced_motion.dart';

/// A small book whose pages flip while the model is answering: three sheets
/// rotate about the spine in a staggered loop, so the book reads as "leafing
/// through" rather than three unrelated things spinning.
///
/// [caption] is REQUIRED: a default English string would render untranslated at
/// any call site that omitted it, which no test can see. Callers pass
/// `l10n.dictionaryStatusLookingUpFallback` (or a more specific status).
/// With [showCaption] false the book stands alone and the caption becomes its
/// accessibility label, so screen readers still hear what is happening.
/// While the system asks for less motion the book stays open, no page
/// turning (XC-70.16 A).
class BookFlipLoader extends StatefulWidget {
  const BookFlipLoader({
    super.key,
    required this.caption,
    this.showCaption = true,
  });

  /// Shown under the book. Kept short — it sits inside a card.
  final String caption;
  final bool showCaption;

  @override
  State<BookFlipLoader> createState() => BookFlipLoaderState();
}

class BookFlipLoaderState extends State<BookFlipLoader>
    with
        SingleTickerProviderStateMixin,
        WidgetsBindingObserver,
        ReducedMotionLoop {
  late final AnimationController _c = AnimationController(
    duration: const Duration(milliseconds: 1800),
    vsync: this,
  );

  @override
  AnimationController get loop => _c;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ink = context.appSecondaryText;
    final accent = context.appAccent;
    final surface = context.appSurface;
    final book = SizedBox(
      width: 56,
      height: 34,
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) => CustomPaint(
          size: Size.infinite,
          painter: _BookFlipPainter(
            progress: _c.value,
            turning: !loopStill,
            accent: accent,
            ink: ink,
            surface: surface,
          ),
        ),
      ),
    );
    if (!widget.showCaption) {
      return Semantics(container: true, label: widget.caption, child: book);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        book,
        const SizedBox(height: AppSpacing.sm),
        Text(
          widget.caption,
          style: AppTypography.micro(context).copyWith(color: ink),
        ),
      ],
    );
  }
}

class _BookFlipPainter extends CustomPainter {
  _BookFlipPainter({
    required this.progress,
    required this.turning,
    required this.accent,
    required this.ink,
    required this.surface,
  });

  final double progress;

  /// False: the open book alone, no page turning.
  final bool turning;
  final Color accent;
  final Color ink;
  final Color surface;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final cx = w / 2;

    final bookW = size.shortestSide * 1.5;
    final bookH = size.shortestSide * 0.8;
    final pageW = bookW / 2;
    final cy = h / 2;
    // Corner rounding scales with the book so it stays proportional at any size.
    final corner = Radius.circular(size.shortestSide * 0.09);

    final spineY1 = cy - bookH / 2;
    final spineY2 = cy + bookH / 2;

    final paintOutline = Paint()
      ..color = ink.withValues(alpha: 0.45)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    final paintFill = Paint()
      ..color = surface
      ..style = PaintingStyle.fill;

    // The two static halves of the open book.
    final leftRect = Rect.fromLTRB(cx - pageW, spineY1, cx, spineY2);
    final leftRRect = RRect.fromRectAndCorners(
      leftRect,
      topLeft: corner,
      bottomLeft: corner,
    );
    canvas.drawRRect(leftRRect, paintFill);
    canvas.drawRRect(leftRRect, paintOutline);

    final rightRect = Rect.fromLTRB(cx, spineY1, cx + pageW, spineY2);
    final rightRRect = RRect.fromRectAndCorners(
      rightRect,
      topRight: corner,
      bottomRight: corner,
    );
    canvas.drawRRect(rightRRect, paintFill);
    canvas.drawRRect(rightRRect, paintOutline);

    // The spine.
    canvas.drawLine(
      Offset(cx, spineY1),
      Offset(cx, spineY2),
      Paint()
        ..color = ink.withValues(alpha: 0.5)
        ..strokeWidth = 1.5,
    );

    // Flipping pages, each offset in the loop.
    const int pageCount = 3;
    for (int i = 0; i < (turning ? pageCount : 0); i++) {
      final double t = (progress + i / pageCount) % 1.0;
      // Only the first 60% of each slot is a visible turn; the rest is the page
      // resting on the left stack, which the static halves already draw.
      if (t > 0.6) continue;

      final p = Curves.easeInOut.transform(t / 0.6);

      final currentW = pageW * math.cos(p * math.pi);
      final liftY = -bookH * 0.15 * math.sin(p * math.pi);

      final sign = p < 0.5 ? 1.0 : -1.0;
      final cpX =
          cx + (currentW * 0.4) + (pageW * 0.3 * math.sin(p * math.pi) * sign);
      final cpY = spineY1 + liftY * 1.5;

      final outerX = cx + currentW;
      final topY = spineY1 + liftY;
      final bottomY = spineY2 + liftY;

      final path = Path();
      path.moveTo(cx, spineY1);
      path.quadraticBezierTo(cpX, cpY, outerX, topY);
      path.lineTo(outerX, bottomY);
      path.quadraticBezierTo(cpX, cpY + (spineY2 - spineY1), cx, spineY2);
      path.close();

      canvas.drawPath(path, paintFill);

      final gradient = ui.Gradient.linear(Offset(cx, cy), Offset(outerX, cy), [
        ink.withValues(alpha: 0.15 * math.sin(p * math.pi)),
        ink.withValues(alpha: 0.0),
      ]);
      canvas.drawPath(path, Paint()..shader = gradient);

      canvas.drawPath(
        path,
        Paint()
          ..color = accent.withValues(alpha: 0.7)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0,
      );
    }
  }

  @override
  bool shouldRepaint(_BookFlipPainter old) =>
      old.progress != progress ||
      old.turning != turning ||
      old.accent != accent ||
      old.ink != ink ||
      old.surface != surface;
}
