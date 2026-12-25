import 'dart:math' as math;

import 'ocr_document.dart';
import 'ocr_ink.dart';
import 'ocr_reading_order.dart';
import 'ocr_text_group.dart';

// Which lines of a picture may be one text flow (design §5.11). Geometry only,
// with no rule of any language: the translation model reads each chain and
// decides where its sentences, items and labels start and end.

/// The picture's chains in reading order: runs of lines, one under another
/// in one column, that may be one text flow. Regions come in their reading
/// order; each is cut at its widest empty bands into blocks (rows before
/// columns), and a line in a block follows the nearest line above it in its
/// column when it may continue it ([_mayContinue]). Every line of
/// [document] is in exactly one chain.
///
/// How far apart lines may be scales with the region's own line spacing: a
/// phone article sets its lines a line and a half apart, a medicine leaflet
/// almost touching.
///
/// Vertical lines (columns of Chinese or Japanese, or a sideways photo's
/// lines) are chained apart from a region's level lines, after them, in a
/// frame turned so they read left to right ([_turned]): a column then
/// follows the column beside it as a line follows the line above.
///
/// A region whose lines lie tilted (a page photographed off level) is
/// chained in pixels, in a frame turned by their median angle
/// ([_deskewed]), each line its own thickness high (review 2026-11-23):
/// a tilted line's upright bounds are its length × sine taller than its
/// text, so a paragraph 15° off level chained alternate lines.
List<OcrTextGroup> ocrChains(OcrDocument document) {
  final byId = {for (final line in document.lines) line.id: line};
  final pageLead = _leading(document.lines) ?? 0.0;
  // A width in heights: gaps across are compared with heights down in
  // pixels (review 2026-11-23).
  final across = document.width > 0 && document.height > 0
      ? document.width / document.height
      : 1.0;
  final out = <OcrTextGroup>[];
  final placed = <String>{};
  void add(OcrLayoutRegion region, List<OcrTextLine> lines) {
    out.add(
      OcrTextGroup(
        id: 'c${out.length}',
        regionId: region.id,
        // Each unit the model returns is classified on its own.
        role: OcrTextRole.paragraph,
        lines: List.unmodifiable(lines),
        regionRect: region.rect,
      ),
    );
    placed.addAll(lines.map((l) => l.id));
  }

  for (final region in orderOcrRegions(document.regions, across: across)) {
    final members = [
      for (final id in region.lineIds)
        if (byId[id] case final line? when !placed.contains(id)) line,
    ];
    if (members.isEmpty) continue;
    final level = [
      for (final line in members)
        if (!_vertical(line)) line,
    ];
    if (level.isNotEmpty) {
      final tilt = _tiltOf(level);
      final List<List<OcrTextLine>> chains;
      if (tilt == 0) {
        final lead = _leading(level) ?? pageLead;
        chains = [
          for (final block in _xyCut(level, lead, across / _gutterLines))
            ..._chainsIn(block, lead, walls: document.rules),
        ];
      } else {
        final deskewed = [
          for (final line in level) _deskewed(line, tilt, document),
        ];
        final lead = _leading(deskewed) ?? pageLead;
        chains = [
          for (final block in _xyCut(deskewed, lead, 1 / _gutterLines))
            for (final chain in _chainsIn(block, lead))
              [for (final line in chain) byId[line.id]!],
        ];
      }
      _joinRowPieces(chains, document);
      for (final chain in chains) {
        add(region, chain);
      }
    }
    final columns = [
      for (final line in members)
        if (_vertical(line)) line,
    ];
    if (columns.isNotEmpty) {
      final turn = _turnOf(columns);
      final turned = [
        for (final line in columns) _turned(line, turn, document),
      ];
      // With no column beside another, each is a chain of its own.
      final lead = _leading(turned) ?? 0.0;
      final chains = [
        for (final block in _xyCut(turned, lead, 1))
          for (final chain in _chainsIn(block, lead))
            [for (final line in chain) byId[line.id]!],
      ];
      // A column OCR split in two is joined along its axis; columns side by
      // side are no row (review 2026-11-23).
      _joinRowPieces(chains, document, rows: false);
      for (final chain in chains) {
        add(region, chain);
      }
    }
  }
  // Lossless even when a malformed document left a line out of its regions.
  for (final line in document.lines) {
    if (placed.contains(line.id)) continue;
    add(
      OcrLayoutRegion(
        id: line.regionId ?? 'unassigned',
        kind: OcrRegionKind.unknown,
        rect: line.rect,
        lineIds: [line.id],
        readingOrder: out.length,
      ),
      [line],
    );
  }
  return out;
}

