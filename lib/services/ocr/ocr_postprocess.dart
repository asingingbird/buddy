// Pure-Dart PP-OCR post-processing — NO onnx/image deps, so it's unit-testable
// in isolation. Two pieces:
//   1. dbBoxes(): DB probability map → threshold → connected components →
//      TEXT-LINE grouping → boxes, axis-aligned or along a line's angle (the
//      fix for the spike's per-blob fragmentation).
//   2. ctcDecode(): greedy CTC over a [T,C] logit grid → string.
//
// Coordinates from dbBoxes are in the DB map's pixel space; the caller scales
// them back to the source image.
import 'dart:math' as math;
import 'dart:typed_data';

import 'ocr_geometry.dart';
import 'ocr_gutters.dart';

/// A detected line in DB-map pixel space: its axis-aligned bounds, and for a
/// line that is not level its [quad] and [angle] (design §5.2).
class DbBox {
  const DbBox(
    this.left,
    this.top,
    this.right,
    this.bottom, {
    this.quad,
    this.angle = 0,
  });
  final int left, top, right, bottom;

  /// The line's rectangle along its long axis, as [OcrRect.quad]; null for a
  /// level line, which is read from its bounds.
  final List<double>? quad;

  /// The long axis in degrees, as [OcrRect.angle]; 0 for a level line.
  final double angle;
  int get width => right - left + 1;
  int get height => bottom - top + 1;
  double get cy => (top + bottom) / 2;
  int get area => width * height;

  DbBox merge(DbBox o) => DbBox(
    math.min(left, o.left),
    math.min(top, o.top),
    math.max(right, o.right),
    math.max(bottom, o.bottom),
  );
}

/// Extract text-line boxes from a DB probability map.
///
/// [prob] is row-major length [h]*[w], values 0..1. [thresh] binarizes it.
/// Connected components (4-neighbour) become character/word blobs; we then
/// GROUP blobs that lie on the same text line (similar vertical band + small
/// horizontal gap) into one line box. This is what makes recognition read a
/// whole line instead of fragmented pieces.
List<DbBox> dbBoxes(
  List<double> prob,
  int w,
  int h, {
  double thresh = 0.3,
  int minArea = 6,
  double rowOverlap = 0.5, // min vertical overlap ratio to be "same line"
  double gapFactor = 1.2, // max horizontal gap (× median height) to merge
}) {
  // Bytes, not bools (review 2026-11-23): a List<bool> holds a reference a
  // pixel, 4 to 8 bytes, so a 960 × 960 map's two masks took 7 to 15 MB.
  final mask = Uint8List(w * h);
  for (var i = 0; i < w * h; i++) {
    if (prob[i] > thresh) mask[i] = 1;
  }

  // 1. Connected components → blobs, each with the corners of its rows'
  // outermost pixels: enough for its minimum-area rectangle. No blob is
  // dropped for a low mean score, as PaddleOCR's box threshold drops it
  // (review 2026-11-23): at 0.4 to 0.6 dense small text read 49.9-74.9%
  // instead of 99.6%, for at most 1% less time.
  final visited = Uint8List(w * h);
  final blobs = <DbBox>[];
  final outlines = <List<double>>[];
  final stack = <int>[];
  final rowMin = Int32List(h)..fillRange(0, h, w);
  final rowMax = Int32List(h)..fillRange(0, h, -1);
  final rows = <int>[];
  for (var start = 0; start < w * h; start++) {
    if (mask[start] == 0 || visited[start] != 0) continue;
    var minX = start % w, maxX = minX, minY = start ~/ w, maxY = minY, area = 0;
    stack
      ..clear()
      ..add(start);
    rows.clear();
    visited[start] = 1;
    while (stack.isNotEmpty) {
      final cur = stack.removeLast();
      final cx = cur % w, cy = cur ~/ w;
      area++;
      if (rowMax[cy] < 0) rows.add(cy);
      if (cx < rowMin[cy]) rowMin[cy] = cx;
      if (cx > rowMax[cy]) rowMax[cy] = cx;
      if (cx < minX) minX = cx;
      if (cx > maxX) maxX = cx;
      if (cy < minY) minY = cy;
      if (cy > maxY) maxY = cy;
      // 4-neighbours
      if (cx > 0) _push(mask, visited, stack, cur - 1);
      if (cx < w - 1) _push(mask, visited, stack, cur + 1);
      if (cy > 0) _push(mask, visited, stack, cur - w);
      if (cy < h - 1) _push(mask, visited, stack, cur + w);
    }
    if (area >= minArea) {
      blobs.add(DbBox(minX, minY, maxX, maxY));
      outlines.add([
        for (final y in rows) ...[
          rowMin[y].toDouble(),
          y.toDouble(),
          rowMax[y] + 1.0,
          y.toDouble(),
          rowMin[y].toDouble(),
          y + 1.0,
          rowMax[y] + 1.0,
          y + 1.0,
        ],
      ]);
    }
    for (final y in rows) {
      rowMin[y] = w;
      rowMax[y] = -1;
    }
  }
  if (blobs.isEmpty) return const [];

  // 2. Group blobs into text lines.
  return _linesFrom(
    blobs,
    outlines,
    w,
    h,
    rowOverlap: rowOverlap,
    gapFactor: gapFactor,
  );
}

