import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/services/ocr/ocr_ink.dart';
import 'package:buddy/ui/image_content_palette.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';

/// IMG-8 A (owner, 2026-11-21): a translation is drawn in its source text's
/// colour, black or white instead when that colour would not read on the
/// plate (contrast under 3:1). Its stroke weight is measured but no longer
/// drawn (owner, 2026-11-22): it misread short lines.
void main() {
  setUpAll(loadRealFonts);

  /// [text] in Roboto at [size] px and [weight], drawn in [ink] on [paper]
  /// and padded as OCR pads a line's crop: 35% of its height above and below,
  /// 6% of its width at each end.
  Future<img.Image> crop(
    WidgetTester tester,
    String text,
    double size,
    FontWeight weight, {
    Color ink = const Color(0xFF141414),
    Color paper = const Color(0xFFFAFAF5),
  }) async {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: 'Roboto',
          fontSize: size,
          fontWeight: weight,
          color: ink,
          height: 1,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final padX = (painter.width * 0.06).ceil() + 1;
    final padY = (painter.height * 0.35).ceil() + 1;
    final width = painter.width.ceil() + padX * 2;
    final height = painter.height.ceil() + padY * 2;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..drawRect(
        Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
        Paint()..color = paper,
      );
    painter.paint(canvas, Offset(padX.toDouble(), padY.toDouble()));
    final picture = recorder.endRecording();
    final bytes = (await tester.runAsync(() async {
      final image = await picture.toImage(width, height);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return data!;
    }))!;
    picture.dispose();
    return img.Image.fromBytes(
      width: width,
      height: height,
      bytes: bytes.buffer,
      numChannels: 4,
    );
  }

  group('stroke weight', () {
    // Drawn by Flutter, as phone screenshots are: light text on a darker
    // ground comes out heavier than dark text on a light one.
    testWidgets('Roboto Regular reads regular and Bold reads bold, 14 to 72 '
        'px, dark on light, light on colour and colour on white', (
      tester,
    ) async {
      for (final text in ['Clear cache', 'SALE 50% OFF', 'typography']) {
        for (final size in [14.0, 18.0, 28.0, 48.0, 72.0]) {
          for (final (ink, paper) in [
            (const Color(0xFF141414), const Color(0xFFFAFAF5)),
            (const Color(0xFFFFFFFF), const Color(0xFFC81E1E)),
            (const Color(0xFFFFFFFF), const Color(0xFF1565C0)),
            (const Color(0xFFD32F2F), const Color(0xFFFFFFFF)),
          ]) {
            for (final (weight, bold) in [
              (FontWeight.normal, false),
              (FontWeight.bold, true),
            ]) {
              final read = ocrInkOf(
                await crop(tester, text, size, weight, ink: ink, paper: paper),
              );
              expect(
                ocrLooksBold(read?.weight, text),
                bold,
                reason: '"$text" $size px $weight: ${read?.weight}',
              );
            }
          }
        }
      }
    });

    img.Image bars(int barWidth, {int height = 24}) {
      final image = img.Image(width: 120, height: height + 18);
      img.fill(image, color: img.ColorRgb8(255, 255, 255));
      for (var x = 10; x + barWidth <= 110; x += barWidth * 4) {
        img.fillRect(
          image,
          x1: x,
          y1: 9,
          x2: x + barWidth - 1,
          y2: 9 + height - 1,
          color: img.ColorRgb8(0, 0, 0),
        );
      }
      return image;
    }

    test(
      'strokes a twelfth of the text\'s height are regular, a sixth bold',
      () {
        // Bars 24 px tall: 2 px wide are 0.064 of the height, 4 px 0.130,
        // and dark text 24 px tall turns bold at 0.0858.
        final thin = ocrInkOf(bars(2))!.weight!;
        final thick = ocrInkOf(bars(4))!.weight!;
        expect(thin, closeTo(0.751, 0.005));
        expect(thick, closeTo(1.520, 0.005));
        expect(ocrLooksBold(thin, 'Clear'), isFalse);
        expect(ocrLooksBold(thick, 'Clear'), isTrue);
      },
    );

    test('something else showing at the crop\'s top or bottom edge is not '
        'weighed; text reaching it is', () {
      img.Image withCorner(img.Color colour) {
        final crop = bars(2);
        // A wall's corner past a small sign, at the bottom right.
        img.fillRect(crop, x1: 100, y1: 34, x2: 119, y2: 41, color: colour);
        return crop;
      }

      // Grey, nearer the background than the text: left out.
      expect(
        ocrInkOf(withCorner(img.ColorRgb8(150, 150, 150)))!.weight,
        closeTo(0.751, 0.005),
      );
      // As dark as the text: it may be the text, so it counts.
      expect(
        ocrInkOf(withCorner(img.ColorRgb8(0, 0, 0)))!.weight,
        closeTo(0.627, 0.005),
      );
    });

    test('Han, kana and Hangul read bold at a lighter weight than Latin', () {
      for (final text in ['清除缓存', 'おすすめ', '캐시 지우기', '清除缓存 ok']) {
        expect(ocrLooksBold(0.8, text), isTrue, reason: text);
        expect(ocrLooksBold(0.79, text), isFalse, reason: text);
      }
      for (final text in ['Clear cache', 'Clear 清', '清除 cache', '50%']) {
        expect(ocrLooksBold(0.99, text), isFalse, reason: text);
        expect(ocrLooksBold(1.0, text), isTrue, reason: text);
      }
      expect(ocrLooksBold(null, 'Clear'), isFalse);
      expect(ocrLooksBold(double.nan, 'Clear'), isFalse);
    });

    test('a crop with no text has no ink to weigh', () {
      final blank = img.Image(width: 60, height: 20);
      img.fill(blank, color: img.ColorRgb8(240, 240, 240));
      expect(ocrInkOf(blank), isNull);
      expect(ocrInkColour(blank), isNull);
    });
  });

  group('drawing', () {
    const white = Color(0xFFFFFFFF);
    OcrBox box({int? ink, bool bold = false}) => OcrBox(
      box: const [0.1, 0.1, 0.5, 0.2],
      sourceBoxes: const [
        [0.1, 0.1, 0.5, 0.2],
      ],
      lineHeight: 0.2,
      src: '限时特惠',
      tgt: 'Sale',
      ink: ink,
      bold: bold,
    );

    test('the source colour where it reads on the plate, else black or '
        'white', () {
      // Red on white: 4.6:1.
      expect(
        overlayInkFor(box(ink: 0xFFD32F2F), white).colour,
        const Color(0xFFD32F2F),
      );
      // Orange on white, 3.8:1, reads at the size of a sign.
      expect(
        overlayInkFor(box(ink: 0xFFE65100), white).colour,
        const Color(0xFFE65100),
      );
      // Yellow on white, 1.1:1, and light grey, 1.4:1: black instead.
      expect(overlayInkFor(box(ink: 0xFFFFEB3B), white).colour, Colors.black);
      expect(overlayInkFor(box(ink: 0xFFDDDDDD), white).colour, Colors.black);
      // White on a light red sign, 4.2:1: white, the source's own colour,
      // though black would read better (5.0:1).
      expect(
        ImageContentPalette.contrastingInk(const Color(0xFFE53935)),
        Colors.black,
      );
      expect(
        overlayInkFor(box(ink: 0xFFFFFFFF), const Color(0xFFE53935)).colour,
        white,
      );
      // Dark red on a black plate, 1.9:1: white.
      expect(
        overlayInkFor(box(ink: 0xFF7F0000), const Color(0xFF000000)).colour,
        white,
      );
      // Unknown: black or white by the plate, as before.
      expect(overlayInkFor(box(), white).colour, Colors.black);
      expect(
        overlayInkFor(box(), const Color(0xFF202020)).colour,
        ImageContentPalette.contrastingInk(const Color(0xFF202020)),
      );
      // A colour read with an alpha is drawn opaque.
      expect(
        overlayInkFor(box(ink: 0x80D32F2F), white).colour,
        const Color(0xFFD32F2F),
      );
    });

    test('bold only for a heading the model marked (IMG-12 B)', () {
      expect(overlayInkFor(box(bold: true), white).bold, isTrue);
      expect(overlayInkFor(box(), white).bold, isFalse);
      final bold = layoutOverlayText(
        'Sale',
        fontSize: 20,
        width: 100,
        direction: TextDirection.ltr,
        alignment: TextAlign.start,
        color: Colors.black,
        bold: true,
      );
      expect(bold.text!.style!.fontWeight, FontWeight.bold);
      final regular = measureOverlayText(
        'Sale',
        fontSize: 20,
        maxWidth: 100,
        direction: TextDirection.ltr,
        alignment: TextAlign.start,
        color: Colors.black,
      );
      expect(regular.text!.style!.fontWeight, FontWeight.normal);
    });

    testWidgets('the translation is painted in the source\'s red', (
      tester,
    ) async {
      final source = img.Image(width: 200, height: 100);
      img.fill(source, color: img.ColorRgb8(255, 255, 255));
      // The source line, red strokes on white.
      for (var x = 40; x < 150; x += 8) {
        img.fillRect(
          source,
          x1: x,
          y1: 40,
          x2: x + 3,
          y2: 59,
          color: img.ColorRgb8(211, 47, 47),
        );
      }
      const red = 0xFFD32F2F;
      final key = GlobalKey<TranslateImageOverlayState>();
      await tester.pumpWidget(
        MaterialApp(
          home: TranslateImageOverlay(
            key: key,
            bytes: img.encodePng(source),
            boxes: const [
              OcrBox(
                box: [0.2, 0.4, 0.55, 0.2],
                sourceBoxes: [
                  [0.2, 0.4, 0.55, 0.2],
                ],
                lineHeight: 0.2,
                src: '限时特惠',
                tgt: 'SALE',
                ink: red,
              ),
            ],
            obstacles: const [
              [0.2, 0.4, 0.55, 0.2],
            ],
          ),
        ),
      );
      Uint8List? png;
      for (var i = 0; i < 20 && png == null; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        png = await tester.runAsync<Uint8List?>(
          () => key.currentState!.exportPng(),
        );
      }
      final out = img.decodePng(png!)!;
      var redPixels = 0, blackPixels = 0;
      for (var y = 38; y < 62; y++) {
        for (var x = 36; x < 154; x++) {
          final p = out.getPixel(x, y);
          if (p.r > 150 && p.g < 100 && p.b < 100) redPixels++;
          if (p.r < 40 && p.g < 40 && p.b < 40) blackPixels++;
        }
      }
      expect(redPixels, greaterThan(40));
      expect(blackPixels, 0);
      await tester.pumpWidget(const SizedBox());
    });
  });

  test('ink and a heading\'s bold survive a restart; a weight read from '
      'pixels before (bd) is ignored; anything else reads as unknown', () {
    const box = OcrBox(
      box: [0.1, 0.1, 0.5, 0.2],
      src: '限时特惠',
      tgt: 'Sale',
      ink: 0xFFD32F2F,
      bold: true,
    );
    final back = OcrBox.fromJson(box.toJson());
    expect(back.ink, 0xFFD32F2F);
    expect(back.bold, isTrue);
    const plain = OcrBox(box: [0.1, 0.1, 0.5, 0.2], src: 'a', tgt: 'b');
    expect(plain.toJson().keys, isNot(contains('ink')));
    expect(plain.toJson().keys, isNot(contains('hd')));
    expect(box.toJson()['hd'], isTrue);
    expect(OcrBox.fromJson({...plain.toJson(), 'bd': true}).bold, isFalse);
    for (final raw in [-1, 0x100000000, 'red', 1.5, null]) {
      final read = OcrBox.fromJson({...plain.toJson(), 'ink': raw, 'hd': 'y'});
      expect(read.ink, isNull, reason: '$raw');
      expect(read.bold, isFalse);
    }
  });
}
