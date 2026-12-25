import 'dart:typed_data';

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/services/ocr/ocr_text_role.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

/// A paragraph's translation fills the block its source took, at the
/// source's line spacing (owner, 2026-11-22: a phone article's Chinese came
/// out in a third of each paragraph's space, under huge empty plates).
void main() {
  int linesOf(String text, double size, double width, double lineHeight) =>
      layoutOverlayText(
        text,
        fontSize: size,
        width: width,
        direction: TextDirection.ltr,
        alignment: TextAlign.start,
        color: Colors.black,
        lineHeight: lineHeight,
      ).computeLineMetrics().length;

  test('a short translation grows to fill its block, at most to the pitch '
      'over 1.25 and the source\'s real size, in no more lines than the '
      'source', () {
    const text = 'Short words fill this';
    final fill = paragraphFill(
      text,
      base: 10,
      maxSize: 20,
      width: 400,
      pitch: 40,
      lines: 4,
      direction: TextDirection.ltr,
      alignment: TextAlign.start,
    )!;
    expect(fill.fontSize, greaterThan(10));
    expect(fill.fontSize, lessThanOrEqualTo(20));
    expect(fill.fontSize * fill.lineHeight, closeTo(40, 0.001));
    expect(linesOf(text, fill.fontSize, 400, fill.lineHeight), lessThan(5));
    // The pitch caps it below twice its size: 24 / 1.25.
    final tight = paragraphFill(
      text,
      base: 10,
      maxSize: 20,
      width: 400,
      pitch: 24,
      lines: 4,
      direction: TextDirection.ltr,
      alignment: TextAlign.start,
    )!;
    expect(tight.fontSize, lessThanOrEqualTo(24 / 1.25 + 0.001));
  });

  test('a picture scales its sizes only when most of its units measure '
      'clearly tighter boxes than glyphs, and five or more were measured', () {
    expect(tightBoxScale([1.3, 1.5, 1.6, 1.2, 1.3]), 1.3);
    // Photos and screenshots: blur and antialiasing, not tight boxes.
    expect(tightBoxScale([1.13, 1.1, 1.2, 1.15, 1.6, 1.0]), 1);
    expect(tightBoxScale([1.0, 1.0, 1.05, 1.59, 1.0]), 1);
    // Too few to tell.
    expect(tightBoxScale([1.5, 1.5, 1.5, 1.5]), 1);
    expect(tightBoxScale(const []), 1);
  });

  Future<int> drawnHeight(WidgetTester tester, {required int boxTop}) async {
    // Five labels of 24 px ink, 48 px apart, their OCR boxes 16 px tall
    // from [boxTop] within the ink (boxTop 4: tight boxes; 0 with 24 px
    // boxes: boxes that hold the ink).
    final tight = boxTop > 0;
    final page = img.Image(width: 400, height: 240);
    img.fill(page, color: img.ColorRgb8(255, 255, 255));
    final boxes = <OcrBox>[];
    final lines = <List<double>>[];
    for (var k = 0; k < 5; k++) {
      final top = 12 + k * 48;
      for (var x = 20; x < 140; x += 8) {
        img.fillRect(
          page,
          x1: x,
          y1: top,
          x2: x + 4,
          y2: top + 23,
          color: img.ColorRgb8(20, 20, 20),
        );
      }
      final rect = [
        20 / 400,
        (top + boxTop) / 240,
        120 / 400,
        (tight ? 16 : 24) / 240,
      ];
      lines.add(rect);
      boxes.add(
        OcrBox(
          box: rect,
          regionRect: rect,
          sourceBoxes: [rect],
          lineHeight: rect[3],
          src: 'label $k',
          tgt: 'Go',
          role: OcrTextRole.label,
          ink: 0xFF141414,
        ),
      );
    }
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          key: key,
          bytes: img.encodePng(page),
          boxes: boxes,
          obstacles: lines,
          displaySize: const Size(400, 240),
        ),
      ),
    );
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    final out = img.decodePng(png!)!;
    // The first label's ink, rows 0–56.
    var top = 56, bottom = -1;
    for (var y = 0; y < 56; y++) {
      for (var x = 0; x < 400; x++) {
        final p = out.getPixel(x, y);
        if (p.r < 80 && p.g < 80 && p.b < 80) {
          top = y < top ? y : top;
          bottom = y > bottom ? y : bottom;
        }
      }
    }
    await tester.pumpWidget(const SizedBox());
    return bottom - top + 1;
  }

  testWidgets('on a picture whose boxes are all tighter than their glyphs, a '
      'single line is drawn at its source\'s real size, as large as on a '
      'picture whose boxes hold the ink', (tester) async {
    final heldInk = await drawnHeight(tester, boxTop: 0);
    final tightBoxes = await drawnHeight(tester, boxTop: 4);
    // Matched to 16 px boxes alone it would be 2/3 as tall.
    expect(tightBoxes, greaterThan(heldInk * 0.9));
  });

  test('where the source is no larger than its matched size, the text keeps '
      'that size and only takes the source\'s line spacing', () {
    final fill = paragraphFill(
      'Short words',
      base: 10,
      maxSize: 10,
      width: 400,
      pitch: 40,
      lines: 4,
      direction: TextDirection.ltr,
      alignment: TextAlign.start,
    )!;
    expect(fill.fontSize, 10);
    expect(fill.lineHeight, 4);
  });

  test('the largest size that still fits the source\'s line count wins', () {
    const text = 'one two three four five six seven eight nine ten';
    final fill = paragraphFill(
      text,
      base: 10,
      maxSize: 40,
      width: 300,
      pitch: 60,
      lines: 2,
      direction: TextDirection.ltr,
      alignment: TextAlign.start,
    )!;
    expect(linesOf(text, fill.fontSize, 300, fill.lineHeight), 2);
    expect(
      linesOf(text, fill.fontSize * 1.05, 300, 60 / (fill.fontSize * 1.05)),
      greaterThan(2),
    );
  });

  test('a word too long for its line at a larger size keeps the size at '
      'which it fits whole', () {
    const word = 'Antidisestablishmentarianism';
    final fill = paragraphFill(
      word,
      base: 6,
      maxSize: 40,
      width: 200,
      pitch: 60,
      lines: 4,
      direction: TextDirection.ltr,
      alignment: TextAlign.start,
    )!;
    expect(linesOf(word, fill.fontSize, 200, fill.lineHeight), 1);
  });

  test('a translation that needs more lines than the source at its own size '
      'is left to the general fitting', () {
    expect(
      paragraphFill(
        'A translation much longer than the two short lines it replaces',
        base: 20,
        maxSize: 40,
        width: 200,
        pitch: 26,
        lines: 2,
        direction: TextDirection.ltr,
        alignment: TextAlign.start,
      ),
      isNull,
    );
    // Lines set closer than 1.05 of the size cannot hold it.
    expect(
      paragraphFill(
        'Short',
        base: 20,
        maxSize: 40,
        width: 400,
        pitch: 20,
        lines: 3,
        direction: TextDirection.ltr,
        alignment: TextAlign.start,
      ),
      isNull,
    );
  });

  testWidgets('a unit with a line OCR found twice is not filled: its lines '
      'would be counted one too many', (tester) async {
    // Two source lines of 24 px ink, 50 px apart; the first detected twice.
    final page = img.Image(width: 400, height: 200);
    img.fill(page, color: img.ColorRgb8(255, 255, 255));
    for (final top in [30, 80]) {
      for (var x = 20; x < 380; x += 8) {
        img.fillRect(
          page,
          x1: x,
          y1: top,
          x2: x + 4,
          y2: top + 23,
          color: img.ColorRgb8(20, 20, 20),
        );
      }
    }
    const lines = [
      [0.05, 0.15, 0.9, 0.12],
      [0.05, 0.15, 0.9, 0.12],
      [0.05, 0.4, 0.9, 0.12],
    ];
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          key: key,
          bytes: img.encodePng(page),
          boxes: const [
            OcrBox(
              box: [0.05, 0.15, 0.9, 0.37],
              regionRect: [0.05, 0.15, 0.9, 0.37],
              sourceBoxes: lines,
              lineHeight: 0.12,
              src: 'two source lines',
              // Three lines at its matched size.
              tgt: 'aaaa bbbb cccc dddd eeee ffff gggg hhhh iiii',
              role: OcrTextRole.paragraph,
              ink: 0xFF141414,
            ),
          ],
          obstacles: lines,
          displaySize: const Size(400, 200),
        ),
      ),
    );
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    final out = img.decodePng(png!)!;
    // Nothing drawn a line's pitch below the second source line.
    for (var y = 120; y < 200; y++) {
      for (var x = 0; x < 400; x++) {
        final p = out.getPixel(x, y);
        expect(p.r > 80 || p.g > 80 || p.b > 80, isTrue, reason: '($x, $y)');
      }
    }
    await tester.pumpWidget(const SizedBox());
  });

  // bb4e805e (REG-315 line 3): a filled paragraph's laid-out height
  // rounds to whole pixels, away from its rows times the pitch; its box is
  // centred on the rows it takes, so its rows sit on their source lines
  // rather than all half that difference above them.
  testWidgets('drawn, a filled paragraph whose rows round away from the '
      'pitch has them centred on its source lines', (tester) async {
    // A blank page: what is dark is the translation's ink.
    final page = img.Image(width: 400, height: 200);
    img.fill(page, color: img.ColorRgb8(255, 255, 255));
    // Two source lines 20 px tall, their centres 46.5 px apart.
    const centres = [50.0, 96.5];
    final lines = [
      for (final c in centres) [0.05, (c - 10) / 200, 0.9, 0.1],
    ];
    final block = [
      0.05,
      lines.first[1],
      0.9,
      lines.last[1] + lines.last[3] - lines.first[1],
    ];
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          key: key,
          bytes: img.encodePng(page),
          boxes: [
            OcrBox(
              box: block,
              regionRect: block,
              sourceBoxes: lines,
              lineHeight: 0.1,
              src: 'two source lines',
              // Two lines at its matched size and at the size it fills.
              tgt: 'aaaa bbbb cccc dddd eeee ffff gggg',
              role: OcrTextRole.paragraph,
              ink: 0xFF141414,
            ),
          ],
          obstacles: lines,
          displaySize: const Size(400, 200),
        ),
      ),
    );
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    final out = img.decodePng(png!)!;
    // The middle of a row's ink, each pixel weighted by how dark it is.
    double inkMiddle(int top, int bottom) {
      var weight = 0.0, sum = 0.0;
      for (var y = top; y < bottom; y++) {
        for (var x = 0; x < out.width; x++) {
          final p = out.getPixel(x, y);
          final dark = 255 - (p.r + p.g + p.b) / 3;
          if (dark < 8) continue;
          weight += dark;
          sum += dark * (y + 0.5);
        }
      }
      expect(weight, greaterThan(0), reason: 'ink between $top and $bottom');
      return sum / weight;
    }

    final between = ((centres.first + centres.last) / 2).round();
    final rows = [inkMiddle(0, between), inkMiddle(between, out.height)];
    // A whole number of pixels apart, as each row's height rounds (47 px).
    expect(rows.last - rows.first, closeTo(46.5, 0.75), reason: '$rows');
    // Glyphs are drawn on whole pixels: centred, the rows are a quarter
    // pixel off their source lines here; set from the first line's top
    // alone, three quarters.
    expect(
      (rows.first + rows.last) / 2,
      closeTo((centres.first + centres.last) / 2, 0.4),
      reason: '$rows',
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('drawn, a paragraph whose boxes are tighter than its ink '
      'grows toward the ink\'s size, its first line on the first source '
      'line', (tester) async {
    // Three source lines of 24 px ink, 50 px apart; their OCR boxes only
    // 16 px tall, centred on the ink.
    final page = img.Image(width: 400, height: 200);
    img.fill(page, color: img.ColorRgb8(255, 255, 255));
    for (final top in [30, 80, 130]) {
      for (var x = 20; x < 380; x += 8) {
        img.fillRect(
          page,
          x1: x,
          y1: top,
          x2: x + 4,
          y2: top + 23,
          color: img.ColorRgb8(20, 20, 20),
        );
      }
    }
    const lines = [
      [0.05, 0.17, 0.9, 0.08],
      [0.05, 0.42, 0.9, 0.08],
      [0.05, 0.67, 0.9, 0.08],
    ];
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          key: key,
          bytes: img.encodePng(page),
          boxes: const [
            OcrBox(
              box: [0.05, 0.17, 0.9, 0.58],
              regionRect: [0.05, 0.17, 0.9, 0.58],
              sourceBoxes: lines,
              lineHeight: 0.08,
              src: 'three source lines of a paragraph',
              tgt: 'Two words',
              role: OcrTextRole.paragraph,
              ink: 0xFF141414,
            ),
          ],
          obstacles: lines,
          displaySize: const Size(400, 200),
        ),
      ),
    );
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    final out = img.decodePng(png!)!;
    var top = 200, bottom = -1;
    for (var y = 0; y < 200; y++) {
      for (var x = 0; x < 400; x++) {
        final p = out.getPixel(x, y);
        if (p.r < 80 && p.g < 80 && p.b < 80) {
          top = y < top ? y : top;
          bottom = y > bottom ? y : bottom;
        }
      }
    }
    // Matched to the 16 px boxes the text is 13.6 px; the ink is 1.5 times
    // the boxes, so it grows to some 20 px, centred on the first line.
    expect(bottom - top, greaterThan(17));
    expect((top + bottom) / 2, closeTo(42, 6));
    await tester.pumpWidget(const SizedBox());
  });
}
