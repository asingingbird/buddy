import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import '../../services/ocr/ocr_text_role.dart';
import '../../ui/image_content_palette.dart';
import 'translate_controller.dart' show OcrBox;

export 'translate_overlay_alignment.dart' show alignedOverlayRect;

/// How a unit of [lines] is aligned. A single label, button or value lines
/// up first with [neighbours], the lines just above and below it in its
/// column ([_alignedWithNeighbours]): a list's items share a left edge
/// whatever region holds them. With no such evidence it is placed in its
/// [container]: centred within a tenth of the container's width of its
/// middle, else end-aligned when right of it. A one-line paragraph is
/// drawn from its start. Two or more lines are centred when their middles
/// agree within a tenth of the widest line and no worse than their edges,
/// drawn from their end when their right edges agree so and better than
/// their left ones, else from their start (a label's or a button's that
/// agree on nothing are centred). A paragraph takes these cues too, unless
/// its lines start together ([_startTogether]) (the owner's TR-54.3 A,
/// 2026-11-30: before, every paragraph was drawn from its start, and a
/// dialog's centred message lost its centring when translated), or it has
/// two lines, the first starting later than the second (BD-TR-54.3 B).
TextAlign detectTextAlign(
  OcrTextRole role,
  List<Rect> lines,
  Rect container, {
  List<Rect> neighbours = const [],
}) {
  if (lines.isEmpty) return TextAlign.start;

  if (lines.length == 1) {
    if (role == OcrTextRole.label ||
        role == OcrTextRole.button ||
        role == OcrTextRole.metadata) {
      final line = lines.single;
      if (_alignedWithNeighbours(line, neighbours) case final align?) {
        return align;
      }
      final tol = container.width * 0.1;
      if ((line.center.dx - container.center.dx).abs() <= tol) {
        return TextAlign.center;
      }
      if (line.center.dx > container.center.dx + tol) {
        return TextAlign.end;
      }
      return TextAlign.start;
    }
    return TextAlign.start;
  }
  if (role == OcrTextRole.paragraph && _startTogether(lines)) {
    return TextAlign.start;
  }

  double maxLeftDiff = 0, maxRightDiff = 0, maxCenterDiff = 0;
  final first = lines.first;
  for (var i = 1; i < lines.length; i++) {
    final line = lines[i];
    maxLeftDiff = math.max(maxLeftDiff, (line.left - first.left).abs());
    maxRightDiff = math.max(maxRightDiff, (line.right - first.right).abs());
    maxCenterDiff = math.max(
      maxCenterDiff,
      (line.center.dx - first.center.dx).abs(),
    );
  }

  final width = lines.map((r) => r.width).reduce(math.max);
  final tol = width * 0.1;

  if (maxCenterDiff <= tol &&
      maxCenterDiff <= maxLeftDiff &&
      maxCenterDiff <= maxRightDiff) {
    return TextAlign.center;
  }
  if (maxRightDiff <= tol && maxRightDiff < maxLeftDiff) {
    // A two-line paragraph whose first line starts later than its second
    // keeps its start (the owner's BD-TR-54.3 B, 2026-12-01): a Chinese
    // paragraph indents its first line two characters, and with a full
    // second line it looks just like a right-aligned two-line block. Such a
    // block whose first line is the shorter is drawn from its start too.
    if (role == OcrTextRole.paragraph && lines.length == 2) {
      final ordered = [...lines]..sort((a, b) => a.top.compareTo(b.top));
      if (ordered.first.left > ordered.last.left) return TextAlign.start;
    }
    return TextAlign.end;
  }
  if (maxLeftDiff <= tol) {
    return TextAlign.start;
  }

  if (role == OcrTextRole.label || role == OcrTextRole.button) {
    return TextAlign.center;
  }
  return TextAlign.start;
}

/// Whether a paragraph's [lines] start together: their left edges within
/// half their median height of one another, as a shared edge is for a
/// label ([_alignedWithNeighbours]), or, with three or more lines, those
/// after the first, its first line indented or hanging. Lines of one width,
/// a justified paragraph's, make the middles and both edges agree alike,
/// and such a tie keeps the start (TR-54.3 A); a justified paragraph whose
/// first line is indented and whose last is nearly full has right edges
/// that agree better than its left ones, and stays at its start too.
bool _startTogether(List<Rect> lines) {
  final heights = [for (final line in lines) line.height]..sort();
  final tolerance = heights[heights.length ~/ 2] / 2;
  bool together(Iterable<Rect> group) {
    final lefts = [for (final line in group) line.left];
    return lefts.reduce(math.max) - lefts.reduce(math.min) <= tolerance;
  }

  final ordered = [...lines]..sort((a, b) => a.top.compareTo(b.top));
  return together(ordered) ||
      (ordered.length >= 3 && together(ordered.skip(1)));
}

/// How [line] lines up with the lines near it among [neighbours] (at most
/// three of its heights above or below; a line beside it shares no edge or
/// middle with it): start when a left edge matches within half its height,
/// else end when a right edge does, else centre when a middle matches
/// within a quarter; null when none is near or none matches. A shared middle
/// is the weaker evidence, as lines of different widths can share one by
/// chance: on the owner's pictures centred lines matched within 0.21 of a
/// height, chance ones (an item whose icon OCR read apart) from 0.26.
TextAlign? _alignedWithNeighbours(Rect line, List<Rect> neighbours) {
  final tol = line.height / 2;
  final near = [
    for (final n in neighbours)
      if (math.max(n.top - line.bottom, line.top - n.bottom) <= line.height * 3)
        n,
  ];
  if (near.any((n) => (n.left - line.left).abs() <= tol)) {
    return TextAlign.start;
  }
  if (near.any((n) => (n.right - line.right).abs() <= tol)) {
    return TextAlign.end;
  }
  if (near.any((n) => (n.center.dx - line.center.dx).abs() <= tol / 2)) {
    return TextAlign.center;
  }
  return null;
}

