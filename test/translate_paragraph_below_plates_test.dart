import 'dart:typed_data';

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/services/ocr/ocr_text_group.dart' show OcrTextRole;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';

/// The owner's TR-49.1 A (2026-11-28): a paragraph that fills its block
/// lays its lines on its source's, and its plate started half a line
/// spacing above its first line, over whatever was placed there before. A
/// heading's translation that grew down toward it lost the bottom of its
/// last line: the tail of the "p" in "past" was cut flat. The paragraph's
/// plate now starts no higher than the bottom of a plate placed above it,
/// plus the gap; its text stays where it was. Drawn in Roboto, as on a
/// phone ([debugOverlayFontFamily]).
void main() {
  setUpAll(loadRealFonts);
  setUp(() => debugOverlayFontFamily = 'Roboto');
  tearDown(() => debugOverlayFontFamily = null);

  const width = 400, height = 300;
  List<double> norm(Rect r) => [
    r.left / width,
    r.top / height,
    r.width / width,
    r.height / height,
  ];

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
          displaySize: Size(width.toDouble(), height.toDouble()),
        ),
      ),
    );
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    await tester.pumpWidget(const SizedBox());
    return img.decodePng(png!)!;
  }

  bool blue(img.Pixel p) => p.b > 110 && p.b - p.r > 60 && p.b - p.g > 60;
  bool dark(img.Pixel p) => p.r < 90 && p.g < 90 && p.b < 90;

  /// [ink]'s pixels in each row of [out].
  List<int> rows(img.Image out, bool Function(img.Pixel) ink) => [
    for (var y = 0; y < out.height; y++)
      [
        for (var x = 0; x < out.width; x++) ink(out.getPixel(x, y)),
      ].where((v) => v).length,
  ];

  void bars(img.Image page, Rect r, (int, int, int) ink) {
    for (var x = r.left.toInt(); x < r.right; x++) {
      if ((x - r.left.toInt()) % 6 >= 4) continue;
      for (var y = r.top.toInt(); y < r.bottom; y++) {
        page.setPixelRgb(x, y, ink.$1, ink.$2, ink.$3);
      }
    }
  }

  // A heading at the top of the picture whose longer translation wraps and
  // grows down to a three-line paragraph below it, set [pitch] apart.
  for (final (lineH, ratio, headingRight, tgt) in [
    (
      24.0,
      2.0,
      120.0,
      'A heading whose translation runs on well past its source',
    ),
    (40.0, 1.8, 200.0, 'A heading that runs past its source'),
  ]) {
    final pitch = lineH * ratio;
    final heading = Rect.fromLTRB(20, 4, headingRight, 4 + lineH);
    final paraTop = heading.bottom + lineH;
    final lines = [
      for (var k = 0; k < 3; k++)
        Rect.fromLTWH(20, paraTop + k * pitch, 360, lineH),
    ];
    final para = lines.reduce((a, b) => a.expandToInclude(b));
    img.Image page() {
      final page = img.Image(width: width, height: height);
      img.fill(page, color: img.ColorRgb8(250, 250, 250));
      bars(page, heading.deflate(3), (20, 20, 160));
      for (final l in lines) {
        bars(page, l.deflate(3), (30, 30, 30));
      }
      return page;
    }

    final headingUnit = OcrBox(
      box: norm(heading),
      regionRect: norm(heading),
      sourceBoxes: [norm(heading)],
      lineHeight: lineH / height,
      src: '标题文字',
      tgt: tgt,
      role: OcrTextRole.label,
      ink: 0xFF1414A0,
      bold: true,
    );
    final paraUnit = OcrBox(
      box: norm(para),
      regionRect: norm(para),
      sourceBoxes: [for (final l in lines) norm(l)],
      lineHeight: lineH / height,
      src: '第一行文字第二行文字第三行文字',
      tgt: 'Three short lines of body text that fill the block.',
      role: OcrTextRole.paragraph,
      ink: 0xFF1E1E1E,
    );
    final obstacles = [norm(heading), for (final l in lines) norm(l)];

    testWidgets('${lineH.toInt()} px lines ${ratio}x apart: a heading that '
        'grew down to a filled paragraph keeps all its ink, and the '
        "paragraph's lines stay where they were", (tester) async {
      final headingAlone = await drawn(tester, page(), [
        headingUnit,
      ], obstacles);
      final paraAlone = await drawn(tester, page(), [paraUnit], obstacles);
      final both = await drawn(tester, page(), [
        headingUnit,
        paraUnit,
      ], obstacles);
      // The heading's translation grew down beside the paragraph's first
      // line's plate: its last row of ink lies below where that plate
      // started, half a spacing above the first line.
      final headingRows = rows(headingAlone, blue);
      final lastBlue = headingRows.lastIndexWhere((n) => n > 0);
      expect(lastBlue, greaterThan(paraTop - (pitch - lineH) / 2));
      expect(rows(both, blue), headingRows);
      // The paragraph is filled, on its source's lines: its rows of ink
      // are those it has drawn alone.
      final paraRows = rows(paraAlone, dark);
      expect(paraRows.where((n) => n > 0), isNotEmpty);
      expect(rows(both, dark), paraRows);
    });
  }

  testWidgets('a label grown down to a paragraph drawn larger than its '
      'boxes keeps all its ink, and so does the paragraph', (tester) async {
    // Three lines of 30 px ink 50 px apart, their OCR boxes only 16 px
    // tall, so the paragraph fills at about the ink's size and its first
    // line's glyphs reach above its box. Above it, a label boxed in by
    // lines above and beside it, whose long translation fills the room
    // down to the paragraph's box.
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
      bars(page, label.deflate(3), (20, 20, 160));
      bars(page, above.deflate(3), (20, 20, 160));
      bars(page, beside.deflate(3), (20, 20, 160));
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
      tgt: 'Tall letters: Hold back the flood.',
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
    final labelAlone = await drawn(tester, page(), [long], obstacles);
    // The same paragraph under a label whose short translation stays in
    // its box: the picture's pads and gaps are the same.
    final apart = await drawn(tester, page(), [
      labelUnit('Hi'),
      paraUnit,
    ], obstacles);
    final both = await drawn(tester, page(), [long, paraUnit], obstacles);
    // The label's text fills its room down toward the paragraph's box,
    // and the paragraph's first line inks above that box.
    final labelRows = rows(labelAlone, blue);
    expect(
      labelRows.sublist(57, 78).lastIndexWhere((n) => n > 0),
      greaterThanOrEqualTo(10),
    );
    final paraRows = rows(apart, dark);
    expect(paraRows.indexWhere((n) => n > 0), lessThan(lines.first.top - 2));
    expect(rows(both, blue), labelRows);
    expect(rows(both, dark), paraRows);
  });

  group("a filled paragraph's plate starts", () {
    const block = Rect.fromLTRB(20, 100, 380, 200);
    double topWith(List<Rect> claimed, {double textTop = 88}) =>
        filledParagraphTop(
          textTop: textTop,
          block: block,
          firstLine: 100,
          claimed: claimed,
          gap: 3,
        );

    test('where its text does, with no plate above it', () {
      expect(topWith(const []), 88);
      // Beside it, below its top, or clear of it above: none counts.
      expect(topWith(const [Rect.fromLTRB(382, 60, 400, 98)]), 88);
      expect(topWith(const [Rect.fromLTRB(300, 104, 400, 160)]), 88);
      expect(topWith(const [Rect.fromLTRB(20, 40, 200, 80)]), 88);
    });

    test('the gap below the lowest plate above it that reaches down to it, '
        'from either side', () {
      expect(topWith(const [Rect.fromLTRB(20, 40, 200, 94)]), 97);
      expect(
        topWith(const [
          Rect.fromLTRB(300, 40, 400, 92),
          Rect.fromLTRB(0, 40, 30, 95),
        ]),
        98,
      );
    });

    test('never below its first source line, nor above its text', () {
      // A plate above reaching into the first line gives up only the room
      // above that line.
      expect(topWith(const [Rect.fromLTRB(20, 40, 200, 110)]), 100);
      // Lines set closer than their height: the text starts below the
      // first line's top, and the plate never grows above it.
      expect(
        topWith(const [Rect.fromLTRB(20, 40, 200, 110)], textTop: 104),
        104,
      );
    });
  });
}
