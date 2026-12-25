import 'dart:typed_data';

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/features/translate/translate_overlay_helpers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

/// Owner, 2026-11-23: in 6.png the OCR boxes of Themes, Editing and
/// Shortcuts start at their row's icon, and the icon was erased with the
/// label. A shape set off at either end of a box is an icon when the text
/// OCR read fits the rest; a label's own first word ("2 Provisioned
/// Devices") is not one.
void main() {
  /// A white page with dark bars every 3 px over each of [blocks]
  /// (left, right, top, bottom).
  img.Image page(List<(int, int, int, int)> blocks) {
    final p = img.Image(width: 600, height: 300);
    img.fill(p, color: img.ColorRgb8(255, 255, 255));
    for (final (left, right, top, bottom) in blocks) {
      for (var x = left; x < right; x += 3) {
        img.fillRect(
          p,
          x1: x,
          y1: top,
          x2: x + 1,
          y2: bottom - 1,
          color: img.ColorRgb8(20, 20, 20),
        );
      }
    }
    return p;
  }

  test('a shape set off at either end is offered as an icon, with its '
      'width', () {
    final p = page([
      (60, 80, 98, 124),
      (100, 300, 101, 121),
      (318, 330, 101, 121),
    ]);
    final bytes = Uint8List.fromList(p.getBytes(order: img.ChannelOrder.rgba));
    final edges = ocrLineIconEdges(
      const Rect.fromLTRB(60, 100, 330, 122),
      const Color(0xFFFFFFFF),
      p.width,
      p.height,
      bytes.length,
      (i) => bytes[i],
    );
    expect(edges.start, 100);
    expect(edges.lead, 20);
    expect(edges.end, 300);
    expect(edges.trail, 11);
  });

  /// [p] with one label over x 60–340, its box 22 px tall at y 100, read as
  /// [source]: the exported translation.
  Future<img.Image> drawn(
    WidgetTester tester,
    img.Image p, {
    required String source,
  }) async {
    final rect = [60 / 600, 100 / 300, 280 / 600, 22 / 300];
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          key: key,
          bytes: img.encodePng(p),
          boxes: [
            OcrBox(
              box: rect,
              sourceBoxes: [rect],
              lineHeight: 22 / 300,
              src: source,
              tgt: 'ab',
              ink: 0xFF141414,
            ),
          ],
          obstacles: [rect],
          displaySize: const Size(600, 300),
        ),
      ),
    );
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    await tester.pumpWidget(const SizedBox());
    return img.decodePng(png!)!;
  }

  bool dark(img.Image out, int x, int y) => out.getPixel(x, y).r < 100;

  testWidgets('an icon before a label stays, and the translation starts '
      'where the label did', (tester) async {
    // A 20 px icon, 20 px before the label's 200 px of text.
    final out = await drawn(
      tester,
      page([(60, 80, 98, 124), (100, 300, 101, 121)]),
      source: 'General',
    );
    expect(dark(out, 63, 110), isTrue, reason: 'the icon');
    // Nothing of the translation over the icon or the gap after it.
    for (var x = 81; x < 99; x++) {
      expect(dark(out, x, 111), isFalse, reason: 'x $x');
    }
  });

  testWidgets('a label\'s own first word, set a little apart, goes with the '
      'label', (tester) async {
    // "2", about as wide as the text's own first word at its size, 12 px
    // before the rest.
    final out = await drawn(
      tester,
      page([(60, 84, 101, 121), (96, 300, 101, 121)]),
      source: '2 ab',
    );
    // Erased with the rest, the translation drawn from the box's left over
    // it: the gaps between the "2"'s strokes are the translation's ink (a
    // "2" kept as an icon would show them white).
    for (final x in [62, 65, 68, 71]) {
      expect(dark(out, x, 111), isTrue, reason: 'x $x');
    }
  });
}