/// A page whose long lines lie within this many degrees of level is level:
/// pixel noise measured up to 0.6° on upright screenshots.
const _levelPage = 1.0;

/// On a level page, a long line at least this far off level is read along its
/// own axis (a tilted label, a vertical column); nearer ones read level.
const _offLevel = 3.0;

/// Whether a blob is long enough for its own angle to be trusted.
bool _isLong(OcrRect r) => r.length >= 4 * r.thickness && r.length >= 40;

/// Groups [blobs] into lines (design §5.2). The page angle is the median angle
/// of the long blobs within 45° of level. A level page keeps today's grouping,
/// apart from long blobs clearly off level, which are lines of their own along
/// their axis. On a tilted page blobs are grouped in the frame turned by the
/// page angle, and each line keeps the rectangle of its blobs; a line too short
/// for its own angle takes the page's.
List<DbBox> _linesFrom(
  List<DbBox> blobs,
  List<List<double>> outlines,
  int w,
  int h, {
  required double rowOverlap,
  required double gapFactor,
}) {
  final rects = [for (final o in outlines) minAreaRect(o)];
  final angles = [
    for (final r in rects)
      if (_isLong(r) && r.angle.abs() <= 45) r.angle,
  ]..sort();
  final page = angles.isEmpty ? 0.0 : angles[angles.length ~/ 2];

  if (page.abs() < _levelPage) {
    final aside = [
      for (var i = 0; i < blobs.length; i++)
        if (_isLong(rects[i]) && rects[i].angle.abs() >= _offLevel) i,
    ];
    final level = [
      for (var i = 0; i < blobs.length; i++)
        if (!aside.contains(i)) blobs[i],
    ];
    final lines = level.isEmpty
        ? <DbBox>[]
        : [
            for (final group in _groupIntoLines(
              level,
              rowOverlap: rowOverlap,
              gapFactor: gapFactor,
            ))
              group.box,
          ];
    lines.addAll([for (final i in aside) _alongAxis(rects[i], w, h)]);
    return lines..sort(_readingOrder);
  }

  // A long blob clearly off the page's angle (a vertical column on a tilted
  // page) is a line of its own along its axis, as on a level page (review
  // 2026-11-23): grouped by rows in the page's frame, neighbouring columns
  // merged into one "line" that read as nothing.
  final offPage = [
    for (var i = 0; i < blobs.length; i++)
      if (_isLong(rects[i]) && _anglesApart(rects[i].angle, page) >= _offLevel)
        i,
  ];
  final onPage = [
    for (var i = 0; i < outlines.length; i++)
      if (!offPage.contains(i)) i,
  ];

  // Turn every other outline by -page, so the page's lines lie level.
  final a = -page * math.pi / 180;
  final c = math.cos(a), s = math.sin(a);
  final turned = <DbBox>[];
  for (final o in [for (final i in onPage) outlines[i]]) {
    var minX = double.infinity, minY = double.infinity;
    var maxX = -double.infinity, maxY = -double.infinity;
    for (var i = 0; i + 1 < o.length; i += 2) {
      final x = o[i] * c - o[i + 1] * s;
      final y = o[i] * s + o[i + 1] * c;
      minX = math.min(minX, x);
      maxX = math.max(maxX, x);
      minY = math.min(minY, y);
      maxY = math.max(maxY, y);
    }
    turned.add(
      DbBox(minX.floor(), minY.floor(), maxX.ceil() - 1, maxY.ceil() - 1),
    );
  }
  final lines = <DbBox>[];
  if (turned.isNotEmpty) {
    for (final group in _groupIntoLines(
      turned,
      rowOverlap: rowOverlap,
      gapFactor: gapFactor,
    )) {
      final points = [for (final k in group.members) ...outlines[onPage[k]]];
      var r = minAreaRect(points);
      if (!_isLong(r) && r.angle.abs() <= 45) r = rectAlong(points, page);
      lines.add(_alongAxis(r, w, h));
    }
  }
  lines.addAll([for (final i in offPage) _alongAxis(rects[i], w, h)]);
  return lines..sort(_readingOrder);
}

