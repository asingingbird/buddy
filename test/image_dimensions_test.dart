import 'dart:typed_data';

import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// Reading a size from an image HEADER, so it can be recorded once at save time
/// instead of every list decoding the image to learn how tall its card is.
void main() {
  /// A real encoded image of a known, deliberately non-square size.
  Uint8List encoded(String format, int w, int h) {
    final src = img.Image(width: w, height: h);
    img.fill(src, color: img.ColorRgb8(120, 90, 200));
    return Uint8List.fromList(switch (format) {
      'png' => img.encodePng(src),
      'jpg' => img.encodeJpg(src),
      'gif' => img.encodeGif(src),
      'bmp' => img.encodeBmp(src),
      _ => throw ArgumentError(format),
    });
  }

  for (final format in ['png', 'jpg', 'gif', 'bmp']) {
    test('reads $format dimensions without decoding', () {
      // Non-square and not a round number, so a transposed or defaulted result
      // can't accidentally match.
      final size = imageDimensions(encoded(format, 137, 61));

      expect(size, isNotNull, reason: '$format header was not recognized');
      expect(size!.width, 137, reason: '$format width');
      expect(size.height, 61, reason: '$format height');
    });
  }

  test('aspect is width over height, the ratio a card is sized by', () {
    final size = imageDimensions(encoded('png', 200, 100));

    expect(size!.aspect, 2.0);
  });

  test('a tall image is not silently transposed', () {
    // The failure that would look "almost right" on screen: a portrait photo
    // rendered in a landscape box.
    final size = imageDimensions(encoded('png', 61, 137));

    expect(size!.width, 61);
    expect(size.height, 137);
    expect(size.aspect, lessThan(1));
  });

  test('JPEG dimensions follow EXIF portrait orientation', () {
    final source = img.Image(width: 137, height: 61);
    source.exif.imageIfd.orientation = 6;
    final size = imageDimensions(img.encodeJpg(source));
    expect(size!.width, 61);
    expect(size.height, 137);
  });

  // R5: a frame larger than the logical screen, or placed past its edge,
  // grows the canvas a decoder draws, so it is the GIF's size.
  group('GIF frames', () {
    Uint8List gif(List<int> screen, List<List<int>> frames) =>
        Uint8List.fromList([
          ...'GIF89a'.codeUnits,
          screen[0] & 0xFF,
          screen[0] >> 8,
          screen[1] & 0xFF,
          screen[1] >> 8,
          0,
          0,
          0,
          for (final f in frames) ...[
            // A graphic control extension, as animations carry.
            0x21, 0xF9, 4, 0, 10, 0, 0, 0,
            0x2C,
            f[0] & 0xFF, f[0] >> 8, f[1] & 0xFF, f[1] >> 8,
            f[2] & 0xFF, f[2] >> 8, f[3] & 0xFF, f[3] >> 8, 0,
            8, 2, 0x4C, 0x01, 0, // a tiny LZW stream, then the terminator
          ],
          0x3B,
        ]);

    test(
      'a frame larger than the screen is the size (the checker\'s shape)',
      () {
        final size = imageDimensions(
          gif(
            [16, 16],
            [
              [0, 0, 6000, 6000],
            ],
          ),
        );
        expect(size?.width, 6000);
        expect(size?.height, 6000);
      },
    );

    test('a frame past the screen edge counts its offset', () {
      final size = imageDimensions(
        gif(
          [64, 64],
          [
            [0, 0, 64, 64],
            [32, 40, 64, 64],
          ],
        ),
      );
      expect(size?.width, 96);
      expect(size?.height, 104);
    });

    test('a normal animated GIF still sizes as its screen', () {
      final animation = img.Image(width: 137, height: 61);
      img.fill(animation, color: img.ColorRgb8(120, 90, 200));
      for (var i = 0; i < 3; i++) {
        final frame = img.Image(width: 137, height: 61);
        img.fill(frame, color: img.ColorRgb8(30 * i, 90, 200));
        animation.addFrame(frame);
      }
      final size = imageDimensions(img.encodeGif(animation));
      expect(size?.width, 137);
      expect(size?.height, 61);
    });

    test('an unknown block is damage', () {
      final bytes = gif(
        [16, 16],
        [
          [0, 0, 16, 16],
        ],
      );
      bytes[bytes.length - 1] = 0x99;
      expect(imageDimensions(bytes), isNull);
    });

    test('a GIF cut short reports what it holds', () {
      final bytes = gif(
        [16, 16],
        [
          [0, 0, 300, 200],
        ],
      );
      // Cut inside the frame's image data, after its descriptor.
      final size = imageDimensions(bytes.sublist(0, 33));
      expect(size?.width, 300);
      expect(size?.height, 200);
    });
  });

  group('unknown or damaged input never throws', () {
    test('empty bytes', () => expect(imageDimensions(Uint8List(0)), isNull));

    test('not an image', () {
      expect(
        imageDimensions(Uint8List.fromList('hello world'.codeUnits)),
        isNull,
      );
    });

    test('a PNG truncated mid-header', () {
      final full = encoded('png', 137, 61);
      expect(imageDimensions(full.sublist(0, 12)), isNull);
    });

    test('a JPEG truncated before its frame header', () {
      final full = encoded('jpg', 137, 61);
      expect(() => imageDimensions(full.sublist(0, 8)), returnsNormally);
    });

    test('a plausible header with a garbage body', () {
      final b = Uint8List(64);
      b.setAll(0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
      expect(() => imageDimensions(b), returnsNormally);
    });
  });
}
