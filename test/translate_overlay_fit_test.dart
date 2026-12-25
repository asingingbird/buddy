import 'dart:typed_data';

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';

/// IMG-7 A (owner, 2026-11-21): a translation that cannot fit at its matched
/// size keeps whole words, goes no smaller than three quarters of that size,
/// and goes below that floor only as far as it must.
void main() {
  setUpAll(loadRealFonts);

  const ltr = TextDirection.ltr;
  double fit(String text, Size space, {double base = 20}) =>
      fittedOverlayFontSize(
        text,
        base: base,
        space: space,
        direction: ltr,
        alignment: TextAlign.start,
      );
  double word(String text) => overlayLongestWordPerEm(text, direction: ltr);
  double height(String text, double size, double width) => measureOverlayText(
    text,
    fontSize: size,
    maxWidth: width,
    direction: ltr,
    alignment: TextAlign.start,
    color: Colors.black,
  ).height;

  test('text that fits at the matched size keeps it', () {
    expect(fit('Clear cache', const Size(400, 40)), 20);
  });

  test('longer text shrinks no lower than the floor, wrapping at spaces', () {
    const text = 'Zwischenspeicher leeren und alle Daten neu laden';
    // The test font draws every glyph an em wide: 16 em for the longest
    // word, three lines at 16 px.
    const space = Size(260, 75);
    final size = fit(text, space);
    expect(size, lessThan(20));
    expect(size, greaterThanOrEqualTo(15));
    // Every word fits a line, so none is broken.
    expect(word(text) * size, lessThanOrEqualTo(space.width));
    expect(height(text, size, space.width), lessThanOrEqualTo(space.height));
  });

  test('a single word too long for its line shrinks below the floor only '
      'as far as it must', () {
    const text = 'Vermögensverwaltung';
    const space = Size(120, 60);
    final size = fit(text, space);
    expect(size, lessThan(15));
    expect(word(text) * size, lessThanOrEqualTo(space.width));
    // A size 2% larger would break the word.
    expect(word(text) * size * 1.02, greaterThan(space.width));
  });

  test('a plate boxed in on every side goes below the floor as far as the '
      'text needs, whole', () {
    const text =
        'Rash, redness, itching, swelling, blisters and a burning '
        'feeling on the skin';
    const space = Size(160, 30);
    final size = fit(text, space);
    expect(size, lessThan(15));
    expect(height(text, size, space.width), lessThanOrEqualTo(space.height));
    expect(word(text) * size, lessThanOrEqualTo(space.width));
  });

  test('a line may break after a hyphen, dash or slash, and between Han or '
      'kana characters', () {
    expect(word('anti-inflammatory'), closeTo(word('inflammatory'), 0.01));
    expect(word('2025/大陆/纪录'), closeTo(word('2025/'), 0.01));
    expect(word('清除缓存'), closeTo(word('清'), 0.05));
    expect(word('清除缓存'), lessThan(word('Cache')));
  });

  test('the size found is the largest that fits, to the search\'s step', () {
    const text = 'Ein etwas längerer Satz für den Test';
    const space = Size(200, 52);
    final size = fit(text, space);
    if (size < 20) {
      final bigger = size * 1.02;
      final fitsBigger =
          word(text) * bigger <= space.width &&
          height(text, bigger, space.width) <= space.height;
      expect(fitsBigger, isFalse);
    }
  });

  testWidgets('a long word in a narrow box widens its plate rather than '
      'breaking into a column of letters', (tester) async {
    final source = img.Image(width: 400, height: 200);
    img.fill(source, color: img.ColorRgb8(255, 255, 255));
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          key: key,
          bytes: img.encodePng(source),
          boxes: const [
            OcrBox(
              box: [0.45, 0.45, 0.1, 0.1],
              sourceBoxes: [
                [0.45, 0.45, 0.1, 0.1],
              ],
              lineHeight: 0.1,
              src: '理财',
              tgt: 'Vermögensverwaltung',
              ink: 0xFF101010,
            ),
          ],
          obstacles: const [
            [0.45, 0.45, 0.1, 0.1],
          ],
          displaySize: const Size(400, 200),
        ),
      ),
    );
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    final out = img.decodePng(png!)!;
    var top = out.height, bottom = -1;
    for (var y = 0; y < out.height; y++) {
      for (var x = 0; x < out.width; x++) {
        final p = out.getPixel(x, y);
        if (p.r < 60 && p.g < 60 && p.b < 60) {
          top = y < top ? y : top;
          bottom = y > bottom ? y : bottom;
        }
      }
    }
    // One line of 17 px text (20 px source line), not ten.
    expect(bottom, greaterThan(top));
    expect(bottom - top + 1, lessThanOrEqualTo(26));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a plate spreads over the picture only as far as its text '
      'needs: two lines beside its cell, not one across the page', (
    tester,
  ) async {
    final source = img.Image(width: 400, height: 200);
    img.fill(source, color: img.ColorRgb8(255, 255, 255));
    final key = GlobalKey<TranslateImageOverlayState>();
    await tester.pumpWidget(
      MaterialApp(
        home: TranslateImageOverlay(
          key: key,
          bytes: img.encodePng(source),
          boxes: const [
            OcrBox(
              box: [0.6, 0.4, 0.1, 0.2],
              sourceBoxes: [
                [0.6, 0.4, 0.1, 0.1],
                [0.6, 0.5, 0.1, 0.1],
              ],
              lineHeight: 0.08,
              src: 'ショック',
              tgt: 'Shock (Anaphylaxis)',
              ink: 0xFF101010,
            ),
          ],
          // Text above, below and to the right; the picture to the left.
          obstacles: const [
            [0.6, 0.4, 0.1, 0.1],
            [0.6, 0.5, 0.1, 0.1],
            [0.0, 0.25, 1.0, 0.13],
            [0.0, 0.62, 1.0, 0.13],
            [0.72, 0.4, 0.25, 0.2],
          ],
          displaySize: const Size(400, 200),
        ),
      ),
    );
    final png = await tester.runAsync<Uint8List?>(
      () => key.currentState!.exportPng(),
    );
    final out = img.decodePng(png!)!;
    var left = out.width, top = out.height, bottom = -1;
    for (var y = 0; y < out.height; y++) {
      for (var x = 0; x < out.width; x++) {
        final p = out.getPixel(x, y);
        if (p.r < 60 && p.g < 60 && p.b < 60) {
          left = x < left ? x : left;
          top = y < top ? y : top;
          bottom = y > bottom ? y : bottom;
        }
      }
    }
    // "(Anaphylaxis)", 13 em at 13.6 px, needs 177 px: the block starts
    // about 100 px in, not at the page's edge, and holds two lines.
    expect(left, greaterThan(80));
    expect(bottom - top + 1, greaterThan(24));
    await tester.pumpWidget(const SizedBox());
  });
}
