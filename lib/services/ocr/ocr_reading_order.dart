import 'dart:math' as math;

import 'ocr_document.dart';

/// Reading order for [regions] (review 2026-11-23): where narrow regions
/// stand in columns, the regions crossing their gutter (a heading, a caption
/// across them) are read in turn with the runs between them; otherwise the
/// regions are cut at the widest empty band across them, rows before
/// columns unless a column gutter is about twice as wide; regions with no
/// empty band between them go top to bottom, then
/// left. [across] is the picture's width over its height, so gaps across
/// and down compare in pixels.
///
/// It replaced an order that trusted the layout model's unless that visited
/// a column twice, then read column by column: two columns, a picture
/// across the page and two more columns read all of the left, then all of
/// the right; a centred title 50–79% wide made both columns one and kept
/// them interleaved. A grid of cards, its rows as far apart as its columns,
/// still reads row by row.
List<OcrLayoutRegion> orderOcrRegions(
  List<OcrLayoutRegion> regions, {
  double across = 1,
}) {
  final byRecordedOrder = [...regions]
    ..sort((a, b) => a.readingOrder.compareTo(b.readingOrder));
  return _cutRegions(byRecordedOrder, across, 0);
}

List<OcrLayoutRegion> _cutRegions(
  List<OcrLayoutRegion> regions,
  double across,
  int depth,
) {
  if (regions.length <= 1 || depth > 40) return regions;

  // A gutter between narrow regions (columns), and the regions crossing it
  // (a heading, a caption across the columns): those split the rest into
  // runs read in turn, each cut at the gutter below.
  final left = regions.map((r) => r.x).reduce(math.min);
  final right = regions.map((r) => r.right).reduce(math.max);
  final narrow = [
    for (final r in regions)
      if (r.w < (right - left) / 2) r,
  ];
  final gutter = narrow.length < 2
      ? null
      : _widestGap(narrow, (r) => r.x, (r) => r.right);
  if (gutter != null) {
    final crossing = [
      for (final r in regions)
        if (r.x < gutter.$2 && r.right > gutter.$1) r,
    ]..sort(_regionsTopThenLeft);
    if (crossing.isNotEmpty && crossing.length < regions.length) {
      final rest = [
        for (final r in regions)
          if (!crossing.contains(r)) r,
      ];
      final out = <OcrLayoutRegion>[];
      for (final spanner in crossing) {
        final above = spanner.y + spanner.h / 2;
        out
          ..addAll(
            _cutRegions(
              [
                for (final r in rest)
                  if (r.y + r.h / 2 < above && !out.contains(r)) r,
              ],
              across,
              depth + 1,
            ),
          )
          ..add(spanner);
      }
      return out..addAll(
        _cutRegions(
          [
            for (final r in rest)
              if (!out.contains(r)) r,
          ],
          across,
          depth + 1,
        ),
      );
    }
  }

  final row = _widestGap(regions, (r) => r.y, (r) => r.bottom);
  final col = _widestGap(regions, (r) => r.x, (r) => r.right);
  final rowWidth = row == null ? 0.0 : row.$2 - row.$1;
  final colWidth = col == null ? 0.0 : (col.$2 - col.$1) * across;
  List<OcrLayoutRegion> split(
    double cut,
    double Function(OcrLayoutRegion) end,
  ) => [
    ..._cutRegions(
      [
        for (final r in regions)
          if (end(r) <= cut) r,
      ],
      across,
      depth + 1,
    ),
    ..._cutRegions(
      [
        for (final r in regions)
          if (end(r) > cut) r,
      ],
      across,
      depth + 1,
    ),
  ];
  // Columns when their gutter is about twice the row gap or more (a grid of
  // cards, as far apart both ways, reads row by row), and when they stand
  // side by side: a chat's bubbles, left and right, each on rows of its
  // own, read in turn down the page.
  final cut = col == null ? 0.0 : (col.$1 + col.$2) / 2;
  final sideBySide =
      col != null &&
      regions.any(
        (a) =>
            a.right <= cut &&
            regions.any((b) => b.x >= cut && a.y < b.bottom && b.y < a.bottom),
      );
  if (row != null && (!sideBySide || colWidth < 1.9 * rowWidth)) {
    return split((row.$1 + row.$2) / 2, (r) => r.bottom);
  }
  if (col != null) return split(cut, (r) => r.right);
  return [...regions]..sort(_regionsTopThenLeft);
}

/// The widest empty band between [regions] along one axis, from where one
/// ends ([hi]) to where the next begins ([lo]); null when they overlap.
(double, double)? _widestGap(
  List<OcrLayoutRegion> regions,
  double Function(OcrLayoutRegion) lo,
  double Function(OcrLayoutRegion) hi,
) {
  final spans = [for (final r in regions) (lo(r), hi(r))]
    ..sort((a, b) => a.$1.compareTo(b.$1));
  (double, double)? best;
  var reach = spans.first.$2;
  for (final (start, end) in spans.skip(1)) {
    if (start > reach && (best == null || start - reach > best.$2 - best.$1)) {
      best = (reach, start);
    }
    reach = math.max(reach, end);
  }
  return best;
}

int _regionsTopThenLeft(OcrLayoutRegion a, OcrLayoutRegion b) {
  final dy = a.y.compareTo(b.y);
  if (dy != 0) return dy;
  final dx = a.x.compareTo(b.x);
  return dx != 0 ? dx : a.readingOrder.compareTo(b.readingOrder);
}