/// [detectTextAlign] for [box] drawn at [drawnW] × [drawnH], against its
/// region and the other OCR lines among [lines] (normalized, as the
/// overlay's obstacles; the box's own lines are left out).
TextAlign detectOcrBoxTextAlign(
  OcrBox box,
  double drawnW,
  double drawnH, {
  List<List<double>> lines = const [],
}) {
  if (!_isFiniteRect(box.regionRect)) return TextAlign.start;
  Rect drawn(List<double> r) =>
      Rect.fromLTWH(r[0] * drawnW, r[1] * drawnH, r[2] * drawnW, r[3] * drawnH);
  final own = <Rect>[
    for (final rect in box.sourceBoxes)
      if (_isFiniteRect(rect)) drawn(rect),
  ];
  return detectTextAlign(
    box.role,
    own,
    drawn(box.regionRect),
    neighbours: [
      for (final rect in lines)
        if (_isFiniteRect(rect) && !own.contains(drawn(rect))) drawn(rect),
    ],
  );
}

bool _isFiniteRect(List<double> rect) =>
    rect.length >= 4 &&
    rect.take(4).every((value) => value.isFinite) &&
    rect[2] > 0 &&
    rect[3] > 0;

/// [sourceBoxes] (normalized) padded into erase masks: 0.15 of [lineHeight]
/// above and below and 0.25 of it at each end, pushed back from every one of
/// [obstacles] they would grow over. [across] is the picture's width over
/// its height: a line height is a share of its height, the side padding a
/// share of its width (review 2026-11-23: it was 0.11 of a line on a phone
/// screenshot and a whole one on a 4:1 banner).
List<List<double>> expandedLineMasks(
  List<List<double>> sourceBoxes,
  double lineHeight, {
  List<List<double>> obstacles = const [],
  double across = 1,
}) {
  if (sourceBoxes.isEmpty) return const [];
  if (lineHeight <= 0) {
    lineHeight = sourceBoxes.map((r) => r[3]).reduce((a, b) => a < b ? a : b);
  }
  final padY = lineHeight * 0.15;
  final padX = lineHeight * 0.25 / across;

  return sourceBoxes.map((r) {
    double left = r[0] - padX;
    double top = r[1] - padY;
    double right = r[0] + r[2] + padX;
    double bottom = r[1] + r[3] + padY;

    for (final obs in obstacles) {
      // Skip if the obstacle is actually this source box, or very highly
      // overlaps it — an obstacle can't push back its own source line.
      final oLeft = obs[0];
      final oTop = obs[1];
      final oRight = obs[0] + obs[2];
      final oBottom = obs[1] + obs[3];

      final interLeft = math.max(r[0], oLeft);
      final interTop = math.max(r[1], oTop);
      final interRight = math.min(r[0] + r[2], oRight);
      final interBottom = math.min(r[1] + r[3], oBottom);
      final interArea =
          math.max(0.0, interRight - interLeft) *
          math.max(0.0, interBottom - interTop);
      if (interArea > 0 && interArea > 0.8 * (r[2] * r[3])) {
        continue;
      }

      // Constrain expanded bounds by the obstacle if they overlap the
      // expanded region but didn't overlap the original region: push the
      // nearest boundary back to the obstacle's edge, picking whichever side
      // needs the smallest push.
      if (right > oLeft && left < oRight && bottom > oTop && top < oBottom) {
        final pushLeft = right - oLeft;
        final pushRight = oRight - left;
        final pushTop = bottom - oTop;
        final pushBottom = oBottom - top;

        final minPush = [
          pushLeft,
          pushRight,
          pushTop,
          pushBottom,
        ].reduce(math.min);
        if (minPush == pushLeft && oLeft >= r[0] + r[2]) {
          right = oLeft;
        } else if (minPush == pushRight && oRight <= r[0]) {
          left = oRight;
        } else if (minPush == pushTop && oTop >= r[1] + r[3]) {
          bottom = oTop;
        } else if (minPush == pushBottom && oBottom <= r[1]) {
          top = oBottom;
        }
      }
    }

    left = left.clamp(0.0, 1.0);
    top = top.clamp(0.0, 1.0);
    right = right.clamp(0.0, 1.0);
    bottom = bottom.clamp(0.0, 1.0);
    // Obstacles pushing in from both sides in the same pass could otherwise
    // cross each other; never let the mask collapse to negative width/height.
    right = math.max(right, left);
    bottom = math.max(bottom, top);

    return [left, top, right - left, bottom - top];
  }).toList();
}

/// The render seam between a box's normalized source geometry and the
/// obstacle-aware, pixel-space erase-mask rects the painter actually draws.
/// Exposed so tests can exercise the exact expansion the overlay paints,
/// rather than re-deriving it by hand.
List<Rect> expandedSourceRectsForBox(
  OcrBox box, {
  required List<List<double>> obstacles,
  List<List<double>> walls = const [],
  required double dx,
  required double dy,
  required double drawnW,
  required double drawnH,
}) {
  final expanded = expandedLineMasks(
    box.sourceBoxes.where(_isFiniteRect).toList(),
    box.lineHeight,
    // Every recognized OCR line is a mask obstacle: a neighboring line this
    // group didn't claim must never be covered by another group's padded
    // erase mask. Nor a frame, rule or border beside the text (review
    // 2026-11-23): padded masks erased table rules.
    obstacles: [...obstacles, ...walls].where(_isFiniteRect).toList(),
    across: drawnH > 0 ? drawnW / drawnH : 1,
  );
  return [
    for (final source in expanded)
      Rect.fromLTWH(
        dx + source[0] * drawnW,
        dy + source[1] * drawnH,
        source[2] * drawnW,
        source[3] * drawnH,
      ),
  ];
}

