import 'dart:typed_data';

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/features/translate/translate_overlay_helpers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

/// A detector's box can be tighter than its glyphs: on a phone article set
/// large, 32 px boxes held 50 px of ink. Where a line's ink ends cleanly at
/// a blank row the painter learns the text's real height from it; where it
/// runs into a frame, a rule or a neighbour, the measure is not trusted.
void main() {
  /// A 400 × 200 white page with dark strokes over the rows [from, to),
  /// columns x 40–360, and optionally a vertical rule at x 50 top to bottom.
  ({int w, int h, Uint8List bytes}) page(
    List<(int, int)> bands, {
    bool rule = false,
  }) {
    final p = img.Image(width: 400, height: 200);
    img.fill(p, color: img.ColorRgb8(255, 255, 255));
    for (final (from, to) in bands) {
      for (var x = 40; x < 360; x += 6) {
        img.fillRect(
          p,
          x1: x,
          y1: from,
          x2: x + 2,
          y2: to - 1,
          color: img.ColorRgb8(20, 20, 20),
        );
      }
    }
    if (rule) {
      img.fillRect(
        p,
        x1: 50,
        y1: 0,
        x2: 51,
        y2: 199,
        color: img.ColorRgb8(200, 30, 30),
      );
    }
    return (
      w: p.width,
      h: p.height,
      bytes: Uint8List.fromList(p.getBytes(order: img.ChannelOrder.rgba)),
    );
  }

  double? ratio(
    ({int w, int h, Uint8List bytes}) p,
    List<Rect> lines, {
    List<Rect> others = const [],
    double maxGrow = 20,
  }) => ocrInkHeightRatio(
    lines,
    const Color(0xFFFFFFFF),
    p.w,
    p.h,
    p.bytes.length,
    (i) => p.bytes[i],
    maxGrow: maxGrow,
    others: others,
  );

  test(
    'ink that ends at blank rows past a tight box gives its real height',
    () {
      // Ink rows 50–100, the box 59–91: 50 px of ink in a 32 px box.
      expect(
        ratio(page([(50, 100)]), [const Rect.fromLTRB(40, 59, 360, 91)]),
        closeTo(50 / 32, 0.01),
      );
    },
  );

  test('a box that holds its ink, or more, is 1; an underline after a '
      'blank row is not text', () {
    final p = page([(50, 100)]);
    expect(ratio(p, [const Rect.fromLTRB(40, 50, 360, 100)]), 1);
    expect(ratio(p, [const Rect.fromLTRB(40, 45, 360, 105)]), 1);
    final underlined = page([(60, 90), (93, 95)]);
    expect(ratio(underlined, [const Rect.fromLTRB(40, 60, 360, 90)]), 1);
  });

  test('ink still going at the limit is not trusted: a frame line through '
      'every row, or a growth cap', () {
    expect(
      ratio(page([(50, 100)], rule: true), [
        const Rect.fromLTRB(40, 59, 360, 91),
      ]),
      isNull,
    );
    expect(
      ratio(page([(50, 100)]), [
        const Rect.fromLTRB(40, 59, 360, 91),
      ], maxGrow: 4),
      isNull,
    );
  });

  test('a line grows at most halfway to the line above or below it', () {
    // Two lines whose inks run into each other (rows 10–114), boxes 19–51
    // and 73–105: the first does not end at a blank row within half the
    // gap between the boxes.
    final p = page([(10, 66), (66, 114)]);
    expect(
      ratio(
        p,
        [const Rect.fromLTRB(40, 19, 360, 51)],
        others: const [Rect.fromLTRB(40, 73, 360, 105)],
      ),
      isNull,
    );
    // Lines far apart end cleanly.
    final apart = page([(10, 60), (100, 150)]);
    expect(
      ratio(
        apart,
        [const Rect.fromLTRB(40, 19, 360, 51)],
        others: const [Rect.fromLTRB(40, 109, 360, 141)],
      ),
      closeTo(50 / 32, 0.01),
    );
  });

  test('ink that ends past halfway to the next line is not this line\'s', () {
    // Ink 10–70 under a box 19–51; the next line's box from 74, so this
    // line may grow down only to 62, and its ink is still going there.
    expect(
      ratio(
        page([(10, 70), (74, 100)]),
        [const Rect.fromLTRB(40, 19, 360, 51)],
        others: const [Rect.fromLTRB(40, 74, 360, 100)],
      ),
      isNull,
    );
    // The same above: a line's box from 59, ink from 40, the line above
    // ending at 33.
    expect(
      ratio(
        page([(10, 36), (40, 100)]),
        [const Rect.fromLTRB(40, 59, 360, 91)],
        others: const [Rect.fromLTRB(40, 19, 360, 33)],
      ),
      isNull,
    );
  });

  test('a unit takes the median of its clean lines, and needs at least half '
      'of them clean', () {
    final p = page([(10, 60), (70, 120), (130, 180)]);
    const tight = [
      Rect.fromLTRB(40, 19, 360, 51),
      Rect.fromLTRB(40, 70, 360, 120),
      Rect.fromLTRB(40, 139, 360, 171),
    ];
    expect(ratio(p, tight), closeTo(50 / 32, 0.01));
    // A rule through every row: none clean, so not measured (null: the
    // painter must not count it as a measurement).
    expect(
      ratio(page([(10, 60), (70, 120), (130, 180)], rule: true), tight),
      isNull,
    );
    expect(ratio(p, const []), isNull);
    // One clean line of three: not enough.
    final mixed = page([(10, 66), (66, 120), (140, 190)]);
    expect(
      ratio(mixed, const [
        Rect.fromLTRB(40, 19, 360, 51),
        Rect.fromLTRB(40, 75, 360, 111),
        Rect.fromLTRB(40, 149, 360, 181),
      ]),
      isNull,
    );
  });

  testWidgets('lines whose ink could not be measured do not outvote those '
      'measured: tight boxes still scale the picture\'s text', (tester) async {
    // Eleven lines, boxes 300 × 20 px, 60 px apart on white. The first five
    // hold 30 px of ink (boxes 1.5 times too tight); a rule runs through
    // the other six, so their ink never ends (review 2026-11-23: they
    // counted as 1, and six 1s outvoted five 1.5s).
    final p = img.Image(width: 600, height: 700);
    img.fill(p, color: img.ColorRgb8(255, 255, 255));
    final boxes = <OcrBox>[];
    for (var i = 0; i < 11; i++) {
      final top = 20 + 60 * i;
      final (from, to) = i < 5 ? (top - 5, top + 25) : (top, top + 20);
      for (var x = 100; x < 400; x += 6) {
        img.fillRect(
          p,
          x1: x,
          y1: from,
          x2: x + 2,
          y2: to - 1,
          color: img.ColorRgb8(20, 20, 20),
        );
      }
      final rect = [100 / 600, top / 700, 300 / 600, 20 / 700];
      boxes.add(
        OcrBox(
          box: rect,
          sourceBoxes: [rect],
          lineHeight: 20 / 700,
          src: 'source',
          tgt: 'ab',
          ink: 0xFF141414,
        ),
      );
    }
    img.fillRect(
      p,
      x1: 120,
      y1: 20 + 60 * 5 - 15,
      x2: 121,
      y2: 699,
      color: img.ColorRgb8(20, 20, 20),
    );
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          key: key,
          bytes: img.encodePng(p),
          boxes: boxes,
          obstacles: [for (final b in boxes) b.box],
          displaySize: const Size(600, 700),
        ),
      ),
    );
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    final out = img.decodePng(png!)!;
    // The first line's translation: the rows its glyphs ink, x 100–400.
    var rows = 0;
    for (var y = 0; y < 50; y++) {
      for (var x = 100; x < 400; x++) {
        if (out.getPixel(x, y).r < 100) {
          rows++;
          break;
        }
      }
    }
    // Its matched size is 17 px (0.85 of its box); scaled by the measured
    // 1.5 it is about 25.
    expect(rows, greaterThan(22));
    await tester.pumpWidget(const SizedBox());
  });
}
