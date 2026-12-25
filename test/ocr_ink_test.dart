import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_ink.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// A line's text colour, read from the crop it was recognized from (design
/// §5.10): lines of clearly different colour are not one translation unit.
void main() {
  /// A 120 × 40 crop of [paper] with [ink] strokes in every third column of
  /// rows 10 to 29.
  img.Image crop(img.Color paper, img.Color ink) {
    final image = img.Image(width: 120, height: 40);
    img.fill(image, color: paper);
    for (var y = 10; y < 30; y++) {
      for (var x = 10; x < 110; x += 3) {
        image.setPixel(x, y, ink);
      }
    }
    return image;
  }

  /// The largest difference between [a] and [b] in any channel.
  int channelGap(int a, int b) => [
    for (final shift in [16, 8, 0])
      (((a >> shift) & 255) - ((b >> shift) & 255)).abs(),
  ].reduce((x, y) => x > y ? x : y);

  test('dark text on paper reads dark', () {
    final ink = ocrInkColour(
      crop(img.ColorRgb8(250, 248, 240), img.ColorRgb8(25, 25, 25)),
    );
    expect(channelGap(ink!, 0xFF191919), lessThanOrEqualTo(2));
  });

  test('thin antialiased strokes read as their cores, not their edges', () {
    // Each stroke one pixel of the ink with lighter blends either side, as
    // small text is drawn: most inked pixels are edge.
    final image = img.Image(width: 120, height: 40);
    img.fill(image, color: img.ColorRgb8(255, 255, 255));
    for (var y = 10; y < 30; y++) {
      for (var x = 10; x < 110; x += 5) {
        image.setPixel(x - 1, y, img.ColorRgb8(150, 150, 150));
        image.setPixel(x, y, img.ColorRgb8(25, 25, 25));
        image.setPixel(x + 1, y, img.ColorRgb8(120, 120, 120));
        image.setPixel(x + 2, y, img.ColorRgb8(180, 180, 180));
      }
    }
    expect(channelGap(ocrInkColour(image)!, 0xFF191919), lessThanOrEqualTo(30));
  });

  test('red text reads red, white text on blue reads white', () {
    expect(
      channelGap(
        ocrInkColour(
          crop(img.ColorRgb8(255, 255, 255), img.ColorRgb8(211, 47, 47)),
        )!,
        0xFFD32F2F,
      ),
      lessThanOrEqualTo(2),
    );
    expect(
      channelGap(
        ocrInkColour(
          crop(img.ColorRgb8(21, 101, 192), img.ColorRgb8(255, 255, 255)),
        )!,
        0xFFFFFFFF,
      ),
      lessThanOrEqualTo(2),
    );
  });

  test('reads RGBA and palette crops as RGB ones', () {
    final rgb = crop(img.ColorRgb8(255, 255, 255), img.ColorRgb8(211, 47, 47));
    final rgba = rgb.convert(numChannels: 4);
    final palette = img.quantize(rgb, numberOfColors: 8);
    expect(ocrInkColour(rgba), ocrInkColour(rgb));
    expect(
      channelGap(ocrInkColour(palette)!, ocrInkColour(rgb)!),
      lessThanOrEqualTo(8),
    );
  });

  test('a crop with no text in it has no colour', () {
    final blank = img.Image(width: 60, height: 20);
    img.fill(blank, color: img.ColorRgb8(200, 200, 200));
    expect(ocrInkColour(blank), isNull);
  });

  test('faint noise is not text', () {
    final noisy = crop(
      img.ColorRgb8(200, 200, 200),
      img.ColorRgb8(215, 215, 215),
    );
    expect(ocrInkColour(noisy), isNull);
  });

  test('a line keeps its colour when it is regrouped', () {
    const line = OcrTextLine(
      id: 'l0',
      text: 'Sale',
      rect: [0.1, 0.1, 0.3, 0.05],
      readingOrder: 0,
      estimatedLineHeight: 0.05,
      ink: 0xFFD32F2F,
    );
    expect(line.copyWith(readingOrder: 3, regionId: 'r1').ink, 0xFFD32F2F);
  });

  group('ocrInksApart', () {
    test('black and red, or black and grey, are apart', () {
      expect(ocrInksApart(0xFF191919, 0xFFD32F2F), isTrue);
      expect(ocrInksApart(0xFF212121, 0xFF757575), isTrue);
    });

    test('black and near-black, as lighting moves it, are not', () {
      expect(ocrInksApart(0xFF191919, 0xFF3C3C3C), isFalse);
      expect(ocrInksApart(0xFF282828, 0xFF505050), isFalse);
    });

    test('an unknown colour is never apart', () {
      expect(ocrInksApart(null, 0xFFD32F2F), isFalse);
      expect(ocrInksApart(0xFF191919, null), isFalse);
    });
  });
}
