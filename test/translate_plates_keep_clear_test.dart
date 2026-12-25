import 'dart:math' as math;
import 'dart:typed_data';

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/services/ocr/ocr_text_group.dart' show OcrTextRole;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/tilted_page.dart';

/// The owner's TR-45 A (2026-11-27): a plate keeps clear of the plates
/// drawn before it. A vertical column translated into English runs across
/// on a plate widened into 0.42 of the gap beside it (IMG-6 A); drawn last,
/// it kept clear only of the picture's lines, so it covered the end of a
/// level label's translation that had grown toward it ("Ramen bo"). On a
/// page photographed off level, the level units drawn after the tilted ones
/// were laid out without the tilted plates, and covered their text the same
/// way. Drawn in Roboto, as on a phone ([debugOverlayFontFamily]).
void main() {
  setUpAll(loadRealFonts);
  setUp(() => debugOverlayFontFamily = 'Roboto');
  tearDown(() => debugOverlayFontFamily = null);

  Future<img.Image> drawn(
    WidgetTester tester,
    img.Image page,
    List<OcrBox> boxes,
    List<List<double>> obstacles,
  ) async {
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          key: key,
          bytes: img.encodePng(page),
          boxes: boxes,
          obstacles: obstacles,
          textLocale: const Locale('en'),
          displaySize: Size(page.width.toDouble(), page.height.toDouble()),
        ),
      ),
    );
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    await tester.pumpWidget(const SizedBox());
    return img.decodePng(png!)!;
  }

  /// Pixels of [out] in [area] (all of it by default) that [ink] picks.
  int count(img.Image out, bool Function(img.Pixel) ink, [Rect? area]) {
    final r = area ?? Rect.fromLTWH(0, 0, out.width + 0.0, out.height + 0.0);
    var n = 0;
    for (var y = r.top.toInt(); y < r.bottom; y++) {
      for (var x = r.left.toInt(); x < r.right; x++) {
        if (ink(out.getPixel(x, y))) n++;
      }
    }
    return n;
  }

  test('a tilted plate is kept clear of by slices that follow its slant, '
      "not by its bounds' empty corners; a level one by its bounds", () {
    const level = [
      Offset(10, 20),
      Offset(110, 20),
      Offset(110, 50),
      Offset(10, 50),
    ];
    expect(overlayPlateCover(level), [const Rect.fromLTRB(10, 20, 110, 50)]);
    // 300 × 24 px along 10°.
    final a = 10 * math.pi / 180;
    final u = Offset(math.cos(a), math.sin(a)), v = Offset(-u.dy, u.dx);
    const o = Offset(50, 40);
    final tilted = [o, o + u * 300, o + u * 300 + v * 24, o + v * 24];
    final cover = overlayPlateCover(tilted);
    var bounds = cover.first;
    var area = 0.0;
    for (final r in cover) {
      bounds = bounds.expandToInclude(r);
      area += r.width * r.height;
    }
    // Every corner, and the middle of every edge, is covered.
    for (var i = 0; i < 4; i++) {
      for (final p in [tilted[i], (tilted[i] + tilted[(i + 1) % 4]) / 2]) {
        expect(
          cover.any((r) => r.inflate(0.01).contains(p)),
          isTrue,
          reason: '$p',
        );
      }
    }
    // The plate's own area is 7200 px², its bounds' about 21,500.
    expect(area, lessThan(7200 * 1.6));
    expect(area, lessThan(bounds.width * bounds.height / 2));
  });

  bool blue(img.Pixel p) => p.b > 110 && p.b - p.r > 60 && p.b - p.g > 60;
  bool black(img.Pixel p) => p.r < 90 && p.g < 90 && p.b < 90;

  void bars(img.Image page, Rect r, (int, int, int) ink, {int step = 6}) {
    for (var x = r.left.toInt(); x < r.right; x++) {
      if ((x - r.left.toInt()) % step >= step - 2) continue;
      for (var y = r.top.toInt(); y < r.bottom; y++) {
        page.setPixelRgb(x, y, ink.$1, ink.$2, ink.$3);
      }
    }
  }

  group("a column's plate keeps clear of a level label's beside it", () {
    const width = 420, height = 300;
    List<double> norm(Rect r) => [
      r.left / width,
      r.top / height,
      r.width / width,
      r.height / height,
    ];
    // A 34 px column of six characters, read top to bottom, and 50 px to
    // its left a two-character label in a list, items 4 px above and below
    // it, so its longer translation grows toward the column.
    const column = Rect.fromLTRB(300, 40, 334, 260);
    const label = Rect.fromLTRB(200, 110, 250, 134);
    const next = Rect.fromLTRB(200, 138, 250, 162);
    const prev = Rect.fromLTRB(200, 82, 250, 106);
    img.Image page() {
      final page = img.Image(width: width, height: height);
      img.fill(page, color: img.ColorRgb8(245, 244, 238));
      for (var k = 0; k < 6; k++) {
        bars(page, Rect.fromLTWH(301, 44.0 + k * 36, 32, 32), (
          20,
          20,
          20,
        ), step: 5);
      }
      bars(page, label, (20, 20, 160));
      bars(page, next, (20, 20, 20));
      bars(page, prev, (20, 20, 20));
      return page;
    }

    OcrBox columnUnit(String tgt) => OcrBox(
      box: norm(column),
      regionRect: norm(column),
      sourceBoxes: [norm(column)],
      lineHeight: column.width / height,
      src: '营业时间十一点',
      tgt: tgt,
      role: OcrTextRole.label,
      ink: 0xFF141414,
      quads: [
        [
          column.right / width, column.top / height, //
          column.right / width, column.bottom / height,
          column.left / width, column.bottom / height,
          column.left / width, column.top / height,
        ],
      ],
    );
    OcrBox labelUnit(String tgt) => OcrBox(
      box: norm(label),
      regionRect: norm(label),
      sourceBoxes: [norm(label)],
      lineHeight: label.height / height,
      src: '拉面',
      tgt: tgt,
      role: OcrTextRole.label,
      ink: 0xFF1414A0,
    );
    final obstacles = [norm(column), norm(label), norm(next), norm(prev)];

    for (final tgt in ['Ramen bowl', 'Ramen with pork']) {
      testWidgets('"$tgt" keeps all its ink, and the column its text', (
        tester,
      ) async {
        // The control: the column into Chinese stands upright on a plate of
        // its own width, reaching nowhere near the label.
        final upright = await drawn(tester, page(), [
          labelUnit(tgt),
          columnUnit('十一点开门'),
        ], obstacles);
        final across = await drawn(tester, page(), [
          labelUnit(tgt),
          columnUnit('Open from eleven'),
        ], obstacles);
        expect(count(across, blue), count(upright, blue));
        // The column's translation is drawn across, on its plate.
        expect(
          count(across, black, const Rect.fromLTRB(258, 40, 380, 260)),
          greaterThan(100),
        );
      });
    }
  });

  group('a column boxed narrower than its strokes keeps clear of a level '
      "label's translation beside it", () {
    // The owner's TR-48 C (2026-11-28): a detector boxes vertical text
    // narrower than its glyphs, so a label's translation grew up to the
    // column's box, inside its strokes, and the column's plate, grown over
    // all of them, covered its last letters ("Ramen bo" across, "Ramen
    // bow" upright). The column is now grown to its strokes before the
    // level text is laid out, and the label's plate stops short of them.
    const width = 420, height = 300;
    List<double> norm(Rect r) => [
      r.left / width,
      r.top / height,
      r.width / width,
      r.height / height,
    ];
    // Six characters of 38 px ink; the label as tall as the column's box
    // is wide, so both take one size whether the column is translated or
    // not.
    const ink = Rect.fromLTRB(298, 44, 336, 256);
    for (final (boxWidth, pushed) in [
      (22.0, false),
      (26.0, false),
      (22.0, true),
    ]) {
      final column = Rect.fromLTRB(
        ink.center.dx - boxWidth / 2,
        40,
        ink.center.dx + boxWidth / 2,
        260,
      );
      final label = Rect.fromLTRB(210, 110, 260, 110 + boxWidth);
      final next = Rect.fromLTRB(210, label.bottom + 4, 260, label.bottom + 28);
      final prev = Rect.fromLTRB(210, label.top - 28, 260, label.top - 4);
      // Pushed: a line just left of the label, so its translation can only
      // grow toward the column, as far as it may.
      final left = Rect.fromLTRB(120, label.top, 206, label.bottom);
      img.Image page() {
        final page = img.Image(width: width, height: height);
        img.fill(page, color: img.ColorRgb8(245, 244, 238));
        for (var k = 0; k < 6; k++) {
          bars(page, Rect.fromLTWH(ink.left, ink.top + k * 36, ink.width, 32), (
            20,
            20,
            20,
          ), step: 5);
        }
        bars(page, label, (20, 20, 160));
        bars(page, next, (20, 20, 20));
        bars(page, prev, (20, 20, 20));
        if (pushed) bars(page, left, (20, 20, 20));
        return page;
      }

      OcrBox columnUnit(String tgt) => OcrBox(
        box: norm(column),
        regionRect: norm(column),
        sourceBoxes: [norm(column)],
        lineHeight: column.width / height,
        src: '营业时间十一点',
        tgt: tgt,
        role: OcrTextRole.label,
        ink: 0xFF141414,
        quads: [
          [
            column.right / width, column.top / height, //
            column.right / width, column.bottom / height,
            column.left / width, column.bottom / height,
            column.left / width, column.top / height,
          ],
        ],
      );
      OcrBox labelUnit(String tgt) => OcrBox(
        box: norm(label),
        regionRect: norm(label),
        sourceBoxes: [norm(label)],
        lineHeight: label.height / height,
        src: '拉面',
        tgt: tgt,
        role: OcrTextRole.label,
        ink: 0xFF1414A0,
      );
      final obstacles = [
        norm(column),
        norm(label),
        norm(next),
        norm(prev),
        if (pushed) norm(left),
      ];

      for (final tgt in [
        'Ramen bowl',
        'Ramen with pork',
        if (pushed) 'Ramen with roast pork',
      ]) {
        testWidgets('${boxWidth.toInt()} px box round 38 px strokes'
            '${pushed ? ', the label pushed toward it' : ''}: "$tgt" '
            'keeps all its ink, upright and across', (tester) async {
          final upright = await drawn(tester, page(), [
            labelUnit(tgt),
            columnUnit('十一点开门'),
          ], obstacles);
          final across = await drawn(tester, page(), [
            labelUnit(tgt),
            columnUnit('Open from eleven'),
          ], obstacles);
          // The label is laid out alike either way, short of the column's
          // strokes, and neither plate takes a pixel of it.
          final blueUpright = count(upright, blue);
          expect(blueUpright, greaterThan(150));
          expect(count(across, blue), blueUpright);
          final right = Rect.fromLTRB(ink.left, 0, width + 0.0, height + 0.0);
          expect(count(upright, blue, right), 0);
          expect(count(across, blue, right), 0);
          // The column's translation is drawn.
          expect(
            count(across, black, const Rect.fromLTRB(258, 40, 400, 260)),
            greaterThan(100),
          );
          expect(count(upright, black, ink), greaterThan(100));
          // Upright, its plate covers all its strokes, its outermost one on
          // the label's side too, which it was not grown to: nothing darker
          // than the page there but the label's translation.
          bool stroke(img.Pixel p) => p.r < 200 && p.b < 200;
          expect(
            count(
              upright,
              stroke,
              Rect.fromLTRB(ink.left, ink.top, ink.left + 3, ink.bottom),
            ),
            0,
          );
        });
      }
    }
  });

  group('on a page photographed off level, a label at its tilt keeps clear '
      "of a column grown to its strokes, and the column's plate upright is "
      'drawn round its text', () {
    // The owner's TR-48 C (2026-11-28), kept as built (TR48-READINGS A,
    // 2026-11-29): the units at a page's tilt are laid out level in the
    // frame turned by it, and keep clear there of the columns grown to
    // their strokes, turned into it too; upright, the column's plate,
    // padded round all its strokes, is drawn round the text of the tilted
    // plates drawn before it. The scene of the tests above turned: a 22 px
    // box round 38 px strokes, and the label beside the column's first
    // character, where on a page turned clockwise the column's pad comes
    // nearest it.
    const width = 420, height = 300;
    const ink = Rect.fromLTRB(298, 44, 336, 256);
    const column = Rect.fromLTRB(306, 40, 328, 260);
    const label = Rect.fromLTRB(210, 44, 260, 66);
    const next = Rect.fromLTRB(210, 70, 260, 94);
    const prev = Rect.fromLTRB(210, 16, 260, 40);
    // Pushed: a line just left of the label.
    const left = Rect.fromLTRB(120, 44, 206, 66);
    // Two more lines at the page's tilt, far from both.
    const others = [
      Rect.fromLTRB(20, 214, 170, 234),
      Rect.fromLTRB(20, 250, 170, 270),
    ];
    for (final (degrees, pushed, tgts) in [
      (3.0, true, ['Ramen bowl']),
      (6.0, false, ['Ramen bowl', 'Ramen with pork']),
      (6.0, true, ['Ramen with roast pork']),
    ]) {
      final page = TiltedPage(width, height, degrees);
      img.Image picture() => page.draw(
        (245, 244, 238),
        [
          for (var k = 0; k < 6; k++)
            (
              Rect.fromLTWH(ink.left, ink.top + k * 36, ink.width, 32),
              (20, 20, 20),
              5,
            ),
          (label, (20, 20, 160), 6),
          (next, (20, 20, 20), 6),
          (prev, (20, 20, 20), 6),
          if (pushed) (left, (20, 20, 20), 6),
          for (final r in others) (r, (20, 20, 20), 6),
        ],
      );
      OcrBox columnUnit(String tgt) {
        final quad = page.column(column);
        return OcrBox(
          box: TiltedPage.bounds(quad),
          regionRect: TiltedPage.bounds(quad),
          sourceBoxes: [TiltedPage.bounds(quad)],
          lineHeight: column.width / height,
          src: '营业时间十一点',
          tgt: tgt,
          role: OcrTextRole.label,
          ink: 0xFF141414,
          quads: [quad],
        );
      }

      OcrBox lineUnit(Rect r, String src, String tgt, int ink) {
        final quad = page.line(r);
        return OcrBox(
          box: TiltedPage.bounds(quad),
          regionRect: TiltedPage.bounds(quad),
          sourceBoxes: [TiltedPage.bounds(quad)],
          lineHeight: r.height / height,
          src: src,
          tgt: tgt,
          role: OcrTextRole.label,
          ink: ink,
          quads: [quad],
        );
      }

      final lines = [
        lineUnit(others[0], '菜单', 'Menu', 0xFF141414),
        lineUnit(others[1], '营业', 'Hours', 0xFF141414),
      ];
      final obstacles = [
        TiltedPage.bounds(page.column(column)),
        for (final r in [label, next, prev, ...others, if (pushed) left])
          TiltedPage.bounds(page.line(r)),
      ];

      for (final tgt in tgts) {
        testWidgets('turned ${degrees.toInt()}°'
            '${pushed ? ', the label pushed toward it' : ''}: "$tgt" '
            'keeps all its ink, upright and across', (tester) async {
          final labelUnit = lineUnit(label, '拉面', tgt, 0xFF1414A0);
          // The page reads as photographed off level.
          expect(
            ocrPageTilt(
                  [labelUnit, columnUnit('十一点开门'), ...lines],
                  width + 0.0,
                  height + 0.0,
                )! *
                180 /
                math.pi,
            closeTo(degrees, 0.01),
          );
          final upright = await drawn(tester, picture(), [
            labelUnit,
            columnUnit('十一点开门'),
            ...lines,
          ], obstacles);
          final across = await drawn(tester, picture(), [
            labelUnit,
            columnUnit('Open from eleven'),
            ...lines,
          ], obstacles);
          // The label is laid out alike either way, short of the column's
          // strokes on the page, and neither plate takes a pixel of it.
          final blueUpright = page.count(upright, blue);
          expect(blueUpright, greaterThan(100));
          expect(page.count(across, blue), blueUpright);
          // Right of the strokes' left edge on the page, wherever in the
          // picture that lands.
          final right = Rect.fromLTRB(ink.left, -300, 840, 600);
          expect(page.count(upright, blue, right), 0);
          expect(page.count(across, blue, right), 0);
          // The column's translation is drawn.
          expect(page.count(upright, black, ink), greaterThan(100));
          expect(
            page.count(across, black, const Rect.fromLTRB(258, 40, 400, 260)),
            greaterThan(100),
          );
        });
      }
    }
  });

  testWidgets('on a page photographed off level, a level label drawn after '
      'the tilted lines keeps clear of their plates', (tester) async {
    const width = 640.0, height = 480.0;
    final a = 8 * math.pi / 180;
    final ux = math.cos(a), uy = math.sin(a);
    List<double> norm(Rect r) => [
      r.left / width,
      r.top / height,
      r.width / width,
      r.height / height,
    ];
    // Three lines 420 × 20 px along 8°, 40 px apart.
    final origins = [
      for (final top in [60.0, 100.0, 140.0]) Offset(40, top),
    ];
    final quads = [
      for (final o in origins)
        [
          for (final (s, t) in [(0.0, 0.0), (420.0, 0.0), (420.0, 20.0)]) ...[
            (o.dx + s * ux - t * uy) / width,
            (o.dy + s * uy + t * ux) / height,
          ],
          (o.dx - 20 * uy) / width,
          (o.dy + 20 * ux) / height,
        ],
    ];
    List<double> bounds(List<double> q) {
      final xs = [q[0], q[2], q[4], q[6]], ys = [q[1], q[3], q[5], q[7]];
      final l = xs.reduce(math.min) - 4 / width;
      final t = ys.reduce(math.min) - 4 / height;
      return [
        l,
        t,
        xs.reduce(math.max) + 4 / width - l,
        ys.reduce(math.max) + 4 / height - t,
      ];
    }

    final page = img.Image(width: width.toInt(), height: height.toInt());
    img.fill(page, color: img.ColorRgb8(245, 244, 238));
    for (final o in origins) {
      for (var s = 0.0; s < 420; s += 0.5) {
        for (var t = 4.0; t < 16; t += 0.5) {
          if ((s ~/ 6).isEven) {
            page.setPixelRgb(
              (o.dx + s * ux - t * uy).round(),
              (o.dy + s * uy + t * ux).round(),
              30,
              30,
              30,
            );
          }
        }
      }
    }
    // A level label under the last line's end, boxed in left, right and
    // below by items of its list, so its longer translation grows up toward
    // that line, whose own long translation grew down.
    final last = bounds(quads[2]);
    final label = Rect.fromLTWH(380, (last[1] + last[3]) * height + 50, 70, 20);
    final around = [
      Rect.fromLTWH(label.right + 2, label.top, 120, 20),
      Rect.fromLTWH(label.left - 122, label.top, 120, 20),
      Rect.fromLTWH(label.left, label.bottom + 6, 70, 20),
    ];
    bars(page, label, (20, 20, 160));
    for (final r in around) {
      bars(page, r, (30, 30, 30));
    }
    OcrBox line(int i, String tgt) => OcrBox(
      box: bounds(quads[i]),
      regionRect: [0.02, 0.02, 0.96, 0.96],
      sourceBoxes: [bounds(quads[i])],
      lineHeight: 20 / height,
      src: 'source line $i',
      tgt: tgt,
      ink: 0xFF1E1E1E,
      quads: [quads[i]],
    );
    final lines = [
      line(0, 'The first line of the page'),
      line(1, 'The second line of the page'),
      line(
        2,
        'The third line of the page grows far longer in translation, so '
        'long that it wraps under itself several times over, and then '
        'again, and once more, until it fills a block of lines right down '
        'to the label',
      ),
    ];
    final labelUnit = OcrBox(
      box: norm(label),
      regionRect: norm(label),
      sourceBoxes: [norm(label)],
      lineHeight: 20 / height,
      src: 'Label',
      tgt: 'Much longer label text',
      role: OcrTextRole.label,
      ink: 0xFF1414A0,
    );
    final obstacles = [
      for (final q in quads) bounds(q),
      norm(label),
      for (final r in around) norm(r),
    ];
    final alone = await drawn(tester, page, lines, obstacles);
    final both = await drawn(tester, page, [...lines, labelUnit], obstacles);
    // The tilted lines' translations (and the items around the label, the
    // same in both) keep every dark pixel with the label translated.
    expect(count(both, black), count(alone, black));
    expect(count(both, blue), greaterThan(100));
  });
}
