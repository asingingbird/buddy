import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'translate_controller.dart' show OcrBox;

/// What a picture shows while it is translated (IMG-13 A, owner
/// 2026-11-22): a soft light sweeps down it while OCR reads; then each line
/// OCR found is outlined, top to bottom, until its translation arrives; and
/// each translation arrives with a light edge passing across it. Drawn over
/// the picture, its size and place; the card shows stage text instead when
/// the system asks for reduced motion. The OCR tool draws its reading with
/// it too (owner, 2026-11-24): the sweep, then each line outlined, staying.
class TranslateScanLayer extends StatefulWidget {
  const TranslateScanLayer({
    super.key,
    required this.found,
    required this.boxes,
    this.foundQuads = const [],
    this.revealFound = true,
  });

  /// The lines OCR found to translate, normalized `[left, top, width,
  /// height]`; empty while it reads.
  final List<List<double>> found;

  /// For each of [found] by index, its corners along its slant, normalized
  /// x then y (top-left, top-right, bottom-right, bottom-left as it reads),
  /// or null for a level line: a tilted line is outlined along its slant.
  /// Empty: every line is outlined by its bounds.
  final List<List<double>?> foundQuads;

  /// Whether lines already found when the layer is first built come in one
  /// after another, top to bottom, as when OCR has just found them; false
  /// outlines them at once (a card read earlier, shown again).
  final bool revealFound;

  /// The translations arrived so far.
  final List<OcrBox> boxes;

  @override
  State<TranslateScanLayer> createState() => _TranslateScanLayerState();
}

class _TranslateScanLayerState extends State<TranslateScanLayer>
    with SingleTickerProviderStateMixin {
  /// Ticks only while something moves (review 2026-11-23): the sweep while
  /// OCR reads, outlines fading in, an edge passing a new translation. A
  /// run waiting minutes on a model draws nothing new, so it repaints
  /// nothing.
  late final Ticker _ticker = createTicker(_tick);
  Duration _now = Duration.zero;

  /// [_now] when the ticker last started: a restarted ticker counts from
  /// zero again.
  Duration _base = Duration.zero;

  void _tick(Duration elapsed) {
    setState(() => _now = _base + elapsed);
    if (!_moving()) _ticker.stop();
  }

  /// Whether anything is drawn differently a moment from now.
  bool _moving() {
    final found = _foundAt;
    if (found == null) return true;
    if (_now < found + scanOutlineStagger + scanOutlineFade) return true;
    return _arrived.values.any((at) => _now - at < scanRevealEdge);
  }

  void _wake() {
    if (_ticker.isActive || !_moving()) return;
    _base = _now;
    _ticker.start();
  }

  /// When OCR's lines arrived.
  Duration? _foundAt;

  /// When each translation arrived, by [_keyOf].
  final _arrived = <String, Duration>{};

  @override
  void initState() {
    super.initState();
    if (!widget.revealFound && widget.found.isNotEmpty) {
      // Outlined as if found long enough ago for every outline to be in.
      _foundAt = -(scanOutlineStagger + scanOutlineFade);
    }
    // Translations already shown when the layer is built (a card built
    // again mid-run: scrolled back into view, or Translate opened again)
    // arrived long ago: no edge passes over them again (owner, 2026-11-27,
    // TR-47.2 A). One arriving later still gets its edge.
    for (final box in widget.boxes) {
      _arrived[_keyOf(box)] = -scanRevealEdge;
    }
    _note();
    _ticker.start();
  }

  @override
  void didUpdateWidget(TranslateScanLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _note();
    _wake();
  }

  void _note() {
    if (widget.found.isNotEmpty) _foundAt ??= _now;
    for (final box in widget.boxes) {
      _arrived.putIfAbsent(_keyOf(box), () => _now);
    }
  }

  static String _keyOf(OcrBox box) => '${box.box.join(',')}|${box.tgt}';

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeSemantics(
      // Its frames repaint the layer alone, not the card under it.
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.infinite,
          painter: _ScanPainter(
            now: _now,
            found: widget.found,
            foundQuads: widget.foundQuads,
            foundAt: _foundAt,
            boxes: [
              for (final box in widget.boxes)
                (box: box, at: _arrived[_keyOf(box)] ?? _now),
            ],
            colour: Theme.of(context).colorScheme.primary,
          ),
        ),
      ),
    ),
  );
}

/// One pass of the light down the picture while OCR reads.
const scanSweepPeriod = Duration(milliseconds: 2400);

/// How long the outlines take to appear, top to bottom, once OCR is done.
const scanOutlineStagger = Duration(milliseconds: 600);

/// How long one outline takes to fade in.
const scanOutlineFade = Duration(milliseconds: 300);

/// How long the light edge takes to pass across an arrived translation.
const scanRevealEdge = Duration(milliseconds: 700);

class _ScanPainter extends CustomPainter {
  _ScanPainter({
    required this.now,
    required this.found,
    required this.foundQuads,
    required this.foundAt,
    required this.boxes,
    required this.colour,
  });

  final Duration now;
  final List<List<double>> found;
  final List<List<double>?> foundQuads;
  final Duration? foundAt;
  final List<({OcrBox box, Duration at})> boxes;
  final Color colour;

  static double _ease(double t) {
    final c = t.clamp(0.0, 1.0);
    return 1 - math.pow(1 - c, 3).toDouble();
  }

  static Rect _scaled(List<double> r, Size size) => Rect.fromLTWH(
    r[0] * size.width,
    r[1] * size.height,
    r[2] * size.width,
    r[3] * size.height,
  );

