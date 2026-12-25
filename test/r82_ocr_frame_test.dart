import 'dart:io';

import 'package:buddy/services/ocr/ocr_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'r80_photo_test.dart' show photo;
import 'r82_photo_metadata_test.dart'
    show orientationTiff, orientationVariants, orientedWebp;

/// TR-35 line 1's on-device half. The engine runs ONNX models, so its decode
/// is tested through [decodeOcrImage], the seam the fix added; at 24ce017c the
/// engine read `img.decodeImage`, the stored, unturned frame asserted first.
void main() {
  test('on-device OCR reads it upright, in the frame the card shows', () {
    final upright = img.Image(width: 48, height: 64);
    img.fillRect(
      upright,
      x1: 0,
      y1: 0,
      x2: 11,
      y2: 7,
      color: img.ColorRgb8(255, 0, 0),
    );
    final webp = orientedWebp(upright, 6);
    // What the engine read before: the stored, unturned frame.
    expect(img.decodeImage(webp)!.width, 64);
    final frame = decodeOcrImage(webp)!;
    expect([frame.width, frame.height], [48, 64]);
    expect(frame.getPixel(2, 2).r, 255, reason: 'the top left is upright');
    expect(frame.getPixel(40, 60).r, 0);
    // JPEG's decoder already turns it, and nothing else is turned.
    final jpeg = photo();
    expect(decodeOcrImage(jpeg)!.width, img.decodeImage(jpeg)!.width);
    final png = img.encodePng(img.Image(width: 30, height: 20));
    expect(decodeOcrImage(png)!.width, 30);
  });

  test('an EXIF chunk the VP8X flags do not announce is read unturned, as '
      'Flutter shows it', () {
    final webp = orientedWebp(img.Image(width: 48, height: 64), 6, flags: 0);
    final frame = decodeOcrImage(webp)!;
    expect([frame.width, frame.height], [64, 48]);
  });

  for (final v in orientationVariants) {
    test('an orientation stored as ${v.name} is read as Flutter shows it', () {
      final frame = decodeOcrImage(
        orientedWebp(
          img.Image(width: 48, height: 64),
          v.value,
          exif: orientationTiff(v.value, little: v.little, type: v.type),
        ),
      )!;
      expect([frame.width, frame.height], v.turned ? [48, 64] : [64, 48]);
    });
  }

  test("the engine's pass reads the picture through decodeOcrImage", () {
    final engine = File('lib/services/ocr/ocr_engine.dart').readAsStringSync();
    // recognizeDocument, the only pass since the OCR tool's paragraph path
    // was removed (review 2026-11-23).
    expect('decodeOcrImage(imageBytes)'.allMatches(engine), hasLength(1));
    // The one img.decodeImage call is the seam's own.
    final seam = engine.indexOf('img.Image? decodeOcrImage(');
    final decode = engine.indexOf('img.decodeImage(');
    expect('img.decodeImage('.allMatches(engine), hasLength(1));
    expect(decode, greaterThan(seam));
    expect(
      decode,
      lessThan(engine.indexOf('return img.bakeOrientation(src);')),
    );
  });
}