/// The typical colour of the pixels under [rects] (a picture [imageWidth] ×
/// [imageHeight], RGBA through [getUint8]): each channel's median, over
/// every second pixel each way, so a line's strokes, fewer than the pixels
/// around them, do not tint it; null when they hold none. The plate of last
/// resort (review 2026-11-23): it was the app theme's surface colour, which
/// a saved picture kept (near-white plates on a dark poster, dark ones on a
/// light photo in a dark theme); a mean took white letters on a blue bottle
/// in as a washed-out lavender.
Color? sampleMedianColour(
  int imageWidth,
  int imageHeight,
  int bytesLength,
  int Function(int) getUint8,
  List<Rect> rects,
) {
  final red = Int32List(256), green = Int32List(256), blue = Int32List(256);
  var n = 0;
  for (final rect in rects) {
    final l = rect.left.floor().clamp(0, imageWidth);
    final t = rect.top.floor().clamp(0, imageHeight);
    final rr = rect.right.ceil().clamp(0, imageWidth);
    final bb = rect.bottom.ceil().clamp(0, imageHeight);
    for (var y = t; y < bb; y += 2) {
      for (var x = l; x < rr; x += 2) {
        final i = (y * imageWidth + x) * 4;
        if (i + 2 >= bytesLength) continue;
        red[getUint8(i)]++;
        green[getUint8(i + 1)]++;
        blue[getUint8(i + 2)]++;
        n++;
      }
    }
  }
  if (n == 0) return null;
  int median(Int32List counts) {
    var seen = 0;
    for (var v = 0; v < 256; v++) {
      seen += counts[v];
      if (seen * 2 > n) return v;
    }
    return 255;
  }

  return ImageContentPalette.sampledBackground(
    median(red),
    median(green),
    median(blue),
  );
}

/// What a picture with transparency is drawn over once translated, as OCR
/// read it (ocrFlattened): white under dark ink, black under light, from
/// the mean luma of its pixels at least half opaque; null for an opaque
/// picture. Its transparent pixels read as black, so plates took black from
/// them (review 2026-11-23). [rgba] is premultiplied, as a picture reads
/// back.
Color? overlayBackdrop(ByteData rgba) {
  final bytes = rgba.buffer.asUint8List(rgba.offsetInBytes, rgba.lengthInBytes);
  var transparent = false;
  for (var i = 3; i < bytes.length; i += 4) {
    if (bytes[i] != 255) {
      transparent = true;
      break;
    }
  }
  if (!transparent) return null;
  var sum = 0.0;
  var count = 0;
  for (var i = 0; i + 3 < bytes.length; i += 4) {
    final a = bytes[i + 3];
    if (a < 128) continue;
    final luma = 0.299 * bytes[i] + 0.587 * bytes[i + 1] + 0.114 * bytes[i + 2];
    sum += luma * 255 / a;
    count++;
  }
  final dark = count == 0 || sum / count < 128;
  return dark
      ? ImageContentPalette.annotationWhite
      : ImageContentPalette.annotationBlack;
}

/// [rgba] (premultiplied) laid over [backdrop] in place, every pixel opaque.
void flattenOverlayPixels(ByteData rgba, Color backdrop) {
  final bytes = rgba.buffer.asUint8List(rgba.offsetInBytes, rgba.lengthInBytes);
  final r = (backdrop.r * 255).round();
  final g = (backdrop.g * 255).round();
  final b = (backdrop.b * 255).round();
  for (var i = 0; i + 3 < bytes.length; i += 4) {
    final a = bytes[i + 3];
    if (a == 255) continue;
    final under = 255 - a;
    bytes[i] = (bytes[i] + r * under / 255).round().clamp(0, 255);
    bytes[i + 1] = (bytes[i + 1] + g * under / 255).round().clamp(0, 255);
    bytes[i + 2] = (bytes[i + 2] + b * under / 255).round().clamp(0, 255);
    bytes[i + 3] = 255;
  }
}

/// The plate when the picture's pixels cannot be read: a light neutral grey,
/// whatever the app's theme.
const neutralOverlayPlate = ImageContentPalette.neutralPlate;

