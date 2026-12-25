import 'dart:typed_data';

import 'package:buddy/services/ocr/ocr_gutters.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// The detector reads two columns 24 px apart as one line, so gutters are found
/// in the picture: runs of empty columns inside a line, much wider than its
/// word spaces, lined up across rows (design §5.5).
Uint8List _band(int width, int height, List<(int, int)> ink, {int shade = 0}) {
  final band = Uint8List(width * height)..fillRange(0, width * height, 255);
  for (final (from, to) in ink) {
    for (var y = 2; y < height - 2; y++) {
      for (var x = from; x <= to; x++) {
        band[y * width + x] = shade;
      }
    }
  }
  return band;
}

OcrGutterRow _row(double cy, List<(double, double)> gaps) =>
    (cy: cy, height: 10, gaps: gaps);

void main() {
  group('ocrGrayBand', () {
    img.Image picture({int channels = 3}) {
      final image = img.Image(width: 30, height: 9, numChannels: channels);
      for (var y = 0; y < 9; y++) {
        for (var x = 0; x < 30; x++) {
          image.setPixelRgba(x, y, x * 8, y * 25, (x * y) % 256, 255);
        }
      }
      return image;
    }

    int grey(img.Pixel p) =>
        (299 * p.r.toInt() + 587 * p.g.toInt() + 114 * p.b.toInt()) ~/ 1000;

    test('reads a region of RGB, RGBA and palette pictures alike', () {
      for (final image in [
        picture(),
        picture(channels: 4),
        img.quantize(picture(), numberOfColors: 64),
      ]) {
        final band = ocrGrayBand(image, 4, 2, 20, 5);
        expect(band, [
          for (var y = 2; y < 7; y++)
            for (var x = 4; x < 24; x++) grey(image.getPixel(x, y)),
        ]);
      }
    });
  });

  group('inkFreeRuns', () {
    test('finds the empty runs between ink, not at the edges', () {
      final band = _band(100, 14, [(10, 30), (35, 50), (70, 90)]);
      expect(inkFreeRuns(band, 100, 14), [(31, 35), (51, 70)]);
    });

    test('faint ink still counts as ink', () {
      final band = _band(60, 14, [(5, 20), (40, 55)], shade: 200);
      expect(inkFreeRuns(band, 60, 14), [(21, 40)]);
    });

    test('a band with no ink has no runs', () {
      expect(inkFreeRuns(_band(40, 10, const []), 40, 10), isEmpty);
    });
  });

  // A detector shrinking a picture more than 3× joins small lines set close
  // together into one box (design §5.6); the empty rows of the picture say
  // where each line is.
  group('lineBands', () {
    /// A [width]-wide band with ink in the rows [rows] (first, last), in
    /// every third column from 4 to width - 5, as glyph strokes are: text
    /// inks a small share of its box, and the median grey is the paper.
    Uint8List rowsBand(
      int width,
      int height,
      List<(int, int)> rows, {
      int shade = 0,
    }) {
      final band = Uint8List(width * height)..fillRange(0, width * height, 255);
      for (final (from, to) in rows) {
        for (var y = from; y <= to; y++) {
          for (var x = 4; x < width - 4; x += 3) {
            band[y * width + x] = shade;
          }
        }
      }
      return band;
    }

    List<(int, int)> rowsOf(List<OcrLineBand> bands) => [
      for (final b in bands) (b.top, b.end),
    ];

    test('four close lines are four bands, from first ink to last', () {
      final band = rowsBand(200, 100, [(3, 16), (27, 40), (51, 64), (75, 88)]);
      expect(rowsOf(lineBands(band, 200, 100)), [
        (3, 17),
        (27, 41),
        (51, 65),
        (75, 89),
      ]);
    });

    test('each band spans its own inked columns', () {
      // A long line over a short last line.
      final band = Uint8List(120 * 40)..fillRange(0, 120 * 40, 255);
      for (final (from, to, left, right) in [
        (2, 15, 10, 110),
        (24, 37, 10, 40),
      ]) {
        for (var y = from; y <= to; y++) {
          for (var x = left; x <= right; x += 2) {
            band[y * 120 + x] = 0;
          }
        }
      }
      expect(
        [for (final b in lineBands(band, 120, 40)) (b.left, b.right)],
        [(10, 111), (10, 41)],
      );
    });

    test('an accent or a dot above, or an underline below, stays with its '
        'line', () {
      // An accent 3 rows tall a row above a 14-row line; an underline 2 rows
      // tall below the next line.
      final band = rowsBand(120, 60, [(2, 4), (6, 19), (30, 43), (46, 47)]);
      expect(rowsOf(lineBands(band, 120, 60)), [(2, 20), (30, 48)]);
    });

    test('a mark as far from the line above as from the line below joins '
        'the one below', () {
      // Lines at rows 2-15 and 25-38; a 3-row mark at 19-21, three empty
      // rows from each.
      final band = rowsBand(120, 44, [(2, 15), (19, 21), (25, 38)]);
      expect(rowsOf(lineBands(band, 120, 44)), [(2, 16), (19, 39)]);
    });

    test('one line with no empty row inside is one band', () {
      final band = rowsBand(120, 30, [(3, 25)]);
      expect(rowsOf(lineBands(band, 120, 30)), [(3, 26)]);
    });

    test('lines of different heights split when each is at least a third of '
        'the tallest', () {
      // 14 rows, then 8 rows (lowercase without ascenders).
      final band = rowsBand(120, 40, [(2, 15), (24, 31)]);
      expect(rowsOf(lineBands(band, 120, 40)), [(2, 16), (24, 32)]);
      // A 30-row heading over a 14-row line.
      final heading = rowsBand(120, 70, [(2, 31), (44, 57)]);
      expect(rowsOf(lineBands(heading, 120, 70)), [(2, 32), (44, 58)]);
    });

    test('faint lines split as dark ones do', () {
      final band = rowsBand(120, 50, [(3, 16), (27, 40)], shade: 200);
      expect(rowsOf(lineBands(band, 120, 50)), [(3, 17), (27, 41)]);
    });

    test('a band with no ink is no line', () {
      expect(lineBands(rowsBand(40, 20, const []), 40, 20), isEmpty);
    });
  });

  // The small detector loses the faint ends of a line of small text on a map
  // shrunk 4×, or reads it in pieces; the picture's ink says where the line
  // runs (design §5.6).
  group('inkReach', () {
    /// One 14-row line across a 400-column band: words of [words] (first,
    /// last column), strokes in every other column.
    Uint8List line(List<(int, int)> words, {int shade = 0}) {
      final band = Uint8List(400 * 14)..fillRange(0, 400 * 14, 255);
      for (final (from, to) in words) {
        for (var y = 2; y < 12; y++) {
          for (var x = from; x <= to; x += 2) {
            band[y * 400 + x] = shade;
          }
        }
      }
      return band;
    }

    test('reaches over word spaces to where the line ends', () {
      // Words 6 columns apart; the detector saw only the middle word.
      final band = line([(40, 80), (86, 140), (146, 200), (206, 250)]);
      expect(inkReach(band, 400, 14, 146, 201, gap: 17), (40, 251));
    });

    test('stops at a gap as wide as [gap]: a gutter, or the next column', () {
      // A 17-column gap on the left, a 30-column gutter on the right.
      final band = line([(20, 60), (78, 140), (146, 200), (231, 300)]);
      expect(inkReach(band, 400, 14, 146, 201, gap: 17), (78, 201));
    });

    test('pieces of one line reach the same ends', () {
      final band = line([(40, 80), (86, 140), (146, 200), (206, 250)]);
      expect(
        inkReach(band, 400, 14, 40, 81, gap: 17),
        inkReach(band, 400, 14, 206, 251, gap: 17),
      );
    });

    test('faint ink is ink, measured against the detected part', () {
      final band = line([(40, 80), (86, 140), (146, 200)], shade: 200);
      expect(inkReach(band, 400, 14, 86, 141, gap: 17), (40, 201));
    });

    test('a part with no ink keeps its columns', () {
      final band = line([(300, 340)]);
      expect(inkReach(band, 400, 14, 100, 150, gap: 17), (100, 150));
    });

    test('ink reaching the edge ends there', () {
      // Strokes in even columns: the last is 398.
      final band = line([(0, 80), (86, 399)]);
      expect(inkReach(band, 400, 14, 86, 141, gap: 17), (0, 399));
    });
  });

  // Reading a line's rows across a 4,000 px picture for every small line, or a
  // region's columns down all of it, is slow; a window around the part is
  // read instead, wider only while the ink may run past it.
  group('inkReachWindowed', () {
    Uint8List words(int width, List<(int, int)> spans) {
      final band = Uint8List(width * 14)..fillRange(0, width * 14, 255);
      for (final (from, to) in spans) {
        for (var y = 2; y < 12; y++) {
          for (var x = from; x <= to; x += 2) {
            band[y * width + x] = 0;
          }
        }
      }
      return band;
    }

    /// Columns [from] to [to] of [band], [width] wide and 14 high.
    Uint8List slice(Uint8List band, int width, int from, int to) {
      final out = Uint8List((to - from) * 14);
      for (var y = 0; y < 14; y++) {
        out.setRange(
          y * (to - from),
          (y + 1) * (to - from),
          band,
          y * width + from,
        );
      }
      return out;
    }

    test('reaches as inkReach does, reading one window around the part', () {
      final band = words(2000, [(900, 940), (946, 1000), (1006, 1050)]);
      final windows = <(int, int)>[];
      final reach = inkReachWindowed(
        start: 946,
        end: 1001,
        limit: 2000,
        across: 14,
        gap: 17,
        read: (from, to) {
          windows.add((from, to));
          return slice(band, 2000, from, to);
        },
      );
      expect(reach, inkReach(band, 2000, 14, 946, 1001, gap: 17));
      expect(reach, (900, 1051));
      expect(windows, hasLength(1));
      expect(windows.single.$2 - windows.single.$1, lessThan(400));
    });

    test('widens while the ink runs to the window\'s edge', () {
      // One line across the whole band, words 6 columns apart.
      final band = words(2000, [
        for (var x = 0; x < 1990; x += 50) (x, x + 43),
      ]);
      final windows = <(int, int)>[];
      final reach = inkReachWindowed(
        start: 1000,
        end: 1044,
        limit: 2000,
        across: 14,
        gap: 17,
        read: (from, to) {
          windows.add((from, to));
          return slice(band, 2000, from, to);
        },
      );
      expect(reach, inkReach(band, 2000, 14, 1000, 1044, gap: 17));
      expect(windows.length, greaterThan(1));
      expect(windows.last, (0, 2000));
    });

    test('widens on either side alone', () {
      // A line from the band's start ending at the detected part, then a
      // line far to the right of it.
      for (final (spans, start, end) in [
        ([for (var x = 0; x < 1040; x += 50) (x, x + 43)], 1000, 1044),
        ([for (var x = 960; x < 1990; x += 50) (x, x + 43)], 960, 1004),
      ]) {
        final band = words(2000, spans);
        final reach = inkReachWindowed(
          start: start,
          end: end,
          limit: 2000,
          across: 14,
          gap: 17,
          read: (from, to) => slice(band, 2000, from, to),
        );
        expect(reach, inkReach(band, 2000, 14, start, end, gap: 17));
      }
    });
  });

  group('transposeBand', () {
    test('rows become columns', () {
      final band = Uint8List.fromList([1, 2, 3, 4, 5, 6]); // 3 wide, 2 high
      expect(transposeBand(band, 3, 2), [1, 4, 2, 5, 3, 6]);
    });

    test('a block of lines reaches up and down over the gaps between them, '
        'read across', () {
      // Five 12-row lines 8 rows apart in a 40-column band; the middle three
      // were found. Turned, inkReach measures rows.
      final band = Uint8List(40 * 120)..fillRange(0, 40 * 120, 255);
      for (final top in [10, 30, 50, 70, 90]) {
        for (var y = top; y < top + 12; y++) {
          for (var x = 2; x < 38; x += 2) {
            band[y * 40 + x] = 0;
          }
        }
      }
      expect(inkReach(transposeBand(band, 40, 120), 120, 40, 30, 82, gap: 14), (
        10,
        102,
      ));
    });
  });

  group('lineCuts', () {
    OcrGutterLine line(
      double left,
      double right,
      double top, [
      List<(double, double)> runs = const [],
    ]) => (left: left, right: right, top: top, bottom: top + 10, runs: runs);

    test('separate cells in other rows line a merged row\'s gap up', () {
      // Row 1 reads "2 $3.50" as one line; rows 2-4 have the two cells as
      // separate lines, 24 px apart at the same place.
      final cuts = lineCuts([
        line(0, 60, 0),
        line(100, 200, 0, [(115, 139)]),
        for (final top in [40.0, 80.0, 120.0]) ...[
          line(0, 60, top),
          line(100, 114, top),
          line(139, 200, top),
        ],
      ]);
      expect(cuts[1], [(115, 139)]);
      expect([
        for (final (i, c) in cuts.indexed)
          if (i != 1) c,
      ], everyElement(isEmpty));
    });

    test('lines side by side need nothing cut', () {
      final cuts = lineCuts([
        for (final top in [0.0, 40.0, 80.0]) ...[
          line(0, 60, top),
          line(90, 200, top),
        ],
      ]);
      expect(cuts, everyElement(isEmpty));
    });
  });

  group('gutterCuts', () {
    // Rows 10 px high and 40 px apart; word gaps are 4–6 px, gutters 18.
    const words = [(30.0, 34.0), (60.0, 66.0)];

    test('three rows sharing a gutter all split there', () {
      final cuts = gutterCuts([
        _row(0, [...words, (100, 118)]),
        _row(40, [(45, 50), (101, 119)]),
        _row(80, [(20, 25), (99, 117), (140, 145)]),
      ]);
      expect(cuts, [
        [(100, 118)],
        [(101, 119)],
        [(99, 117)],
      ]);
    });

    test('word gaps never cut, even when they line up', () {
      expect(gutterCuts([_row(0, words), _row(40, words), _row(80, words)]), [
        isEmpty,
        isEmpty,
        isEmpty,
      ]);
    });

    test('a single row never splits', () {
      expect(
        gutterCuts([
          _row(0, [(100, 130)]),
        ]),
        [isEmpty],
      );
    });

    test('two rows split only at a wide gutter', () {
      expect(
        gutterCuts([
          _row(0, [(100, 118)]),
          _row(40, [(101, 119)]),
        ]),
        [
          [(100, 118)],
          [(101, 119)],
        ],
      );
      expect(
        gutterCuts([
          _row(0, [(100, 113)]),
          _row(40, [(101, 114)]),
        ]),
        [isEmpty, isEmpty],
        reason: '13 px is a candidate (≥ 12) but too narrow for two rows (16)',
      );
    });

    test('staggered gaps do not line up', () {
      expect(
        gutterCuts([
          _row(0, [(100, 118)]),
          _row(40, [(130, 148)]),
          _row(80, [(160, 178)]),
        ]),
        [isEmpty, isEmpty, isEmpty],
      );
    });

    test('rows far apart do not support each other', () {
      expect(
        gutterCuts([
          _row(0, [(100, 118)]),
          _row(70, [(101, 119)]),
        ]),
        [isEmpty, isEmpty],
      );
    });
  });
}