/// How far apart two line angles are, in degrees: lines have no direction,
/// so 0 to 90.
double _anglesApart(double a, double b) {
  final d = (a - b).abs() % 180;
  return d > 90 ? 180 - d : d;
}

int _readingOrder(DbBox a, DbBox b) {
  final dy = a.cy.compareTo(b.cy);
  return dy != 0 ? dy : a.left.compareTo(b.left);
}

/// The box of a line read along [r]: its bounds, its quad and its angle.
DbBox _alongAxis(OcrRect r, int w, int h) {
  var minX = double.infinity, minY = double.infinity;
  var maxX = -double.infinity, maxY = -double.infinity;
  for (var i = 0; i < 8; i += 2) {
    minX = math.min(minX, r.quad[i]);
    maxX = math.max(maxX, r.quad[i]);
    minY = math.min(minY, r.quad[i + 1]);
    maxY = math.max(maxY, r.quad[i + 1]);
  }
  return DbBox(
    minX.floor().clamp(0, w - 1),
    minY.floor().clamp(0, h - 1),
    (maxX.ceil() - 1).clamp(0, w - 1),
    (maxY.ceil() - 1).clamp(0, h - 1),
    quad: r.quad,
    angle: r.angle,
  );
}

/// One line seen by two overlapping strips as [a] and [b], in a [w] × [h]
/// picture: read along the longer view's axis, around both views (review
/// 2026-11-23). The longer view's corners alone left the rest of a turned
/// line, a column of a tall screenshot, unread while its plate covered it
/// all. Two level views give their union.
DbBox mergeLineViews(DbBox a, DbBox b, int w, int h) {
  double length(DbBox x) {
    final q = x.quad;
    if (q == null) return -1;
    return math.sqrt(math.pow(q[2] - q[0], 2) + math.pow(q[3] - q[1], 2));
  }

  final axis = length(b) > length(a) ? b : a;
  if (axis.quad == null) return a.merge(b);
  return _alongAxis(
    rectAlong([..._corners(a), ..._corners(b)], axis.angle),
    w,
    h,
  );
}

/// [b]'s corners, x then y: its quad, or its bounds' outer corners.
List<double> _corners(DbBox b) =>
    b.quad ??
    [
      b.left.toDouble(), b.top.toDouble(), //
      b.right + 1.0, b.top.toDouble(),
      b.right + 1.0, b.bottom + 1.0,
      b.left.toDouble(), b.bottom + 1.0,
    ];

void _push(Uint8List mask, Uint8List visited, List<int> stack, int i) {
  if (mask[i] != 0 && visited[i] == 0) {
    visited[i] = 1;
    stack.add(i);
  }
}

