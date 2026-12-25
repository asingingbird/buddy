import 'dart:typed_data';

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/features/translate/translate_overlay_helpers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

/// IMG-5 A (owner, 2026-11-21): a plate takes the colour between its
/// source's strokes, so a heading on a black bar keeps a black plate.
void main() {
  /// White strokes on a black bar one pixel taller than its line, on white
  /// paper, as a leaflet's section headings are printed.
  img.Image headingBar() {
    final page = img.Image(width: 400, height: 120);
    img.fill(page, color: img.ColorRgb8(250, 250, 250));
    img.fillRect(
      page,
      x1: 40,
      y1: 39,
      x2: 360,
      y2: 81,
      color: img.ColorRgb8(20, 20, 20),
    );
    // Bold strokes: five pixels of every eight.
    for (var x = 120; x < 280; x += 8) {
      img.fillRect(
        page,
        x1: x,
        y1: 46,
        x2: x + 4,
        y2: 74,
        color: img.ColorRgb8(255, 255, 255),
      );
    }
    return page;
  }

  test('between the strokes of white text on a black bar is black; a ring '
      'around the box finds the page', () {
    final page = headingBar();
    final bytes = Uint8List.fromList(
      page.getBytes(order: img.ChannelOrder.rgba),
    );
    const box = Rect.fromLTWH(110, 42, 180, 36);
    final between = sampleBetweenStrokes(
      page.width,
      page.height,
      bytes.length,
      (i) => bytes[i],
      [box],
      0xFFFFFFFF,
    );
    expect(
      [
        (between!.r * 255).round(),
        (between.g * 255).round(),
        (between.b * 255).round(),
      ],
      [20, 20, 20],
    );
    final ring = sampleFlatBackground(
      page.width,
      page.height,
      bytes.length,
      (i) => bytes[i],
      [box],
    );
    expect(ring == null || ring.computeLuminance() > 0.5, isTrue);
  });

  test('on a small or compressed picture, the greys a stroke blurs into its '
      'bar are left out, and the bar is still found', () {
    // One pixel per sample: white strokes on a near-black bar, each with
    // greys beside it, as a JPEG of small text has. The bar is the median
    // but only 14 of the 24 samples off the strokes, under three in five.
    const group = [100, 255, 255, 160, 40, 40, 40, 130];
    const last = [100, 255, 255, 40, 40, 40, 40, 40];
    final columns = [...group, ...group, ...group, ...last];
    final page = img.Image(width: 32, height: 8);
    for (var x = 0; x < 32; x++) {
      final v = columns[x];
      img.fillRect(
        page,
        x1: x,
        y1: 0,
        x2: x,
        y2: 7,
        color: img.ColorRgb8(v, v, v),
      );
    }
    final bytes = Uint8List.fromList(
      page.getBytes(order: img.ChannelOrder.rgba),
    );
    final colour = sampleBetweenStrokes(
      page.width,
      page.height,
      bytes.length,
      (i) => bytes[i],
      [const Rect.fromLTWH(0, 0, 32, 8)],
      0xFFFFFFFF,
    );
    expect(colour, isNotNull);
    expect((colour!.r * 255).round(), 40);
  });

  test('text over a busy picture has no flat colour between its strokes', () {
    final page = img.Image(width: 200, height: 60);
    for (var y = 0; y < 60; y++) {
      for (var x = 0; x < 200; x++) {
        page.setPixelRgb(x, y, (x * 37) % 256, (y * 53) % 256, (x * y) % 256);
      }
    }
    final bytes = Uint8List.fromList(
      page.getBytes(order: img.ChannelOrder.rgba),
    );
    expect(
      sampleBetweenStrokes(
        page.width,
        page.height,
        bytes.length,
        (i) => bytes[i],
        [const Rect.fromLTWH(10, 10, 180, 40)],
        0xFF000000,
      ),
      isNull,
    );
  });

  testWidgets('a heading on a black bar is drawn on a black plate, in white', (
    tester,
  ) async {
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          key: key,
          bytes: img.encodePng(headingBar()),
          boxes: const [
            OcrBox(
              box: [0.3, 0.38, 0.4, 0.27],
              sourceBoxes: [
                [0.3, 0.38, 0.4, 0.27],
              ],
              lineHeight: 0.25,
              src: '用法·用量',
              // One letter: the test font draws glyphs as solid squares, so
              // the plate around it dominates the measured area.
              tgt: 'A',
              ink: 0xFFFFFFFF,
              bold: true,
            ),
          ],
          obstacles: const [
            [0.3, 0.38, 0.4, 0.27],
          ],
          displaySize: const Size(400, 120),
        ),
      ),
    );
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    final out = img.decodePng(png!)!;
    var light = 0, dark = 0;
    for (var y = 44; y < 78; y++) {
      for (var x = 112; x < 288; x++) {
        final p = out.getPixel(x, y);
        if (p.r > 200 && p.g > 200 && p.b > 200) light++;
        if (p.r < 50 && p.g < 50 && p.b < 50) dark++;
      }
    }
    // The plate is the bar's black; the translation's strokes are white.
    expect(dark, greaterThan(light));
    expect(light, greaterThan(100));
    await tester.pumpWidget(const SizedBox());
  });
}
