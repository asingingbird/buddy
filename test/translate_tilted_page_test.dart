import 'dart:math' as math;
import 'dart:typed_data';

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

/// Review 2026-11-23: a page photographed off level was drawn unit by unit,
/// each turned on its own plate padded half a line above and below, over
/// the lines around it. Its units are now laid out level in the frame
/// turned by the page's tilt and drawn turned back.
void main() {
  const width = 800.0, height = 600.0;

  /// Normalized corners of a line [length] × [thickness] px from [x], [y]
  /// along [degrees], in a [width] × [height] picture.
  List<double> quad(
    double x,
    double y,
    double degrees, {
    double length = 500,
    double thickness = 20,
  }) {
    final a = degrees * math.pi / 180;
    final ux = math.cos(a), uy = math.sin(a);
    final vx = -uy, vy = ux;
    return [
      for (final (px, py) in [
        (x, y),
        (x + ux * length, y + uy * length),
        (x + ux * length + vx * thickness, y + uy * length + vy * thickness),
        (x + vx * thickness, y + vy * thickness),
      ]) ...[px / width, py / height],
    ];
  }

  /// [q]'s upright bounds, normalized, [pad] px wider on every side (OCR's
  /// rect of a line is its quad's bounds padded so: 5 px on a photographed
  /// page).
  List<double> bounds(List<double> q, {double pad = 0}) {
    final xs = [q[0], q[2], q[4], q[6]], ys = [q[1], q[3], q[5], q[7]];
    final l = xs.reduce(math.min) - pad / width;
    final t = ys.reduce(math.min) - pad / height;
    return [
      l,
      t,
      xs.reduce(math.max) + pad / width - l,
      ys.reduce(math.max) + pad / height - t,
    ];
  }

  OcrBox unit(
    List<List<double>> quads, {
    String tgt = 'A short line',
    double pad = 0,
  }) {
    final sources = [for (final q in quads) bounds(q, pad: pad)];
    final l = sources.map((r) => r[0]).reduce(math.min);
    final t = sources.map((r) => r[1]).reduce(math.min);
    final r = sources.map((r) => r[0] + r[2]).reduce(math.max);
    final b = sources.map((r) => r[1] + r[3]).reduce(math.max);
    return OcrBox(
      box: [l, t, r - l, b - t],
      sourceBoxes: sources,
      lineHeight: 20 / height,
      src: 'source',
      tgt: tgt,
      ink: 0xFF1E1E1E,
      quads: quads,
    );
  }

  group('the tilt of a page', () {
    test('lines that agree on a slant of a degree or more give it; a level '
        'page, a lone line or scattered slants give none', () {
      double? tilt(List<double> degrees) => ocrPageTilt(
        [
          for (final (i, d) in degrees.indexed)
            unit([quad(100, 60.0 + 80 * i, d)]),
        ],
        width,
        height,
      );
      expect(tilt([4, 4, 4])! * 180 / math.pi, closeTo(4, 0.01));
      expect(tilt([-3, -3.5, -3])! * 180 / math.pi, closeTo(-3, 0.01));
      // Two of three within 2° of the median are enough.
      expect(tilt([4, 4, -10])! * 180 / math.pi, closeTo(4, 0.01));
      expect(tilt([4, -6, 12]), isNull);
      expect(tilt([0, 0, 0]), isNull);
      expect(tilt([0.5, 0.5]), isNull);
      expect(tilt([4]), isNull);
      // A vertical column is not a slant of the page.
      expect(tilt([4, 4, 90])! * 180 / math.pi, closeTo(4, 0.01));
      // Level units (no quads) have no say.
      expect(
        ocrPageTilt(
              [
                unit([quad(100, 60, 4)]),
                unit([quad(100, 140, 4)]),
                const OcrBox(box: [0.1, 0.5, 0.5, 0.05], src: 's', tgt: 't'),
              ],
              width,
              height,
            )! *
            180 /
            math.pi,
        closeTo(4, 0.01),
      );
    });

    test('a line no unit holds is turned back to the rectangle its upright '
        'bounds came from, not to the bounds of its bounds', () {
      final q = quad(150, 200, 4, length: 300, thickness: 20);
      final centre = const Offset(width / 2, height / 2);
      final level = uprightOcrLine(
        bounds(q),
        -4 * math.pi / 180,
        centre,
        width,
        height,
      );
      expect(level[2] * width, closeTo(300, 0.5));
      expect(level[3] * height, closeTo(20, 0.5));
      // Centred where the line's middle turns to.
      final a = -4 * math.pi / 180;
      final mx =
          150 +
          150 * math.cos(4 * math.pi / 180) -
          10 * math.sin(4 * math.pi / 180);
      final my =
          200 +
          150 * math.sin(4 * math.pi / 180) +
          10 * math.cos(4 * math.pi / 180);
      final cx =
          centre.dx +
          (mx - centre.dx) * math.cos(a) -
          (my - centre.dy) * math.sin(a);
      final cy =
          centre.dy +
          (mx - centre.dx) * math.sin(a) +
          (my - centre.dy) * math.cos(a);
      expect((level[0] + level[2] / 2) * width, closeTo(cx, 0.5));
      expect((level[1] + level[3] / 2) * height, closeTo(cy, 0.5));
    });
  });

  testWidgets('a page photographed off level: each paragraph is drawn along '
      'the tilt and erases its lines to their ends, and the space between '
      'paragraphs is left as it was', (tester) async {
    // Two paragraphs of two lines along 4°, 500 × 20 px each, the lines 40
    // px apart, the paragraphs 140; dark strokes on a paper colour; a red
    // mark 7 px under the first paragraph.
    const degrees = 4.0;
    final a = degrees * math.pi / 180;
    const paper = (240, 238, 230);
    final page = img.Image(width: width.toInt(), height: height.toInt());
    img.fill(page, color: img.ColorRgb8(paper.$1, paper.$2, paper.$3));
    (int, int) at(Offset origin, double s, double t) => (
      (origin.dx + s * math.cos(a) - t * math.sin(a)).round(),
      (origin.dy + s * math.sin(a) + t * math.cos(a)).round(),
    );
    final origins = [
      for (final top in [120.0, 160.0, 300.0, 340.0])
        Offset(100 - top * math.sin(a) + 120 * math.sin(a), top),
    ];
    for (final o in origins) {
      for (var s = 0.0; s < 500; s += 0.5) {
        for (var t = 4.0; t < 16; t += 0.5) {
          if ((s ~/ 6).isEven) {
            final (x, y) = at(o, s, t);
            page.setPixelRgb(x, y, 30, 30, 30);
          }
        }
      }
    }
    // Ascenders 5 px over each line's quad near its end, as a "d" has.
    for (final o in origins) {
      for (var s = 440.0; s < 444; s += 0.5) {
        for (var t = -5.0; t < 0; t += 0.5) {
          final (x, y) = at(o, s, t);
          page.setPixelRgb(x, y, 30, 30, 30);
        }
      }
    }
    // The mark: s 250–256, t 27–30 from the first paragraph's second line.
    for (var s = 250.0; s < 256; s += 0.5) {
      for (var t = 27.0; t < 30; t += 0.5) {
        final (x, y) = at(origins[1], s, t);
        page.setPixelRgb(x, y, 220, 30, 30);
      }
    }
    final quads = [for (final o in origins) quad(o.dx, o.dy, degrees)];
    // Each line's rect, its quad's bounds padded 5 px, as OCR gives it. A
    // short translation: drawn at its source's size (owner, 2026-11-23), in
    // the test font's em-wide glyphs, it ends well before s 300.
    final boxes = [
      unit([quads[0], quads[1]], pad: 5, tgt: 'Short'),
      unit([quads[2], quads[3]], pad: 5, tgt: 'Short'),
    ];
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          key: key,
          bytes: img.encodePng(page),
          boxes: boxes,
          obstacles: [for (final q in quads) bounds(q, pad: 5)],
          displaySize: const Size(width, height),
        ),
      ),
    );
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    final out = img.decodePng(png!)!;
    List<num> rgb(Offset origin, double s, double t) {
      final (x, y) = at(origin, s, t);
      final p = out.getPixel(x, y);
      return [p.r, p.g, p.b];
    }

    // The mark between the paragraphs: still red (each plate was padded
    // half a line, 10 px, over it).
    expect(rgb(origins[1], 253, 28.5), [220, 30, 30]);
    // Every line's strokes are gone to its far end, past the short
    // translation, and its ascenders with them: the paper's colour.
    for (final o in origins) {
      for (final (s, t) in [(300.0, 10.0), (420.0, 10.0), (490.0, 10.0)]) {
        expect(rgb(o, s, t), [paper.$1, paper.$2, paper.$3], reason: '$s');
      }
      expect(rgb(o, 442, -4), [
        paper.$1,
        paper.$2,
        paper.$3,
      ], reason: 'ascender');
    }
    // The translation starts at each paragraph's first line, along it:
    // its ink near the line's start, at the line's middle.
    for (final o in [origins[0], origins[2]]) {
      final inked = [
        for (var s = 0.0; s < 60; s += 1)
          if (rgb(o, s, 10).every((v) => v < 120)) s,
      ];
      expect(inked, isNotEmpty, reason: '$o');
    }
    await tester.pumpWidget(const SizedBox());
  });
}
