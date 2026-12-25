import 'dart:math' as math;

// Geometry for lines that are not level (design §5.2, §5.3). The detector
// returns one region per line at any angle; its minimum-area rectangle gives
// the line's long axis, and recognition reads an upright strip sampled along
// it. Which way round a strip reads is left to the recognizer's confidence.

/// A line's minimum-area rectangle.
///
/// [quad] holds four corners, x then y, of the upright strip it maps to:
/// top-left, top-right, bottom-right, bottom-left. The strip runs along the
/// long axis, whose [angle] is in (-90, 90] degrees, positive clockwise in
/// image coordinates, so a vertical column (90°) starts at its top and its
/// right side is the strip's top edge. [length] is along the axis,
/// [thickness] across it.
typedef OcrRect = ({
  List<double> quad,
  double angle,
  double length,
  double thickness,
});

/// The minimum-area rectangle around [points] (x, y pairs).
OcrRect minAreaRect(List<double> points) {
  final hull = _convexHull([
    for (var i = 0; i + 1 < points.length; i += 2) (points[i], points[i + 1]),
  ]);
  var best = double.infinity;
  var ux = 1.0, uy = 0.0;
  var minU = 0.0, maxU = 0.0, minV = 0.0, maxV = 0.0;
  for (var i = 0; i < hull.length; i++) {
    final (ax, ay) = hull[i];
    final (bx, by) = hull[(i + 1) % hull.length];
    final dx = bx - ax, dy = by - ay;
    final norm = math.sqrt(dx * dx + dy * dy);
    if (norm == 0 && hull.length > 1) continue;
    final ex = hull.length == 1 ? 1.0 : dx / norm;
    final ey = hull.length == 1 ? 0.0 : dy / norm;
    var lo = double.infinity, hi = -double.infinity;
    var lo2 = double.infinity, hi2 = -double.infinity;
    for (final (x, y) in hull) {
      final s = x * ex + y * ey;
      final t = -x * ey + y * ex;
      lo = math.min(lo, s);
      hi = math.max(hi, s);
      lo2 = math.min(lo2, t);
      hi2 = math.max(hi2, t);
    }
    final area = (hi - lo) * (hi2 - lo2);
    if (area < best - 1e-9) {
      best = area;
      ux = ex;
      uy = ey;
      (minU, maxU, minV, maxV) = (lo, hi, lo2, hi2);
    }
  }
  // Make u the long axis.
  if (maxV - minV > maxU - minU) {
    final (px, py) = (ux, uy);
    ux = -py;
    uy = px;
    (minU, maxU, minV, maxV) = (minV, maxV, -maxU, -minU);
  }
  return _rect(ux, uy, minU, maxU, minV, maxV);
}

/// The rectangle around [points] (x, y pairs) whose long axis lies at
/// [angle] degrees: for a line too short for its own angle to be trusted,
/// which takes its page's.
OcrRect rectAlong(List<double> points, double angle) {
  final a = angle * math.pi / 180;
  final ux = math.cos(a), uy = math.sin(a);
  var minU = double.infinity, maxU = -double.infinity;
  var minV = double.infinity, maxV = -double.infinity;
  for (var i = 0; i + 1 < points.length; i += 2) {
    final x = points[i], y = points[i + 1];
    final s = x * ux + y * uy;
    final t = -x * uy + y * ux;
    minU = math.min(minU, s);
    maxU = math.max(maxU, s);
    minV = math.min(minV, t);
    maxV = math.max(maxV, t);
  }
  return _rect(ux, uy, minU, maxU, minV, maxV);
}

