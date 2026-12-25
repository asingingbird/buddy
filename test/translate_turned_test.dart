import 'dart:math' as math;
import 'dart:typed_data';

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_text_group.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

/// IMG-5 A (owner, 2026-11-21): a tilted line's translation is drawn at the
/// line's angle, on a plate along it.
void main() {
  /// Normalized corners of a line [length] × [thickness] px from [x], [y]
  /// along [degrees], in a 400 × 200 picture.
  List<double> quad(
    double x,
    double y,
    double degrees, {
    double length = 200,
    double thickness = 30,
  }) {
    final a = degrees * math.pi / 180;
    final ux = math.cos(a), uy = math.sin(a);
    final vx = -uy, vy = ux;
    final points = [
      (x, y),
      (x + ux * length, y + uy * length),
      (x + ux * length + vx * thickness, y + uy * length + vy * thickness),
      (x + vx * thickness, y + vy * thickness),
    ];
    return [
      for (final (px, py) in points) ...[px / 400, py / 200],
    ];
  }

  test('the plate runs along the line, padded at its ends and sides', () {
    final plate = turnedPlate([quad(100, 50, 10)], const Size(400, 200))!;
    expect(plate.angle * 180 / math.pi, closeTo(10, 0.01));
    expect(plate.size.width, closeTo(200 + 0.9 * 30, 0.01));
    expect(plate.size.height, closeTo(30 + 30, 0.01));
    final a = 10 * math.pi / 180;
    final centre = Offset(
      100 + math.cos(a) * 100 - math.sin(a) * 15,
      50 + math.sin(a) * 100 + math.cos(a) * 15,
    );
    expect((plate.centre - centre).distance, lessThan(0.01));
    // Two lines along one axis make one plate across both.
    final two = turnedPlate([
      quad(100, 50, 10),
      quad(
        100 - math.sin(10 * math.pi / 180) * 34,
        50 + math.cos(10 * math.pi / 180) * 34,
        10,
      ),
    ], const Size(400, 200))!;
    expect(two.size.height, closeTo(64 + 30, 0.1));
    expect(turnedPlate(const [], const Size(400, 200)), isNull);
    // A line under twice as long as it is thick has no reliable direction.
    expect(
      turnedPlate([
        quad(100, 50, 10, length: 55, thickness: 30),
      ], const Size(400, 200)),
      isNull,
    );
    expect(
      turnedPlate([
        quad(100, 50, 10, length: 61, thickness: 30),
      ], const Size(400, 200)),
      isNotNull,
    );
  });

  OcrTextLine line(String id, double angle, List<double>? q) => OcrTextLine(
    id: id,
    text: '欢迎',
    rect: const [0.2, 0.2, 0.5, 0.3],
    readingOrder: 0,
    estimatedLineHeight: 0.15,
    angle: angle,
    quad: q,
  );
  OcrBox boxOf(List<OcrTextLine> lines) => ocrBoxOf(
    OcrTextGroup(
      id: 'u0',
      regionId: 'r',
      role: OcrTextRole.label,
      lines: lines,
      regionRect: const [0, 0, 1, 1],
    ),
    'Welcome',
  );

  test('a unit is drawn turned when every line is turned alike, and level '
      'otherwise', () {
    final q8 = quad(100, 50, 8), q10 = quad(100, 90, 10);
    expect(boxOf([line('a', 8, q8), line('b', 10, q10)]).quads, [q8, q10]);
    // Upside down reads as tilted too: 186° is 6° from 180°.
    expect(boxOf([line('a', 186, q8)]).quads, [q8]);
    expect(boxOf([line('a', 8, q8), line('b', 20, q10)]).quads, isEmpty);
    expect(boxOf([line('a', 8, q8), line('b', 0, null)]).quads, isEmpty);
    // A column keeps its quads too, for IMG-6's drawing.
    expect(boxOf([line('a', 90, q8)]).quads, [q8]);
  });

  test('quads survive a restart; anything malformed reads as none', () {
    final box = OcrBox(
      box: const [0.2, 0.2, 0.5, 0.3],
      src: '欢迎',
      tgt: 'Welcome',
      quads: [quad(100, 50, 10)],
    );
    // Kept to 5 decimals (review 2026-11-23: history is compact).
    final back = OcrBox.fromJson(box.toJson()).quads;
    expect(back, hasLength(1));
    for (var i = 0; i < 8; i++) {
      expect(back.single[i], closeTo(box.quads.single[i], 5e-6));
    }
    const level = OcrBox(box: [0.2, 0.2, 0.5, 0.3], src: 'a', tgt: 'b');
    expect(level.toJson().keys, isNot(contains('q')));
    for (final raw in [
      'q',
      [
        [1, 2, 3],
      ],
      [
        [1, 2, 3, 4, 5, 6, 7, 'x'],
      ],
      [
        [1, 2, 3, 4, 5, 6, 7, double.nan],
      ],
    ]) {
      expect(OcrBox.fromJson({...level.toJson(), 'q': raw}).quads, isEmpty);
    }
  });

  testWidgets('a tilted sign gets a plate along it, leaving the corners of '
      'its level bounds as they were', (tester) async {
    // A blue wall; a red sign along 15°, with white strokes.
    final wall = img.Image(width: 400, height: 200);
    img.fill(wall, color: img.ColorRgb8(40, 60, 160));
    final q = quad(100, 40, 15, length: 220, thickness: 40);
    final a = 15 * math.pi / 180;
    for (var s = -20.0; s < 240; s += 0.5) {
      for (var t = -20.0; t < 60; t += 0.5) {
        final x = (100 + math.cos(a) * s - math.sin(a) * t).round();
        final y = (40 + math.sin(a) * s + math.cos(a) * t).round();
        final stroke = t > 8 && t < 32 && (s ~/ 8) % 2 == 0;
        wall.setPixelRgb(
          x,
          y,
          stroke ? 255 : 210,
          stroke ? 255 : 40,
          stroke ? 255 : 40,
        );
      }
    }
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          key: key,
          bytes: img.encodePng(wall),
          boxes: [
            OcrBox(
              box: const [0.2, 0.15, 0.55, 0.65],
              sourceBoxes: const [
                [0.2, 0.15, 0.55, 0.65],
              ],
              lineHeight: 0.2,
              src: '请勿吸烟',
              tgt: 'No',
              ink: 0xFFFFFFFF,
              quads: [q],
            ),
          ],
          obstacles: const [
            [0.2, 0.15, 0.55, 0.65],
          ],
          displaySize: const Size(400, 200),
        ),
      ),
    );
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    final out = img.decodePng(png!)!;
    img.Pixel at(double s, double t) => out.getPixel(
      (100 + math.cos(a) * s - math.sin(a) * t).round(),
      (40 + math.sin(a) * s + math.cos(a) * t).round(),
    );
    // Along the sign, near its far end: the plate, the sign's red, no
    // strokes left (an upright plate around the text would be red too).
    final end = at(200, 20);
    expect([end.r, end.g, end.b], [210, 40, 40]);
    // A stroke near the sign's start, above where a level plate would sit:
    // covered too.
    final start = at(2, 10);
    expect([start.r, start.g, start.b], [210, 40, 40]);
    // The level bounding box's top-right and bottom-left corners: still wall.
    for (final (x, y) in [(318, 42), (100, 150)]) {
      final p = out.getPixel(x, y);
      expect([p.r, p.g, p.b], [40, 60, 160], reason: '($x, $y)');
    }
    await tester.pumpWidget(const SizedBox());
  });

  group("the owner's TR-42 C (2026-11-25): a tilted label drawn on its own "
      'keeps clear of the line beside it', () {
    // A 600 × 300 picture, light grey.
    const w = 600.0, h = 300.0;

    /// Corners in pixels of a line [length] × [thickness] from [x], [y]
    /// along [degrees].
    List<Offset> corners(
      double x,
      double y,
      double degrees, {
      double length = 400,
      double thickness = 24,
    }) {
      final a = degrees * math.pi / 180;
      final u = Offset(math.cos(a), math.sin(a)), v = Offset(-u.dy, u.dx);
      final o = Offset(x, y);
      return [
        o,
        o + u * length,
        o + u * length + v * thickness,
        o + v * thickness,
      ];
    }

    List<double> norm(List<Offset> c) => [
      for (final p in c) ...[p.dx / w, p.dy / h],
    ];
    List<double> bounds(List<Offset> c) {
      final xs = c.map((p) => p.dx), ys = c.map((p) => p.dy);
      final l = xs.reduce(math.min), t = ys.reduce(math.min);
      return [
        l / w,
        t / h,
        (xs.reduce(math.max) - l) / w,
        (ys.reduce(math.max) - t) / h,
      ];
    }

    /// Strokes across a line from [o] along [degrees], [length] long: a bar
    /// every 8 px, from [from] to [to] across it.
    void strokes(
      img.Image page,
      Offset o,
      double degrees,
      double length,
      double from,
      double to,
      img.Color colour,
    ) {
      final a = degrees * math.pi / 180;
      for (var s = 0.0; s < length; s += 0.5) {
        if ((s ~/ 8).isOdd) continue;
        for (var t = from; t < to; t += 0.5) {
          page.setPixel(
            (o.dx + math.cos(a) * s - math.sin(a) * t).round(),
            (o.dy + math.sin(a) * s + math.cos(a) * t).round(),
            colour,
          );
        }
      }
    }

    int dark(img.Image page, Rect where) {
      var n = 0;
      for (var y = where.top.toInt(); y < where.bottom; y++) {
        for (var x = where.left.toInt(); x < where.right; x++) {
          final p = page.getPixel(x, y);
          if (p.r < 60 && p.g < 60 && p.b < 60) n++;
        }
      }
      return n;
    }

    Future<img.Image> draw(
      WidgetTester tester,
      img.Image page,
      List<OcrBox> units,
      List<List<double>> others,
    ) async {
      final key = GlobalKey<TranslateImageOverlayState>();
      await tester.pumpWidget(
        MaterialApp(
          home: TranslateImageOverlay(
            key: key,
            bytes: img.encodePng(page),
            boxes: units,
            obstacles: [for (final u in units) ...u.sourceBoxes, ...others],
            displaySize: const Size(w, h),
          ),
        ),
      );
      final png = await tester.runAsync<Uint8List?>(
        () => key.currentState!.exportPng(),
      );
      await tester.pumpWidget(const SizedBox());
      return img.decodePng(png!)!;
    }

    const long =
        'Parking is not allowed here at any time of the day or night, '
        'except for vans loading goods for the shops on this street';

    // A sign along 8°: "NO PARKING" (blue strokes), translated; 6 px under
    // it its hours (black), numbers, so only an obstacle, as a line OCR is
    // unsure of is (IMG-4 A). Its plate used to be padded half a line
    // under the label, over the hours, and thickened over them for a long
    // translation.
    for (final (name, tgt) in [('a short', 'Exit'), ('a long', long)]) {
      testWidgets('$name translation leaves the line under it', (tester) async {
        final page = img.Image(width: w.toInt(), height: h.toInt());
        img.fill(page, color: img.ColorRgb8(230, 230, 225));
        final label = corners(100, 80, 8);
        final hours = corners(
          100 - math.sin(8 * math.pi / 180) * 30,
          80 + math.cos(8 * math.pi / 180) * 30,
          8,
        );
        strokes(page, label.first, 8, 400, 3, 21, img.ColorRgb8(40, 60, 200));
        strokes(page, hours.first, 8, 400, 2, 22, img.ColorRgb8(20, 20, 20));
        final area = Rect.fromLTWH(0, 0, w, h);
        final before = dark(page, area);
        final out = await draw(
          tester,
          page,
          [
            OcrBox(
              box: bounds(label),
              sourceBoxes: [bounds(label)],
              lineHeight: 24 / h,
              src: 'NO PARKING',
              tgt: tgt,
              ink: 0xFF283CC8,
              quads: [norm(label)],
            ),
          ],
          [bounds(hours)],
        );
        expect(
          dark(out, area) / before,
          greaterThan(0.99),
          reason: 'the hours keep their ink',
        );
        // Its translation drawn, and the label's own strokes covered: none
        // left in its first and last 60 px, beside the centred "Exit".
        final a = 8 * math.pi / 180;
        int blue(double s0, double s1) {
          var n = 0;
          for (var s = s0; s < s1; s += 1) {
            for (var t = 3.0; t < 21; t += 1) {
              final p = out.getPixel(
                (label.first.dx + math.cos(a) * s - math.sin(a) * t).round(),
                (label.first.dy + math.sin(a) * s + math.cos(a) * t).round(),
              );
              if (p.b > 150 && p.r < 120) n++;
            }
          }
          return n;
        }

        expect(blue(0, 400), greaterThan(0), reason: 'its translation');
        if (tgt == 'Exit') {
          expect(blue(0, 60) + blue(340, 400), 0, reason: 'its strokes');
        }
      });
    }

    // A sticker along 12° on a level page; 8 px under its lowest corner a
    // level label 160 × 40 px, its ink to its box's edges, only an
    // obstacle. Taken at the sticker's slant, its box would be a line 6 px
    // thick: as no level line could cross the sticker's own, it is taken
    // level too.
    for (final (name, tgt) in [
      ('a short', 'Sale'),
      ('a long', 'Everything on these shelves is half price until Sunday'),
    ]) {
      testWidgets('on a level page, $name translation leaves a level word '
          'under it', (tester) async {
        final page = img.Image(width: w.toInt(), height: h.toInt());
        img.fill(page, color: img.ColorRgb8(230, 230, 225));
        final sticker = corners(150, 60, 12, length: 200, thickness: 30);
        final lowest = sticker.map((p) => p.dy).reduce(math.max);
        final word = Rect.fromLTWH(290, lowest + 8, 160, 40);
        strokes(
          page,
          sticker.first,
          12,
          200,
          4,
          26,
          img.ColorRgb8(40, 60, 200),
        );
        img.fillRect(
          page,
          x1: word.left.toInt(),
          y1: word.top.toInt() + 1,
          x2: word.right.toInt() - 1,
          y2: word.bottom.toInt() - 2,
          color: img.ColorRgb8(20, 20, 20),
        );
        final before = dark(page, word);
        final out = await draw(
          tester,
          page,
          [
            OcrBox(
              box: bounds(sticker),
              sourceBoxes: [bounds(sticker)],
              lineHeight: 30 / h,
              src: 'SALE',
              tgt: tgt,
              ink: 0xFF283CC8,
              quads: [norm(sticker)],
            ),
          ],
          [
            [word.left / w, word.top / h, word.width / w, word.height / h],
          ],
        );
        expect(dark(out, word), greaterThan(before - 5));
      });
    }

    // A level line across the page above a sign along 3°, its translation
    // too long for the room so its plate fills it, down to the sign's
    // bounds: the sign's plate, padded half a line above it, used to cover
    // that plate's last rows.
    testWidgets('a level plate drawn before keeps its text', (tester) async {
      Future<int> green({required bool withLabel}) async {
        final page = img.Image(width: w.toInt(), height: h.toInt());
        img.fill(page, color: img.ColorRgb8(230, 230, 225));
        final label = corners(60, 125, 3, length: 480, thickness: 30);
        const level = [20 / w, 40 / h, 560 / w, 24 / h];
        final out = await draw(
          tester,
          page,
          [
            const OcrBox(
              box: level,
              sourceBoxes: [level],
              lineHeight: 24 / h,
              src: 'Opening hours',
              tgt: '$long. $long.',
              ink: 0xFF006400,
            ),
            if (withLabel)
              OcrBox(
                box: bounds(label),
                sourceBoxes: [bounds(label)],
                lineHeight: 30 / h,
                src: 'NO PARKING',
                tgt: 'Exit',
                ink: 0xFF283CC8,
                quads: [norm(label)],
              ),
          ],
          [if (!withLabel) bounds(label)],
        );
        var n = 0;
        for (var y = 0; y < h; y++) {
          for (var x = 0; x < w; x++) {
            final p = out.getPixel(x, y);
            if (p.g > 70 && p.r < 40 && p.b < 40) n++;
          }
        }
        return n;
      }

      final alone = await green(withLabel: false);
      expect(alone, greaterThan(1000));
      expect(await green(withLabel: true), greaterThan(alone - 10));
    });

    testWidgets('alone, a long translation still thickens its plate', (
      tester,
    ) async {
      final page = img.Image(width: w.toInt(), height: h.toInt());
      img.fill(page, color: img.ColorRgb8(230, 230, 225));
      final label = corners(100, 120, 8);
      final out = await draw(tester, page, [
        OcrBox(
          box: bounds(label),
          sourceBoxes: [bounds(label)],
          lineHeight: 24 / h,
          src: 'NO PARKING',
          tgt: long,
          ink: 0xFF283CC8,
          quads: [norm(label)],
        ),
      ], const []);
      // Across the label's middle, the plate (white-ish, its colour from a
      // page with no strokes) runs well past its 24 px and half a line each
      // side: its text needs more.
      final a = 8 * math.pi / 180;
      final mid = label.first + Offset(math.cos(a), math.sin(a)) * 200;
      var inked = 0;
      for (var t = -60.0; t < 84; t += 1) {
        final p = out.getPixel(
          (mid.dx - math.sin(a) * t).round(),
          (mid.dy + math.cos(a) * t).round(),
        );
        if (p.b > 150 && p.r < 120) inked++;
      }
      expect(inked, greaterThan(0));
      // Text rows above the label's top and below its bottom.
      bool textAt(double t0, double t1) {
        for (var s = 20.0; s < 380; s += 1) {
          for (var t = t0; t < t1; t += 1) {
            final o = label.first + Offset(math.cos(a), math.sin(a)) * s;
            final p = out.getPixel(
              (o.dx - math.sin(a) * t).round(),
              (o.dy + math.cos(a) * t).round(),
            );
            if (p.b > 150 && p.r < 120) return true;
          }
        }
        return false;
      }

      expect(textAt(-30, -12), isTrue, reason: 'above its pad');
      expect(textAt(36, 54), isTrue, reason: 'below its pad');
    });
  });
}