/// Merge blobs that share a horizontal text line: same vertical band (overlap
/// ≥ [rowOverlap] of the smaller height) AND horizontally near (gap ≤
/// [gapFactor] × median blob height). Greedy, sorted reading order.
List<({DbBox box, List<int> members})> _groupIntoLines(
  List<DbBox> blobs, {
  required double rowOverlap,
  required double gapFactor,
}) {
  final heights = blobs.map((b) => b.height).toList()..sort();
  final medianH = heights[heights.length ~/ 2].toDouble();
  final maxGap = medianH * gapFactor;

  // Sort by y-center then x so we build lines left-to-right, top-to-bottom.
  final sorted = List<int>.generate(blobs.length, (i) => i)
    ..sort((a, b) {
      final dy = blobs[a].cy.compareTo(blobs[b].cy);
      return dy != 0 ? dy : blobs[a].left.compareTo(blobs[b].left);
    });

  final lines = <DbBox>[];
  final members = <List<int>>[];
  for (final index in sorted) {
    final b = blobs[index];
    var mergedInto = -1;
    for (var i = 0; i < lines.length; i++) {
      final l = lines[i];
      // vertical overlap ratio vs the smaller height
      final ov = _vOverlap(b, l);
      final minH = math.min(b.height, l.height).toDouble();
      if (minH <= 0 || ov / minH < rowOverlap) continue;
      // horizontal gap between this blob and the line box
      final gap = b.left > l.right
          ? b.left - l.right
          : (l.left > b.right ? l.left - b.right : 0);
      if (gap <= maxGap) {
        lines[i] = l.merge(b);
        members[i].add(index);
        mergedInto = i;
        break;
      }
    }
    if (mergedInto < 0) {
      lines.add(b);
      members.add([index]);
    }
  }

  // Return the merged lines in top-to-bottom, left-to-right order.
  final order = List<int>.generate(lines.length, (i) => i)
    ..sort((a, b) => _readingOrder(lines[a], lines[b]));
  return [for (final i in order) (box: lines[i], members: members[i])];
}

/// Lines at least this many map pixels high crop precisely from the detection
/// pass; shorter ones can lose a quarter of their height to rounding.
const _smallMapHeight = 6;

/// Screenshots up to 2,880 px, shrunk at most this much for detection, read
/// small text well from the map; a 12 MP photo, shrunk 4×, does not.
const _smallTextShrink = 3;

/// The height of [box]'s text across its own axis: the box's height for a
/// level line, the distance between its first and last corners for a tilted
/// or vertical one, whose bounds are as tall as it is long or slanted.
double ocrTextThickness(DbBox box) {
  final q = box.quad;
  if (q == null) return box.height.toDouble();
  return math.sqrt(math.pow(q[6] - q[0], 2) + math.pow(q[7] - q[1], 2));
}

/// The source-pixel rectangle, left, top, width and height, a detected line
/// is drawn and masked in: [b] padded by 15% of its text's height at the
/// sides, 8% above and 12% below, a large bottom pad having made neighbouring
/// paragraphs overlap. The text's height is [textHeight], else its own
/// ([ocrTextThickness]): a vertical column padded by its length was five times
/// as wide as its text, over the columns beside it. Null when too small.
(int, int, int, int)? ocrLineRect(
  DbBox b,
  double sx,
  double sy,
  int imgW,
  int imgH, {
  double? textHeight,
}) {
  final t = textHeight ?? ocrTextThickness(b);
  final padX = (t * 0.15).ceil() + 1;
  final padTop = (t * 0.08).ceil() + 1;
  final padBottom = (t * 0.12).ceil() + 1;
  final bx = ((b.left - padX) * sx).floor().clamp(0, imgW - 1);
  final by = ((b.top - padTop) * sy).floor().clamp(0, imgH - 1);
  final bw = ((b.width + padX * 2) * sx).round().clamp(1, imgW - bx);
  final bh = ((b.height + padTop + padBottom) * sy).round().clamp(1, imgH - by);
  if (bw < 4 || bh < 4) return null;
  return (bx, by, bw, bh);
}

/// Whether [box] is a small line on its map (design §5.6): level, under
/// [_smallMapHeight] map pixels, on a map shrunk more than [_smallTextShrink].
/// [mapScale] is how many of [box]'s pixels one map pixel took, when [box]
/// is in source pixels already: a picture detected in strips (review
/// 2026-11-23); 1 for a box in map pixels.
bool isSmallLine(DbBox box, double sx, double sy, {double mapScale = 1}) =>
    math.max(sx, sy) * mapScale > _smallTextShrink &&
    box.quad == null &&
    box.height < _smallMapHeight * mapScale;

