import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/services/ocr/ocr_text_group.dart' show OcrTextRole;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/tilted_page.dart';

/// The owner's REG-315.3 B (2026-11-28): a translation with a capital
/// marked above it (É, Á, Ü) held room for its marks in its own height,
/// which at the matched size is taller than its box, so it never stayed on
/// one line where its source was: "État du compte" wrapped onto two lines
/// and "Área de trabajo" onto three where the same words without the
/// accent widened onto one. Every text is now fitted, widened and sized at
/// 1.05 of its size a line, and the plate of a marked one then grows by its
/// marks' room into the source's erased area or free space; its text is
/// drawn smaller only where neither has room. Drawn in Roboto, as on a
/// phone ([debugOverlayFontFamily]).
void main() {
  setUpAll(loadRealFonts);
  setUp(() => debugOverlayFontFamily = 'Roboto');
  tearDown(() => debugOverlayFontFamily = null);

  Future<img.Image> drawn(
    WidgetTester tester,
    img.Image page,
    List<OcrBox> boxes,
    List<List<double>> obstacles,
    Locale locale,
  ) async {
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          key: key,
          bytes: img.encodePng(page),
          boxes: boxes,
          obstacles: obstacles,
          textLocale: locale,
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

  bool dark(img.Pixel p) => img.getLuminanceRgb(p.r, p.g, p.b) < 110;

  /// The first and last rows of [out] in [area] holding a dark pixel.
  (int, int) inkRows(img.Image out, Rect area) {
    int? top, bottom;
    for (var y = area.top.toInt(); y < area.bottom; y++) {
      for (var x = area.left.toInt(); x < area.right; x++) {
        if (dark(out.getPixel(x, y))) {
          top ??= y;
          bottom = y;
          break;
        }
      }
    }
    return (top!, bottom!);
  }

  void bars(img.Image page, Rect r, (int, int, int) ink, {int step = 6}) {
    for (var x = r.left.toInt(); x < r.right; x++) {
      if ((x - r.left.toInt()) % step >= step - 2) continue;
      for (var y = r.top.toInt(); y < r.bottom; y++) {
        page.setPixelRgb(x, y, ink.$1, ink.$2, ink.$3);
      }
    }
  }

  /// How far an É's accent rises over its capital, against the capital's
  /// height, as Roboto draws "ÉCOLE" against "ECOLE" at 100 px unclipped.
  Future<double> romanRise() async {
    Future<(int, int)> rows(String text) async {
      final p = layoutOverlayText(
        text,
        fontSize: 100,
        width: 600,
        direction: TextDirection.ltr,
        alignment: TextAlign.start,
        color: const Color(0xFF000000),
      );
      final recorder = ui.PictureRecorder();
      p.paint(Canvas(recorder), const Offset(0, 50));
      final picture = recorder.endRecording();
      final image = await picture.toImage(600, 250);
      final bytes = (await image.toByteData())!;
      int? top, bottom;
      for (var y = 0; y < 250; y++) {
        for (var x = 0; x < 600; x++) {
          if (bytes.getUint8((y * 600 + x) * 4 + 3) > 140) {
            top ??= y;
            bottom = y;
            break;
          }
        }
      }
      return (top!, bottom!);
    }

    final (plainTop, bottom) = await rows('ECOLE');
    final (markedTop, _) = await rows('ÉCOLE');
    return (plainTop - markedTop) / (bottom - plainTop);
  }

  group('a translation with a marked capital is laid out as the same words '
      'without the mark, its accent above', () {
    // REG-313's form: 48 × 24 px labels 60 px apart, a filler label at x
    // 40 and the one under test at x 360, with room on both sides.
    const width = 640, height = 160;
    List<double> norm(Rect r) => [
      r.left / width,
      r.top / height,
      r.width / width,
      r.height / height,
    ];
    const filler = Rect.fromLTWH(40, 40, 48, 24);
    const label = Rect.fromLTWH(360, 40, 48, 24);
    img.Image page() {
      final page = img.Image(width: width, height: height);
      img.fill(page, color: img.ColorRgb8(255, 255, 255));
      bars(page, filler, (30, 30, 30));
      bars(page, label, (30, 30, 30));
      return page;
    }

    List<OcrBox> units(String src, String tgt) => [
      for (final (r, t) in [(filler, 'Name'), (label, tgt)])
        OcrBox(
          box: norm(r),
          regionRect: norm(Rect.fromLTWH(r.left - 20, 10, 300, 140)),
          sourceBoxes: [norm(r)],
          lineHeight: r.height / height,
          src: src,
          tgt: t,
          role: OcrTextRole.label,
          ink: 0xFF1E1E1E,
        ),
    ];
    final obstacles = [norm(filler), norm(label)];

    for (final (src, marked, plain, language) in [
      ('状态', 'État du compte', 'Etat du compte', 'fr'),
      ('区域', 'Área de trabajo', 'Area de trabajo', 'es'),
      ('步骤', 'Étape suivante', 'Etape suivante', 'fr'),
    ]) {
      testWidgets('"$marked" as "$plain"', (tester) async {
        final locale = Locale(language);
        final withMark = await drawn(
          tester,
          page(),
          units(src, marked),
          obstacles,
          locale,
        );
        final without = await drawn(
          tester,
          page(),
          units(src, plain),
          obstacles,
          locale,
        );
        // From near the top: at its source's size (the owner's TR-52 A,
        // 2026-11-30) "Area de trabajo" wraps onto three lines, too wide to
        // widen onto one, its first line above y 20.
        const band = Rect.fromLTRB(330, 2, 640, 150);
        final (top, _) = inkRows(without, band);
        // Below the capital's top, pixel for pixel the same: the same size
        // on the same lines.
        for (var y = top + 2; y < band.bottom; y++) {
          for (var x = band.left.toInt(); x < band.right; x++) {
            expect(
              dark(withMark.getPixel(x, y)),
              dark(without.getPixel(x, y)),
              reason: '($x, $y)',
            );
          }
        }
        // And its accent above it.
        final (markedTop, _) = inkRows(withMark, band);
        expect(markedTop, lessThan(top - 1));
      });
    }
  });

  testWidgets("a capital's accent stands whole over a one-line label, its "
      "plate grown into the source's erased area", (tester) async {
    const width = 480, height = 200;
    List<double> norm(Rect r) => [
      r.left / width,
      r.top / height,
      r.width / width,
      r.height / height,
    ];
    const label = Rect.fromLTWH(40, 80, 200, 48);
    img.Image page() {
      final page = img.Image(width: width, height: height);
      img.fill(page, color: img.ColorRgb8(255, 255, 255));
      bars(page, label, (30, 30, 30));
      return page;
    }

    OcrBox unit(String tgt) => OcrBox(
      box: norm(label),
      regionRect: norm(label),
      sourceBoxes: [norm(label)],
      lineHeight: label.height / height,
      src: '学校',
      tgt: tgt,
      role: OcrTextRole.label,
      ink: 0xFF1E1E1E,
    );
    final marked = await drawn(
      tester,
      page(),
      [unit('ÉCOLE')],
      [norm(label)],
      const Locale('fr'),
    );
    final plain = await drawn(
      tester,
      page(),
      [unit('ECOLE')],
      [norm(label)],
      const Locale('fr'),
    );
    const band = Rect.fromLTRB(0, 40, 480, 170);
    final (plainTop, bottom) = inkRows(plain, band);
    final (markedTop, markedBottom) = inkRows(marked, band);
    expect(markedBottom, bottom);
    // The accent rises over its capital as far as Roboto draws it, to a
    // row: cut by the plate's clip, it lost some 3 px.
    final rise = await tester.runAsync(romanRise) as double;
    expect(plainTop - markedTop, closeTo(rise * (bottom - plainTop), 1));
  });

  testWidgets('boxed in by lines touching it above and below, a marked '
      'label keeps its accent whole inside its box', (tester) async {
    const width = 480, height = 240;
    List<double> norm(Rect r) => [
      r.left / width,
      r.top / height,
      r.width / width,
      r.height / height,
    ];
    const above = Rect.fromLTWH(40, 40, 200, 48);
    const label = Rect.fromLTWH(40, 88, 200, 48);
    const below = Rect.fromLTWH(40, 136, 200, 48);
    img.Image page() {
      final page = img.Image(width: width, height: height);
      img.fill(page, color: img.ColorRgb8(255, 255, 255));
      // The lines around it are blue, so only the translation is dark.
      bars(page, above, (40, 40, 200));
      bars(page, label, (30, 30, 30));
      bars(page, below, (40, 40, 200));
      return page;
    }

    OcrBox unit(String tgt) => OcrBox(
      box: norm(label),
      regionRect: norm(label),
      sourceBoxes: [norm(label)],
      lineHeight: label.height / height,
      src: '学校',
      tgt: tgt,
      role: OcrTextRole.label,
      ink: 0xFF1E1E1E,
    );
    final obstacles = [norm(above), norm(label), norm(below)];
    final marked = await drawn(
      tester,
      page(),
      [unit('ÉCOLE')],
      obstacles,
      const Locale('fr'),
    );
    final plain = await drawn(
      tester,
      page(),
      [unit('ECOLE')],
      obstacles,
      const Locale('fr'),
    );
    final band = Rect.fromLTRB(0, label.top, 480, label.bottom);
    final (plainTop, plainBottom) = inkRows(plain, band);
    final (markedTop, markedBottom) = inkRows(marked, band);
    // Its capitals after the É: their top is where the accent's rise ends.
    var left = 480, right = 0;
    for (var y = markedTop; y <= markedBottom; y++) {
      for (var x = 0; x < 480; x++) {
        if (!dark(marked.getPixel(x, y))) continue;
        left = x < left ? x : left;
        right = x > right ? x : right;
      }
    }
    final (capsTop, capsBottom) = inkRows(
      marked,
      Rect.fromLTRB(
        left + (right - left) * 0.3,
        label.top,
        right + 1.0,
        label.bottom,
      ),
    );
    expect(capsBottom, markedBottom);
    // As large as the same word without the accent, to a pixel: its
    // erased area, its box, a little shorter than the font's own height
    // there, holds the accent.
    expect(
      markedBottom - capsTop,
      inInclusiveRange(plainBottom - plainTop - 1, plainBottom - plainTop),
    );
    expect(markedTop, greaterThanOrEqualTo(label.top));
    final rise = await tester.runAsync(romanRise) as double;
    expect(capsTop - markedTop, closeTo(rise * (markedBottom - capsTop), 1));
  });

  testWidgets("a column translated across keeps its capital's accent on its "
      'plate', (tester) async {
    // A column of two large characters whose box holds their strokes: its
    // plate is its box, widened sideways.
    const width = 480, height = 320;
    List<double> norm(Rect r) => [
      r.left / width,
      r.top / height,
      r.width / width,
      r.height / height,
    ];
    const column = Rect.fromLTRB(170, 40, 300, 300);
    final page = img.Image(width: width, height: height);
    img.fill(page, color: img.ColorRgb8(255, 255, 255));
    for (var k = 0; k < 2; k++) {
      bars(page, Rect.fromLTWH(172, 46.0 + k * 128, 126, 120), (
        20,
        20,
        20,
      ), step: 5);
    }
    OcrBox unit(String tgt) => OcrBox(
      box: norm(column),
      regionRect: norm(column),
      sourceBoxes: [norm(column)],
      lineHeight: column.width / height,
      src: '学校',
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
    const fr = Locale('fr');
    final out = await drawn(tester, page, [unit('École')], [norm(column)], fr);
    final plain = await drawn(
      tester,
      page,
      [unit('Ecole')],
      [norm(column)],
      fr,
    );
    // Its translation is drawn, at the top of its plate.
    const band = Rect.fromLTRB(100, 40, 370, 300);
    final (top, bottom) = inkRows(out, band);
    expect(top, lessThan(column.top + 8));
    // Nothing of it above its plate, on the picture.
    for (var y = 0; y < column.top; y++) {
      for (var x = 100; x < 370; x++) {
        expect(dark(out.getPixel(x, y)), isFalse, reason: '($x, $y)');
      }
    }
    // Set down by its accent, at the size the same word without it takes:
    // the plate is the column's height.
    final (plainTop, plainBottom) = inkRows(plain, band);
    expect(bottom - top, greaterThan(plainBottom - plainTop));
    // The letters after the first: "cole" in both.
    int lettersOf(img.Image image, int from, int to) {
      var left = 480, right = 0;
      for (var y = from; y <= to; y++) {
        for (var x = 100; x < 370; x++) {
          if (!dark(image.getPixel(x, y))) continue;
          left = x < left ? x : left;
          right = x > right ? x : right;
        }
      }
      final (t, b) = inkRows(
        image,
        Rect.fromLTRB(
          left + (right - left) * 0.3,
          band.top,
          right + 1.0,
          band.bottom,
        ),
      );
      return b - t;
    }

    expect(
      lettersOf(out, top, bottom),
      closeTo(lettersOf(plain, plainTop, plainBottom), 1),
    );
  });

  testWidgets('a marked paragraph whose plate starts below a label grown '
      "down to it holds its accent without covering the label's text", (
    tester,
  ) async {
    // Three lines of 30 px ink 50 px apart in 16 px boxes, so the paragraph
    // fills at about the ink's size; above it a label boxed in by lines
    // above and beside it, whose long translation grows down to it (the
    // owner's TR-49.1 A keeps the paragraph's plate below the label's).
    const width = 400, height = 300;
    List<double> norm(Rect r) => [
      r.left / width,
      r.top / height,
      r.width / width,
      r.height / height,
    ];
    const label = Rect.fromLTRB(20, 40, 120, 56);
    const above = Rect.fromLTRB(20, 10, 380, 26);
    const beside = Rect.fromLTRB(130, 40, 380, 56);
    final lines = [
      for (var k = 0; k < 3; k++) Rect.fromLTWH(20, 78.0 + k * 50, 360, 16),
    ];
    final para = lines.reduce((a, b) => a.expandToInclude(b));
    img.Image page() {
      final page = img.Image(width: width, height: height);
      img.fill(page, color: img.ColorRgb8(250, 250, 250));
      for (final r in [label, above, beside]) {
        bars(page, r.deflate(3), (20, 20, 160));
      }
      for (final l in lines) {
        bars(page, Rect.fromLTRB(l.left, l.top - 7, l.right, l.bottom + 7), (
          30,
          30,
          30,
        ));
      }
      return page;
    }

    OcrBox labelUnit(String tgt) => OcrBox(
      box: norm(label),
      regionRect: norm(label),
      sourceBoxes: [norm(label)],
      lineHeight: 16 / height,
      src: '标签',
      tgt: tgt,
      role: OcrTextRole.label,
      ink: 0xFF1414A0,
    );
    final paraUnit = OcrBox(
      box: norm(para),
      regionRect: norm(para),
      sourceBoxes: [for (final l in lines) norm(l)],
      lineHeight: 16 / height,
      src: '第一行文字第二行文字第三行文字',
      tgt: 'Élan vital: Hold back the flood.',
      role: OcrTextRole.paragraph,
      ink: 0xFF1E1E1E,
    );
    final obstacles = [
      norm(above),
      norm(label),
      norm(beside),
      for (final l in lines) norm(l),
    ];
    final long = labelUnit(
      'A label whose translation runs on and on, and wraps down to the '
      'paragraph below',
    );
    const fr = Locale('fr');
    final labelAlone = await drawn(tester, page(), [long], obstacles, fr);
    final apart = await drawn(
      tester,
      page(),
      [labelUnit('Hi'), paraUnit],
      obstacles,
      fr,
    );
    final both = await drawn(tester, page(), [long, paraUnit], obstacles, fr);
    bool blue(img.Pixel p) => p.b > 110 && p.b - p.r > 60 && p.b - p.g > 60;
    List<int> rows(img.Image out, bool Function(img.Pixel) ink) => [
      for (var y = 0; y < height; y++)
        [
          for (var x = 0; x < width; x++) ink(out.getPixel(x, y)),
        ].where((v) => v).length,
    ];
    // The label keeps every pixel of its text.
    expect(rows(both, blue), rows(labelAlone, blue));
    // The paragraph's lines stay on the source's: each ends on the row it
    // does under a label that keeps to its box.
    List<int> lineEnds(img.Image out) {
      final inked = rows(out, (p) => p.r < 90 && p.g < 90 && p.b < 90);
      return [
        for (var y = lines.first.top.toInt() - 12; y < height; y++)
          if (inked[y - 1] > 0 && inked[y] == 0) y,
      ];
    }

    final ends = lineEnds(apart);
    expect(ends, hasLength(greaterThanOrEqualTo(2)));
    final bothEnds = lineEnds(both);
    expect(bothEnds, hasLength(ends.length));
    for (final (i, y) in ends.indexed) {
      expect(bothEnds[i], closeTo(y, 1));
    }
  });

  group('on a page photographed off level, a label at its tilt with a '
      'marked capital is laid out as the same words without the mark, its '
      'accent above', () {
    // The owner's REG-315.3 B (2026-11-28), kept as built on tilted photos
    // (REG3153-TILT A, 2026-11-29): the units at a page's tilt are laid
    // out level in the frame turned by it, as plain text too. REG-313's
    // form above, turned.
    const width = 640, height = 160;
    const filler = Rect.fromLTWH(40, 40, 48, 24);
    const label = Rect.fromLTWH(360, 40, 48, 24);
    for (final degrees in [4.0, -4.0]) {
      final page = TiltedPage(width, height, degrees);
      final picture = page.draw(
        (255, 255, 255),
        [(filler, (30, 30, 30), 6), (label, (30, 30, 30), 6)],
      );
      List<OcrBox> units(String src, String tgt) => [
        for (final (r, t) in [(filler, 'Name'), (label, tgt)])
          OcrBox(
            box: TiltedPage.bounds(page.line(r)),
            regionRect: TiltedPage.bounds(
              page.line(Rect.fromLTWH(r.left - 20, 10, 300, 140)),
            ),
            sourceBoxes: [TiltedPage.bounds(page.line(r))],
            lineHeight: r.height / height,
            src: src,
            tgt: t,
            role: OcrTextRole.label,
            ink: 0xFF1E1E1E,
            quads: [page.line(r)],
          ),
      ];
      final obstacles = [
        TiltedPage.bounds(page.line(filler)),
        TiltedPage.bounds(page.line(label)),
      ];

      for (final (src, marked, plain, language) in [
        ('状态', 'État du compte', 'Etat du compte', 'fr'),
        ('区域', 'Área de trabajo', 'Area de trabajo', 'es'),
        ('步骤', 'Étape suivante', 'Etape suivante', 'fr'),
      ]) {
        testWidgets('turned ${degrees.toInt()}°: "$marked" as "$plain"', (
          tester,
        ) async {
          expect(
            ocrPageTilt(units(src, marked), width + 0.0, height + 0.0)! *
                180 /
                math.pi,
            closeTo(degrees, 0.01),
          );
          final locale = Locale(language);
          final withMark = await drawn(
            tester,
            picture,
            units(src, marked),
            obstacles,
            locale,
          );
          final without = await drawn(
            tester,
            picture,
            units(src, plain),
            obstacles,
            locale,
          );
          // Read on the level page: each of its pixels where it lands.
          bool darkAt(img.Image out, int x, int y) =>
              dark(page.at(out, Offset(x + 0.5, y + 0.5)));
          (int, int) rows(img.Image out) {
            int? top, bottom;
            // From near the top, as above (TR-52 A).
            for (var y = 2; y < 150; y++) {
              for (var x = 330; x < width; x++) {
                if (darkAt(out, x, y)) {
                  top ??= y;
                  bottom = y;
                  break;
                }
              }
            }
            return (top!, bottom!);
          }

          final (top, _) = rows(without);
          // Below the capital's top, pixel for pixel the same: the same
          // size on the same lines.
          for (var y = top + 2; y < 150; y++) {
            for (var x = 330; x < width; x++) {
              expect(
                darkAt(withMark, x, y),
                darkAt(without, x, y),
                reason: '($x, $y)',
              );
            }
          }
          // And its accent above it.
          final (markedTop, _) = rows(withMark);
          expect(markedTop, lessThan(top - 1));
        });
      }
    }
  });

  for (final degrees in [4.0, -4.0]) {
    testWidgets('on a page photographed off level (${degrees.toInt()}°), a '
        "capital's accent stands whole over a one-line label at its tilt, "
        'its plate grown for it', (tester) async {
      // The one-line label of "a capital's accent stands whole" above,
      // turned, a second label along the tilt beside it: laid out level in
      // the frame turned by the tilt, its plate grows into its erased area
      // as a level one's does.
      const width = 480, height = 200;
      final page = TiltedPage(width, height, degrees);
      const label = Rect.fromLTWH(40, 80, 200, 48);
      const other = Rect.fromLTWH(320, 120, 120, 30);
      final picture = page.draw(
        (255, 255, 255),
        [(label, (30, 30, 30), 6), (other, (30, 30, 30), 6)],
      );
      List<OcrBox> units(String tgt) => [
        for (final (r, t) in [(label, tgt), (other, 'Name')])
          OcrBox(
            box: TiltedPage.bounds(page.line(r)),
            regionRect: TiltedPage.bounds(page.line(r)),
            sourceBoxes: [TiltedPage.bounds(page.line(r))],
            lineHeight: r.height / height,
            src: '学校',
            tgt: t,
            role: OcrTextRole.label,
            ink: 0xFF1E1E1E,
            quads: [page.line(r)],
          ),
      ];
      final obstacles = [
        for (final r in [label, other]) TiltedPage.bounds(page.line(r)),
      ];
      expect(
        ocrPageTilt(units('ÉCOLE'), width + 0.0, height + 0.0)! * 180 / math.pi,
        closeTo(degrees, 0.01),
      );
      const fr = Locale('fr');
      final marked = await drawn(
        tester,
        picture,
        units('ÉCOLE'),
        obstacles,
        fr,
      );
      final plain = await drawn(tester, picture, units('ECOLE'), obstacles, fr);
      // Rows of the level page, each of its pixels read where it lands.
      (int, int) rows(img.Image out) {
        int? top, bottom;
        for (var y = 30; y < 180; y++) {
          for (var x = 0; x < 300; x++) {
            if (dark(page.at(out, Offset(x + 0.5, y + 0.5)))) {
              top ??= y;
              bottom = y;
              break;
            }
          }
        }
        return (top!, bottom!);
      }

      final (plainTop, bottom) = rows(plain);
      final (markedTop, markedBottom) = rows(marked);
      expect(markedBottom, bottom);
      // The accent rises over its capital as far as Roboto draws it, to a
      // row and a half: cut by the plate's clip, it lost some 3 px.
      final rise = await tester.runAsync(romanRise) as double;
      expect(plainTop - markedTop, closeTo(rise * (bottom - plainTop), 1.5));
    });
  }

  group("a tilted label's plate grows to hold its capital's accent, its "
      'text laid out as the same words without the mark', () {
    // The owner's REG-315.3 B (2026-11-28), kept as built on tilted plates
    // (REG3153-TILT A, 2026-11-29): a label drawn along its own slant
    // (IMG-5 A), as a sticker on the owner's picture 8 is, is fitted as
    // plain text, and its plate then grows across its axis by its marks'
    // room, as far as the lines across leave room. Its text is not clipped:
    // without the growth, the accent stood past the plate on the picture.
    // A sticker along 18° on a blue wall, as large as its plate before it
    // grows, and a translation long enough to fill its plate, so its accent
    // needs room past it.
    const width = 520, height = 400;
    const wall = (40, 60, 160), sticker = (226, 222, 204);
    const length = 200.0, thick = 48.0;
    final a = 18 * math.pi / 180;
    final u = Offset(math.cos(a), math.sin(a)), v = Offset(-u.dy, u.dx);
    const origin = Offset(110, 120);
    Offset at(double s, double t) => origin + u * s + v * t;
    final quad = [
      for (final c in [
        at(0, 0),
        at(length, 0),
        at(length, thick),
        at(0, thick),
      ]) ...[c.dx / width, c.dy / height],
    ];
    final box = TiltedPage.bounds(quad);
    const markedText =
        'État du compte : papier vert, petit format, à garder au sec';
    const plainText =
        'Etat du compte : papier vert, petit format, à garder au sec';
    // On a page photographed off level, two lines along 4°, far from it:
    // it is drawn after them, at a slant of its own.
    const lines = [
      Rect.fromLTRB(330, 300, 490, 320),
      Rect.fromLTRB(330, 332, 490, 352),
    ];

    for (final offLevel in [false, true]) {
      testWidgets(
        offLevel ? 'on a page photographed off level' : 'on a level page',
        (tester) async {
          final page = TiltedPage(width, height, offLevel ? 4 : 0);
          final picture = page.draw(wall, [
            if (offLevel)
              for (final r in lines) (r, (30, 30, 30), 6),
          ]);
          for (var s = -0.45 * thick; s < length + 0.45 * thick; s += 0.4) {
            for (var t = -thick / 2; t < thick * 1.5; t += 0.4) {
              final stroke =
                  s >= 0 &&
                  s < length &&
                  t >= 8 &&
                  t < thick - 8 &&
                  (s ~/ 8).isEven;
              final c = stroke ? (30, 30, 30) : sticker;
              final p = at(s, t);
              picture.setPixelRgb(p.dx.round(), p.dy.round(), c.$1, c.$2, c.$3);
            }
          }
          OcrBox label(String tgt) => OcrBox(
            box: box,
            sourceBoxes: [box],
            lineHeight: thick / height,
            src: '纸张状态',
            tgt: tgt,
            role: OcrTextRole.label,
            ink: 0xFF1E1E1E,
            quads: [quad],
          );
          final others = [
            if (offLevel)
              for (final (i, r) in lines.indexed)
                OcrBox(
                  box: TiltedPage.bounds(page.line(r)),
                  sourceBoxes: [TiltedPage.bounds(page.line(r))],
                  lineHeight: r.height / height,
                  src: i == 0 ? '菜单' : '营业',
                  tgt: i == 0 ? 'Menu' : 'Hours',
                  role: OcrTextRole.label,
                  ink: 0xFF1E1E1E,
                  quads: [page.line(r)],
                ),
          ];
          final obstacles = [box, for (final o in others) ...o.sourceBoxes];
          final tilt = ocrPageTilt(
            [label(markedText), ...others],
            width + 0.0,
            height + 0.0,
          );
          expect(
            tilt == null ? null : tilt * 180 / math.pi,
            offLevel ? closeTo(4, 0.01) : isNull,
          );
          const fr = Locale('fr');
          final marked = await drawn(
            tester,
            picture,
            [label(markedText), ...others],
            obstacles,
            fr,
          );
          final plain = await drawn(
            tester,
            picture,
            [label(plainText), ...others],
            obstacles,
            fr,
          );
          // Each pixel's place in the plate's frame: along its axis, and
          // across it, downward, from its middle.
          final plate = turnedPlate([quad], Size(width + 0.0, height + 0.0))!;
          final cos = math.cos(plate.angle), sin = math.sin(plate.angle);
          (double, double) frame(int x, int y) {
            final d = Offset(x + 0.5, y + 0.5) - plate.centre;
            return (d.dx * cos + d.dy * sin, -d.dx * sin + d.dy * cos);
          }

          bool black(img.Pixel p) => p.r < 90 && p.g < 90 && p.b < 90;
          bool onPlate(img.Pixel p) =>
              (p.r - sticker.$1).abs() < 6 &&
              (p.g - sticker.$2).abs() < 6 &&
              (p.b - sticker.$3).abs() < 6;
          // The top, across the axis, of the text's ink and of the plate.
          (double, double) tops(img.Image out) {
            var ink = double.infinity, plate = double.infinity;
            for (var y = 0; y < height; y++) {
              for (var x = 0; x < width; x++) {
                final (s, t) = frame(x, y);
                if (s.abs() > 140 || t.abs() > 140) continue;
                final p = out.getPixel(x, y);
                if (black(p)) ink = math.min(ink, t);
                if (onPlate(p)) plate = math.min(plate, t);
              }
            }
            return (ink, plate);
          }

          final (plainInk, plainPlate) = tops(plain);
          final (markedInk, markedPlate) = tops(marked);
          // Below the capital's top, pixel for pixel the same ink: the same
          // size on the same lines.
          var differ = 0;
          for (var y = 0; y < height; y++) {
            for (var x = 0; x < width; x++) {
              if (frame(x, y).$2 < plainInk + 2) continue;
              if (black(marked.getPixel(x, y)) != black(plain.getPixel(x, y))) {
                differ++;
              }
            }
          }
          expect(differ, 0);
          // Its accent above it, on its plate, grown for it.
          expect(markedInk, lessThan(plainInk - 1));
          expect(markedPlate, lessThan(plainPlate - 1));
          expect(markedInk, greaterThanOrEqualTo(markedPlate - 0.5));
        },
      );
    }
  });

  group('on a page photographed off level, a column translated across '
      "keeps its capital's accent on its plate", () {
    // The owner's REG-315.3 B (2026-11-28), kept as built for columns run
    // across (REG3153-TILT A, 2026-11-29): the column of "a column
    // translated across keeps its capital's accent" above, on a page turned
    // 4° either way, two lines along the tilt beside it. Its plate is
    // upright, as tall as the column's bounds.
    const width = 480, height = 320;
    const column = Rect.fromLTRB(170, 40, 300, 300);
    const lines = [
      Rect.fromLTRB(340, 60, 460, 84),
      Rect.fromLTRB(340, 100, 460, 124),
    ];
    for (final degrees in [4.0, -4.0]) {
      testWidgets('turned ${degrees.toInt()}°', (tester) async {
        final page = TiltedPage(width, height, degrees);
        final picture = page.draw(
          (255, 255, 255),
          [
            for (var k = 0; k < 2; k++)
              (Rect.fromLTWH(172, 46.0 + k * 128, 126, 120), (20, 20, 20), 5),
            for (final r in lines) (r, (40, 40, 200), 6),
          ],
        );
        final quad = page.column(column);
        final bounds = TiltedPage.bounds(quad);
        OcrBox unit(String tgt) => OcrBox(
          box: bounds,
          regionRect: bounds,
          sourceBoxes: [bounds],
          lineHeight: column.width / height,
          src: '学校',
          tgt: tgt,
          role: OcrTextRole.label,
          ink: 0xFF141414,
          quads: [quad],
        );
        final others = [
          for (final (i, r) in lines.indexed)
            OcrBox(
              box: TiltedPage.bounds(page.line(r)),
              sourceBoxes: [TiltedPage.bounds(page.line(r))],
              lineHeight: r.height / height,
              src: i == 0 ? '菜单' : '营业',
              tgt: i == 0 ? 'Menu' : 'Hours',
              role: OcrTextRole.label,
              ink: 0xFF2828C8,
              quads: [page.line(r)],
            ),
        ];
        final obstacles = [bounds, for (final o in others) ...o.sourceBoxes];
        expect(
          ocrPageTilt([unit('École'), ...others], width + 0.0, height + 0.0)! *
              180 /
              math.pi,
          closeTo(degrees, 0.01),
        );
        const fr = Locale('fr');
        final out = await drawn(
          tester,
          picture,
          [unit('École'), ...others],
          obstacles,
          fr,
        );
        final plain = await drawn(
          tester,
          picture,
          [unit('Ecole'), ...others],
          obstacles,
          fr,
        );
        // Its translation is drawn, at the top of its plate: the top of the
        // column's bounds.
        final top = bounds[1] * height;
        final band = Rect.fromLTRB(
          bounds[0] * width - 60,
          top,
          (bounds[0] + bounds[2]) * width + 10,
          (bounds[1] + bounds[3]) * height,
        );
        final (inkTop, inkBottom) = inkRows(out, band);
        expect(inkTop, lessThan(top + 8));
        // Nothing of it above its plate, on the picture.
        for (var y = 0; y < top.floor(); y++) {
          for (var x = band.left.toInt(); x < band.right; x++) {
            expect(dark(out.getPixel(x, y)), isFalse, reason: '($x, $y)');
          }
        }
        // Set down by its accent, at the size the same word without it
        // takes: the letters after the first as tall in both.
        final (plainTop, plainBottom) = inkRows(plain, band);
        expect(inkBottom - inkTop, greaterThan(plainBottom - plainTop));
        int lettersOf(img.Image image, int from, int to) {
          var left = width, right = 0;
          for (var y = from; y <= to; y++) {
            for (var x = band.left.toInt(); x < band.right; x++) {
              if (!dark(image.getPixel(x, y))) continue;
              left = math.min(left, x);
              right = math.max(right, x);
            }
          }
          final (t, b) = inkRows(
            image,
            Rect.fromLTRB(
              left + (right - left) * 0.3,
              band.top,
              right + 1.0,
              band.bottom,
            ),
          );
          return b - t;
        }

        expect(
          lettersOf(out, inkTop, inkBottom),
          closeTo(lettersOf(plain, plainTop, plainBottom), 1),
        );
      });
    }
  });
}
