import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

// Column gutters inside detected lines (design §5.5). The detector reads two
// columns 24 px apart as one line: its probability stays high across the
// gutter, so the gutter is found in the picture instead, as a run of empty
// columns much wider than a word space that other rows have in the same place.
// Word spaces wander from row to row; gutters and table gaps stay put.

/// A detected line's empty runs, in source pixels, with its centre and the
/// height of its text core (the detector's box) as the unit of every rule.
typedef OcrGutterRow = ({
  double cy,
  double height,
  List<(double, double)> gaps,
});

/// A run at least this many core heights wide may be a gutter; word spaces
/// measure about 0.7.
const _candidate = 1.2;

/// A gutter only two rows share must be at least this many core heights wide.
const _twoRows = 1.6;

/// Rows whose centres are within this many core heights can share a gutter;
/// line spacing puts neighbouring rows 2–5 core heights apart.
const _reach = 6.0;

/// Grey values of the [width] × [height] region at ([x], [y]) of [image],
/// read from the byte buffer for 8-bit RGB and RGBA as `ocr_tensor.dart` does.
Uint8List ocrGrayBand(img.Image image, int x, int y, int width, int height) {
  final out = Uint8List(width * height);
  final data = image.data;
  final channels = image.numChannels;
  if (data is img.ImageDataUint8 && !image.hasPalette && channels >= 3) {
    final bytes = data.data;
    final stride = data.rowStride;
    var o = 0;
    for (var j = 0; j < height; j++) {
      var i = (y + j) * stride + x * channels;
      for (var k = 0; k < width; k++) {
        out[o++] =
            (299 * bytes[i] + 587 * bytes[i + 1] + 114 * bytes[i + 2]) ~/ 1000;
        i += channels;
      }
    }
    return out;
  }
  for (var j = 0; j < height; j++) {
    for (var k = 0; k < width; k++) {
      final p = image.getPixel(x + k, y + j);
      out[j * width + k] =
          (299 * (p.rNormalized * 255).round() +
              587 * (p.gNormalized * 255).round() +
              114 * (p.bNormalized * 255).round()) ~/
          1000;
    }
  }
  return out;
}

/// The background grey of [band], its median, and the least difference from
/// it that is ink: a third of the band's strongest contrast, and at least 24
/// grey levels, so noise is not ink and faint text is. Null when nothing in
/// the band is ink.
({int background, int threshold})? _inkLevels(Uint8List band) {
  // The median grey value, from a histogram: sorting every line's pixels
  // cost half a second on a 12 MP photo.
  final histogram = List<int>.filled(256, 0);
  for (final v in band) {
    histogram[v]++;
  }
  var background = 0;
  for (var seen = 0; background < 255; background++) {
    seen += histogram[background];
    if (seen > band.length ~/ 2) break;
  }
  var contrast = 0;
  for (final v in band) {
    contrast = math.max(contrast, (v - background).abs());
  }
  final threshold = math.max(24, contrast ~/ 3);
  if (contrast < threshold) return null;
  return (background: background, threshold: threshold);
}

/// Runs of columns with no ink in [band], as (first empty column, first inked
/// column after it); runs touching either edge are padding, not gaps. Ink is
/// as [_inkLevels] has it.
List<(int, int)> inkFreeRuns(Uint8List band, int width, int height) {
  if (width == 0 || height == 0) return const [];
  final levels = _inkLevels(band);
  if (levels == null) return const [];
  final (:background, :threshold) = levels;
  final inked = List<bool>.filled(width, false);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      if ((band[y * width + x] - background).abs() >= threshold) {
        inked[x] = true;
      }
    }
  }
  final runs = <(int, int)>[];
  var start = -1;
  var seenInk = false;
  for (var x = 0; x < width; x++) {
    if (!inked[x]) {
      if (start < 0 && seenInk) start = x;
      continue;
    }
    if (start >= 0) runs.add((start, x));
    start = -1;
    seenInk = true;
  }
  return runs;
}

/// A part shorter than this share of the tallest part of a box is an accent,
/// a dot or an underline, and joins the line nearest to it.
const _partOfLine = 1 / 3;

/// One text line found in a band of the picture: rows [top] to [end] and
/// columns [left] to [right], first inked to one past the last.
typedef OcrLineBand = ({int top, int end, int left, int right});

