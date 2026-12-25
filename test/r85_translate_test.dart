import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/services/ocr/ocr_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'r82_photo_metadata_test.dart' show orientedWebp;

/// A TIFF holding only [orientation], written by hand, as some tools write
/// one: [little] picks its byte order, [type] its field type (3 is SHORT, as
/// EXIF stores it; 4 is LONG, which EXIF doesn't allow) and [count] how many
/// values it holds (EXIF has one; a second here is 0).
Uint8List _orientationTiff(
  int orientation, {
  bool little = false,
  int type = 3,
  int count = 1,
}) {
  final order = little ? Endian.little : Endian.big;
  final tiff = ByteData(26)
    ..setUint8(0, little ? 0x49 : 0x4d)
    ..setUint8(1, little ? 0x49 : 0x4d)
    ..setUint16(2, 42, order)
    ..setUint32(4, 8, order)
    ..setUint16(8, 1, order)
    ..setUint16(10, 0x0112, order)
    ..setUint16(12, type, order)
    ..setUint32(14, count, order)
    ..setUint32(22, 0, order);
  if (type == 3) {
    tiff.setUint16(18, orientation, order);
  } else {
    tiff.setUint32(18, orientation, order);
  }
  return tiff.buffer.asUint8List();
}

/// The orientations a viewer may meet: [turned] when Flutter turns it, which
/// is for one SHORT only.
const _variants = [
  (
    name: 'LONG 6, little-endian',
    little: true,
    type: 4,
    count: 1,
    value: 6,
    turned: false,
  ),
  (
    name: 'LONG 6, big-endian',
    little: false,
    type: 4,
    count: 1,
    value: 6,
    turned: false,
  ),
  (
    name: 'SHORT 6 with count 2, little-endian',
    little: true,
    type: 3,
    count: 2,
    value: 6,
    turned: false,
  ),
  (
    name: 'SHORT 6 with count 2, big-endian',
    little: false,
    type: 3,
    count: 2,
    value: 6,
    turned: false,
  ),
  (
    name: 'SHORT 6, little-endian',
    little: true,
    type: 3,
    count: 1,
    value: 6,
    turned: true,
  ),
  (
    name: 'SHORT 6, big-endian',
    little: false,
    type: 3,
    count: 1,
    value: 6,
    turned: true,
  ),
  (
    name: 'SHORT 8, little-endian',
    little: true,
    type: 3,
    count: 1,
    value: 8,
    turned: true,
  ),
  (
    name: 'SHORT 8, big-endian',
    little: false,
    type: 3,
    count: 1,
    value: 8,
    turned: true,
  ),
];

/// A 64x48 picture, a gradient so a turn shows, as a JPEG with no metadata.
Uint8List _plainJpeg() {
  final src = img.Image(width: 64, height: 48);
  for (final p in src) {
    p
      ..r = p.x * 4
      ..g = p.y * 5
      ..b = 0;
  }
  return img.encodeJpg(src);
}

/// [plain] with an APP1 holding only [tiff], as some tools write one.
Uint8List _withExif(Uint8List plain, Uint8List tiff) {
  final payload = [0x45, 0x78, 0x69, 0x66, 0, 0, ...tiff];
  final length = payload.length + 2;
  return Uint8List.fromList([
    0xff,
    0xd8,
    0xff,
    0xe1,
    length >> 8,
    length & 0xff,
    ...payload,
    ...plain.sublist(2),
  ]);
}

/// The size Flutter shows [bytes] at: the app's own decoder.
Future<List<int>> _shown(WidgetTester tester, Uint8List bytes) async =>
    (await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final size = [frame.image.width, frame.image.height];
      frame.image.dispose();
      codec.dispose();
      return size;
    }))!;

/// TR-36 line 1: Flutter applies a JPEG's EXIF orientation only when it is
/// stored as one SHORT, as EXIF stores it; one stored as a LONG, or as two
/// SHORTs, leaves the picture unturned. The card's size and the frame
/// on-device OCR reads turned it anyway. Each now follows the picture as
/// Flutter shows it; one SHORT turns all three as before. A provider gets
/// the file as it was attached, its orientation as stored (owner,
/// 2026-11-19).
void main() {
  final plain = _plainJpeg();

  group('TR-36 line 1: a JPEG\'s orientation', () {
    for (final v in _variants) {
      final jpeg = _withExif(
        plain,
        _orientationTiff(
          v.value,
          little: v.little,
          type: v.type,
          count: v.count,
        ),
      );
      final shown = v.turned ? [48, 64] : [64, 48];

      testWidgets('stored as ${v.name}: Flutter shows it '
          '${shown.join('x')}', (tester) async {
        expect(await _shown(tester, jpeg), shown);
      });

      test('stored as ${v.name}: the card is measured as shown', () {
        final size = imageDimensions(jpeg)!;
        expect([size.width, size.height], shown);
      });

      test('stored as ${v.name}: OCR reads the frame shown', () {
        final frame = decodeOcrImage(jpeg)!;
        expect([frame.width, frame.height], shown);
        if (!v.turned) {
          // The stored picture as it is, not turned.
          expect(frame.getBytes(), img.decodeJpg(plain)!.getBytes());
        }
      });
    }

    test('none at all: nothing is turned, as before', () {
      final size = imageDimensions(plain)!;
      expect([size.width, size.height], [64, 48]);
      final frame = decodeOcrImage(plain)!;
      expect([frame.width, frame.height], [64, 48]);
    });
  });

  group('TR-36 line 1: a WebP\'s orientation, by the same rule', () {
    // Stored turned, 64x48, as a camera stores a 48x64 picture.
    for (final little in [true, false]) {
      final order = little ? 'little-endian' : 'big-endian';
      for (final (count, shown) in [
        (2, [64, 48]),
        (1, [48, 64]),
      ]) {
        final webp = orientedWebp(
          img.Image(width: 48, height: 64),
          6,
          exif: _orientationTiff(6, little: little, count: count),
        );
        final name = 'SHORT 6 with count $count, $order';

        testWidgets('stored as $name: Flutter shows it '
            '${shown.join('x')}', (tester) async {
          expect(await _shown(tester, webp), shown);
        });

        test('stored as $name: the card is measured as shown', () {
          final size = imageDimensions(webp)!;
          expect([size.width, size.height], shown);
        });

        test('stored as $name: OCR reads the frame shown', () {
          final frame = decodeOcrImage(webp)!;
          expect([frame.width, frame.height], shown);
        });
      }
    }
  });

  group('TR-36 line 1: OCR keeps the image package\'s pixel limit', () {
    final limit = img.Decoder.defaultMaxPixels;
    // 64x48 is 3,072 pixels.
    setUp(() => img.Decoder.defaultMaxPixels = 1000);
    tearDown(() => img.Decoder.defaultMaxPixels = limit);

    for (final (name, type) in [('SHORT', 3), ('LONG', 4)]) {
      test('a picture past it, its orientation 6 stored as a $name, is '
          'refused', () {
        final jpeg = _withExif(plain, _orientationTiff(6, type: type));
        expect(() => decodeOcrImage(jpeg), throwsA(isA<img.ImageException>()));
      });
    }
  });
}