/// How much taller the text of [lines] really is than their OCR boxes, at
/// least 1. A detector's box can be tighter than its glyphs (on a phone
/// article set large, 32 px boxes held 50 px of ink), and a size matched to
/// the box comes out small. Each line's ink grows from its box up and down
/// while a row holds a pixel at least 60 levels from [background], no
/// farther than [maxGrow] nor half the gap to the nearest of the other
/// lines and [others] above or below it. Only a line whose ink ends at a
/// blank row on both sides is measured: ink still going at a limit is a
/// frame, a rule, a bar or a neighbour's strokes. The ratio is the median of
/// the measured lines' ink heights over their boxes', and null unless at
/// least half of [lines] were measured (review 2026-11-23: it was 1, which a
/// picture's [tightBoxScale] then counted as a measurement).
double? ocrInkHeightRatio(
  List<Rect> lines,
  Color background,
  int imageWidth,
  int imageHeight,
  int bytesLength,
  int Function(int) getUint8, {
  required double maxGrow,
  List<Rect> others = const [],
}) {
  final br = (background.r * 255).round();
  final bg = (background.g * 255).round();
  final bb = (background.b * 255).round();
  bool rowInked(int y, int from, int to) {
    if (y < 0 || y >= imageHeight) return false;
    for (var x = from; x < to; x++) {
      final i = (y * imageWidth + x) * 4;
      if (i + 2 >= bytesLength) return false;
      final dr = getUint8(i) - br, dg = getUint8(i + 1) - bg;
      final db = getUint8(i + 2) - bb;
      if (dr * dr + dg * dg + db * db >= 3600) return true;
    }
    return false;
  }

  final ratios = <double>[];
  for (final line in lines) {
    final l = line.left.floor().clamp(0, imageWidth);
    final r = line.right.ceil().clamp(0, imageWidth);
    final t0 = line.top.floor().clamp(0, imageHeight);
    final b0 = line.bottom.ceil().clamp(0, imageHeight);
    if (r <= l || b0 <= t0) continue;
    var up = maxGrow, down = maxGrow;
    for (final o in [...lines, ...others]) {
      if (identical(o, line) || o.right <= line.left || o.left >= line.right) {
        continue;
      }
      if (o.bottom <= line.top) up = math.min(up, (line.top - o.bottom) / 2);
      if (o.top >= line.bottom) {
        down = math.min(down, (o.top - line.bottom) / 2);
      }
    }
    var t = t0, b = b0;
    while (t0 - t < up && rowInked(t - 1, l, r)) {
      t--;
    }
    while (b - b0 < down && rowInked(b, l, r)) {
      b++;
    }
    // Ink still going at a limit is not the line's own.
    if (rowInked(t - 1, l, r) || rowInked(b, l, r)) continue;
    ratios.add((b - t) / (b0 - t0));
  }
  if (ratios.isEmpty || ratios.length * 2 < lines.length) return null;
  ratios.sort();
  return math.max(1.0, ratios[ratios.length ~/ 2]);
}

/// The shape of [text]'s ink, in ems: its [span], from its highest stroke
/// to its lowest. Capitals, digits and the tall lowercase letters reach
/// about 0.72 of an em above the baseline (Roboto's capitals 0.71, SF's
/// 0.70), descenders about 0.21 below it, and CJK and Hangul glyphs about
/// 0.88 of the em. Lowercase letters with neither stay at the x-height,
/// about 0.53, but a line of them is taken as reaching the capitals'
/// height, 0.72, and 0.93 with descenders: a capital misread as lowercase,
/// or a dot or an accent above, would otherwise make it a third larger
/// again. Null when [text] has letters of another script, or none
/// at all. An OCR box hugs its
/// line's ink, so a line of capitals without descenders boxes about 0.72 of
/// its size, not a whole em (owner, 2026-11-23: 6.png's sidebar labels came
/// out two thirds of the source's).
({double span})? ocrTextInkShape(String text) {
  var cjk = false, latin = false, deep = false;
  for (final rune in text.runes) {
    if (isOcrCjkRune(rune)) {
      cjk = true;
      continue;
    }
    final c = String.fromCharCode(rune);
    if (_tallGlyph.hasMatch(c)) {
      latin = true;
    } else if (c == 'j') {
      latin = deep = true;
    } else if (_deepGlyph.hasMatch(c)) {
      latin = deep = true;
    } else if (_bracketGlyph.hasMatch(c)) {
      deep = true;
    } else if (_shortGlyph.hasMatch(c)) {
      latin = true;
    } else if (_otherLetter.hasMatch(c)) {
      return null;
    }
  }
  if (cjk) return (span: 0.88);
  if (!latin) return null;
  return (span: 0.72 + (deep ? 0.21 : 0));
}

/// The size of [source]'s text, whose lines' ink spans [inkHeight], less a
/// margin for the measure: a serif's ascenders and descenders reach past
/// the sans shapes ocrTextInkShape counts on, by up to a tenth. A
/// translation at this size looks as a localized screen does, every script
/// at one size (owner, 2026-11-23). Null when [source]'s shape is unknown.
double? sourceTextSize(String source, double inkHeight) {
  final shape = ocrTextInkShape(source);
  if (shape == null || inkHeight <= 0) return null;
  return inkHeight / shape.span * 0.92;
}

/// Capitals, digits, the tall lowercase letters, and accented ones.
final _tallGlyph = RegExp(r'[A-Z0-9bdfhiklt!?À-ÖØ-öø-ÿĀ-ž]');
final _deepGlyph = RegExp(r'[gpqy,;]');
final _bracketGlyph = RegExp(r'[()\[\]{}|/@$§]');
final _shortGlyph = RegExp(r'[acemnorsuvwxz]');

/// A letter of a script [ocrTextInkShape] has no measure for.
final _otherLetter = RegExp(r'\p{L}', unicode: true);

