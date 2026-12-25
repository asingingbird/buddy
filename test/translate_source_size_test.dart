import 'dart:typed_data';

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/features/translate/translate_overlay_helpers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

/// Owner, 2026-11-23: in 6.png the sidebar's translated labels looked
/// smaller than the source's. OCR boxes hug a line's ink, and a label of
/// capitals without descenders boxes about 0.72 of its size, so a size of
/// 0.85 of the box came out two thirds of the source's. A translation now
/// grows to the source's own size, measured from its ink and the shapes of
/// its letters, where it fits.
void main() {
  group('the shape of a line\'s ink', () {
    test('capitals and tall letters without descenders span 0.72 of an em', () {
      expect(ocrTextInkShape('General'), (span: 0.72));
      expect(ocrTextInkShape('2026'), (span: 0.72));
    });

    test('descenders add 0.21; x-height letters alone are taken as '
        'reaching the capitals\' height', () {
      final apple = ocrTextInkShape('Apple Accounts')!;
      expect(apple.span, closeTo(0.93, 1e-9));
      // Their own top is the x-height, but a misread capital or a dot above
      // must not make the line a third larger.
      expect(ocrTextInkShape('menu'), (span: 0.72));
      expect(ocrTextInkShape('song')!.span, closeTo(0.93, 1e-9));
    });

    test('CJK and Hangul fill about 0.88 of the em, also beside Latin', () {
      expect(ocrTextInkShape('设置'), (span: 0.88));
      expect(ocrTextInkShape('Apple 账户'), (span: 0.88));
      expect(ocrTextInkShape('설정'), (span: 0.88));
    });

    test('another script, or no letters, has no shape', () {
      expect(ocrTextInkShape('Настройки'), isNull);
      expect(ocrTextInkShape('—'), isNull);
      expect(ocrTextInkShape(''), isNull);
    });

    test('the source\'s size: its ink over its span, less a tenth\'s '
        'margin', () {
      expect(sourceTextSize('General', 21), closeTo(21 / 0.72 * 0.92, 1e-9));
      expect(sourceTextSize('Настройки', 21), isNull);
      expect(sourceTextSize('General', 0), isNull);
    });
  });

  group('the rows a line\'s ink spans', () {
    /// A white page 400 × 120 with dark bars over [from, to) every 6 px
    /// across columns [left, right), for each of [blocks].
    ({int w, int h, Uint8List bytes}) page(List<(int, int, int, int)> blocks) {
      final p = img.Image(width: 400, height: 120);
      img.fill(p, color: img.ColorRgb8(255, 255, 255));
      for (final (left, right, from, to) in blocks) {
        for (var x = left; x < right; x += 6) {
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
      return (
        w: p.width,
        h: p.height,
        bytes: Uint8List.fromList(p.getBytes(order: img.ChannelOrder.rgba)),
      );
    }

    ({double top, double bottom})? rows(
      ({int w, int h, Uint8List bytes}) p,
      Rect line, {
      List<Rect> others = const [],
    }) => ocrLineInkRows(
      line,
      const Color(0xFFFFFFFF),
      p.w,
      p.h,
      p.bytes.length,
      (i) => p.bytes[i],
      maxGrow: 10,
      others: others,
    );

    test('a box roomier than its ink comes down to the ink', () {
      expect(
        rows(page([(100, 300, 42, 62)]), const Rect.fromLTRB(100, 40, 300, 64)),
        (top: 42.0, bottom: 62.0),
      );
    });

    test('ink past a tight box is followed to where it ends', () {
      expect(
        rows(page([(100, 300, 36, 66)]), const Rect.fromLTRB(100, 40, 300, 62)),
        (top: 36.0, bottom: 66.0),
      );
    });

    test('an icon at the start or the end of the box is not the text\'s', () {
      // Text rows 44–60; a 20 px icon, rows 38–66, 14 px before it.
      final line = const Rect.fromLTRB(60, 40, 300, 64);
      expect(rows(page([(60, 80, 38, 66), (100, 300, 44, 60)]), line), (
        top: 44.0,
        bottom: 60.0,
      ));
      expect(rows(page([(60, 240, 44, 60), (260, 280, 38, 66)]), line), (
        top: 44.0,
        bottom: 60.0,
      ));
    });

    test('a word set a space apart is the text\'s own', () {
      // A short first word, 6 px before the next: a space, not an icon.
      final line = const Rect.fromLTRB(60, 40, 300, 64);
      expect(rows(page([(60, 78, 38, 66), (84, 300, 44, 60)]), line), (
        top: 38.0,
        bottom: 66.0,
      ));
    });

    test('ink still going at the limit is not measured', () {
      expect(
        rows(
          page([(100, 300, 10, 110)]),
          const Rect.fromLTRB(100, 40, 300, 64),
        ),
        isNull,
      );
    });
  });

  group('a one-line translation at the source\'s size', () {
    /// The rows the translation inks across x 100–400 within [from, to).
    Future<int> drawnRows(
      WidgetTester tester, {
      required List<(int top, int inkFrom, int inkTo)> lines,
      required int from,
      required int to,
      String source = 'General',
      String translation = 'ab',
      bool paragraph = false,
    }) async {
      final p = img.Image(width: 600, height: 300);
      img.fill(p, color: img.ColorRgb8(255, 255, 255));
      final boxes = <OcrBox>[];
      final rects = <List<double>>[];
      for (final (top, inkFrom, inkTo) in lines) {
        for (var x = 100; x < 400; x += 6) {
          img.fillRect(
            p,
            x1: x,
            y1: inkFrom,
            x2: x + 2,
            y2: inkTo - 1,
            color: img.ColorRgb8(20, 20, 20),
          );
        }
        // A box 22 px tall that hugs its capitals.
        final rect = [100 / 600, top / 300, 300 / 600, 22 / 300];
        rects.add(rect);
        if (!paragraph) {
          boxes.add(
            OcrBox(
              box: rect,
              sourceBoxes: [rect],
              lineHeight: 22 / 300,
              src: source,
              tgt: translation,
              ink: 0xFF141414,
            ),
          );
        }
      }
      if (paragraph) {
        final top = rects.first[1];
        final bottom = rects.last[1] + rects.last[3];
        boxes.add(
          OcrBox(
            box: [100 / 600, top, 300 / 600, bottom - top],
            sourceBoxes: rects,
            lineHeight: 22 / 300,
            src: source,
            tgt: translation,
            ink: 0xFF141414,
          ),
        );
      }
      final key = GlobalKey<TranslateImageOverlayState>();
      await tester.pumpWidget(
        MaterialApp(
          home: TranslateImageOverlay(
            key: key,
            bytes: img.encodePng(p),
            boxes: boxes,
            obstacles: rects,
            displaySize: const Size(600, 300),
          ),
        ),
      );
      final png = await tester.runAsync<Uint8List?>(
        () => key.currentState!.exportPng(),
      );
      final out = img.decodePng(png!)!;
      var rows = 0;
      for (var y = from; y < to; y++) {
        for (var x = 100; x < 400; x++) {
          if (out.getPixel(x, y).r < 100) {
            rows++;
            break;
          }
        }
      }
      await tester.pumpWidget(const SizedBox());
      return rows;
    }

    testWidgets('a label whose box holds only its capitals grows to the '
        'source\'s size', (tester) async {
      // Capitals 21 px tall: the source is about 27 px (21 / 0.72, less a
      // tenth); 0.85 of the box is 19.
      final rows = await drawnRows(
        tester,
        lines: [(100, 100, 121)],
        from: 80,
        to: 150,
      );
      expect(rows, greaterThan(24));
      expect(rows, lessThan(30));
    });

    testWidgets('a label whose ink runs past its box grows at most 1.5 '
        'times its matched size', (tester) async {
      // 30 px of capitals over a 22 px box: a source of about 38 px, but
      // the growth stops at 1.5 x 0.85 x 22 = 28 px (PLAT-30 line 4: no
      // test reached the limit).
      final rows = await drawnRows(
        tester,
        lines: [(100, 96, 126)],
        from: 50,
        to: 200,
      );
      expect(rows, greaterThan(22));
      expect(rows, lessThanOrEqualTo(30));
    });

    testWidgets('a label with a line right below it keeps to its room', (
      tester,
    ) async {
      // The next line's box starts where this one's ends.
      final rows = await drawnRows(
        tester,
        lines: [(100, 100, 121), (122, 122, 143)],
        from: 90,
        to: 122,
      );
      expect(rows, lessThanOrEqualTo(22));
    });

    testWidgets('a label with a little room grows as far as its room', (
      tester,
    ) async {
      // The next line 4 px under this one's box: past its matched 19 px,
      // short of the source's 27.
      final rows = await drawnRows(
        tester,
        lines: [(100, 100, 121), (126, 126, 147)],
        from: 90,
        to: 124,
      );
      expect(rows, inInclusiveRange(21, 24));
    });

    testWidgets('a paragraph fills its lines at the source\'s size', (
      tester,
    ) async {
      // Two lines 40 px apart, their boxes hugging their capitals. At 0.85
      // of the box the translation takes 19 px lines; at the source's size
      // it still takes no more lines than the source.
      final rows = await drawnRows(
        tester,
        lines: [(100, 100, 121), (140, 140, 161)],
        from: 90,
        to: 130,
        source: 'Hello World',
        translation: 'ab ab ab ab ab ab',
        paragraph: true,
      );
      expect(rows, greaterThan(23));
    });
  });
}