  static String _rectKey(List<double> r) => r.join(',');

  /// [quad]'s corners in [size], 3 px outside it as a level line's outline
  /// is, or null for a level line or a degenerate quad.
  static List<Offset>? _slantedCorners(List<double>? quad, Size size) {
    if (quad == null || quad.length < 8) return null;
    final p = [
      for (var k = 0; k < 4; k++)
        Offset(quad[2 * k] * size.width, quad[2 * k + 1] * size.height),
    ];
    final along = p[1] - p[0], across = p[3] - p[0];
    if (along.distance < 1e-6 || across.distance < 1e-6) return null;
    final u = along / along.distance * 3, v = across / across.distance * 3;
    return [p[0] - u - v, p[1] + u - v, p[2] + u + v, p[3] - u + v];
  }

  /// [quad]'s outline in [size] ([_slantedCorners]), or null.
  static Path? _slanted(List<double>? quad, Size size) {
    final c = _slantedCorners(quad, size);
    return c == null ? null : (Path()..addPolygon(c, true));
  }

  /// The light edge passing across a tilted unit's lines (their [quads]):
  /// clipped to their slanted outlines and moving along the first one's
  /// slant, [t] of the way (owner, 2026-11-27, TR-47.1 A: an upright band
  /// over their bounds lit the lines beside them). False when a quad is
  /// degenerate, for the upright edge.
  bool _paintSlantedEdge(
    Canvas canvas,
    Size size,
    List<List<double>> quads,
    double t,
  ) {
    final corners = [for (final q in quads) _slantedCorners(q, size)];
    if (corners.isEmpty || corners.any((c) => c == null)) return false;
    final first = corners.first!;
    final along = first[1] - first[0];
    final u = along / along.distance;
    final v = Offset(-u.dy, u.dx);
    double dot(Offset p, Offset d) => p.dx * d.dx + p.dy * d.dy;
    final points = [for (final c in corners) ...c!];
    final s = points.map((p) => dot(p, u));
    final n = points.map((p) => dot(p, v));
    final s0 = s.reduce(math.min), s1 = s.reduce(math.max);
    final x = s0 + (s1 - s0) * _ease(t);
    // In the frame turned along the slant: x along it, y across.
    final edge = Rect.fromLTRB(
      x - 24,
      n.reduce(math.min),
      x + 4,
      n.reduce(math.max),
    );
    canvas.save();
    final clip = Path();
    for (final c in corners) {
      clip.addPolygon(c!, true);
    }
    canvas.clipPath(clip);
    canvas.rotate(math.atan2(u.dy, u.dx));
    canvas.drawRect(
      edge,
      Paint()
        ..shader = LinearGradient(
          colors: [colour.withValues(alpha: 0), colour.withValues(alpha: 0.6)],
        ).createShader(edge),
    );
    canvas.restore();
    return true;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final foundTime = foundAt;
    // While OCR reads: a soft light sweeps down, a line at its foot.
    if (foundTime == null) {
      final period = scanSweepPeriod.inMicroseconds;
      final p = (now.inMicroseconds % period) / period;
      final y = -12 + (size.height + 24) * p;
      final band = Rect.fromLTRB(0, y - 60, size.width, y + 6);
      canvas.drawRect(
        band,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              colour.withValues(alpha: 0),
              colour.withValues(alpha: 0.35),
            ],
          ).createShader(band),
      );
      canvas.drawRect(
        Rect.fromLTWH(0, y, size.width, 2),
        Paint()..color = colour.withValues(alpha: 0.9),
      );
      return;
    }
    // Each found line not yet translated: outlined, top to bottom.
    final translated = {
      for (final b in boxes)
        for (final r in b.box.sourceBoxes) _rectKey(r),
    };
    final outline = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..strokeJoin = StrokeJoin.round;
    for (final (i, r) in found.indexed) {
      if (r.length < 4 || translated.contains(_rectKey(r))) continue;
      final start = foundTime + scanOutlineStagger * r[1].clamp(0.0, 1.0);
      final t = (now - start).inMicroseconds / scanOutlineFade.inMicroseconds;
      if (t <= 0) continue;
      outline.color = colour.withValues(alpha: 0.85 * _ease(t));
      final quad = i < foundQuads.length ? foundQuads[i] : null;
      if (_slanted(quad, size) case final path?) {
        canvas.drawPath(path, outline);
        continue;
      }
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          _scaled(r, size).inflate(3),
          const Radius.circular(4),
        ),
        outline,
      );
    }
    // Each translation as it arrives: a light edge passing across it.
    for (final arrival in boxes) {
      final box = arrival.box;
      final t =
          (now - arrival.at).inMicroseconds / scanRevealEdge.inMicroseconds;
      if (t < 0 || t >= 1 || box.sourceBoxes.isEmpty) continue;
      if (box.quads.length == box.sourceBoxes.length &&
          _paintSlantedEdge(canvas, size, box.quads, t)) {
        continue;
      }
      var area = _scaled(box.sourceBoxes.first, size);
      for (final r in box.sourceBoxes.skip(1)) {
        area = area.expandToInclude(_scaled(r, size));
      }
      area = area.inflate(3);
      final x = area.left + area.width * _ease(t);
      final edge = Rect.fromLTRB(x - 24, area.top, x + 4, area.bottom);
      canvas.save();
      canvas.clipRect(area);
      canvas.drawRect(
        edge,
        Paint()
          ..shader = LinearGradient(
            colors: [
              colour.withValues(alpha: 0),
              colour.withValues(alpha: 0.6),
            ],
          ).createShader(edge),
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_ScanPainter old) => true;
}