/// Where an icon at either end of [line] leaves its text, on a flat
/// [background]: past a shape at most 1.6 box heights wide at the start,
/// set off from the rest by a gap of at least 0.45 box heights (wider than
/// a word's space), and before one such at the end. A shape is a run of
/// inked columns (a pixel at least 60 levels from [background]) that a
/// quarter of the box's height of blank columns parts from the next; a
/// letter's gap is less. Each is null where there is no such shape; [lead]
/// and [trail] are the shapes' widths. Whether one is an icon or a word the
/// text's own reading tells (the OCR box takes in a label's icon, and reads
/// nothing of it).
({double? start, double? lead, double? end, double? trail}) ocrLineIconEdges(
  Rect line,
  Color background,
  int imageWidth,
  int imageHeight,
  int bytesLength,
  int Function(int) getUint8,
) {
  final br = (background.r * 255).round();
  final bg = (background.g * 255).round();
  final bb = (background.b * 255).round();
  final l = line.left.floor().clamp(0, imageWidth);
  final r = line.right.ceil().clamp(0, imageWidth);
  final rowFrom = line.top.floor().clamp(0, imageHeight);
  final rowTo = line.bottom.ceil().clamp(0, imageHeight);
  final height = line.height;
  final runs = <(int, int)>[];
  int? start;
  var end = l;
  for (var x = l; x < r; x++) {
    var any = false;
    for (var y = rowFrom; y < rowTo && !any; y++) {
      final i = (y * imageWidth + x) * 4;
      if (i + 2 >= bytesLength) break;
      final dr = getUint8(i) - br, dg = getUint8(i + 1) - bg;
      final db = getUint8(i + 2) - bb;
      any = dr * dr + dg * dg + db * db >= 3600;
    }
    if (!any) continue;
    if (start != null && x - end >= height * 0.25) {
      runs.add((start, end));
      start = null;
    }
    start ??= x;
    end = x + 1;
  }
  if (start != null) runs.add((start, end));
  bool icon((int, int) run) => run.$2 - run.$1 <= height * 1.6;
  double? first, last, lead, trail;
  if (runs.length >= 2 &&
      icon(runs.first) &&
      runs[1].$1 - runs.first.$2 >= height * 0.45) {
    first = runs[1].$1.toDouble();
    lead = (runs.first.$2 - runs.first.$1).toDouble();
  }
  if (runs.length >= 2 &&
      icon(runs.last) &&
      runs.last.$1 - runs[runs.length - 2].$2 >= height * 0.45) {
    last = runs[runs.length - 2].$2.toDouble();
    trail = (runs.last.$2 - runs.last.$1).toDouble();
  }
  return (start: first, lead: lead, end: last, trail: trail);
}

/// The rows the ink of [line] spans on a flat [background]: those inside its
/// box that hold ink (a pixel at least 60 levels from it), and past the box
/// while ink goes on, no farther than [maxGrow] nor half the gap to the
/// nearest of [others] above or below it. An icon at either end of the box
/// (ocrLineIconEdges) is left out: its ink is not the text's. Null when ink
/// still runs at a limit (a frame, a rule, a neighbour's strokes), or the
/// box holds none.
({double top, double bottom})? ocrLineInkRows(
  Rect line,
  Color background,
  int imageWidth,
  int imageHeight,
  int bytesLength,
  int Function(int) getUint8, {
  required double maxGrow,
  List<Rect> others = const [],
}) {
  final br = (background.r * 255).round();
  final bg = (background.g * 255).round();
  final bb = (background.b * 255).round();
  bool pixel(int x, int y) {
    final i = (y * imageWidth + x) * 4;
    if (i + 2 >= bytesLength) return false;
    final dr = getUint8(i) - br, dg = getUint8(i + 1) - bg;
    final db = getUint8(i + 2) - bb;
    return dr * dr + dg * dg + db * db >= 3600;
  }

  final edges = ocrLineIconEdges(
    line,
    background,
    imageWidth,
    imageHeight,
    bytesLength,
    getUint8,
  );
  final l = (edges.start ?? line.left).floor().clamp(0, imageWidth);
  final r = (edges.end ?? line.right).ceil().clamp(0, imageWidth);
  final rowFrom = line.top.floor().clamp(0, imageHeight);
  final rowTo = line.bottom.ceil().clamp(0, imageHeight);
  bool inked(int y) {
    if (y < 0 || y >= imageHeight) return false;
    for (var x = l; x < r; x++) {
      if (pixel(x, y)) return true;
    }
    return false;
  }

  final t0 = rowFrom;
  final b0 = rowTo;
  if (r <= l || b0 <= t0) return null;
  var up = maxGrow, down = maxGrow;
  for (final o in others) {
    if (o.right <= line.left || o.left >= line.right) continue;
    if (o.bottom <= line.top) up = math.min(up, (line.top - o.bottom) / 2);
    if (o.top >= line.bottom) down = math.min(down, (o.top - line.bottom) / 2);
  }
  var t = t0, b = b0;
  while (t0 - t < up && inked(t - 1)) {
    t--;
  }
  while (b - b0 < down && inked(b)) {
    b++;
  }
  if (inked(t - 1) || inked(b)) return null;
  while (t < b && !inked(t)) {
    t++;
  }
  while (b > t && !inked(b - 1)) {
    b--;
  }
  if (b <= t) return null;
  return (top: t.toDouble(), bottom: b.toDouble());
}

