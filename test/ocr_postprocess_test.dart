import 'dart:math' as math;

import 'package:buddy/services/ocr/ocr_geometry.dart';
import 'package:buddy/services/ocr/ocr_postprocess.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ctcDecode', () {
    final dict = ['<blank>', 'a', 'b', 'c'];
    List<double> oneHot(List<int> classes, int c) {
      final out = <double>[];
      for (final k in classes) {
        for (var i = 0; i < c; i++) {
          out.add(i == k ? 1.0 : 0.0);
        }
      }
      return out;
    }

    test('collapses repeats and drops blanks', () {
      // a a <blank> b b -> "ab"
      final l = oneHot([1, 1, 0, 2, 2], 4);
      expect(ctcDecode(l, 5, 4, dict), 'ab');
    });
    test('blank between same char keeps both', () {
      // a <blank> a -> "aa"
      final l = oneHot([1, 0, 1], 4);
      expect(ctcDecode(l, 3, 4, dict), 'aa');
    });
    test('all blank -> empty', () {
      expect(ctcDecode(oneHot([0, 0], 4), 2, 4, dict), '');
    });

    // A line's confidence is the mean probability of its emitted characters,
    // each taken at the first step of its run, as PaddleOCR reports it
    // (design §5.4).
    List<double> rows(List<(int, double)> steps) => [
      for (final (k, p) in steps)
        for (var i = 0; i < 4; i++) i == k ? p : (1 - p) / 3,
    ];

    test('scored decoding averages the first step of each emitted run', () {
      final scored = ctcDecodeScored(
        rows([(0, .9), (1, .8), (1, .7), (0, .9), (2, .6)]),
        5,
        4,
        dict,
      );
      expect(scored.text, 'ab');
      expect(scored.confidence, closeTo(0.7, 1e-6));
    });

    test('nothing emitted scores 0', () {
      final scored = ctcDecodeScored(rows([(0, .9), (0, .95)]), 2, 4, dict);
      expect(scored.text, '');
      expect(scored.confidence, 0);
    });

    test('scored text is ctcDecode\'s', () {
      final grid = rows([(1, .6), (3, .9), (3, .99), (0, .7), (1, .51)]);
      expect(
        ctcDecodeScored(grid, 5, 4, dict).text,
        ctcDecode(grid, 5, 4, dict),
      );
    });
  });

  group('dbBoxes line grouping', () {
    // 20x10 map; draw two horizontal "text lines" of blobs with gaps.
    List<double> makeMap(int w, int h, List<List<int>> rects) {
      final m = List<double>.filled(w * h, 0.0);
      for (final r in rects) {
        for (var y = r[1]; y <= r[3]; y++) {
          for (var x = r[0]; x <= r[2]; x++) {
            m[y * w + x] = 1.0;
          }
        }
      }
      return m;
    }

    test('merges near blobs on same line, splits distinct lines', () {
      const w = 30, h = 12;
      // line 1 (y 1-3): two words at x0-4 and x7-11 (gap 2, small)
      // line 2 (y 8-10): one word x0-5
      final map = makeMap(w, h, [
        [0, 1, 4, 3],
        [7, 1, 11, 3],
        [0, 8, 5, 10],
      ]);
      final boxes = dbBoxes(map, w, h, minArea: 2);
      expect(boxes.length, 2, reason: 'two text lines');
      // line 1 spans x0..11 after merge
      final top = boxes.firstWhere((b) => b.top < 5);
      expect(top.left, 0);
      expect(top.right, 11);
      final bot = boxes.firstWhere((b) => b.top >= 5);
      expect(bot.left, 0);
      expect(bot.right, 5);
    });

    test('far-apart blobs on same band do NOT merge (big gap)', () {
      const w = 60, h = 8;
      // two blobs same y but gap ~40 (>> median height ~3)
      final map = makeMap(w, h, [
        [0, 1, 3, 3],
        [50, 1, 53, 3],
      ]);
      final boxes = dbBoxes(map, w, h, minArea: 2);
      expect(
        boxes.length,
        2,
        reason: 'huge horizontal gap keeps them separate',
      );
    });
  });

  // Lines that are not level keep their angle (design §5.2): on a level page
  // only long regions clearly off level (≥ 3°, or vertical) leave today's
  // grouping; on a tilted page every line is grouped in the de-skewed frame.
  group('dbBoxes angles', () {
    /// A probability map with filled rotated rectangles, each given by centre,
    /// length, thickness and angle in degrees.
    List<double> mapWith(
      int w,
      int h,
      List<(double, double, double, double, double)> rects,
    ) {
      final m = List<double>.filled(w * h, 0.0);
      for (final (cx, cy, length, thick, deg) in rects) {
        final a = deg * math.pi / 180;
        final c = math.cos(a), s = math.sin(a);
        for (var y = 0; y < h; y++) {
          for (var x = 0; x < w; x++) {
            final dx = x + 0.5 - cx, dy = y + 0.5 - cy;
            if ((dx * c + dy * s).abs() <= length / 2 &&
                (-dx * s + dy * c).abs() <= thick / 2) {
              m[y * w + x] = 1.0;
            }
          }
        }
      }
      return m;
    }

    test('a page tilted 6° gives one tilted line per row', () {
      final map = mapWith(420, 260, [
        for (final cy in [60.0, 120.0, 180.0]) (210, cy, 300, 10, 6),
      ]);
      final boxes = dbBoxes(map, 420, 260, minArea: 8);
      expect(boxes, hasLength(3));
      for (final b in boxes) {
        expect(b.quad, isNotNull);
        expect(b.angle, closeTo(6, 0.8));
      }
    });

    test('tilted words of one line merge along the page angle', () {
      final a = 6 * math.pi / 180;
      final map = mapWith(420, 260, [
        for (final cy in [60.0, 120.0, 180.0])
          for (final s in [-100.0, 0.0, 100.0])
            (210 + s * math.cos(a), cy + s * math.sin(a), 92, 10, 6),
      ]);
      final boxes = dbBoxes(map, 420, 260, minArea: 8);
      expect(boxes, hasLength(3));
      for (final b in boxes) {
        expect(b.angle, closeTo(6, 0.8));
        // Each spans its three words.
        expect(b.right - b.left, greaterThan(280));
      }
    });

    test(
      'a vertical column on a level page is its own line along its axis',
      () {
        final map = mapWith(300, 260, [
          (110, 40, 180, 10, 0),
          (110, 80, 180, 10, 0),
          (110, 120, 180, 10, 0),
          (260, 130, 200, 12, 90),
        ]);
        final boxes = dbBoxes(map, 300, 260, minArea: 8);
        expect(boxes, hasLength(4));
        final column = boxes.singleWhere((b) => b.quad != null);
        expect(column.angle, closeTo(90, 0.5));
        expect(boxes.where((b) => b.quad == null), hasLength(3));
      },
    );

    // Review 2026-11-23: on a tilted page every blob was grouped by rows in
    // the page's frame, so columns side by side merged into one "line".
    test('vertical columns on a tilted page are lines of their own along '
        'their axes', () {
      final map = mapWith(420, 420, [
        (210, 40, 300, 10, 4),
        for (final cx in [150.0, 180.0, 210.0]) (cx, 240, 240, 12, 94),
      ]);
      final boxes = dbBoxes(map, 420, 420, minArea: 8);
      expect(boxes, hasLength(4));
      final columns = boxes.where((b) => (b.angle.abs() - 90).abs() < 10);
      expect(columns, hasLength(3));
      for (final c in columns) {
        expect(c.right - c.left, lessThan(40), reason: 'one column wide');
      }
    });

    test('a short line on a tilted page takes the page angle', () {
      final map = mapWith(420, 300, [
        for (final cy in [60.0, 120.0, 180.0]) (210, cy, 300, 10, 6),
        (200, 250, 22, 12, 0), // a short word whose own shape says 0°
      ]);
      final boxes = dbBoxes(map, 420, 300, minArea: 8);
      expect(boxes, hasLength(4));
      final short = boxes.last;
      expect(short.angle, closeTo(6, 0.8));
    });

    test('near-level lines keep axis-aligned boxes', () {
      final map = mapWith(420, 200, [
        for (final cy in [40.0, 90.0, 140.0]) (210, cy, 300, 10, 0.6),
      ]);
      final boxes = dbBoxes(map, 420, 200, minArea: 8);
      expect(boxes, hasLength(3));
      for (final b in boxes) {
        expect(b.quad, isNull);
        expect(b.angle, 0);
      }
    });

    test('a single tall glyph stays in its level line', () {
      final map = mapWith(300, 100, [
        (80, 50, 120, 10, 0),
        (150, 48, 14, 4, 90), // a "1" just after the word
      ]);
      final boxes = dbBoxes(map, 300, 100, minArea: 8);
      expect(boxes, hasLength(1));
      expect(boxes.single.quad, isNull);
    });
  });

  // A line's rectangle is padded by its text's height: a vertical column's
  // box is as tall as the column, and padding it by that made its rectangle
  // five times as wide as its text, over the columns beside it.
  group('ocrLineRect', () {
    test('a level line pads by its height, as before', () {
      expect(ocrLineRect(const DbBox(10, 20, 109, 39), 1, 1, 1000, 1000), (
        6,
        17,
        108,
        27,
      ));
    });

    test('a vertical column pads by its width across, not its length', () {
      const column = DbBox(
        100,
        50,
        119,
        449,
        quad: [120, 50, 120, 450, 100, 450, 100, 50],
        angle: 90,
      );
      expect(ocrTextThickness(column), 20);
      expect(ocrLineRect(column, 1, 1, 1000, 1000), (96, 47, 28, 407));
    });

    test('a tilted line pads by its thickness, not its slanted bounds', () {
      // 400 long and 21 thick at about 10 degrees: its bounds are 89 high.
      const line = DbBox(
        0,
        0,
        397,
        88,
        quad: [3.6, 0, 397.5, 69.5, 393.9, 89.2, 0, 20.7],
        angle: 10,
      );
      expect(ocrTextThickness(line), closeTo(21, 0.05));
      final (_, _, w, h) = ocrLineRect(line, 1, 1, 1000, 1000)!;
      expect(w, 398 + 2 * 5);
      expect(h, 89 + 3 + 4);
    });

    test('scales to the picture and stays inside it', () {
      expect(ocrLineRect(const DbBox(0, 0, 9, 9), 4, 4, 30, 30), (
        0,
        0,
        30,
        30,
      ));
    });
  });

  // Review 2026-11-23: a tall screenshot is detected in overlapping strips,
  // and a column crossing their seam kept the corners of one piece only.
  test('a turned line two strips saw in pieces is read around both pieces; '
      'two level views give their union', () {
    DbBox piece(double top, double bottom) {
      final r = rectAlong([40, top, 60, top, 60, bottom, 40, bottom], 90);
      return DbBox(
        40,
        top.floor(),
        59,
        bottom.ceil() - 1,
        quad: r.quad,
        angle: r.angle,
      );
    }

    final merged = mergeLineViews(piece(0, 120), piece(100, 300), 100, 400);
    expect(
      [merged.left, merged.top, merged.right, merged.bottom],
      [40, 0, 59, 299],
    );
    final q = merged.quad!;
    final along = math.sqrt(
      math.pow(q[2] - q[0], 2) + math.pow(q[3] - q[1], 2),
    );
    expect(along, closeTo(300, 0.5), reason: 'both pieces, top to bottom');
    expect(merged.angle, 90);

    final level = mergeLineViews(
      const DbBox(0, 10, 50, 20),
      const DbBox(40, 12, 120, 22),
      200,
      100,
    );
    expect(
      [level.left, level.top, level.right, level.bottom, level.quad],
      [0, 10, 120, 22, null],
    );
  });

  // Review 2026-11-23: a picture detected in strips gives its lines in
  // source pixels; whether one is small is a matter of the map it was found
  // on.
  test('a line in source pixels is small by the map it was found on', () {
    const line = DbBox(100, 100, 400, 114);
    expect(isSmallLine(line, 1, 1), isFalse);
    expect(isSmallLine(line, 1, 1, mapScale: 4), isTrue);
    expect(
      isSmallLine(line, 1, 1, mapScale: 2),
      isFalse,
      reason: 'not shrunk 3x',
    );
    expect(smallLineRegions([line], 1, 1, 2000, 2000), isEmpty);
    expect(
      [
        for (final r in smallLineRegions([line], 1, 1, 2000, 2000, mapScale: 4))
          [r.x, r.y, r.w, r.h, ...r.lines],
      ],
      [
        [70, 70, 361, 75, 0],
      ],
    );
    const joined = DbBox(0, 0, 400, 29);
    expect(mayHoldSmallLines(joined, 1, 1), isFalse);
    expect(mayHoldSmallLines(joined, 1, 1, mapScale: 4), isTrue);
    expect(
      mayHoldSmallLines(const DbBox(0, 0, 400, 19), 1, 1, mapScale: 4),
      isFalse,
      reason: 'one small line, five map pixels',
    );
  });
}