/// [lines] with each small line ([isSmallLine]) widened to the map columns,
/// left and right inclusive, that [reach] finds its ink spans (`inkReach`),
/// and pieces of one line that then overlap joined (design §5.6). The small
/// detector loses the faint ends of small text on a map shrunk 4×, or reads a
/// line in pieces; what [smallLineRegions] detects again must hold it whole.
/// Sorted top to bottom, then left.
List<DbBox> reachSmallLines(
  List<DbBox> lines,
  double sx,
  double sy,
  (int, int) Function(DbBox line) reach, {
  double mapScale = 1,
}) {
  bool small(DbBox b) => isSmallLine(b, sx, sy, mapScale: mapScale);
  if (!lines.any(small)) return lines;
  final out = <DbBox>[];
  final smallLines = <DbBox>[];
  for (final b in lines) {
    if (!small(b)) {
      out.add(b);
      continue;
    }
    final (left, right) = reach(b);
    smallLines.add(
      DbBox(math.min(b.left, left), b.top, math.max(b.right, right), b.bottom),
    );
  }
  // Two small lines sharing columns and half the shorter one's rows are
  // pieces of one line.
  for (var joined = true; joined;) {
    joined = false;
    for (var i = 0; i < smallLines.length && !joined; i++) {
      for (var j = i + 1; j < smallLines.length; j++) {
        final a = smallLines[i], b = smallLines[j];
        final rows = math.min(a.bottom, b.bottom) - math.max(a.top, b.top) + 1;
        final columns =
            math.min(a.right, b.right) - math.max(a.left, b.left) + 1;
        if (columns > 0 && rows * 2 >= math.min(a.height, b.height)) {
          smallLines[i] = a.merge(b);
          smallLines.removeAt(j);
          joined = true;
          break;
        }
      }
    }
  }
  return [...out, ...smallLines]..sort(_readingOrder);
}

/// A box tilted this many degrees or more is not tried for joined lines: the
/// small detector tilts a block of lines of different lengths by a degree or
/// two, and a column of vertical text has empty rows between its characters.
const _joinedMaxAngle = 10;

/// Whether [box] may be several small lines the detector joined (design
/// §5.6): a box tilted under [_joinedMaxAngle], at least [_smallMapHeight]
/// high on a map shrunk more than [_smallTextShrink]. The picture's empty
/// rows (`lineBands`) say whether it is.
bool mayHoldSmallLines(
  DbBox box,
  double sx,
  double sy, {
  double mapScale = 1,
}) =>
    math.max(sx, sy) * mapScale > _smallTextShrink &&
    box.angle.abs() < _joinedMaxAngle &&
    box.height >= _smallMapHeight * mapScale;

/// A part of a tilted box spanning less than this share of its width is a
/// neighbour's corner inside the box's bounds, not a line of its own.
const _tiltedPartWidth = 0.4;

/// A line is at least this many times wider than tall; a column of vertical
/// text cut at its empty rows gives characters about as wide as tall.
const _lineAspect = 2;

/// [box] (map pixels) cut into the lines [bands] holds, as level boxes with
/// the box's columns inside it. [box] alone when [bands] is one line; when
/// more than one part is under [_lineAspect] times as wide as tall (a
/// paragraph's last line may be one word); or when [box] is tilted and a part
/// spans under [_tiltedPartWidth] of its [width] source columns. [bands] are
/// spans of source rows counted from row [top], at [sy] source rows a map row.
List<DbBox> splitBoxAtBands(
  DbBox box,
  List<OcrLineBand> bands, {
  required int top,
  required int width,
  required double sy,
}) {
  if (bands.length < 2) return [box];
  final narrow = bands
      .where((b) => b.right - b.left < _lineAspect * (b.end - b.top))
      .length;
  if (narrow > 1) return [box];
  if (box.quad != null &&
      bands.any((b) => b.right - b.left < width * _tiltedPartWidth)) {
    return [box];
  }
  return [
    for (final b in bands)
      DbBox(
        box.left,
        ((top + b.top) / sy).floor().clamp(box.top, box.bottom),
        box.right,
        ((top + b.end - 1) / sy).floor().clamp(box.top, box.bottom),
      ),
  ];
}