/// [source] grown to cover the strokes of its text that run past it, on a
/// flat [background]: each side moves out a pixel at a time while the next
/// row or column inside it holds ink (a pixel at least 60 levels from the
/// background), then over the antialiased edge: up to 3 pixels more while
/// they hold faint ink (24 levels), at least one past grown strokes. A side
/// stops at
/// [maxGrow] or before entering any of [keepOut], another OCR line. A
/// detector's box hugs a glyph's body, so a large bold headline's strokes ran
/// past its padded mask and showed around the translation.
Rect coverSourceInk(
  Rect source,
  Color background,
  int imageWidth,
  int imageHeight,
  int bytesLength,
  int Function(int) getUint8, {
  required double maxGrow,
  List<Rect> keepOut = const [],
}) {
  final br = (background.r * 255).round();
  final bg = (background.g * 255).round();
  final bb = (background.b * 255).round();
  bool inked(int x, int y, [int level = 3600]) {
    final i = (y * imageWidth + x) * 4;
    if (i + 2 >= bytesLength) return false;
    final dr = getUint8(i) - br, dg = getUint8(i + 1) - bg;
    final db = getUint8(i + 2) - bb;
    return dr * dr + dg * dg + db * db >= level;
  }

  bool rowInked(int y, int from, int to, [int level = 3600]) {
    for (var x = from; x < to; x++) {
      if (inked(x, y, level)) return true;
    }
    return false;
  }

  bool columnInked(int x, int from, int to, [int level = 3600]) {
    for (var y = from; y < to; y++) {
      if (inked(x, y, level)) return true;
    }
    return false;
  }

  bool blocked(int l, int t, int r, int b) {
    final strip = Rect.fromLTRB(
      l.toDouble(),
      t.toDouble(),
      r.toDouble(),
      b.toDouble(),
    );
    return keepOut.any((o) => o.overlaps(strip));
  }

  var l = source.left.floor().clamp(0, imageWidth);
  var t = source.top.floor().clamp(0, imageHeight);
  var r = source.right.ceil().clamp(0, imageWidth);
  var b = source.bottom.ceil().clamp(0, imageHeight);
  final limit = maxGrow.floor();
  final l0 = l, t0 = t, r0 = r, b0 = b;
  // A side that stopped at clear background, not at a limit, gets one pixel
  // more.
  var openL = false, openT = false, openR = false, openB = false;
  for (var moved = true; moved;) {
    moved = false;
    if (t > 0 && t0 - t < limit && !blocked(l, t - 1, r, t)) {
      if (rowInked(t - 1, l, r)) {
        t--;
        moved = openT = true;
      }
    }
    if (b < imageHeight && b - b0 < limit && !blocked(l, b, r, b + 1)) {
      if (rowInked(b, l, r)) {
        b++;
        moved = openB = true;
      }
    }
    if (l > 0 && l0 - l < limit && !blocked(l - 1, t, l, b)) {
      if (columnInked(l - 1, t, b)) {
        l--;
        moved = openL = true;
      }
    }
    if (r < imageWidth && r - r0 < limit && !blocked(r, t, r + 1, b)) {
      if (columnInked(r, t, b)) {
        r++;
        moved = openR = true;
      }
    }
  }
  bool clear(int ll, int tt, int rr, int bb) =>
      ll >= 0 &&
      tt >= 0 &&
      rr <= imageWidth &&
      bb <= imageHeight &&
      !blocked(ll, tt, rr, bb);
  const faint = 576;
  for (var k = 0; k < 3 && t0 - t < limit; k++) {
    if (!clear(l, t - 1, r, t) ||
        !((k == 0 && openT) || rowInked(t - 1, l, r, faint))) {
      break;
    }
    t--;
  }
  for (var k = 0; k < 3 && b - b0 < limit; k++) {
    if (!clear(l, b, r, b + 1) ||
        !((k == 0 && openB) || rowInked(b, l, r, faint))) {
      break;
    }
    b++;
  }
  for (var k = 0; k < 3 && l0 - l < limit; k++) {
    if (!clear(l - 1, t, l, b) ||
        !((k == 0 && openL) || columnInked(l - 1, t, b, faint))) {
      break;
    }
    l--;
  }
  for (var k = 0; k < 3 && r - r0 < limit; k++) {
    if (!clear(r, t, r + 1, b) ||
        !((k == 0 && openR) || columnInked(r, t, b, faint))) {
      break;
    }
    r++;
  }
  if (l == l0 && t == t0 && r == r0 && b == b0) return source;
  return Rect.fromLTRB(
    math.min(source.left, l.toDouble()),
    math.min(source.top, t.toDouble()),
    math.max(source.right, r.toDouble()),
    math.max(source.bottom, b.toDouble()),
  );
}