/// [lines] cut into blocks in reading order at their widest empty bands, as
/// [ocrChains] cuts a region: what a layout region would be where the layout
/// model found none. Each column of text stays one block however its rows
/// interleave with a neighbour's, where a scan line by line down the page
/// would break it at every line of the column beside it. [across] is the
/// picture's width over its height, so gaps across and heights down compare
/// in pixels.
List<List<OcrTextLine>> ocrBlocks(
  List<OcrTextLine> lines, {
  double across = 1,
}) {
  if (lines.isEmpty) return const [];
  return _xyCut(lines, _leading(lines) ?? 0.0, across / _gutterLines);
}

/// The angle [lines] lie at, as a page photographed off level: their
/// median, each taken within 90° of level (a line read upside down lies as
/// one read upright), when two thirds of them lie within 2° of it; else, or
/// within half a degree of level, 0. A curved label's pieces, at slants
/// apart, are no tilted page.
double _tiltOf(List<OcrTextLine> lines) {
  final angles = [
    for (final line in lines) ((line.angle + 90) % 180 + 180) % 180 - 90,
  ]..sort();
  final median = angles[angles.length ~/ 2];
  if (median.abs() < 0.5) return 0;
  final agree = angles.where((a) => (a - median).abs() <= 2).length;
  return agree * 3 >= lines.length * 2 ? median : 0;
}

/// [line] in pixels, in a frame turned by -[tilt] degrees so a page's lines
/// lie level: its quad's corners (else its box's) turned, and their bounds.
OcrTextLine _deskewed(OcrTextLine line, double tilt, OcrDocument document) {
  final w = document.width > 0 ? document.width.toDouble() : 1.0;
  final h = document.height > 0 ? document.height.toDouble() : 1.0;
  final q = line.quad;
  final corners = q != null && q.length >= 8
      ? q
      : [
          line.x, line.y, line.right, line.y, //
          line.right, line.bottom, line.x, line.bottom,
        ];
  final a = -tilt * math.pi / 180;
  final c = math.cos(a), s = math.sin(a);
  var minX = double.infinity, minY = double.infinity;
  var maxX = -double.infinity, maxY = -double.infinity;
  for (var i = 0; i + 1 < corners.length; i += 2) {
    final x = corners[i] * w, y = corners[i + 1] * h;
    final tx = x * c - y * s, ty = x * s + y * c;
    minX = math.min(minX, tx);
    maxX = math.max(maxX, tx);
    minY = math.min(minY, ty);
    maxY = math.max(maxY, ty);
  }
  return OcrTextLine(
    id: line.id,
    text: line.text,
    rect: [minX, minY, maxX - minX, maxY - minY],
    readingOrder: line.readingOrder,
    estimatedLineHeight: line.estimatedLineHeight,
    regionId: line.regionId,
    confidence: line.confidence,
    angle: line.angle,
    quad: line.quad,
    ink: line.ink,
    weight: line.weight,
    background: line.background,
    charEdges: line.charEdges,
  );
}

/// Whether [line] reads along the picture's height: its axis within 45° of
/// straight down or up.
bool _vertical(OcrTextLine line) {
  final quarter = ((line.angle % 360) / 90).round() % 4;
  return quarter.isOdd;
}

/// Which way vertical [lines] read: down (columns right to left, as Chinese
/// and Japanese are set; a quarter turn clockwise) unless most read up (a
/// book's spine; three quarters).
int _turnOf(List<OcrTextLine> lines) {
  var up = 0;
  for (final line in lines) {
    if (((line.angle % 360) / 90).round() % 4 == 3) up++;
  }
  return up * 2 > lines.length ? 3 : 1;
}

