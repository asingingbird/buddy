import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/features/translate/translate_overlay_helpers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

/// Review 2026-11-23, the overlay's masks and plates: masks are padded by
/// line heights whatever the picture's shape and kept off frames and rules
/// beside the text; the plate of last resort is taken from the picture, not
/// the app's theme; and a picture with nothing drawn over it exports as it
/// is.
void main() {
  group('erase masks', () {
    test('the side padding is a quarter of a line height whatever the '
        "picture's shape", () {
      // A line 0.05 of the height tall in a picture twice as wide as high.
      final masks = expandedLineMasks(
        const [
          [0.2, 0.4, 0.5, 0.05],
        ],
        0.05,
        across: 2,
      );
      // 0.25 × 0.05 of the height is 0.00625 of the width.
      expect(masks.single[0], closeTo(0.2 - 0.00625, 1e-9));
      expect(masks.single[0] + masks.single[2], closeTo(0.7 + 0.00625, 1e-9));
      // Above and below: 0.15 of a line, of the height.
      expect(masks.single[1], closeTo(0.4 - 0.0075, 1e-9));
    });

    test('a mask stops at a frame or rule beside its line', () {
      const box = OcrBox(
        box: [0.1, 0.4, 0.5, 0.05],
        sourceBoxes: [
          [0.1, 0.4, 0.5, 0.05],
        ],
        lineHeight: 0.05,
        src: 's',
        tgt: 't',
      );
      Rect mask({List<List<double>> walls = const []}) =>
          expandedSourceRectsForBox(
            box,
            obstacles: const [
              [0.1, 0.4, 0.5, 0.05],
            ],
            walls: walls,
            dx: 0,
            dy: 0,
            drawnW: 1000,
            drawnH: 1000,
          ).single;
      expect(mask().right, closeTo(612.5, 1e-6));
      // A table's rule 5 px past the line's end.
      expect(
        mask(
          walls: const [
            [0.605, 0.3, 0.002, 0.3],
          ],
        ).right,
        closeTo(605, 1e-6),
      );
    });
  });

  test('the plate of last resort is the typical colour under it: strokes '
      'fewer than the pixels around them do not tint it', () {
    // 40 × 20 patches with strokes on a third of their columns: white on a
    // blue bottle, dark on paper.
    Color? sample(
      (int, int, int) ground,
      (int, int, int) stroke,
      List<Rect> rects,
    ) {
      final p = img.Image(width: 40, height: 20);
      for (var y = 0; y < 20; y++) {
        for (var x = 0; x < 40; x++) {
          final (r, g, b) = x % 6 < 2 ? stroke : ground;
          p.setPixelRgb(x, y, r, g, b);
        }
      }
      final bytes = p.getBytes(order: img.ChannelOrder.rgba);
      return sampleMedianColour(40, 20, bytes.length, (i) => bytes[i], rects);
    }

    const all = [Rect.fromLTWH(0, 0, 40, 20)];
    expect(
      sample((40, 60, 170), (250, 250, 250), all),
      const Color(0xFF283CAA),
    );
    expect(sample((230, 220, 200), (20, 20, 20), all), const Color(0xFFE6DCC8));
    const white = (255, 255, 255);
    expect(sample(white, white, const [Rect.fromLTWH(50, 50, 10, 10)]), isNull);
    expect(sample(white, white, const []), isNull);
  });

  testWidgets('with nothing drawn over it, Export gives the picture itself', (
    tester,
  ) async {
    final p = img.Image(width: 60, height: 40);
    img.fill(p, color: img.ColorRgb8(12, 200, 90));
    p.setPixelRgb(5, 7, 250, 0, 0);
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          key: key,
          bytes: img.encodePng(p),
          boxes: const [],
          obstacles: const [],
        ),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    final out = img.decodePng(png!)!;
    expect([out.width, out.height], [60, 40]);
    final mark = out.getPixel(5, 7), rest = out.getPixel(30, 20);
    expect([mark.r, mark.g, mark.b], [250, 0, 0]);
    expect([rest.r, rest.g, rest.b], [12, 200, 90]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a small rendering keeps a label at its matched size on one '
      'line, as the full-size one does', (tester) async {
    // Labels 8 px tall, 2 px apart (a card's rendering of a desktop
    // screenshot), each "Save": 4 glyphs of the test font, each 1 em wide.
    final p = img.Image(width: 200, height: 120);
    img.fill(p, color: img.ColorRgb8(255, 255, 255));
    final boxes = <OcrBox>[];
    for (var i = 0; i < 8; i++) {
      final top = 10 + 10 * i;
      for (var x = 10; x < 110; x += 4) {
        img.fillRect(
          p,
          x1: x,
          y1: top + 1,
          x2: x + 1,
          y2: top + 6,
          color: img.ColorRgb8(20, 20, 20),
        );
      }
      final rect = [10 / 200, top / 120, 100 / 200, 8 / 120];
      boxes.add(
        OcrBox(
          box: rect,
          sourceBoxes: [rect],
          lineHeight: 8 / 120,
          src: 'Save',
          tgt: 'Save',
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
          obstacles: [for (final b in boxes) b.box],
          displaySize: const Size(200, 120),
        ),
      ),
    );
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    final out = img.decodePng(png!)!;
    // The fourth label's text: its inked columns, rows 41–47.
    var left = 200, right = -1;
    for (var y = 41; y < 48; y++) {
      for (var x = 0; x < 200; x++) {
        if (out.getPixel(x, y).r < 100) {
          left = x < left ? x : left;
          right = x > right ? x : right;
        }
      }
    }
    // Matched to the line, 0.85 × 8 = 6.8 px: "Save" is 27 px wide. Fixed
    // 1 px pads above and below shrank it to 5.7 px, 23 wide.
    expect(right - left + 1, greaterThanOrEqualTo(26));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets("a unit's analysis is made once for all the drawings of a "
      'run, and they come out as a fresh drawing would', (tester) async {
    // Two lines of dark strokes on paper.
    final p = img.Image(width: 300, height: 120);
    img.fill(p, color: img.ColorRgb8(240, 236, 228));
    for (final top in [20, 70]) {
      for (var x = 20; x < 260; x += 5) {
        img.fillRect(
          p,
          x1: x,
          y1: top + 3,
          x2: x + 1,
          y2: top + 17,
          color: img.ColorRgb8(30, 30, 30),
        );
      }
    }
    final bytes = img.encodePng(p);
    OcrBox unit(int top, String tgt) {
      final rect = [20 / 300, top / 120, 240 / 300, 20 / 120];
      return OcrBox(
        box: rect,
        sourceBoxes: [rect],
        lineHeight: 20 / 120,
        src: 'source',
        tgt: tgt,
        ink: 0xFF1E1E1E,
      );
    }

    final a = unit(20, 'First'), b = unit(70, 'Second');
    const obstacles = [
      [20 / 300, 20 / 120, 240 / 300, 20 / 120],
      [20 / 300, 70 / 120, 240 / 300, 20 / 120],
    ];
    Future<void> show(Key key, List<OcrBox> boxes) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 300,
              height: 120,
              child: TranslateImageOverlay(
                key: key,
                bytes: bytes,
                boxes: boxes,
                obstacles: obstacles,
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();
      }
    }

    Future<Uint8List> shown() async {
      final image = tester.widget<RawImage>(find.byType(RawImage)).image!;
      final data = await tester.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      return data!.buffer.asUint8List();
    }

    debugOverlayLooks = 0;
    await show(const ValueKey('run'), [a]);
    await show(const ValueKey('run'), [a, b]);
    // A was analysed for the first drawing only, B for the second.
    expect(debugOverlayLooks, 2);
    final run = await shown();
    await show(const ValueKey('fresh'), [a, b]);
    expect(debugOverlayLooks, 4);
    expect(await shown(), run);
    await tester.pumpWidget(const SizedBox());
  });

  // TR-44 line 1: the cache reached level units only; a turned label, a
  // column and every unit of a page photographed off level were analysed
  // again on every drawing.
  group('kept across the drawings of a run, beyond level units', () {
    const width = 400, height = 200;

    /// Draws [boxes] over [bytes] as a run does, and lets it settle.
    Future<void> show(
      WidgetTester tester,
      Key key,
      Uint8List bytes,
      List<OcrBox> boxes,
      List<List<double>> obstacles,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width.toDouble(),
              height: height.toDouble(),
              child: TranslateImageOverlay(
                key: key,
                bytes: bytes,
                boxes: boxes,
                obstacles: obstacles,
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();
      }
    }

    Future<Uint8List> shown(WidgetTester tester) async {
      final image = tester.widget<RawImage>(find.byType(RawImage)).image!;
      final data = await tester.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      return data!.buffer.asUint8List();
    }

    /// A line [length] × 20 px from ([x], [y]) along [degrees], as OCR
    /// gives its corners, normalized; and its upright bounds.
    (List<double>, List<double>) line(
      double x,
      double y,
      double degrees, {
      double length = 240,
    }) {
      final a = degrees * math.pi / 180;
      final ux = math.cos(a), uy = math.sin(a);
      final points = [
        (x, y),
        (x + ux * length, y + uy * length),
        (x + ux * length - uy * 20, y + uy * length + ux * 20),
        (x - uy * 20, y + ux * 20),
      ];
      final quad = [
        for (final (px, py) in points) ...[px / width, py / height],
      ];
      final xs = [for (final p in points) p.$1];
      final ys = [for (final p in points) p.$2];
      final l = xs.reduce(math.min), t = ys.reduce(math.min);
      return (
        quad,
        [
          l / width,
          t / height,
          (xs.reduce(math.max) - l) / width,
          (ys.reduce(math.max) - t) / height,
        ],
      );
    }

    /// Dark strokes along each of [lines] on paper.
    Uint8List page(List<(double, double, double, double)> lines) {
      final p = img.Image(width: width, height: height);
      img.fill(p, color: img.ColorRgb8(240, 236, 228));
      for (final (x, y, degrees, length) in lines) {
        final a = degrees * math.pi / 180;
        for (var s = 0.0; s < length; s += 0.5) {
          if ((s ~/ 5).isOdd) continue;
          for (var t = 3.0; t < 17; t += 0.5) {
            p.setPixelRgb(
              (x + s * math.cos(a) - t * math.sin(a)).round(),
              (y + s * math.sin(a) + t * math.cos(a)).round(),
              30,
              30,
              30,
            );
          }
        }
      }
      return img.encodePng(p);
    }

    OcrBox unit(
      (List<double>, List<double>) line,
      String src,
      String tgt, {
      bool level = false,
    }) => OcrBox(
      box: line.$2,
      sourceBoxes: [line.$2],
      lineHeight: 20 / height,
      src: src,
      tgt: tgt,
      ink: 0xFF1E1E1E,
      quads: level ? const [] : [line.$1],
    );

    testWidgets('a turned label and a column are analysed once, and the '
        'run comes out as a fresh drawing would', (tester) async {
      final bytes = page([
        (20, 10, 0, 160),
        (60, 60, 15, 200),
        (350, 20, 90, 160),
      ]);
      final level = unit(
        line(20, 10, 0, length: 160),
        'Level',
        'Flat',
        level: true,
      );
      final turned = unit(line(60, 60, 15, length: 200), 'Tilted', 'Turned');
      // A column read from its top: its axis points down.
      final column = unit(line(350, 20, 90, length: 160), '春の旅', 'A trip');
      expect(isOcrColumn(column, const Size(400, 200)), isTrue);
      final obstacles = [
        for (final b in [level, turned, column]) b.box,
      ];
      debugOverlayLooks = 0;
      const run = ValueKey('run');
      await show(tester, run, bytes, [level], obstacles);
      await show(tester, run, bytes, [level, turned], obstacles);
      await show(tester, run, bytes, [level, turned, column], obstacles);
      // The run's end: the same units, listed again.
      await show(tester, run, bytes, [level, turned, column], obstacles);
      expect(debugOverlayLooks, 3, reason: 'each unit analysed once');
      final drawn = await shown(tester);
      await show(tester, const ValueKey('fresh'), bytes, [
        level,
        turned,
        column,
      ], obstacles);
      expect(debugOverlayLooks, 6);
      expect(await shown(tester), drawn);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets("a page photographed off level: the run's last drawing "
        'analyses nothing again, and comes out as a fresh drawing would', (
      tester,
    ) async {
      final lines = [
        for (final y in [20.0, 80.0, 140.0]) line(40, y, 4),
      ];
      final bytes = page([
        for (final y in [20.0, 80.0, 140.0]) (40, y, 4, 240),
      ]);
      final units = [
        for (final (i, l) in lines.indexed) unit(l, 'Line $i', 'Zeile $i'),
      ];
      final obstacles = [for (final l in lines) l.$2];
      debugOverlayLooks = 0;
      const run = ValueKey('run');
      await show(tester, run, bytes, units.sublist(0, 2), obstacles);
      await show(tester, run, bytes, units, obstacles);
      final batches = debugOverlayLooks;
      expect(batches, greaterThanOrEqualTo(3));
      // The run's end: the same units, listed again.
      await show(tester, run, bytes, [...units], obstacles);
      expect(debugOverlayLooks, batches, reason: 'nothing analysed again');
      final drawn = await shown(tester);
      await show(tester, const ValueKey('fresh'), bytes, units, obstacles);
      expect(debugOverlayLooks, batches + 3);
      expect(await shown(tester), drawn);
      await tester.pumpWidget(const SizedBox());
    });

    // What a unit at the tilt is analysed against changes when a batch's
    // new unit holds a line, which then turns by its own corners: the
    // drawing analyses the units again, as a fresh one would.
    testWidgets('off level, a batch whose unit turns a line differently '
        'draws as a fresh drawing would', (tester) async {
      final a = line(40, 20, 4), b = line(40, 80, 4);
      // The line 2 px under B, whose unit, held by its corners in the
      // corner of the page, comes in later.
      final under = line(40, 102, 4);
      final corner = line(300, 160, 4, length: 60);
      final bytes = page([
        (40, 20, 4, 240),
        (40, 80, 4, 240),
        (40, 102, 4, 240),
        (300, 160, 4, 60),
      ]);
      final first = unit(a, 'One', 'Eins'), second = unit(b, 'Two', 'Zwei');
      final third = OcrBox(
        box: under.$2,
        sourceBoxes: [under.$2],
        lineHeight: 20 / height,
        src: 'Three',
        tgt: 'Drei',
        ink: 0xFF1E1E1E,
        quads: [corner.$1],
      );
      final obstacles = [a.$2, b.$2, under.$2];
      expect(
        ocrPageTilt([first, second, third], 400, 200),
        ocrPageTilt([first, second], 400, 200),
        reason: 'the same tilt',
      );
      debugOverlayLooks = 0;
      const run = ValueKey('run');
      await show(tester, run, bytes, [first, second], obstacles);
      await show(tester, run, bytes, [first, second, third], obstacles);
      expect(debugOverlayLooks, 5, reason: 'all three analysed again');
      final drawn = await shown(tester);
      await show(tester, const ValueKey('fresh'), bytes, [
        first,
        second,
        third,
      ], obstacles);
      expect(await shown(tester), drawn);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('off level, a batch that changes the tilt draws as a fresh '
        'drawing would', (tester) async {
      final ys = [10.0, 45.0, 80.0, 115.0, 150.0];
      final angles = [4.0, 4.0, 5.5, 5.5, 5.5];
      final lines = [
        for (final (i, y) in ys.indexed) line(40, y, angles[i], length: 160),
      ];
      final bytes = page([
        for (final (i, y) in ys.indexed) (40, y, angles[i], 160),
      ]);
      final units = [
        for (final (i, l) in lines.indexed) unit(l, 'Line $i', 'Zeile $i'),
      ];
      expect(
        ocrPageTilt(units, 400, 200),
        isNot(ocrPageTilt(units.sublist(0, 2), 400, 200)),
      );
      const run = ValueKey('run');
      await show(tester, run, bytes, units.sublist(0, 2), const []);
      await show(tester, run, bytes, units, const []);
      final drawn = await shown(tester);
      await show(tester, const ValueKey('fresh'), bytes, units, const []);
      expect(await shown(tester), drawn);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('a picture with transparency', () {
    /// A 120 × 60 picture, transparent but for [ink] strokes, rows 20–40,
    /// read back as Flutter reads it: premultiplied.
    (img.Image, ByteData) sticker((int, int, int) ink) {
      final p = img.Image(width: 120, height: 60, numChannels: 4);
      for (var x = 10; x < 110; x += 4) {
        for (var y = 20; y < 40; y++) {
          p.setPixelRgba(x, y, ink.$1, ink.$2, ink.$3, 255);
        }
      }
      final bytes = Uint8List.fromList(
        p.getBytes(order: img.ChannelOrder.rgba),
      );
      return (p, ByteData.sublistView(bytes));
    }

    test('is laid over white under dark ink and black under light, as OCR '
        'reads it; an opaque one over nothing', () {
      expect(
        overlayBackdrop(sticker((20, 20, 20)).$2),
        const Color(0xFFFFFFFF),
      );
      expect(
        overlayBackdrop(sticker((240, 240, 240)).$2),
        const Color(0xFF000000),
      );
      final opaque = ByteData.sublistView(
        Uint8List.fromList([10, 20, 30, 255, 40, 50, 60, 255]),
      );
      expect(overlayBackdrop(opaque), isNull);
      // Half transparent red over white, premultiplied: pink.
      final half = ByteData.sublistView(Uint8List.fromList([128, 0, 0, 128]));
      flattenOverlayPixels(half, const Color(0xFFFFFFFF));
      expect(half.buffer.asUint8List(), [255, 127, 127, 255]);
    });

    testWidgets('its translation is drawn over that backdrop, plates and '
        'all, not over black', (tester) async {
      final (p, _) = sticker((20, 20, 20));
      const line = [10 / 120, 20 / 60, 100 / 120, 20 / 60];
      final key = GlobalKey<TranslateImageOverlayState>();
      await tester.pumpWidget(
        MaterialApp(
          home: TranslateImageOverlay(
            key: key,
            bytes: img.encodePng(p),
            boxes: const [
              OcrBox(
                box: line,
                sourceBoxes: [line],
                lineHeight: 20 / 60,
                src: 'source',
                tgt: 'ab',
                ink: 0xFF141414,
              ),
            ],
            obstacles: const [line],
            displaySize: const Size(120, 60),
          ),
        ),
      );
      final png = await tester.runAsync<Uint8List?>(
        () => key.currentState!.exportPng(),
      );
      final out = img.decodePng(png!)!;
      // The plate near the line's end, past the short translation: white.
      final plate = out.getPixel(100, 30);
      expect([plate.r, plate.g, plate.b, plate.a], [255, 255, 255, 255]);
      // Outside any plate: the backdrop, opaque.
      final corner = out.getPixel(2, 2);
      expect([corner.r, corner.g, corner.b, corner.a], [255, 255, 255, 255]);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('a picture larger than 4096 px is shown at 4096 and saved at '
      'its own size', (tester) async {
    final p = img.Image(width: 5000, height: 40);
    img.fill(p, color: img.ColorRgb8(240, 240, 240));
    const line = [0.01, 0.25, 0.5, 0.5];
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          key: key,
          bytes: img.encodePng(p),
          boxes: const [
            OcrBox(
              box: line,
              sourceBoxes: [line],
              lineHeight: 0.5,
              src: 'source',
              tgt: 'ab',
            ),
          ],
          obstacles: const [line],
          displaySize: const Size(4096, 4096),
        ),
      ),
    );
    for (var i = 0; i < 20 && find.byType(RawImage).evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(tester.widget<RawImage>(find.byType(RawImage)).image!.width, 4096);
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    expect(img.decodePng(png!)!.width, 5000);
    await tester.pumpWidget(const SizedBox());
  });

  group('plates where the light falls off', () {
    /// Pieces along a row at x 10, 30 … from [from] grey to [to].
    List<(Offset, Color)> row(int from, int to, {int n = 8, double y = 50}) => [
      for (var k = 0; k < n; k++)
        (
          Offset(10.0 + 20 * k, y),
          Color.fromARGB(
            255,
            from + (to - from) * k ~/ (n - 1),
            from + (to - from) * k ~/ (n - 1),
            from + (to - from) * k ~/ (n - 1),
          ),
        ),
    ];

    test('follow the light, darker end to lighter, within the colours '
        'measured', () {
      final shade = overlayPlateShade(
        row(200, 100),
        const Rect.fromLTRB(0, 40, 160, 60),
      )!;
      // Lighter to the left: the gradient runs right to left.
      expect(shade.from.dx, greaterThan(shade.to.dx));
      expect((shade.start.r * 255).round(), closeTo(100, 3));
      expect((shade.end.r * 255).round(), closeTo(200, 3));
      // A plate far wider than its pieces: its ends no darker or lighter
      // than any piece measured.
      final wide = overlayPlateShade(
        row(200, 100),
        const Rect.fromLTRB(-400, 40, 600, 60),
      )!;
      expect((wide.start.r * 255).round(), 100);
      expect((wide.end.r * 255).round(), 200);
    });

    test('a fall-off down the plate runs down it', () {
      final shade = overlayPlateShade([
        ...row(210, 210, y: 10),
        ...row(150, 150, y: 50),
      ], const Rect.fromLTRB(0, 0, 160, 60))!;
      expect(shade.from.dy, greaterThan(shade.to.dy));
      expect((shade.from.dx - shade.to.dx).abs(), lessThan(1));
    });

    test('none when the light is even, or too few pieces', () {
      expect(
        overlayPlateShade(row(180, 188), const Rect.fromLTRB(0, 40, 160, 60)),
        isNull,
      );
      expect(
        overlayPlateShade(
          row(200, 100, n: 2),
          const Rect.fromLTRB(0, 40, 160, 60),
        ),
        isNull,
      );
    });

    testWidgets("a lit label's plate is light where the label is and dark "
        'where it is', (tester) async {
      // Grey from 230 at the left to 110 at the right, a line of dark
      // strokes across it.
      final p = img.Image(width: 400, height: 100);
      for (var x = 0; x < 400; x++) {
        final v = 230 - 120 * x ~/ 399;
        for (var y = 0; y < 100; y++) {
          p.setPixelRgb(x, y, v, v, v);
        }
      }
      for (var x = 20; x < 380; x += 6) {
        img.fillRect(
          p,
          x1: x,
          y1: 42,
          x2: x + 1,
          y2: 57,
          color: img.ColorRgb8(20, 20, 20),
        );
      }
      const line = [20 / 400, 0.4, 360 / 400, 0.2];
      final key = GlobalKey<TranslateImageOverlayState>();
      await tester.pumpWidget(
        MaterialApp(
          home: TranslateImageOverlay(
            key: key,
            bytes: img.encodePng(p),
            boxes: const [
              OcrBox(
                box: line,
                sourceBoxes: [line],
                lineHeight: 0.2,
                src: 'source',
                tgt: 'ab',
                ink: 0xFF141414,
              ),
            ],
            obstacles: const [line],
            displaySize: const Size(400, 100),
          ),
        ),
      );
      final png = await tester.runAsync<Uint8List?>(
        () => key.currentState!.exportPng(),
      );
      final out = img.decodePng(png!)!;
      // Past the short translation, near each end of the line: the
      // label's own grey there, not one colour for the whole plate.
      final left = out.getPixel(120, 50).r, right = out.getPixel(370, 50).r;
      expect(left, closeTo(230 - 120 * 120 ~/ 399, 20));
      expect(right, closeTo(230 - 120 * 370 ~/ 399, 20));
      await tester.pumpWidget(const SizedBox());
    });
  });
}
