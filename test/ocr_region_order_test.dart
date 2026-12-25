import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_reading_order.dart';
import 'package:flutter_test/flutter_test.dart';

/// Review 2026-11-23: regions in reading order, cut at their widest empty
/// bands as lines are.
void main() {
  List<String> order(
    List<(String, List<double>)> regions, {
    double across = 1,
  }) => [
    for (final r in orderOcrRegions([
      for (final (k, (id, rect)) in regions.indexed)
        OcrLayoutRegion(
          id: id,
          kind: OcrRegionKind.text,
          rect: rect,
          lineIds: const [],
          readingOrder: k,
        ),
    ], across: across))
      r.id,
  ];

  test('two columns, a picture across the page, two more columns: each '
      'tier left then right', () {
    expect(
      order([
        ('top left', [0.05, 0.05, 0.4, 0.3]),
        ('top right', [0.55, 0.05, 0.4, 0.3]),
        ('bottom left', [0.05, 0.65, 0.4, 0.3]),
        ('bottom right', [0.55, 0.65, 0.4, 0.3]),
      ]),
      ['top left', 'top right', 'bottom left', 'bottom right'],
    );
  });

  test('a centred title over two columns, then each column whole', () {
    expect(
      order([
        ('title', [0.2, 0.02, 0.6, 0.05]),
        ('left 1', [0.05, 0.1, 0.4, 0.2]),
        ('right 1', [0.55, 0.1, 0.4, 0.25]),
        ('left 2', [0.05, 0.32, 0.4, 0.2]),
        ('right 2', [0.55, 0.37, 0.4, 0.2]),
      ]),
      ['title', 'left 1', 'left 2', 'right 1', 'right 2'],
    );
  });

  test('a grid of cards, rows as far apart as columns, reads row by row', () {
    expect(
      order([
        ('a', [0.05, 0.05, 0.4, 0.2]),
        ('b', [0.5, 0.05, 0.4, 0.2]),
        ('c', [0.05, 0.3, 0.4, 0.2]),
        ('d', [0.5, 0.3, 0.4, 0.2]),
      ]),
      ['a', 'b', 'c', 'd'],
    );
  });

  test('gaps across are measured in pixels', () {
    // On a phone screenshot, 0.1 of the width is less than 0.05 of the
    // height: the row cut comes first.
    final regions = [
      ('a', [0.05, 0.05, 0.4, 0.2]),
      ('b', [0.55, 0.05, 0.4, 0.2]),
      ('c', [0.05, 0.3, 0.4, 0.2]),
      ('d', [0.55, 0.3, 0.4, 0.2]),
    ];
    expect(order(regions, across: 0.45), ['a', 'b', 'c', 'd']);
    expect(order(regions, across: 3), ['a', 'c', 'b', 'd']);
  });

  test('a chat\'s bubbles, left and right on rows of their own, read in '
      'turn down the page', () {
    expect(
      order([
        ('left 1', [0.05, 0.05, 0.4, 0.1]),
        ('right 1', [0.55, 0.17, 0.4, 0.1]),
        ('left 2', [0.05, 0.29, 0.4, 0.1]),
        ('right 2', [0.55, 0.41, 0.4, 0.1]),
      ]),
      ['left 1', 'right 1', 'left 2', 'right 2'],
    );
  });
}