/// [line] in pixels, in a frame turned by [turn] quarters so a vertical
/// line reads left to right and the next line is below it: reading down,
/// across is down the picture and down is leftward; reading up, across is
/// up the picture and down is rightward. Pixels, not the document's
/// normalized units, so a column's width and the gap beside it are measured
/// alike.
OcrTextLine _turned(OcrTextLine line, int turn, OcrDocument document) {
  final w = document.width > 0 ? document.width.toDouble() : 1.0;
  final h = document.height > 0 ? document.height.toDouble() : 1.0;
  final x0 = line.x * w, x1 = line.right * w;
  final y0 = line.y * h, y1 = line.bottom * h;
  final rect = turn == 3
      ? [-y1, x0, y1 - y0, x1 - x0]
      : [y0, -x1, y1 - y0, x1 - x0];
  return OcrTextLine(
    id: line.id,
    text: line.text,
    rect: rect,
    readingOrder: line.readingOrder,
    estimatedLineHeight: line.estimatedLineHeight,
    regionId: line.regionId,
    confidence: line.confidence,
    angle: line.angle,
    quad: line.quad,
    ink: line.ink,
    weight: line.weight,
    background: line.background,
    charEdges: line.charEdges,
  );
}

/// The nearest line above [b] in its column among [lines]: ending above its
/// middle and overlapping it side to side.
OcrTextLine? _lineAbove(Iterable<OcrTextLine> lines, OcrTextLine b) {
  OcrTextLine? best;
  for (final a in lines) {
    if (identical(a, b)) continue;
    if (a.centerY >= b.centerY || a.bottom > b.y + b.h / 2) continue;
    if (math.min(a.right, b.right) <= math.max(a.x, b.x)) continue;
    if (best == null || a.bottom > best.bottom) best = a;
  }
  return best;
}

/// The usual gap from a line to the line under it, in line heights: the
/// median over each line and the one above it in its column. Null when no
/// line has one above it.
double? _leading(List<OcrTextLine> lines) {
  final gaps = <double>[
    for (final b in lines)
      if (_lineAbove(lines, b) case final a?)
        math.max(0.0, b.y - a.bottom) / ((a.h + b.h) / 2),
  ]..sort();
  return gaps.isEmpty ? null : gaps[gaps.length ~/ 2];
}

/// How many line heights wide a gutter between columns of level text must
/// be (review 2026-11-23): measured in fractions of the width against
/// fractions of the height, it was 0.45 of a line on a phone screenshot and
/// 1.6 on a desktop one, where the owner's pictures were checked. Columns
/// of vertical text, turned, keep one.
const _gutterLines = 1.6;

/// [lines] cut into blocks in reading order, recursively at the widest empty
/// band across them: a row band at least a line height wide and clearly
/// wider than the usual line spacing [lead], else a column gutter at least
/// a line height wide; rows first unless a gutter is twice as wide. A width
/// counts [across] heights: for lines in normalized units the picture's
/// width over its height, for lines in pixels 1, each over [_gutterLines]
/// for level text.
List<List<OcrTextLine>> _xyCut(
  List<OcrTextLine> lines,
  double lead,
  double across, [
  int depth = 0,
]) {
  if (lines.length <= 1 || depth > 30) return [lines];
  final heights = [for (final l in lines) l.h]..sort();
  final unit = heights[heights.length ~/ 2];
  final rowMin = unit * math.max(1.0, 1.6 * lead);

  (double, double)? widestGap(
    double Function(OcrTextLine) lo,
    double Function(OcrTextLine) hi,
  ) {
    final spans = [for (final l in lines) (lo(l), hi(l))]
      ..sort((a, b) => a.$1.compareTo(b.$1));
    (double, double)? best;
    var reach = spans.first.$2;
    for (final (start, end) in spans.skip(1)) {
      if (start > reach &&
          (best == null || start - reach > best.$2 - best.$1)) {
        best = (reach, start);
      }
      reach = math.max(reach, end);
    }
    return best;
  }

  final row = widestGap((l) => l.y, (l) => l.bottom);
  final col = widestGap((l) => l.x, (l) => l.right);
  final rowWidth = row == null ? 0.0 : row.$2 - row.$1;
  final colWidth = col == null ? 0.0 : (col.$2 - col.$1) * across;

  List<List<OcrTextLine>> split(double cut, double Function(OcrTextLine) end) =>
      [
        ..._xyCut(
          [
            for (final l in lines)
              if (end(l) <= cut) l,
          ],
          lead,
          across,
          depth + 1,
        ),
        ..._xyCut(
          [
            for (final l in lines)
              if (end(l) > cut) l,
          ],
          lead,
          across,
          depth + 1,
        ),
      ];

  // Lines left and right of a gutter, each on rows of its own (a chat's
  // bubbles), read in turn down the page (review 2026-11-23).
  final cut = col == null ? 0.0 : (col.$1 + col.$2) / 2;
  final sideBySide =
      col != null &&
      lines.any(
        (a) =>
            a.right <= cut &&
            lines.any((b) => b.x >= cut && a.y < b.bottom && b.y < a.bottom),
      );
  if (row != null && col != null && !sideBySide && rowWidth >= unit ||
      rowWidth >= rowMin && rowWidth >= colWidth / 2) {
    return split((row!.$1 + row.$2) / 2, (l) => l.bottom);
  }
  if (colWidth >= unit) {
    return split((col!.$1 + col.$2) / 2, (l) => l.right);
  }
  if (rowWidth >= rowMin) {
    return split((row!.$1 + row.$2) / 2, (l) => l.bottom);
  }
  return [lines];
}