/// The rectangle spanning [minU]..[maxU] along the axis (ux, uy) and
/// [minV]..[maxV] across it, with the axis pointing right or straight down.
OcrRect _rect(
  double ux,
  double uy,
  double minU,
  double maxU,
  double minV,
  double maxV,
) {
  if (ux < -1e-12 || (ux.abs() <= 1e-12 && uy < 0)) {
    ux = -ux;
    uy = -uy;
    (minU, maxU, minV, maxV) = (-maxU, -minU, -maxV, -minV);
  }
  // v is u turned 90° clockwise in image coordinates: (-uy, ux).
  final vx = -uy, vy = ux;
  final cu = (minU + maxU) / 2, cv = (minV + maxV) / 2;
  final cx = ux * cu + vx * cv, cy = uy * cu + vy * cv;
  final hl = (maxU - minU) / 2, ht = (maxV - minV) / 2;
  final quad = [
    cx - ux * hl - vx * ht, cy - uy * hl - vy * ht, // top-left
    cx + ux * hl - vx * ht, cy + uy * hl - vy * ht, // top-right
    cx + ux * hl + vx * ht, cy + uy * hl + vy * ht, // bottom-right
    cx - ux * hl + vx * ht, cy - uy * hl + vy * ht, // bottom-left
  ];
  var angle = math.atan2(uy, ux) * 180 / math.pi;
  if (angle.abs() < 1e-9) angle = 0;
  return (
    quad: [for (final v in quad) _tidy(v)],
    angle: angle,
    length: _tidy(maxU - minU),
    thickness: _tidy(maxV - minV),
  );
}

/// Rounds away floating-point noise, so an axis-aligned rectangle comes back
/// as exactly its own corners.
double _tidy(double v) {
  final r = v.roundToDouble();
  return (v - r).abs() < 1e-9 ? r : v;
}

/// Andrew's monotone chain; collinear points are dropped.
List<(double, double)> _convexHull(List<(double, double)> points) {
  final p = [
    ...points,
  ]..sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
  if (p.length < 3) return p;
  double cross((double, double) o, (double, double) a, (double, double) b) =>
      (a.$1 - o.$1) * (b.$2 - o.$2) - (a.$2 - o.$2) * (b.$1 - o.$1);
  final lower = <(double, double)>[];
  for (final q in p) {
    while (lower.length >= 2 &&
        cross(lower[lower.length - 2], lower.last, q) <= 0) {
      lower.removeLast();
    }
    lower.add(q);
  }
  final upper = <(double, double)>[];
  for (final q in p.reversed) {
    while (upper.length >= 2 &&
        cross(upper[upper.length - 2], upper.last, q) <= 0) {
      upper.removeLast();
    }
    upper.add(q);
  }
  return [...lower..removeLast(), ...upper..removeLast()];
}

/// A recognized reading of one line.
typedef OcrReading = ({String text, double confidence});

/// A reading at least this sure is kept without reading the line another way.
/// Measured: right way round 0.97–1.00, the wrong way at most 0.87.
const _sureEnough = 0.9;

/// Another reading must beat the first by this much to replace it.
const _margin = 0.1;

/// A reading's confidence, counting one with no visible characters as none:
/// PP-OCRv6 reads a Korean line as one confident space.
double _sureness(OcrReading r) => r.text.trim().isEmpty ? 0 : r.confidence;

/// Whether [first] is unsure enough to read the line another way round.
bool needsAnotherReading(OcrReading first) => _sureness(first) < _sureEnough;

/// Which reading to keep: 0 for [first], i for `others[i - 1]`. Another
/// reading wins only when it beats [first] by [_margin] (the most confident
/// of those that do).
int pickReading(OcrReading first, List<OcrReading> others) {
  var best = 0;
  var bestConfidence = _sureness(first) + _margin;
  for (var i = 0; i < others.length; i++) {
    if (_sureness(others[i]) >= bestConfidence) {
      best = i + 1;
      bestConfidence = _sureness(others[i]);
    }
  }
  return best;
}

/// Which recognizer reads first: [auto] the general one, falling back to
/// Korean for lines it is unsure of; [korean] the Korean one, for a source
/// language the user set to Korean, falling back to the general one
/// (design §5.7).
enum OcrScript { auto, korean }