/// Regions of the source picture, in source pixels, to detect again at full
/// resolution (design §5.6): around level lines under [_smallMapHeight] map
/// pixels on a map shrunk more than 3×, padded by two of their heights and
/// merged where they touch. Each region lists the lines lying wholly inside it,
/// which its own detection replaces.
List<({int x, int y, int w, int h, List<int> lines})> smallLineRegions(
  List<DbBox> lines,
  double sx,
  double sy,
  int width,
  int height, {
  double mapScale = 1,
}) {
  if (math.max(sx, sy) * mapScale <= _smallTextShrink) return const [];
  final rects = <List<int>>[];
  for (final b in lines) {
    if (!isSmallLine(b, sx, sy, mapScale: mapScale)) continue;
    final pad = 2 * b.height;
    rects.add([
      ((b.left - pad) * sx).floor().clamp(0, width),
      ((b.top - pad) * sy).floor().clamp(0, height),
      ((b.right + pad + 1) * sx).ceil().clamp(0, width),
      ((b.bottom + pad + 1) * sy).ceil().clamp(0, height),
    ]);
  }
  // Merge regions that touch until none do.
  for (var merged = true; merged;) {
    merged = false;
    for (var i = 0; i < rects.length && !merged; i++) {
      for (var j = i + 1; j < rects.length; j++) {
        final a = rects[i], b = rects[j];
        if (a[0] > b[2] || b[0] > a[2] || a[1] > b[3] || b[1] > a[3]) continue;
        rects[i] = [
          math.min(a[0], b[0]),
          math.min(a[1], b[1]),
          math.max(a[2], b[2]),
          math.max(a[3], b[3]),
        ];
        rects.removeAt(j);
        merged = true;
        break;
      }
    }
  }
  return [
    for (final r in rects)
      (
        x: r[0],
        y: r[1],
        w: r[2] - r[0],
        h: r[3] - r[1],
        lines: [
          for (final (i, b) in lines.indexed)
            if (b.left * sx >= r[0] &&
                b.top * sy >= r[1] &&
                (b.right + 1) * sx <= r[2] &&
                (b.bottom + 1) * sy <= r[3])
              i,
        ],
      ),
  ];
}

double _vOverlap(DbBox a, DbBox b) {
  final lo = math.max(a.top, b.top);
  final hi = math.min(a.bottom, b.bottom);
  return (hi - lo + 1).clamp(0, double.infinity).toDouble();
}

/// Greedy CTC decode. [logits] is row-major [T]*[C]; index 0 is the CTC blank.
/// Collapses repeats and drops blanks, mapping surviving indices through [dict]
/// (which must be aligned so dict[i] is the char for class i; blank has no char).
///
/// When [probabilities] is true each row must sum to 1, as the recognition
/// model's softmax output does. A value above one half is then the row's
/// largest, so the scan stops there: most timesteps are blanks (class 0) and
/// stop at once, where a full scan of 18,710 classes cost 3.6 ms a line
/// (design §4.1). The result is the same as the full scan's.
String ctcDecode(
  List<double> logits,
  int t,
  int c,
  List<String> dict, {
  bool probabilities = false,
}) => _ctc(logits, t, c, dict, probabilities: probabilities).text;

/// [ctcDecode] over the recognition model's probabilities, with the line's
/// confidence: the mean probability of its emitted characters, each taken at
/// the first step of its run, as PaddleOCR reports it; 0 when nothing is
/// emitted (design §5.4).
({String text, double confidence}) ctcDecodeScored(
  List<double> probabilities,
  int t,
  int c,
  List<String> dict,
) {
  final r = _ctc(probabilities, t, c, dict, probabilities: true);
  return (text: r.text, confidence: r.confidence);
}