/// OCR splits a line where letters or words are set far apart (a table
/// head's letter-spaced word, a code chip mid-sentence), and where a curved
/// label bends it (IMG-11 A): the pieces may fall in different blocks, or
/// one under a line above. A piece that begins where a line on its row ends
/// is put after that line in its chain, so the model may join them: a lone
/// line just right of it, no more than a line height away and alike in size
/// and ink; or one that begins within a line's thickness of its end along
/// its own axis ([_continuesAlong]) and read the same way (slants within
/// 45°), lone or, when their slants differ by more than 3°, ending a
/// chain. A curve's pieces are read at different slants, and their boxes
/// swell with the tilt: on a bottle's label "BEST
/// BEFORE / LOT: On" (+11°) boxed 269 px high around 91 px of text, its
/// "he bottom of the bottle" (−9°) had joined the address above it.
///
/// A lone line just left of a chain's first line on its row, close and
/// alike, goes before it when the chain's next line reaches under it too
/// (review 2026-11-23): the line under a line OCR split in two had followed
/// the piece ending lower, and the other piece stayed a chain of its own. A
/// label beside the first line of a value that runs on stays apart: the
/// value's next line is under the value only. With [rows] false (columns),
/// pieces join along their axes only.
void _joinRowPieces(
  List<List<OcrTextLine>> chains,
  OcrDocument document, {
  bool rows = true,
}) {
  // Gaps, heights and thicknesses are compared in pixels.
  final w = document.width > 0 ? document.width.toDouble() : 1.0;
  final h = document.height > 0 ? document.height.toDouble() : 1.0;
  final across = w / h;
  final chainOf = {
    for (final c in chains)
      for (final l in c) l.id: c,
  };
  final lines = [for (final c in chains) ...c];
  // Left to right, so a piece joins the one before it after that one has
  // joined its own.
  for (final piece in [...lines]..sort((a, b) => a.x.compareTo(b.x))) {
    final own = chainOf[piece.id]!;
    final lone = own.length == 1;
    if (rows && !lone && identical(own.first, piece)) {
      _joinHead(own, piece, lines, chains, chainOf, across, document.rules);
      continue;
    }
    if (!lone && !identical(own.last, piece)) continue;
    final start = _axisOf(piece, w, h);
    OcrTextLine? left;
    var nearest = double.infinity;
    for (final l in lines) {
      if (identical(chainOf[l.id], own)) continue;
      final end = _axisOf(l, w, h);
      final onRow =
          rows &&
          lone &&
          l.right <= piece.x &&
          math.min(l.bottom, piece.bottom) - math.max(l.y, piece.y) >=
              0.6 * math.max(l.h, piece.h) &&
          (piece.x - l.right) * across <= math.min(l.h, piece.h) &&
          _alike(l, piece);
      final slant = _slantBetween(l, piece);
      final alongAxis =
          slant <= 45 &&
          (lone || slant > 3) &&
          _continuesAlong(end, start) &&
          !ocrInksApart(l.ink, piece.ink);
      if (!onRow && !alongAxis) continue;
      if (_walledBetween(l, piece, document.rules, across)) continue;
      final gap = math.sqrt(
        math.pow(start.x0 - end.x1, 2) + math.pow(start.y0 - end.y1, 2),
      );
      if (gap < nearest) {
        nearest = gap;
        left = l;
      }
    }
    if (left == null) continue;
    own.remove(piece);
    if (own.isEmpty) chains.remove(own);
    final target = chainOf[left.id]!;
    target.insert(target.indexOf(left) + 1, piece);
    chainOf[piece.id] = target;
  }
}

