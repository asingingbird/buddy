import 'dart:math' as math;
import 'dart:typed_data';

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/features/translate/translate_overlay_helpers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

/// IMG-11 A (owner, 2026-11-22): along a bottle's curved label the light
/// falls off, so a long line, or a curve's pieces joined into one unit, is
/// not one flat colour as a whole; piece by piece it is, and its plate
/// takes their middle colour rather than white.
void main() {
  /// Blue that brightens along x (or y when not [across]), from
  /// (10, 30, 100) to (110, 140, 250), as light falls off around a bottle.
  img.Image falloff(int width, int height, {bool across = true}) {
    final page = img.Image(width: width, height: height);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final t = across ? x / (width - 1) : y / (height - 1);
        page.setPixelRgb(
          x,
          y,
          (10 + 100 * t).round(),
          (30 + 110 * t).round(),
          (100 + 150 * t).round(),
        );
      }
    }
    return page;
  }

  Color? whole(img.Image page, List<Rect> sources) {
    final bytes = page.getBytes(order: img.ChannelOrder.rgba);
    return sampleBetweenStrokes(
      page.width,
      page.height,
      bytes.length,
      (i) => bytes[i],
      sources,
      0xFFFFFFFF,
    );
  }

  Color? piecewise(img.Image page, List<Rect> sources) {
    final bytes = page.getBytes(order: img.ChannelOrder.rgba);
    return sampleBetweenStrokesPiecewise(
      page.width,
      page.height,
      bytes.length,
      (i) => bytes[i],
      sources,
      0xFFFFFFFF,
    );
  }

  List<int> rgb(Color c) => [
    (c.r * 255).round(),
    (c.g * 255).round(),
    (c.b * 255).round(),
  ];

  test('a long line over light falling off is flat piece by piece, and '
      'takes the middle colour', () {
    final page = falloff(800, 100);
    const line = Rect.fromLTWH(40, 30, 720, 40);
    expect(whole(page, [line]), isNull);
    final colour = rgb(piecewise(page, [line])!);
    // The middle of the line, x 400: (60, 85, 175).
    expect(colour[0], closeTo(60, 12));
    expect(colour[1], closeTo(85, 12));
    expect(colour[2], closeTo(175, 16));
    // A column, down its height.
    final upright = falloff(100, 800, across: false);
    const column = Rect.fromLTWH(30, 40, 40, 720);
    expect(whole(upright, [column]), isNull);
    expect(rgb(piecewise(upright, [column])!)[2], closeTo(175, 16));
  });

  test('over a busy picture, or where under half the pieces are flat, there '
      'is no colour', () {
    img.Image busyFrom(int flatUntil) {
      final page = img.Image(width: 800, height: 100);
      for (var y = 0; y < 100; y++) {
        for (var x = 0; x < 800; x++) {
          if (x < flatUntil) {
            page.setPixelRgb(x, y, 20, 40, 160);
          } else {
            page.setPixelRgb(
              x,
              y,
              (x * 37) % 256,
              (y * 53) % 256,
              (x * y) % 256,
            );
          }
        }
      }
      return page;
    }

    const line = Rect.fromLTWH(40, 30, 720, 40);
    expect(piecewise(busyFrom(0), [line]), isNull);
    // Nine pieces of 80 px: four flat blue, five busy.
    expect(whole(busyFrom(360), [line]), isNull);
    expect(piecewise(busyFrom(360), [line]), isNull);
    // Five flat: the blue.
    expect(rgb(piecewise(busyFrom(440), [line])!), [20, 40, 160]);
  });

  /// How many pixels within [within] of the export are the plate's blue,
  /// and how many white.
  Future<(int, int)> plate(
    WidgetTester tester,
    img.Image page,
    OcrBox box,
    bool Function(int x, int y) within,
  ) async {
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          key: key,
          bytes: img.encodePng(page),
          boxes: [box],
          obstacles: [box.box],
          displaySize: Size(page.width.toDouble(), page.height.toDouble()),
        ),
      ),
    );
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    await tester.pumpWidget(const SizedBox());
    final out = img.decodePng(png!)!;
    var blue = 0, white = 0;
    for (var y = 0; y < out.height; y++) {
      for (var x = 0; x < out.width; x++) {
        if (!within(x, y)) continue;
        final p = out.getPixel(x, y);
        if (p.b - p.r > 60 && p.b > 90 && p.r < 150) blue++;
        if (p.r > 220 && p.g > 220 && p.b > 220) white++;
      }
    }
    return (blue, white);
  }

  testWidgets('a long level line\'s plate is the label\'s blue, not white', (
    tester,
  ) async {
    const line = [0.05, 0.4, 0.9, 0.2];
    final (blue, white) = await plate(
      tester,
      falloff(800, 200),
      const OcrBox(
        box: line,
        sourceBoxes: [line],
        lineHeight: 0.2,
        src: 'KEEP OUT OF THE REACH OF YOUNG CHILDREN.',
        // One letter: the test font draws glyphs as solid squares.
        tgt: 'A',
        ink: 0xFFFFFFFF,
      ),
      (x, y) => x >= 50 && x < 750 && y >= 84 && y < 116,
    );
    expect(blue, greaterThan(white * 4));
  });

  testWidgets('a tilted line\'s plate, and a column\'s, are the label\'s '
      'blue', (tester) async {
    // 600 px along 10°, 40 px thick, from (100, 100) on 800 × 300.
    const a = 10 * math.pi / 180;
    final ux = math.cos(a), uy = math.sin(a);
    final corners = [
      (100 + uy * 20, 100 - ux * 20),
      (100 + ux * 600 + uy * 20, 100 + uy * 600 - ux * 20),
      (100 + ux * 600 - uy * 20, 100 + uy * 600 + ux * 20),
      (100 - uy * 20, 100 + ux * 20),
    ];
    final quad = [
      for (final (x, y) in corners) ...[x / 800, y / 300],
    ];
    final xs = corners.map((c) => c.$1), ys = corners.map((c) => c.$2);
    final bounds = [
      xs.reduce(math.min) / 800,
      ys.reduce(math.min) / 300,
      (xs.reduce(math.max) - xs.reduce(math.min)) / 800,
      (ys.reduce(math.max) - ys.reduce(math.min)) / 300,
    ];
    final (blue, white) = await plate(
      tester,
      falloff(800, 300),
      OcrBox(
        box: bounds,
        sourceBoxes: [bounds],
        lineHeight: 40 / 300,
        src: 'he bottom of the bottle',
        tgt: 'A',
        ink: 0xFFFFFFFF,
        quads: [quad],
      ),
      (x, y) {
        // Within 12 px of the line's axis, along its length.
        final dx = x - 100.0, dy = y - 100.0;
        final along = dx * ux + dy * uy, off = (dy * ux - dx * uy).abs();
        return along > 20 && along < 580 && off < 12;
      },
    );
    expect(blue, greaterThan(white * 4));

    // A column of Japanese x 180–220, y 40–760 on 400 × 800, read from its
    // top, into English.
    const column = [
      220 / 400, 40 / 800, //
      220 / 400, 760 / 800,
      180 / 400, 760 / 800,
      180 / 400, 40 / 800,
    ];
    const rect = [180 / 400, 40 / 800, 40 / 400, 720 / 800];
    final (cBlue, cWhite) = await plate(
      tester,
      falloff(400, 800, across: false),
      const OcrBox(
        box: rect,
        sourceBoxes: [rect],
        lineHeight: 40 / 800,
        src: '春の旅は瓶の底に',
        tgt: 'A',
        ink: 0xFFFFFFFF,
        quads: [column],
      ),
      (x, y) => x >= 184 && x < 216 && y >= 60 && y < 740,
    );
    expect(cBlue, greaterThan(cWhite * 4));
  });
}