/// [ctcDecodeScored] with where the text lies along the recognition input
/// (owner, 2026-11-24: a selection on the picture begins where its letter
/// is), as PaddleOCR's word boxes place it: [edges] holds, for each code
/// unit of [text] and after its last, the fraction of the input's width
/// where it begins, so the code unit `i` spans `edges[i]` to
/// `edges[i + 1]`.
///
/// The [t] steps span the input evenly: the recognizer reads the crop
/// resized to its height with nothing added beside it. A character sits
/// where its run of steps does: two characters part halfway between their
/// runs' middles, and the first begins (the last ends) half the next gap
/// out from its middle. A space is read anywhere in the gap between words,
/// so a letter beside it begins (ends) half the gap to the next letter of
/// its word out from its middle. A character of several code units shares
/// its span among them evenly.
({String text, double confidence, List<double> edges}) ctcDecodePlaced(
  List<double> probabilities,
  int t,
  int c,
  List<String> dict,
) {
  final r = _ctc(probabilities, t, c, dict, probabilities: true);
  final runs = r.runs;
  final n = runs.length;
  // Each character's edges in steps.
  final mids = [for (final (a, b) in runs) (a + b + 1) / 2];
  final cuts = <double>[];
  if (n == 1) {
    cuts.addAll([runs[0].$1.toDouble(), runs[0].$2 + 1.0]);
  } else if (n > 1) {
    bool space(int k) => r.chars[k].trim().isEmpty;
    // Half the gap from character [k] to the letter beside it on the side
    // [side] away from a space, when it has one.
    double? half(int k, int side) {
      final j = k + side;
      if (j < 0 || j >= n || space(j)) return null;
      return (mids[j] - mids[k]).abs() / 2;
    }

    final inner = [
      for (var k = 1; k < n; k++)
        // A space says only that a gap is there: the recognizer reads it
        // anywhere in the gap. A letter beside one keeps its own width,
        // half the gap to its neighbour in the word.
        switch ((space(k - 1), space(k))) {
          (true, false) when half(k, 1) != null => mids[k] - half(k, 1)!,
          (false, true) when half(k - 1, -1) != null =>
            mids[k - 1] + half(k - 1, -1)!,
          _ => (mids[k - 1] + mids[k]) / 2,
        },
    ];
    // In order: where a gap reads narrower than its letters' halves, its
    // edges meet halfway.
    for (var k = 1; k < inner.length; k++) {
      if (inner[k] < inner[k - 1]) {
        final meet = (inner[k] + inner[k - 1]) / 2;
        inner[k - 1] = meet;
        inner[k] = meet;
      }
    }
    for (var k = 1; k < inner.length; k++) {
      inner[k] = math.max(inner[k], inner[k - 1]);
    }
    cuts
      ..add(math.max(0.0, mids[0] - (inner.first - mids[0])))
      ..addAll(inner)
      ..add(math.min(t.toDouble(), mids[n - 1] + (mids[n - 1] - inner.last)));
  }
  final edges = <double>[];
  for (var k = 0; k < n; k++) {
    final units = r.chars[k].length;
    for (var u = 0; u < units; u++) {
      edges.add((cuts[k] + (cuts[k + 1] - cuts[k]) * u / units) / t);
    }
  }
  edges.add(n == 0 ? 0 : cuts.last / t);
  return (text: r.text, confidence: r.confidence, edges: edges);
}

({String text, double confidence, List<String> chars, List<(int, int)> runs})
_ctc(
  List<double> logits,
  int t,
  int c,
  List<String> dict, {
  required bool probabilities,
}) {
  final grid = logits is Float32List ? logits : Float32List.fromList(logits);
  // A margin above one half for the float32 rounding in a row's sum.
  final certain = probabilities ? 0.5001 : double.infinity;
  final sb = StringBuffer();
  // Each character written, and the first and last step of its run.
  final chars = <String>[];
  final runs = <(int, int)>[];
  var sum = 0.0;
  var emitted = 0;
  var prev = -1;
  for (var i = 0; i < t; i++) {
    final row = i * c;
    var best = 0;
    var bestV = grid[row];
    for (var k = 1; k < c && bestV <= certain; k++) {
      final v = grid[row + k];
      if (v > bestV) {
        bestV = v;
        best = k;
      }
    }
    if (best != 0 && best != prev && best < dict.length) {
      sb.write(dict[best]);
      sum += bestV;
      emitted++;
      if (dict[best].isNotEmpty) {
        chars.add(dict[best]);
        runs.add((i, i));
      }
    } else if (best != 0 &&
        best == prev &&
        best < dict.length &&
        runs.isNotEmpty &&
        runs.last.$2 == i - 1 &&
        dict[best].isNotEmpty) {
      // The run goes on.
      runs.last = (runs.last.$1, i);
    }
    prev = best;
  }
  return (
    text: sb.toString(),
    confidence: emitted == 0 ? 0.0 : sum / emitted,
    chars: chars,
    runs: runs,
  );
}