/// Puts before [head], the first of its chain [own], the lone line just left
/// of it on its row, no more than the shorter's height away and alike, when
/// [own]'s next line reaches under that line too ([_joinRowPieces]).
void _joinHead(
  List<OcrTextLine> own,
  OcrTextLine head,
  List<OcrTextLine> lines,
  List<List<OcrTextLine>> chains,
  Map<String, List<OcrTextLine>> chainOf,
  double across,
  List<List<double>> walls,
) {
  final next = own[1];
  OcrTextLine? left;
  var nearest = double.infinity;
  for (final l in lines) {
    if (chainOf[l.id]!.length != 1 || l.right > head.x) continue;
    final gap = (head.x - l.right) * across;
    if (math.min(l.bottom, head.bottom) - math.max(l.y, head.y) <
            0.6 * math.max(l.h, head.h) ||
        gap > math.min(l.h, head.h) ||
        !_alike(l, head) ||
        math.min(next.right, l.right) <= math.max(next.x, l.x) ||
        _walledBetween(l, head, walls, across) ||
        gap >= nearest) {
      continue;
    }
    nearest = gap;
    left = l;
  }
  if (left == null) return;
  chains.remove(chainOf[left.id]);
  own.insert(0, left);
  chainOf[left.id] = own;
}

/// [line]'s axis in pixels, as read: from the middle of its first side
/// ([x0], [y0]) to the middle of its last ([x1], [y1]), of its quad, else of
/// its box; and its thickness across the axis.
({double x0, double y0, double x1, double y1, double thick}) _axisOf(
  OcrTextLine line,
  double w,
  double h,
) {
  final q = line.quad;
  if (q != null && q.length >= 8) {
    double side(int a, int b) => math.sqrt(
      math.pow((q[a] - q[b]) * w, 2) + math.pow((q[a + 1] - q[b + 1]) * h, 2),
    );
    return (
      x0: (q[0] + q[6]) / 2 * w,
      y0: (q[1] + q[7]) / 2 * h,
      x1: (q[2] + q[4]) / 2 * w,
      y1: (q[3] + q[5]) / 2 * h,
      thick: (side(0, 6) + side(2, 4)) / 2,
    );
  }
  final mid = (line.y + line.h / 2) * h;
  return (
    x0: line.x * w,
    y0: mid,
    x1: line.right * w,
    y1: mid,
    thick: line.h * h,
  );
}

/// Whether a line with axis [next] begins where one with axis [before]
/// ends: past its end by no more than the thinner one's thickness (a
/// quarter of it back), at most 0.4 of it off [before]'s axis (as a row's
/// boxes overlap by 0.6), the two alike in thickness (the thinner at least
/// 0.6 of the other). A bottle's curved pieces lay 0.16 and 0.23 off.
bool _continuesAlong(
  ({double x0, double y0, double x1, double y1, double thick}) before,
  ({double x0, double y0, double x1, double y1, double thick}) next,
) {
  final t = math.min(before.thick, next.thick);
  if (t <= 0 || t < 0.6 * math.max(before.thick, next.thick)) return false;
  final len = math.sqrt(
    math.pow(before.x1 - before.x0, 2) + math.pow(before.y1 - before.y0, 2),
  );
  if (len <= 0) return false;
  final ux = (before.x1 - before.x0) / len, uy = (before.y1 - before.y0) / len;
  final dx = next.x0 - before.x1, dy = next.y0 - before.y1;
  final along = dx * ux + dy * uy, off = (dx * uy - dy * ux).abs();
  return along >= -0.25 * t && along <= t && off <= 0.4 * t;
}

/// How far apart, in degrees, the slants [a] and [b] are read at: 180 for
/// a line read upside down beside a level one.
double _slantBetween(OcrTextLine a, OcrTextLine b) =>
    ((a.angle - b.angle + 540) % 360 - 180).abs();

