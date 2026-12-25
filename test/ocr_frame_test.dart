import 'dart:isolate';
import 'dart:typed_data';

import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_engine.dart';
import 'package:buddy/services/ocr/ocr_frame.dart';
import 'package:buddy/services/ocr/ocr_isolate.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'r82_photo_metadata_test.dart'
    show orientationTiff, orientationVariants, orientedWebp;

/// On-device OCR decodes with the platform codec and sends the worker the
/// frame (design §5.1.4): the picture as Flutter shows it, which is what
/// [decodeOcrImage] reproduces in pure Dart, so both must agree.
img.Image _picture(int width, int height) {
  final image = img.Image(width: width, height: height);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgb(x, y, (x * 9) % 256, (y * 13) % 256, (x + y) % 256);
    }
  }
  // A block in the top left, so a turn shows.
  img.fillRect(
    image,
    x1: 0,
    y1: 0,
    x2: 9,
    y2: 7,
    color: img.ColorRgb8(255, 0, 0),
  );
  return image;
}

img.Image _frameImage(OcrFrame frame) {
  final rgba = frame.rgba.materialize().asUint8List();
  return img.Image.fromBytes(
    width: frame.width,
    height: frame.height,
    bytes: rgba.buffer,
    numChannels: 4,
  );
}

double _meanDifference(img.Image a, img.Image b) {
  var sum = 0.0;
  for (var y = 0; y < a.height; y++) {
    for (var x = 0; x < a.width; x++) {
      final p = a.getPixel(x, y), q = b.getPixel(x, y);
      sum += (p.r - q.r).abs() + (p.g - q.g).abs() + (p.b - q.b).abs();
    }
  }
  return sum / (a.width * a.height * 3);
}

class _Worker implements OcrWorker {
  final inputs = <OcrImageInput>[];

  @override
  Future<OcrDocument> recognizeDocument(
    OcrImageInput image, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  }) async {
    inputs.add(image);
    return const OcrDocument.empty();
  }

  @override
  bool get isAlive => true;

  @override
  void dispose() {}
}

void main() {
  testWidgets('a PNG decodes to the same pixels as the Dart decoder', (
    tester,
  ) async {
    final png = img.encodePng(_picture(37, 23));
    final frame = (await tester.runAsync(() => decodeOcrFrame(png)))!;
    expect([frame.width, frame.height], [37, 23]);
    expect(_meanDifference(_frameImage(frame), decodeOcrImage(png)!), 0);
  });

  testWidgets('a JPEG turned by its EXIF orientation comes out as the Dart '
      'decoder turns it', (tester) async {
    final picture = _picture(64, 48)..exif.imageIfd.orientation = 6;
    final jpeg = img.encodeJpg(picture, quality: 95);
    final frame = (await tester.runAsync(() => decodeOcrFrame(jpeg)))!;
    final dart = decodeOcrImage(jpeg)!;
    expect([frame.width, frame.height], [48, 64]);
    expect([frame.width, frame.height], [dart.width, dart.height]);
    // The two JPEG decoders round differently; the picture is the same.
    expect(_meanDifference(_frameImage(frame), dart), lessThan(3));
  });

  for (final v in orientationVariants) {
    testWidgets('a WebP orientation stored as ${v.name} matches the Dart '
        'decoder', (tester) async {
      final webp = orientedWebp(
        _picture(48, 64),
        v.value,
        exif: orientationTiff(v.value, little: v.little, type: v.type),
      );
      final frame = (await tester.runAsync(() => decodeOcrFrame(webp)))!;
      final dart = decodeOcrImage(webp)!;
      expect([frame.width, frame.height], [dart.width, dart.height]);
    });
  }

  testWidgets('translucent pixels keep their colour, as the Dart decoder '
      'reads them', (tester) async {
    final picture = img.Image(width: 8, height: 4, numChannels: 4);
    for (var x = 0; x < 8; x++) {
      for (var y = 0; y < 4; y++) {
        picture.setPixelRgba(x, y, 200, 40 * y, 10 * x, 30 + 25 * x);
      }
    }
    final png = img.encodePng(picture);
    final frame = (await tester.runAsync(() => decodeOcrFrame(png)))!;
    // The codec keeps pictures premultiplied, so straightening them again
    // rounds a little; a premultiplied frame would be dozens of levels off.
    // Both ways in lay the translucency over the same background (review
    // 2026-11-23).
    expect(_meanDifference(frame.toImage(), decodeOcrImage(png)!), lessThan(2));
  });

  testWidgets('bytes the codec cannot read give no frame', (tester) async {
    final frame = await tester.runAsync(
      () => decodeOcrFrame(Uint8List.fromList([1, 2, 3, 4, 5])),
    );
    expect(frame, isNull);
  });

  testWidgets('oversized frames use the Dart decoder', (tester) async {
    final png = img.encodePng(_picture(37, 23));
    expect(
      await tester.runAsync(() => decodeOcrFrame(png, maxPixels: 37 * 23 - 1)),
      isNull,
    );
    expect(
      await tester.runAsync(() => decodeOcrFrame(png, maxPixels: 37 * 23)),
      isNotNull,
    );
  });

  group('OcrService', () {
    OcrService service(_Worker worker, OcrFrameDecoder? decodeFrame) =>
        OcrService(
          resolveModel: () async =>
              const OcrModelFiles(detPath: 'd', recPath: 'r', dict: []),
          spawnWorker: (_) async => worker,
          decodeFrame: decodeFrame,
        );
    final bytes = Uint8List.fromList([9, 9, 9]);
    final frame = OcrFrame(
      width: 1,
      height: 1,
      rgba: TransferableTypedData.fromList([Uint8List(4)]),
    );

    test('sends the worker the decoded frame', () async {
      final worker = _Worker();
      final ocr = service(worker, (_) async => frame);
      await ocr.recognizeDocument(bytes);
      expect(worker.inputs, [same(frame)]);
      ocr.dispose();
    });

    test('sends the bytes when there is no frame', () async {
      final worker = _Worker();
      for (final decodeFrame in <OcrFrameDecoder?>[null, (_) async => null]) {
        worker.inputs.clear();
        final ocr = service(worker, decodeFrame);
        await ocr.recognizeDocument(bytes);
        expect(worker.inputs.single, isA<OcrEncodedImage>());
        expect((worker.inputs.single as OcrEncodedImage).bytes, same(bytes));
        ocr.dispose();
      }
    });
  });
}