/// The colour between a line's strokes (IMG-5 A): the median of pixels
/// inside [sources] that are not its text, at least 90 levels (RGB distance)
/// from [ink], 0xAARRGGBB; null unless that colour is flat, with three in
/// five such pixels within 40 levels of it. Inside the line's box it is the
/// sign's or the bar's own colour, where a ring around the box can fall on
/// the page beyond a heading bar barely larger than its text.
Color? sampleBetweenStrokes(
  int imageWidth,
  int imageHeight,
  int bytesLength,
  int Function(int) getUint8,
  List<Rect> sources,
  int ink,
) {
  final ir = (ink >> 16) & 255, ig = (ink >> 8) & 255, ib = ink & 255;
  final samples = <(int, int, int)>[];
  for (final rect in sources) {
    for (var i = 0; i < 32; i++) {
      for (var j = 0; j < 8; j++) {
        final x = (rect.left + rect.width * (i + 0.5) / 32).floor();
        final y = (rect.top + rect.height * (j + 0.5) / 8).floor();
        if (x < 0 || y < 0 || x >= imageWidth || y >= imageHeight) continue;
        final offset = (y * imageWidth + x) * 4;
        if (offset + 2 >= bytesLength) continue;
        final r = getUint8(offset), g = getUint8(offset + 1);
        final b = getUint8(offset + 2);
        final dr = r - ir, dg = g - ig, db = b - ib;
        if (dr * dr + dg * dg + db * db < 90 * 90) continue;
        samples.add((r, g, b));
      }
    }
  }
  (int, int, int)? flat(List<(int, int, int)> samples) {
    if (samples.length < 16) return null;
    int median(int Function((int, int, int)) channel) {
      final values = samples.map(channel).toList()..sort();
      return values[values.length ~/ 2];
    }

    final r = median((s) => s.$1), g = median((s) => s.$2);
    final b = median((s) => s.$3);
    var near = 0;
    for (final (sr, sg, sb) in samples) {
      final dr = sr - r, dg = sg - g, db = sb - b;
      if (dr * dr + dg * dg + db * db <= 40 * 40) near++;
    }
    return near * 5 < samples.length * 3 ? null : (r, g, b);
  }

  if (samples.length < 16) return null;
  if (flat(samples) case (final r, final g, final b)) {
    return ImageContentPalette.sampledBackground(r, g, b);
  }
  // A small or compressed picture blurs each stroke into its background:
  // a white stroke on a black bar leaves greys around it that are far from
  // the ink, yet not the bar. Leave out what lies over a quarter of the way
  // from the background toward the ink, then look again.
  int median(int Function((int, int, int)) channel) {
    final values = samples.map(channel).toList()..sort();
    return values[values.length ~/ 2];
  }

  final mr = median((s) => s.$1), mg = median((s) => s.$2);
  final mb = median((s) => s.$3);
  final span2 =
      (mr - ir) * (mr - ir) + (mg - ig) * (mg - ig) + (mb - ib) * (mb - ib);
  final apart = [
    for (final s in samples)
      if ((s.$1 - ir) * (s.$1 - ir) +
              (s.$2 - ig) * (s.$2 - ig) +
              (s.$3 - ib) * (s.$3 - ib) >=
          span2 * 9 / 16)
        s,
  ];
  if (flat(apart) case (final r, final g, final b)) {
    return ImageContentPalette.sampledBackground(r, g, b);
  }
  return null;
}

/// [sampleBetweenStrokes] piece by piece, for text too long to be flat as
/// a whole (IMG-11 A): along a bottle's curved label the light falls off,
/// so a line across it, or a curve's pieces joined into one unit, read
/// neither between their strokes nor around them as one colour, and their
/// plates fell back to white. Each of [sources] is cut along its longer
/// side into pieces about twice as long as its shorter one (a column is
/// cut down its height); the colour is the median of the pieces'
/// own when at least half of them are flat; null else, as over a busy
/// picture.
Color? sampleBetweenStrokesPiecewise(
  int imageWidth,
  int imageHeight,
  int bytesLength,
  int Function(int) getUint8,
  List<Rect> sources,
  int ink,
) => sampleBetweenStrokesPieces(
  imageWidth,
  imageHeight,
  bytesLength,
  getUint8,
  sources,
  ink,
)?.median;

/// [sampleBetweenStrokesPiecewise]'s pieces: the centre and colour of each
/// flat one, and their median; null as there.
({List<(Offset, Color)> flat, Color median})? sampleBetweenStrokesPieces(
  int imageWidth,
  int imageHeight,
  int bytesLength,
  int Function(int) getUint8,
  List<Rect> sources,
  int ink,
) {
  final flat = <(Offset, Color)>[];
  var pieces = 0;
  for (final rect in sources) {
    if (rect.width <= 0 || rect.height <= 0) continue;
    final across = rect.width >= rect.height;
    final n = math.max(
      1,
      (across ? rect.width / (rect.height * 2) : rect.height / (rect.width * 2))
          .round(),
    );
    for (var k = 0; k < n; k++) {
      pieces++;
      final piece = across
          ? Rect.fromLTRB(
              rect.left + rect.width * k / n,
              rect.top,
              rect.left + rect.width * (k + 1) / n,
              rect.bottom,
            )
          : Rect.fromLTRB(
              rect.left,
              rect.top + rect.height * k / n,
              rect.right,
              rect.top + rect.height * (k + 1) / n,
            );
      if (sampleBetweenStrokes(imageWidth, imageHeight, bytesLength, getUint8, [
            piece,
          ], ink)
          case final colour?) {
        flat.add((piece.center, colour));
      }
    }
  }
  if (flat.isEmpty || flat.length * 2 < pieces) return null;
  int median(double Function(Color) channel) {
    final values = flat.map((p) => (channel(p.$2) * 255).round()).toList()
      ..sort();
    return values[values.length ~/ 2];
  }

  return (
    flat: flat,
    median: ImageContentPalette.sampledBackground(
      median((c) => c.r),
      median((c) => c.g),
      median((c) => c.b),
    ),
  );
}

/// A plate shaded from [start] at [from] to [end] at [to] (overlayPlateShade).
class OverlayPlateShade {
  const OverlayPlateShade({
    required this.from,
    required this.to,
    required this.start,
    required this.end,
  });

  final Offset from;
  final Offset to;
  final Color start;
  final Color end;

  Paint paint() => Paint()..shader = Gradient.linear(from, to, [start, end]);
}

