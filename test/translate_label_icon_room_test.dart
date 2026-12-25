import 'dart:typed_data';

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/services/ocr/ocr_text_role.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';

/// TR-40: a label's icon inside its OCR box is kept out of the erase mask
/// and its translation goes where the text was (owner, 2026-11-23). A
/// translation that needs more room than the text grew over the icon: the
/// plate covered it and the translation was drawn where it was. The icon
/// is an obstacle of the label's own: growth goes the other way, or the
/// translation wraps or shrinks.
void main() {
  setUpAll(loadRealFonts);

  /// A white 600 × 200 page: a solid 20 px icon at x 100–120, and label
  /// strokes over x 132–232 and each of [extra], y 90–110.
  img.Image page({List<(int, int)> extra = const []}) {
    final p = img.Image(width: 600, height: 200);
    img.fill(p, color: img.ColorRgb8(255, 255, 255));
    img.fillRect(
      p,
      x1: 100,
      y1: 90,
      x2: 119,
      y2: 109,
      color: img.ColorRgb8(20, 20, 20),
    );
    for (final (l, r) in [(132, 232), ...extra]) {
      for (var x = l; x < r; x += 3) {
        img.fillRect(
          p,
          x1: x,
          y1: 91,
          x2: x,
          y2: 108,
          color: img.ColorRgb8(20, 20, 20),
        );
      }
    }
    return p;
  }

  List<double> n(double l, double t, double r, double b) => [
    l / 600,
    t / 200,
    (r - l) / 600,
    (b - t) / 200,
  ];

  /// [p] with one label, [line] its OCR box, translated [tgt]: exported at
  /// native size.
  Future<img.Image> drawn(
    WidgetTester tester,
    img.Image p, {
    required String src,
    required String tgt,
    required List<double> line,
    OcrTextRole role = OcrTextRole.paragraph,
    List<List<double>> more = const [],
  }) async {
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          key: key,
          bytes: img.encodePng(p),
          boxes: [
            OcrBox(
              box: line,
              regionRect: line,
              sourceBoxes: [line],
              lineHeight: 20 / 200,
              src: src,
              tgt: tgt,
              role: role,
              ink: 0xFF141414,
            ),
          ],
          obstacles: [line, ...more],
          displaySize: const Size(600, 200),
        ),
      ),
    );
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    await tester.pumpWidget(const SizedBox());
    return img.decodePng(png!)!;
  }

  /// The share of [area]'s pixels that are no longer dark.
  double lost(img.Image out, Rect area) {
    var light = 0, all = 0;
    for (var y = area.top.toInt(); y < area.bottom; y++) {
      for (var x = area.left.toInt(); x < area.right; x++) {
        all++;
        if (out.getPixel(x, y).r > 100) light++;
      }
    }
    return light / all;
  }

  const icon = Rect.fromLTRB(100, 90, 120, 110);

  testWidgets('a shorter translation keeps the icon', (tester) async {
    final out = await drawn(
      tester,
      page(),
      src: 'Save',
      tgt: '保存',
      line: n(100, 90, 232, 110),
    );
    expect(lost(out, icon), lessThan(0.05));
  });

  testWidgets('a centred button whose translation is longer keeps its '
      'icon', (tester) async {
    final out = await drawn(
      tester,
      page(),
      src: 'Save',
      tgt: 'Dateien jetzt speichern',
      line: n(100, 90, 232, 110),
      role: OcrTextRole.button,
    );
    expect(lost(out, icon), lessThan(0.05));
  });

  testWidgets('a label with its right side taken and a longer translation '
      'keeps its icon', (tester) async {
    final out = await drawn(
      tester,
      page(extra: [(240, 560)]),
      src: 'Save',
      tgt: 'Speicherungsdateien',
      line: n(100, 90, 232, 110),
      more: [n(240, 90, 560, 110)],
    );
    expect(lost(out, icon), lessThan(0.05));
  });

  testWidgets('a dropdown\'s arrow after its label stays under a longer '
      'translation', (tester) async {
    final p = img.Image(width: 600, height: 200);
    img.fill(p, color: img.ColorRgb8(255, 255, 255));
    for (var x = 100; x < 160; x += 3) {
      img.fillRect(
        p,
        x1: x,
        y1: 91,
        x2: x,
        y2: 108,
        color: img.ColorRgb8(20, 20, 20),
      );
    }
    img.fillRect(
      p,
      x1: 172,
      y1: 94,
      x2: 183,
      y2: 105,
      color: img.ColorRgb8(20, 20, 20),
    );
    final out = await drawn(
      tester,
      p,
      src: '语言',
      tgt: 'Language settings',
      line: n(100, 90, 184, 110),
    );
    expect(lost(out, const Rect.fromLTRB(172, 94, 184, 106)), lessThan(0.05));
  });

  testWidgets('the icon boxed as its own OCR line stays too', (tester) async {
    final out = await drawn(
      tester,
      page(),
      src: 'Save',
      tgt: 'Dateien jetzt speichern',
      line: n(130, 90, 232, 110),
      role: OcrTextRole.button,
      more: [n(100, 90, 120, 110)],
    );
    expect(lost(out, icon), lessThan(0.05));
  });
}