/// The chains of one block: each line, top to bottom, follows the nearest
/// line above it in its column when that line has no follower yet and it
/// may continue it, with no wall between them ([walls], lines and walls in
/// the document's units). Chains come in the order of their first lines.
List<List<OcrTextLine>> _chainsIn(
  List<OcrTextLine> block,
  double lead, {
  List<List<double>> walls = const [],
}) {
  final sorted = [...block]
    ..sort((a, b) {
      final dy = a.y.compareTo(b.y);
      return dy != 0 ? dy : a.x.compareTo(b.x);
    });
  final chainOf = <String, List<OcrTextLine>>{};
  final followed = <String>{};
  final chains = <List<OcrTextLine>>[];
  for (var k = 0; k < sorted.length; k++) {
    final line = sorted[k];
    final above = _lineAbove(sorted.take(k), line);
    final List<OcrTextLine> chain;
    if (above != null &&
        !followed.contains(above.id) &&
        _mayContinue(above, line, lead) &&
        !_walledAcross(above, line, walls)) {
      followed.add(above.id);
      chain = chainOf[above.id]!;
    } else {
      chain = [];
      chains.add(chain);
    }
    chain.add(line);
    chainOf[line.id] = chain;
  }
  return chains;
}

/// Whether a level wall of [walls] lies between [a] and [b] below it, clear
/// of both by a tenth of a line, across at least half of where they overlap
/// (review 2026-11-23): a frame's edge or a table's rule ends a flow. The
/// thin light gap between two lines of dense text is found as a wall too,
/// touching both, and is none.
bool _walledAcross(OcrTextLine a, OcrTextLine b, List<List<double>> walls) {
  final left = math.max(a.x, b.x), right = math.min(a.right, b.right);
  if (right <= left) return false;
  final clear = 0.1 * (a.h + b.h) / 2;
  for (final w in walls) {
    if (w.length < 4 || w[2] < w[3]) continue;
    if (w[1] < a.bottom + clear || w[1] + w[3] > b.y - clear) continue;
    final across = math.min(right, w[0] + w[2]) - math.max(left, w[0]);
    if (across >= (right - left) / 2) return true;
  }
  return false;
}

/// Whether an upright wall of [walls] lies between [l] and [r] on its right,
/// clear of both by a tenth of a line, across at least half of where their
/// rows overlap. [across] is a width in heights.
bool _walledBetween(
  OcrTextLine l,
  OcrTextLine r,
  List<List<double>> walls,
  double across,
) {
  final top = math.max(l.y, r.y), bottom = math.min(l.bottom, r.bottom);
  if (bottom <= top) return false;
  final clear = 0.1 * math.min(l.h, r.h) / across;
  for (final w in walls) {
    if (w.length < 4 || w[3] < w[2]) continue;
    if (w[0] < l.right + clear || w[0] + w[2] > r.x - clear) continue;
    final along = math.min(bottom, w[1] + w[3]) - math.max(top, w[1]);
    if (along >= (bottom - top) / 2) return true;
  }
  return false;
}

/// Whether [b] may continue [a]: under it, no farther than the usual line
/// spacing [lead] allows, overlapping it side to side, of similar height,
/// and of the same ink (a red heading over its text is another flow).
bool _mayContinue(OcrTextLine a, OcrTextLine b, double lead) {
  final h = (a.h + b.h) / 2;
  if (b.y - a.bottom > math.max(1.2, 1.3 * lead) * h) return false;
  if (b.y < a.y + a.h / 2) return false;
  if (math.min(a.right, b.right) <= math.max(a.x, b.x)) return false;
  return _alike(a, b);
}

/// Whether [a] and [b] look like one flow's text: of similar height, the
/// same ink, on the same background (review 2026-11-23: a chat's bubbles,
/// a card on a page). Not of weight: measured over the height a line's ink spans,
/// a line without a descender read half again as heavy as one with, and the
/// rule split paragraphs before their last lines on the owner's issue page;
/// a heading over its text stays in one chain, and the model, which reads
/// them, keeps it a unit of its own.
bool _alike(OcrTextLine a, OcrTextLine b) {
  if (math.min(a.h, b.h) / math.max(a.h, b.h) < 0.6) return false;
  return !ocrInksApart(a.ink, b.ink) &&
      !ocrBackgroundsApart(a.background, b.background);
}
