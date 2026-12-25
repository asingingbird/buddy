import 'package:buddy/services/ocr/ocr_crop.dart';
import 'package:buddy/services/ocr/ocr_gutters.dart';
import 'package:buddy/services/ocr/ocr_postprocess.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// Small text in a big photo (design §5.6): the detection pass shrinks the
/// picture by area, so thin strokes survive, and lines too small to crop from
/// that pass are found again on the full-resolution picture around them.
void main() {
  group('areaResize', () {
    test('averages each block of the picture', () {
      final image = img.Image(width: 4, height: 2);
      for (var x = 0; x < 4; x++) {
        image.setPixelRgb(x, 0, x * 40, 100, 0);
        image.setPixelRgb(x, 1, x * 40 + 20, 100, 200);
      }
      final small = areaResize(image, 2, 1);
      expect([small.width, small.height], [2, 1]);
      // Left block: x 0-1, both rows: (0 + 40 + 20 + 60) / 4.
      expect(small.getPixel(0, 0).r, 30);
      expect(small.getPixel(1, 0).r, 110);
      expect(small.getPixel(0, 0).b, 100);
    });

    test('a thin stroke survives where nearest sampling loses it', () {
      final image = img.Image(width: 40, height: 40);
      img.fill(image, color: img.ColorRgb8(255, 255, 255));
      img.drawLine(
        image,
        x1: 0,
        y1: 21,
        x2: 39,
        y2: 21,
        color: img.ColorRgb8(0, 0, 0),
      );
      final nearest = img.copyResize(image, width: 10, height: 10);
      final area = areaResize(image, 10, 10);
      expect(
        [
          for (var y = 0; y < 10; y++) nearest.getPixel(5, y).r,
        ].reduce((a, b) => a < b ? a : b),
        255,
      );
      expect(area.getPixel(5, 5).r, lessThan(200));
    });

    test('RGBA and palette pictures resize as RGB does', () {
      final rgb = img.Image(width: 30, height: 12);
      for (var y = 0; y < 12; y++) {
        for (var x = 0; x < 30; x++) {
          rgb.setPixelRgb(x, y, x * 8, y * 20, (x * y) % 256);
        }
      }
      final palette = img.quantize(rgb, numberOfColors: 32);
      for (final (image, plain) in [
        (rgb.convert(numChannels: 4), rgb),
        (palette, palette.convert(numChannels: 3)),
      ]) {
        final a = areaResize(image, 7, 5), b = areaResize(plain, 7, 5);
        for (var y = 0; y < 5; y++) {
          for (var x = 0; x < 7; x++) {
            expect(a.getPixel(x, y).r, closeTo(b.getPixel(x, y).r, 1));
          }
        }
      }
    });
  });

  // The small detector joins small lines set close together into one box on
  // a map shrunk more than 3× (14 px lines 24 px apart in a 12 MP photo); the
  // box is cut at the picture's empty rows, so each part is a small line found
  // again below.
  group('mayHoldSmallLines', () {
    test('a box at least a small line high, on a map shrunk past 3×', () {
      expect(mayHoldSmallLines(const DbBox(10, 50, 90, 66), 4, 4), isTrue);
      expect(mayHoldSmallLines(const DbBox(10, 50, 90, 55), 4, 4), isTrue);
      // A paragraph of many lines is taller than wide.
      expect(mayHoldSmallLines(const DbBox(10, 50, 60, 150), 4, 4), isTrue);
    });

    test('not on a map shrunk 3× or less', () {
      expect(mayHoldSmallLines(const DbBox(10, 50, 90, 66), 3, 3), isFalse);
      expect(mayHoldSmallLines(const DbBox(10, 50, 90, 66), 1, 3.5), isTrue);
    });

    test('not a box already under a small line\'s height', () {
      expect(mayHoldSmallLines(const DbBox(10, 50, 90, 54), 4, 4), isFalse);
    });

    // The small detector tilts a block of lines of different lengths by a
    // degree or two; its empty rows still show the lines.
    DbBox tilted(double angle) => DbBox(
      10,
      50,
      90,
      66,
      quad: const [10, 50, 90, 52, 90, 66, 10, 64],
      angle: angle,
    );

    test('a box tilted under 10° may be joined lines; a steeper one not', () {
      expect(mayHoldSmallLines(tilted(1.5), 4, 4), isTrue);
      expect(mayHoldSmallLines(tilted(-9.9), 4, 4), isTrue);
      expect(mayHoldSmallLines(tilted(10), 4, 4), isFalse);
      expect(mayHoldSmallLines(tilted(-30), 4, 4), isFalse);
    });
  });

  group('splitBoxAtBands', () {
    OcrLineBand band(int top, int end, {int left = 0, int right = 320}) =>
        (top: top, end: end, left: left, right: right);

    test('each band of source rows becomes a level part with the box\'s '
        'columns', () {
      // A box from map row 50 to 70 (source rows 200 to 283 at 4×) holding
      // four 13-row lines.
      expect(
        splitBoxAtBands(
          const DbBox(10, 50, 90, 70),
          [band(0, 13), band(24, 37), band(48, 61), band(72, 84)],
          top: 200,
          width: 324,
          sy: 4,
        ).map((b) => (b.left, b.top, b.right, b.bottom, b.quad)),
        [
          (10, 50, 90, 53, null),
          (10, 56, 90, 59, null),
          (10, 62, 90, 65, null),
          (10, 68, 90, 70, null),
        ],
      );
    });

    test('parts stay inside the box', () {
      expect(
        splitBoxAtBands(
          const DbBox(10, 50, 90, 60),
          [band(0, 20), band(30, 60)],
          top: 196,
          width: 324,
          sy: 4,
        ).map((b) => (b.top, b.bottom)),
        [(50, 53), (56, 60)],
      );
    });

    test('one band leaves the box as it is', () {
      const box = DbBox(10, 50, 90, 60);
      expect(splitBoxAtBands(box, [band(4, 30)], top: 200, width: 324, sy: 4), [
        same(box),
      ]);
    });

    test('a tilted box splits only when every part spans 40% of its width', () {
      const box = DbBox(
        10,
        50,
        90,
        70,
        quad: [10, 50, 90, 52, 90, 70, 10, 68],
        angle: 1.5,
      );
      // Ragged lines, the shortest 45% of the box: lines.
      expect(
        splitBoxAtBands(
          box,
          [band(0, 13, right: 300), band(24, 37, left: 20, right: 166)],
          top: 200,
          width: 324,
          sy: 4,
        ),
        hasLength(2),
      );
      // A neighbour's corner in the bounds of a tilted line: not a line.
      expect(
        splitBoxAtBands(
          box,
          [band(0, 40, right: 300), band(50, 62, left: 250, right: 320)],
          top: 200,
          width: 324,
          sy: 4,
        ),
        [same(box)],
      );
    });

    test('a column of vertical text, cut at its empty rows into characters '
        'about as wide as tall, stays whole', () {
      const box = DbBox(10, 50, 16, 90);
      expect(
        splitBoxAtBands(
          box,
          [
            band(0, 14, right: 14),
            band(18, 32, right: 15),
            band(36, 50, right: 14),
          ],
          top: 200,
          width: 28,
          sy: 4,
        ),
        [same(box)],
      );
    });

    test('one part about as wide as tall is no column: a paragraph\'s last '
        'line can be one word', () {
      expect(
        splitBoxAtBands(
          const DbBox(10, 50, 90, 70),
          [band(0, 13), band(24, 37, right: 20)],
          top: 200,
          width: 324,
          sy: 4,
        ),
        hasLength(2),
      );
    });
  });

  group('reachSmallLines', () {
    List<(int, int, int, int)> boxes(List<DbBox> lines) => [
      for (final b in lines) (b.left, b.top, b.right, b.bottom),
    ];

    test('a small line takes the columns its ink reaches; others stay', () {
      final lines = reachSmallLines(
        [const DbBox(40, 100, 60, 103), const DbBox(40, 120, 60, 131)],
        4,
        4,
        (line) => (10, 90),
      );
      expect(boxes(lines), [(10, 100, 90, 103), (40, 120, 60, 131)]);
    });

    test('nothing changes on a map shrunk 3× or less', () {
      expect(
        boxes(
          reachSmallLines(
            [const DbBox(40, 100, 60, 103)],
            3,
            3,
            (line) => (10, 90),
          ),
        ),
        [(40, 100, 60, 103)],
      );
    });

    test('a reach never narrows the box', () {
      expect(
        boxes(
          reachSmallLines(
            [const DbBox(40, 100, 60, 103)],
            4,
            4,
            (line) => (45, 50),
          ),
        ),
        [(40, 100, 60, 103)],
      );
    });

    test('pieces of one line that now overlap become one line', () {
      final lines = reachSmallLines(
        [const DbBox(20, 100, 30, 103), const DbBox(60, 101, 70, 104)],
        4,
        4,
        (line) => (10, 90),
      );
      expect(boxes(lines), [(10, 100, 90, 104)]);
    });

    test('lines on other rows stay apart, however far they reach', () {
      final lines = reachSmallLines(
        [const DbBox(20, 100, 30, 103), const DbBox(20, 106, 30, 109)],
        4,
        4,
        (line) => (10, 90),
      );
      expect(boxes(lines), [(10, 100, 90, 103), (10, 106, 90, 109)]);
    });
  });

  group('smallLineRegions', () {
    test('no regions unless the map shrank the picture more than 3×', () {
      expect(
        smallLineRegions([const DbBox(10, 10, 60, 13)], 3, 3, 1000, 1000),
        isEmpty,
      );
    });

    test('lines tall enough on the map need none', () {
      expect(
        smallLineRegions([const DbBox(10, 10, 60, 16)], 4, 4, 4000, 4000),
        isEmpty,
      );
      // Six map pixels is tall enough; five is not.
      expect(isSmallLine(const DbBox(10, 10, 60, 15), 4, 4), isFalse);
      expect(isSmallLine(const DbBox(10, 10, 60, 14), 4, 4), isTrue);
    });

    test('tilted lines are left to their own crops', () {
      expect(
        smallLineRegions(
          [
            const DbBox(
              10,
              10,
              60,
              13,
              quad: [10, 10, 60, 10, 60, 13, 10, 13],
              angle: 1,
            ),
          ],
          4,
          4,
          4000,
          4000,
        ),
        isEmpty,
      );
    });

    test('nearby small lines share a region; a far one has its own', () {
      final regions = smallLineRegions(
        [
          const DbBox(100, 300, 340, 303), // 4 map px high
          const DbBox(100, 306, 330, 309),
          const DbBox(100, 312, 250, 317), // 6 high: readable, but inside
          const DbBox(100, 500, 200, 520), // outside
          const DbBox(800, 900, 860, 903),
        ],
        4,
        4,
        4000,
        4000,
      );
      expect(regions, hasLength(2));
      // The small lines padded by two of their 4 px heights, scaled by 4; it
      // replaces every line lying wholly inside it.
      expect(
        (regions[0].x, regions[0].y, regions[0].w, regions[0].h),
        (368, 1168, 1028, 104),
      );
      expect(regions[0].lines, [0, 1, 2]);
      expect(regions[1].lines, [4]);
    });

    test('a line reaching out of a region keeps its own box', () {
      final regions = smallLineRegions(
        [
          const DbBox(100, 300, 340, 303),
          const DbBox(20, 296, 250, 301), // starts left of the region
          const DbBox(120, 296, 600, 301), // ends right of it
          const DbBox(120, 285, 250, 296), // starts above it
        ],
        4,
        4,
        4000,
        4000,
      );
      expect(regions.single.lines, [0]);
    });

    test('regions stay inside the picture', () {
      final r = smallLineRegions(
        [const DbBox(0, 0, 50, 3)],
        4,
        4,
        300,
        200,
      ).single;
      expect((r.x, r.y), (0, 0));
      expect(r.x + r.w, lessThanOrEqualTo(300));
      expect(r.y + r.h, lessThanOrEqualTo(200));
    });
  });
}