/// The text lines in [band] (one detected box, in source pixels), split at
/// the empty rows between them (design §5.6). A part under [_partOfLine] of
/// the tallest joins the part nearer to it, the one below on a tie. Empty
/// when nothing is ink.
List<OcrLineBand> lineBands(Uint8List band, int width, int height) {
  if (width == 0 || height == 0) return const [];
  final levels = _inkLevels(band);
  if (levels == null) return const [];
  final (:background, :threshold) = levels;
  final parts = <OcrLineBand>[];
  var start = -1, left = width, right = 0;
  for (var y = 0; y <= height; y++) {
    var first = -1, last = -1;
    if (y < height) {
      for (var x = 0, i = y * width; x < width; x++, i++) {
        if ((band[i] - background).abs() >= threshold) {
          if (first < 0) first = x;
          last = x;
        }
      }
    }
    if (first >= 0) {
      if (start < 0) start = y;
      left = math.min(left, first);
      right = math.max(right, last + 1);
    } else if (start >= 0) {
      parts.add((top: start, end: y, left: left, right: right));
      start = -1;
      left = width;
      right = 0;
    }
  }
  while (parts.length > 1) {
    var tallest = 0;
    for (final p in parts) {
      tallest = math.max(tallest, p.end - p.top);
    }
    var shortest = -1;
    for (var i = 0; i < parts.length; i++) {
      final h = parts[i].end - parts[i].top;
      if (h < tallest * _partOfLine &&
          (shortest < 0 || h < parts[shortest].end - parts[shortest].top)) {
        shortest = i;
      }
    }
    if (shortest < 0) break;
    final p = parts[shortest];
    final above = shortest > 0 ? p.top - parts[shortest - 1].end : null;
    final below = shortest + 1 < parts.length
        ? parts[shortest + 1].top - p.end
        : null;
    final into = below != null && (above == null || below <= above)
        ? shortest + 1
        : shortest - 1;
    final q = parts[into];
    parts[into] = (
      top: math.min(p.top, q.top),
      end: math.max(p.end, q.end),
      left: math.min(p.left, q.left),
      right: math.max(p.right, q.right),
    );
    parts.removeAt(shortest);
  }
  return parts;
}

/// The columns, first inked to one past the last, that one line's ink spans
/// in [band] (the line's rows across the picture), reaching out from its
/// detected columns [left] to [right] over empty runs narrower than [gap]
/// (design §5.6). Ink is as [_inkLevels] has it in the detected columns; with
/// none there, those columns are the answer.
(int, int) inkReach(
  Uint8List band,
  int width,
  int height,
  int left,
  int right, {
  required int gap,
}) {
  final part = Uint8List((right - left) * height);
  for (var y = 0; y < height; y++) {
    part.setRange(
      y * (right - left),
      (y + 1) * (right - left),
      band,
      y * width + left,
    );
  }
  final levels = _inkLevels(part);
  if (levels == null) return (left, right);
  final (:background, :threshold) = levels;
  bool inked(int x) {
    for (var i = x; i < band.length; i += width) {
      if ((band[i] - background).abs() >= threshold) return true;
    }
    return false;
  }

  var first = left;
  for (var x = left - 1, run = 0; x >= 0; x--) {
    if (inked(x)) {
      first = x;
      run = 0;
    } else if (++run >= gap) {
      break;
    }
  }
  var end = right;
  for (var x = right, run = 0; x < width; x++) {
    if (inked(x)) {
      end = x + 1;
      run = 0;
    } else if (++run >= gap) {
      break;
    }
  }
  return (first, end);
}

/// [inkReach] of the part [start] to [end] along an axis [limit] long,
/// reading only a window of it: [read] gives the band of positions `from` to
/// `to` along the axis as columns, [across] high. The window starts eight
/// [gap]s past the part and doubles while the ink may run past its edge.
(int, int) inkReachWindowed({
  required int start,
  required int end,
  required int limit,
  required int across,
  required int gap,
  required Uint8List Function(int from, int to) read,
}) {
  for (var margin = math.max(8 * gap, end - start); ; margin *= 2) {
    final from = math.max(0, start - margin);
    final to = math.min(limit, end + margin);
    final (first, last) = inkReach(
      read(from, to),
      to - from,
      across,
      start - from,
      end - from,
      gap: gap,
    );
    final open =
        (from > 0 && first < gap) || (to < limit && to - from - last < gap);
    if (!open) return (first + from, last + from);
  }
}

/// [band] ([width] × [height]) turned so its rows are columns, for
/// [inkReach] to measure rows.
Uint8List transposeBand(Uint8List band, int width, int height) {
  final out = Uint8List(band.length);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      out[x * height + y] = band[y * width + x];
    }
  }
  return out;
}

/// A detected line in source pixels, with its [inkFreeRuns] in x.
typedef OcrGutterLine = ({
  double left,
  double right,
  double top,
  double bottom,
  List<(double, double)> runs,
});