/// What one picture's lines have shown so far about how it reads (review
/// 2026-11-23), so that later lines are read fewer ways and alike: every
/// line OCR was unsure of was read up to four ways, an icon's junk among
/// them, and a Korean picture in Auto read each line by the general
/// recognizer first, so a line such as "5,000원" kept that reading.
class OcrPageSense {
  /// Lines whose first reading was sure, upright.
  int sureUpright = 0;

  /// Lines a reading turned 180° won.
  int turnedWins = 0;

  /// Lines the Korean recognizer won, with Hangul, when it was not the first
  /// to read.
  int koreanWins = 0;

  /// Sure upright lines with none won turned after which a page is upright.
  static const settled = 8;

  /// Whether lines are still read turned 180°: until [settled] lines read
  /// surely upright and none read better turned.
  bool get tryTurned => turnedWins > 0 || sureUpright < settled;

  /// Whether lines are read by the Korean recognizer first: once it won one.
  bool get koreanFirst => koreanWins > 0;
}

/// The reading of one line to keep, made by [read] (the crop as cropped or
/// turned 180°, by the general or the Korean recognizer), and how it was made.
///
/// The first read uses the Korean recognizer when [script] says so, or
/// [page] has seen it win a line, and [hasKorean]; else the general one. A
/// sure first read is the only one. Otherwise the line is read turned 180°
/// with the same recognizer while [page] still tries that, and by the other
/// recognizer too when both are there (Korean in Auto, the general one for
/// a Korean source), turned as well when that is unsure. [pickReading]
/// keeps another reading only when it beats the first by its margin. What
/// the line showed is added to [page].
({OcrReading reading, bool turned, bool korean}) readBestWay({
  required OcrReading Function({required bool turned, required bool korean})
  read,
  required OcrScript script,
  required bool hasKorean,
  OcrPageSense? page,
}) {
  final firstKorean =
      (script == OcrScript.korean || (page?.koreanFirst ?? false)) && hasKorean;
  final tryTurned = page?.tryTurned ?? true;
  final first = read(turned: false, korean: firstKorean);
  final made = [(reading: first, turned: false, korean: firstKorean)];
  if (needsAnotherReading(first)) {
    if (tryTurned) {
      made.add((
        reading: read(turned: true, korean: firstKorean),
        turned: true,
        korean: firstKorean,
      ));
    }
    // The other recognizer: Korean in Auto; the general one for a Korean
    // source, whose pictures carry Chinese, Japanese and Latin-only lines
    // too (review 2026-11-23).
    if (hasKorean) {
      final other = !firstKorean;
      final reading = read(turned: false, korean: other);
      made.add((reading: reading, turned: false, korean: other));
      if (tryTurned && needsAnotherReading(reading)) {
        made.add((
          reading: read(turned: true, korean: other),
          turned: true,
          korean: other,
        ));
      }
    }
  } else if (page != null) {
    page.sureUpright++;
  }
  final best =
      made[pickReading(first, [for (final m in made.skip(1)) m.reading])];
  if (page != null) {
    if (best.turned) page.turnedWins++;
    // Only Hangul makes a page Korean: the Korean recognizer can also win a
    // Latin line, and read first it takes the page's 0s for o.
    if (best.korean && !firstKorean && _hasHangul(best.reading.text)) {
      page.koreanWins++;
    }
  }
  return best;
}

/// Whether [text] holds a Hangul syllable or letter.
bool _hasHangul(String text) => text.runes.any(
  (r) =>
      (r >= 0xac00 && r <= 0xd7a3) ||
      (r >= 0x1100 && r <= 0x11ff) ||
      (r >= 0x3130 && r <= 0x318f),
);