/// The light falling off across a plate over [extent] (review 2026-11-23:
/// a lit label's plates were one colour, a band across its fall-off): a
/// plane per channel fitted to the colours of its flat [pieces] at their
/// centres, drawn as a gradient along the way it grows lighter, between its
/// colours where that line leaves [extent]; null when no channel changes by
/// [minStep] of 255 across it, or with fewer than 3 pieces.
OverlayPlateShade? overlayPlateShade(
  List<(Offset, Color)> pieces,
  Rect extent, {
  int minStep = 16,
}) {
  if (pieces.length < 3) return null;
  final n = pieces.length;
  var mx = 0.0, my = 0.0;
  for (final (p, _) in pieces) {
    mx += p.dx;
    my += p.dy;
  }
  mx /= n;
  my /= n;
  var sxx = 0.0, sxy = 0.0, syy = 0.0;
  for (final (p, _) in pieces) {
    final x = p.dx - mx, y = p.dy - my;
    sxx += x * x;
    sxy += x * y;
    syy += y * y;
  }
  // Each channel: its mean and its slopes along x and y.
  (double, double, double) fit(double Function(Color) channel) {
    var mean = 0.0, sxv = 0.0, syv = 0.0;
    for (final (_, c) in pieces) {
      mean += channel(c) * 255;
    }
    mean /= n;
    for (final (p, c) in pieces) {
      final v = channel(c) * 255 - mean;
      sxv += (p.dx - mx) * v;
      syv += (p.dy - my) * v;
    }
    final det = sxx * syy - sxy * sxy;
    if (det > 1e-6 * (sxx + syy) * (sxx + syy)) {
      return (
        mean,
        (sxv * syy - syv * sxy) / det,
        (syv * sxx - sxv * sxy) / det,
      );
    }
    // The pieces in a row (or a column): along it only.
    return sxx >= syy
        ? (mean, sxx > 0 ? sxv / sxx : 0.0, 0.0)
        : (mean, 0.0, syy > 0 ? syv / syy : 0.0);
  }

  final planes = [fit((c) => c.r), fit((c) => c.g), fit((c) => c.b)];
  const weights = [0.299, 0.587, 0.114];
  var gx = 0.0, gy = 0.0;
  for (var k = 0; k < 3; k++) {
    gx += weights[k] * planes[k].$2;
    gy += weights[k] * planes[k].$3;
  }
  final length = math.sqrt(gx * gx + gy * gy);
  if (length < 1e-9) return null;
  final ux = gx / length, uy = gy / length;
  var t0 = double.infinity, t1 = -double.infinity;
  for (final corner in [
    extent.topLeft,
    extent.topRight,
    extent.bottomLeft,
    extent.bottomRight,
  ]) {
    final t = (corner.dx - mx) * ux + (corner.dy - my) * uy;
    t0 = math.min(t0, t);
    t1 = math.max(t1, t);
  }
  final from = Offset(mx + ux * t0, my + uy * t0);
  final to = Offset(mx + ux * t1, my + uy * t1);
  // Each end within the colours measured: carried to the plate's edges,
  // past the pieces, the plane overshot (a bottle's plate came out lighter
  // than the bottle beside it).
  final low = [255, 255, 255], high = [0, 0, 0];
  for (final (_, c) in pieces) {
    final rgb = [c.r, c.g, c.b];
    for (var k = 0; k < 3; k++) {
      final v = (rgb[k] * 255).round();
      low[k] = math.min(low[k], v);
      high[k] = math.max(high[k], v);
    }
  }
  Color at(Offset p) {
    int channel(int k) =>
        (planes[k].$1 + planes[k].$2 * (p.dx - mx) + planes[k].$3 * (p.dy - my))
            .round()
            .clamp(low[k], high[k]);
    return ImageContentPalette.sampledBackground(
      channel(0),
      channel(1),
      channel(2),
    );
  }

  final start = at(from), end = at(to);
  final step = [
    ((start.r - end.r) * 255).abs(),
    ((start.g - end.g) * 255).abs(),
    ((start.b - end.b) * 255).abs(),
  ].reduce(math.max);
  if (step < minStep) return null;
  return OverlayPlateShade(from: from, to: to, start: start, end: end);
}

Color? sampleFlatBackground(
  int imageWidth,
  int imageHeight,
  int bytesLength,
  int Function(int) getUint8,
  List<Rect> sources, {
  double varianceThreshold = 900.0,
}) {
  if (sources.isEmpty) return null;
  var bounds = sources.first;
  for (final r in sources.skip(1)) {
    bounds = bounds.expandToInclude(r);
  }
  final pad = (sources.map((r) => r.height).reduce(math.min) * 0.22).clamp(
    2.0,
    12.0,
  );
  final outer = bounds.inflate(pad);
  final samples = <(int, int, int)>[];
  final stepX = math.max(1, (outer.width / 36).round());
  final stepY = math.max(1, (outer.height / 24).round());

  void sample(double dx, double dy) {
    final x = dx.round().clamp(0, imageWidth - 1);
    final y = dy.round().clamp(0, imageHeight - 1);
    final offset = (y * imageWidth + x) * 4;
    if (offset + 2 >= bytesLength) return;
    samples.add((getUint8(offset), getUint8(offset + 1), getUint8(offset + 2)));
  }

  for (var x = outer.left; x <= outer.right; x += stepX) {
    sample(x, outer.top);
    sample(x, outer.bottom);
  }
  for (var y = outer.top; y <= outer.bottom; y += stepY) {
    sample(outer.left, y);
    sample(outer.right, y);
  }
  if (samples.length < 8) return null;
  final rs = samples.map((s) => s.$1).toList()..sort();
  final gs = samples.map((s) => s.$2).toList()..sort();
  final bs = samples.map((s) => s.$3).toList()..sort();
  final r = rs[rs.length ~/ 2];
  final g = gs[gs.length ~/ 2];
  final b = bs[bs.length ~/ 2];
  var variance = 0.0;
  for (final value in samples) {
    variance +=
        math.pow(value.$1 - r, 2) +
        math.pow(value.$2 - g, 2) +
        math.pow(value.$3 - b, 2);
  }
  variance /= samples.length * 3;
  if (variance > varianceThreshold) return null;
  return ImageContentPalette.sampledBackground(r, g, b);
}
