import 'dart:isolate';
import 'dart:typed_data';

import 'package:buddy/services/ocr/ocr_engine.dart' show decodeOcrImage;
import 'package:buddy/services/ocr/ocr_flatten.dart';
import 'package:buddy/services/ocr/ocr_frame.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// Review 2026-11-23: every reader takes RGB only, so black text on a
/// transparent PNG read as black on black ("No text found"), and a grey
/// picture reached the models as red only.
void main() {
  /// A 20 × 10 transparent picture with an opaque 6 × 4 block of [ink].
  img.Image sticker(int ink) {
    final p = img.Image(width: 20, height: 10, numChannels: 4);
    img.fill(p, color: img.ColorRgba8(0, 0, 0, 0));
    img.fillRect(
      p,
      x1: 2,
      y1: 3,
      x2: 7,
      y2: 6,
      color: img.ColorRgba8(ink, ink, ink, 255),
    );
    return p;
  }

  List<num> rgbaAt(img.Image p, int x, int y) {
    final px = p.getPixel(x, y);
    return [px.r, px.g, px.b, px.a];
  }

  test('dark ink on transparency gets a white background, light ink a black '
      'one; the ink stays', () {
    final dark = ocrFlattened(sticker(10));
    expect(rgbaAt(dark, 15, 1), [255, 255, 255, 255]);
    expect(rgbaAt(dark, 4, 4), [10, 10, 10, 255]);
    final light = ocrFlattened(sticker(240));
    expect(rgbaAt(light, 15, 1), [0, 0, 0, 255]);
    expect(rgbaAt(light, 4, 4), [240, 240, 240, 255]);
  });

  test('a half transparent pixel is blended over the background', () {
    final p = sticker(0)..setPixelRgba(15, 1, 0, 0, 0, 128);
    final flat = ocrFlattened(p);
    // Half black over white.
    expect(rgbaAt(flat, 15, 1)[0], closeTo(127, 1));
  });

  test('an opaque picture is left as it is', () {
    final p = img.Image(width: 4, height: 4, numChannels: 4);
    img.fill(p, color: img.ColorRgba8(1, 2, 3, 255));
    expect(identical(ocrFlattened(p), p), isTrue);
    expect(rgbaAt(p, 0, 0), [1, 2, 3, 255]);
  });

  test('a grey picture becomes grey RGB, not red', () {
    final p = img.Image(width: 4, height: 4, numChannels: 1);
    img.fill(p, color: img.ColorUint8.rgb(90, 90, 90));
    final flat = ocrFlattened(p);
    expect(flat.numChannels, greaterThanOrEqualTo(3));
    final px = flat.getPixel(1, 1);
    expect([px.r, px.g, px.b], [90, 90, 90]);
  });

  test('an orientation tag left on the picture is cleared', () {
    final p = img.Image(width: 4, height: 2, numChannels: 3);
    p.exif.imageIfd.orientation = 6;
    expect(ocrFlattened(p).exif.imageIfd.orientation, isNull);
  });

  test('both ways in are flattened: encoded bytes and a platform frame', () {
    final bytes = img.encodePng(sticker(10));
    final decoded = decodeOcrImage(Uint8List.fromList(bytes))!;
    expect(rgbaAt(decoded, 15, 1).take(3), [255, 255, 255]);

    final rgba = sticker(10).getBytes(order: img.ChannelOrder.rgba);
    final frame = OcrFrame(
      width: 20,
      height: 10,
      rgba: TransferableTypedData.fromList([rgba]),
    );
    expect(rgbaAt(frame.toImage(), 15, 1).take(3), [255, 255, 255]);
  });
}