/// Where a line's characters lie along the line itself, from where the
/// recognizer placed them along the strip it read (`ctcDecodePlaced`):
/// [along], fractions of the strip's width, through the strip to the
/// picture and onto the line's [axis] (owner, 2026-11-24: a selection on
/// the picture begins where its letter is).
///
/// [strip] is the strip's top edge in the picture's pixels, its left end
/// then its right (`x0, y0, x1, y1`), the strip's padding included; the
/// strip read [turned] 180° runs the other way. [axis] is the line's own
/// axis in the same pixels, from where it begins to where it ends as it
/// reads. The result holds the same edges as fractions of [axis], clamped
/// to it: null when they do not run forward along it (the line drawn the
/// other way, or a degenerate axis).
List<double>? ocrEdgesAlong(
  List<double> along, {
  required bool turned,
  required List<double> strip,
  required List<double> axis,
}) {
  if (along.isEmpty || strip.length < 4 || axis.length < 4) return null;
  final ax = axis[2] - axis[0], ay = axis[3] - axis[1];
  final length2 = ax * ax + ay * ay;
  if (length2 < 1) return null;
  final sx = strip[2] - strip[0], sy = strip[3] - strip[1];
  final out = <double>[];
  for (final f in along) {
    final g = turned ? 1 - f : f;
    final px = strip[0] + sx * g - axis[0], py = strip[1] + sy * g - axis[1];
    final t = ((px * ax + py * ay) / length2).clamp(0.0, 1.0);
    if (out.isNotEmpty && t < out.last - 1e-6) return null;
    out.add(math.max(t, out.isEmpty ? 0.0 : out.last));
  }
  return out.last > out.first ? out : null;
}

/// [edges] (one per code unit of [text] and one after its last) of the
/// text [text] trims to: null when they don't fit [text].
List<double>? ocrEdgesTrimmed(String text, List<double>? edges) {
  if (edges == null || edges.length != text.length + 1) return null;
  final start = text.length - text.trimLeft().length;
  final kept = text.trim().length;
  return edges.sublist(start, start + kept + 1);
}

/// [edges] (fractions of a strip [inked]`.length` columns wide: one per
/// code unit of [text] and one after its last) with the text's ends, and
/// each edge between a space and a letter, moved onto where the letter's
/// ink begins or ends ([inked], a column each), when that is within [reach]
/// columns: the recognizer reads a space anywhere in its gap, and a letter
/// a little after its start. An edge with no such place near it stays; the
/// edges keep their order.
List<double> ocrEdgesOnInk(
  String text,
  List<double> edges,
  List<bool> inked, {
  required double reach,
}) {
  final w = inked.length;
  if (w < 2 || edges.length != text.length + 1 || text.isEmpty) return edges;
  bool blank(int i) => text[i].trim().isEmpty;
  // The column nearest [x] where ink begins ([begins]) or ends.
  int? snap(double x, {required bool begins}) {
    int? best;
    var bestDistance = double.infinity;
    final from = math.max(1, (x - reach).floor());
    final to = math.min(w - 1, (x + reach).ceil());
    for (var c = from; c <= to; c++) {
      final at = begins ? !inked[c - 1] && inked[c] : inked[c - 1] && !inked[c];
      if (!at) continue;
      final d = (c - x).abs();
      if (d < bestDistance) {
        bestDistance = d;
        best = c;
      }
    }
    return best;
  }

  final out = [...edges];
  for (var i = 0; i <= text.length; i++) {
    final before = i > 0 && !blank(i - 1);
    final after = i < text.length && !blank(i);
    // A letter after a space or the text's start begins on its ink; one
    // before a space or the text's end ends on it.
    final bool begins;
    if (after && (i == 0 || blank(i - 1))) {
      begins = true;
    } else if (before && (i == text.length || blank(i))) {
      begins = false;
    } else {
      continue;
    }
    final c = snap(edges[i] * w, begins: begins);
    if (c != null) out[i] = c / w;
  }
  // In order, each moved edge kept between its neighbours.
  for (var i = 1; i < out.length; i++) {
    if (out[i] < out[i - 1]) out[i] = out[i - 1];
  }
  return out;
}