/// For each of [lines], the runs inside it that are gutters.
///
/// Lines side by side, overlapping vertically by at least half the shorter,
/// form one visual row, and the space between them is a gap of that row too:
/// cells the detector kept apart in other rows then line up a gap it bridged
/// in this one. Only gaps inside a line are cut.
List<List<(double, double)>> lineCuts(List<OcrGutterLine> lines) {
  double cy(int i) => (lines[i].top + lines[i].bottom) / 2;
  final order = List<int>.generate(lines.length, (i) => i)
    ..sort((a, b) => cy(a).compareTo(cy(b)));
  final rows = <List<int>>[];
  for (final i in order) {
    if (rows.isNotEmpty) {
      final row = rows.last;
      final top = row.map((j) => lines[j].top).reduce(math.min);
      final bottom = row.map((j) => lines[j].bottom).reduce(math.max);
      final line = lines[i];
      final overlap = math.min(bottom, line.bottom) - math.max(top, line.top);
      final shorter = math.min(bottom - top, line.bottom - line.top);
      if (shorter > 0 && overlap >= 0.5 * shorter) {
        row.add(i);
        continue;
      }
    }
    rows.add([i]);
  }
  final gutterRows = <OcrGutterRow>[];
  for (final row in rows) {
    row.sort((a, b) => lines[a].left.compareTo(lines[b].left));
    final gaps = [for (final i in row) ...lines[i].runs];
    var right = lines[row.first].right;
    for (final i in row.skip(1)) {
      if (lines[i].left > right) gaps.add((right, lines[i].left));
      right = math.max(right, lines[i].right);
    }
    final heights = [for (final i in row) lines[i].bottom - lines[i].top]
      ..sort();
    final top = row.map((j) => lines[j].top).reduce(math.min);
    final bottom = row.map((j) => lines[j].bottom).reduce(math.max);
    gutterRows.add((
      cy: (top + bottom) / 2,
      height: heights[heights.length ~/ 2],
      gaps: gaps,
    ));
  }
  final cuts = gutterCuts(gutterRows);
  final out = [for (final _ in lines) <(double, double)>[]];
  for (final (r, row) in rows.indexed) {
    for (final (start, end) in cuts[r]) {
      for (final i in row) {
        if (lines[i].left < start && end < lines[i].right) {
          out[i].add((start, end));
        }
      }
    }
  }
  return out;
}

/// For each row, the gaps it splits at.
///
/// A gap at least [_candidate] core heights wide is a candidate. Candidates in
/// rows whose centres are within [_reach] core heights, overlapping by at least
/// half the narrower one, line up; a chain of them is one gutter. A gutter
/// splits every row it crosses when it spans three rows, or two with a gap at
/// least [_twoRows] core heights wide. A row nothing lines up with never
/// splits.
List<List<(double, double)>> gutterCuts(List<OcrGutterRow> rows) {
  final nodes = <(int, double, double)>[];
  for (final (r, row) in rows.indexed) {
    for (final (start, end) in row.gaps) {
      if (end - start >= _candidate * row.height) nodes.add((r, start, end));
    }
  }
  final cuts = [for (final _ in rows) <(double, double)>[]];
  if (nodes.length < 2) return cuts;
  final parent = List<int>.generate(nodes.length, (i) => i);
  int find(int i) => parent[i] == i ? i : parent[i] = find(parent[i]);
  for (var a = 0; a < nodes.length; a++) {
    for (var b = a + 1; b < nodes.length; b++) {
      final (ra, sa, ea) = nodes[a];
      final (rb, sb, eb) = nodes[b];
      if (ra == rb) continue;
      final unit = math.max(rows[ra].height, rows[rb].height);
      if ((rows[ra].cy - rows[rb].cy).abs() > _reach * unit) continue;
      final overlap = math.min(ea, eb) - math.max(sa, sb);
      if (overlap < 0.5 * math.min(ea - sa, eb - sb)) continue;
      parent[find(a)] = find(b);
    }
  }
  final rowsOf = <int, Set<int>>{};
  for (var n = 0; n < nodes.length; n++) {
    rowsOf.putIfAbsent(find(n), () => {}).add(nodes[n].$1);
  }
  for (var n = 0; n < nodes.length; n++) {
    final (row, start, end) = nodes[n];
    final shared = rowsOf[find(n)]!.length;
    if (shared >= 3 ||
        (shared == 2 && end - start >= _twoRows * rows[row].height)) {
      cuts[row].add((start, end));
    }
  }
  return cuts;
}
