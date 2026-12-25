import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/core/picture_details.dart';
import 'package:buddy/features/chat/chat_attachment_policy.dart';
import 'package:buddy/features/chat/chat_image_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'support/hidden_details_samples.dart';

// The owner's answer of 2026-11-27: "let's just send the original
// attachment, do not remove anything, keep it original, because sometimes it
// might be useful like when user explicitly ask the model when and where
// this photo is taken". A Chat or Workshop photo every model takes goes as
// the user chose it. One Buddy must make smaller or convert carries nothing
// of the original (owner, 2026-11-27: "we should not copy anything to that
// photo"; remade_picture_nothing_copied_test.dart), so nothing in Buddy
// calls the copier below (pictureDetailSegments, withPictureDetails,
// withDetailsOfFile) any more; it and these tests of it stay for the
// owner to remove.
//
// The fixtures in test/fixtures/pictures were drawn and written with Pillow
// 12 (a gradient with a red block in the stored top-left corner): EXIF with
// orientation 6, a GPS position in Central Park, New York (40°46'58.44" N,
// 73°57'55.44" W), times with their offset, make and model and the pixel
// size; XMP with the creator, a city and tiff:Orientation 6; an sRGB colour
// profile; and, in the JPEGs, IPTC (city and by-line) and a comment; in the
// PNG, text, compressed text and a tIME chunk. gps_small.jpg is 320 x 240;
// the others are 2100 x 300. Their place was later moved to Central Park by
// rewriting only those bytes (owner, 2026-11-30: "set the Test pictures GPS
// location to central park in the US").

Uint8List _fixture(String name) =>
    File('test/fixtures/pictures/$name').readAsBytesSync();

/// The segments of [jpeg] before its first scan, as (marker, payload).
List<(int, Uint8List)> _segments(Uint8List jpeg) => jpegParts(jpeg).$1;

/// The payloads of [jpeg]'s segments with [marker] that start with
/// [signature], as Latin-1 text.
List<String> _payloads(Uint8List jpeg, int marker, [String signature = '']) => [
  for (final (m, payload) in _segments(jpeg))
    if (m == marker && latin1.decode(payload).startsWith(signature))
      latin1.decode(payload),
];

/// That [jpeg] holds the fixtures' EXIF, its orientation 1 and its pixel
/// size [width] by [height].
void _expectExif(Uint8List jpeg, int width, int height) {
  final exif = img.decodeJpgExif(jpeg)!;
  // Degrees, minutes and seconds, as cameras write them.
  double degrees(int tag) {
    final value = exif.gpsIfd[tag]!;
    return value.toDouble(0) +
        value.toDouble(1) / 60 +
        value.toDouble(2) / 3600;
  }

  expect(exif.gpsIfd.gpsLatitudeRef, 'N');
  expect(degrees(2), closeTo(40.7829, 0.0001));
  expect(exif.gpsIfd.gpsLongitudeRef, 'W');
  expect(degrees(4), closeTo(73.9654, 0.0001));
  expect(exif.imageIfd.make, 'PillowCam');
  expect(exif.imageIfd.model, 'Test 1');
  expect(exif.exifIfd[0x9003]?.toString(), '2026:11:27 09:30:00');
  expect(exif.exifIfd[0x9011]?.toString(), '-05:00');
  expect(exif.imageIfd.orientation, 1);
  expect(exif.exifIfd[0xA002]?.toInt(), width);
  expect(exif.exifIfd[0xA003]?.toInt(), height);
}

/// That [jpeg] holds the fixtures' XMP, its orientation made 1.
void _expectXmp(Uint8List jpeg) {
  final xmp = _payloads(jpeg, 0xE1, 'http://ns.adobe.com/xap/1.0/').single;
  expect(xmp, contains('<rdf:li>Jane Q. Example</rdf:li>'));
  expect(xmp, contains('photoshop:City="Harlem XMP"'));
  expect(xmp, contains('photoshop:DateCreated="2026-11-27T09:30:00-05:00"'));
  expect(xmp, contains('tiff:Orientation="1"'));
  expect(xmp, isNot(contains('tiff:Orientation="6"')));
}

/// A JPEG of [width] x [height] with the details of [original], as the
/// copier gives them.
Uint8List _copied(Uint8List original, int width, int height) =>
    withPictureDetails(
      Uint8List.fromList(
        img.encodeJpg(img.Image(width: width, height: height)),
      ),
      pictureDetailSegments(
        PictureBytes.of(original),
        width: width,
        height: height,
      ),
    );

void main() {
  group('a photo every model takes goes as the user chose it', () {
    for (final (name, bytes) in [
      (
        'a Pillow JPEG with GPS, XMP, IPTC and a profile',
        _fixture('gps_small.jpg'),
      ),
      ('a JPEG with MPF, C2PA and a motion photo', jpegWithDetails()),
      ('a PNG with text, XMP and EXIF', pngWithDetails()),
      ('a WebP with EXIF and XMP', webpWithDetails()),
    ]) {
      test(name, () {
        expect(normalizeChatImage(bytes), same(bytes));
      });
    }
  });

  group('the copier gives a JPEG every detail of its original', () {
    test('a Pillow JPEG: EXIF, XMP, IPTC and comment', () {
      final sent = _copied(_fixture('gps_wide.jpg'), 293, 2048);
      _expectExif(sent, 293, 2048);
      _expectXmp(sent);
      expect(
        _payloads(sent, 0xED, 'Photoshop 3.0').single,
        allOf(contains('New York IPTC'), contains('Jane Q. Example')),
      );
      expect(_payloads(sent, 0xFE), ['Shot at the river, comment']);
      // Every segment comes once, the JFIF header first.
      expect(_segments(sent).first.$1, 0xE0);
      expect(_payloads(sent, 0xE1, 'Exif'), hasLength(1));
    });

    test('a Pillow PNG: EXIF, XMP, text and time', () {
      final sent = _copied(_fixture('gps_wide.png'), 2048, 293);
      _expectExif(sent, 2048, 293);
      _expectXmp(sent);
      expect(
        _payloads(sent, 0xFE),
        containsAll([
          'Author: Jane Q. Example',
          'Description: Harlem, compressed',
          'Last modified: 2026-11-27 01:30:00 UTC',
        ]),
      );
    });

    test('a Pillow WebP: EXIF and XMP', () {
      final sent = _copied(_fixture('gps_wide.webp'), 293, 2048);
      _expectExif(sent, 293, 2048);
      _expectXmp(sent);
    });

    test('a GIF: its XMP and comment', () {
      final sent = _copied(gifWithDetails(), 64, 48);
      expect(
        _payloads(sent, 0xE1, 'http://ns.adobe.com/xap/1.0/').single,
        endsWith('<x:xmpmeta>New York $hiddenTime</x:xmpmeta>'),
      );
      expect(_payloads(sent, 0xFE), [hiddenCamera]);
    });

    test('a JPEG gives IPTC, not its C2PA record, the MPF index, the Adobe '
        'transform or the motion photo after its end', () {
      final original = jpegWithDetails();
      expect(_payloads(original, 0xEB, 'JP'), hasLength(2));
      final sent = _copied(original, 48, 64);
      expect(detailsIn(sent), containsAll([hiddenPlace, hiddenCamera]));
      expect(_payloads(sent, 0xEB), isEmpty);
      expect(_payloads(sent, 0xED, 'Photoshop'), hasLength(1));
      expect(_payloads(sent, 0xE2, 'MPF'), isEmpty);
      expect(_payloads(sent, 0xEE), isEmpty);
      expect(latin1.decode(sent), isNot(contains('ftypmp42')));
      expect(img.decodeJpgExif(sent)!.imageIfd.orientation, 1);
    });
  });

  // ORIG-C2PA A (owner, 2026-11-27): content credentials are bound to the
  // pixels they were made for, so the copier leaves them out and gives
  // every other detail; a photo sent as it is keeps them. A JPEG Buddy makes
  // again now carries nothing at all (owner, 2026-11-27).
  group('content credentials (C2PA)', () {
    /// A 2100 x 300 JPEG, which Buddy must make smaller, with [segments]
    /// before its own and GPS in its EXIF.
    Uint8List wide(List<int> segments) {
      final picture = img.Image(width: 2100, height: 300)
        ..exif.gpsIfd.setGpsLocation(latitude: 40.7829, longitude: -73.9654);
      final jpeg = img.encodeJpg(picture);
      return Uint8List.fromList([
        ...jpeg.take(2),
        ...segments,
        ...jpeg.skip(2),
      ]);
    }

    // Another JUMBF box (a JPEG 360 description, say) is a detail like any
    // other and stays.
    final other = jumbfSegments(
      instance: 7,
      type: List.filled(16, 0x11),
      label: 'jp360',
      content: 'a stand-in box',
      packets: 1,
    );

    test('the copier leaves out every packet of its C2PA record, and gives '
        'the rest', () {
      // Named by its type alone; c2paSegments names its label too.
      final original = wide([
        ...jumbfSegments(
          instance: 3,
          type: c2paType,
          label: 'store',
          content: 'c2pa claim made 2026-11-27',
        ),
        ...other,
        ...jpegSegment(0xFE, ascii.encode('a comment')),
      ]);
      expect(_payloads(original, 0xEB, 'JP'), hasLength(3));

      final sent = _copied(original, 2048, 293);

      expect(_payloads(sent, 0xEB, 'JP'), hasLength(1));
      expect(_payloads(sent, 0xEB).single, contains('jp360'));
      expect(latin1.decode(sent), isNot(contains('c2pa claim')));
      expect(_payloads(sent, 0xFE), ['a comment']);
      expect(img.decodeJpgExif(sent)!.gpsIfd.gpsLatitudeRef, 'N');
    });

    test('one named only by its label, in three packets, with a long box '
        'header, goes too', () {
      // A long box (LBox 1, then an 8-byte XLBox) carries its description
      // after the XLBox; its packets after the first carry no description.
      final packets = jumbfSegments(
        instance: 2,
        type: List.filled(16, 0),
        label: 'c2pa',
        content: 'claim ' * 40,
        packets: 3,
      );
      final long = <int>[];
      var at = 0;
      while (at < packets.length) {
        final size = (packets[at + 2] << 8 | packets[at + 3]) + 2;
        final segment = packets.sublist(at, at + size);
        // LBox 1, then the true size as XLBox.
        final lbox = segment.sublist(12, 16);
        final body = segment.sublist(20);
        final payload = [
          ...segment.sublist(4, 12),
          0, 0, 0, 1, //
          ...ascii.encode('jumb'),
          0, 0, 0, 0, ...lbox,
          ...body,
        ];
        long.addAll(jpegSegment(0xEB, payload));
        at += size;
      }

      final sent = _copied(wide([...long, ...other]), 2048, 293);

      expect(_payloads(sent, 0xEB).single, contains('jp360'));
      expect(latin1.decode(sent), isNot(contains('claim claim')));
    });

    test('a photo sent as it is keeps its credentials', () {
      final small = _fixture('gps_small.jpg');
      final credited = Uint8List.fromList([
        ...small.take(2),
        ...c2paSegments(),
        ...small.skip(2),
      ]);
      expect(normalizeChatImage(credited), same(credited));
    });

    test('the file reader leaves them out as well', () async {
      final directory = await Directory.systemTemp.createTemp('c2pa-');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/photo.jpg')
        ..writeAsBytesSync(wide([...c2paSegments(), ...other]));
      final made = Uint8List.fromList(
        img.encodeJpg(img.Image(width: 2048, height: 293)),
      );

      final sent = withDetailsOfFile((made, file.path));

      expect(_payloads(sent, 0xEB).single, contains('jp360'));
      expect(img.decodeJpgExif(sent)!.gpsIfd.gpsLatitudeRef, 'N');
    });
  });

  // ORIG-PICKER C (owner, 2026-11-27): a phone hands over its original
  // photo, which on an iPhone is mostly a HEIC; the device makes it a JPEG
  // and the copier gives it the HEIC's EXIF and XMP items.
  group('a HEIF original', () {
    /// The details of [heif] as a JPEG of 2048 x 1536 takes them.
    Uint8List made(Uint8List heif) => withPictureDetails(
      Uint8List.fromList(img.encodeJpg(img.Image(width: 2048, height: 1536))),
      pictureDetailSegments(PictureBytes.of(heif), width: 2048, height: 1536),
    );

    for (final idat in [false, true]) {
      test('gives its EXIF (in two extents) and its XMP '
          '(${idat ? 'in idat, iloc 1' : 'in mdat, iloc 0'})', () {
        final sent = made(heicWithDetails(idat: idat));
        final exif = img.decodeJpgExif(sent)!;
        expect(exif.imageIfd.make, 'PhoneCam');
        expect(exif.gpsIfd.gpsLongitudeRef, 'W');
        expect(exif.gpsIfd.gpsLongitude, closeTo(73.9654, 1e-4));
        expect(exif.imageIfd.orientation, 1);
        final xmp = _payloads(
          sent,
          0xE1,
          'http://ns.adobe.com/xap/1.0/',
        ).single;
        expect(xmp, contains('photoshop:City="Harlem HEIC"'));
        expect(xmp, contains('tiff:Orientation="1"'));
      });
    }

    test('an AVIF too; another ISO file, such as a video, gives nothing', () {
      expect(
        img.decodeJpgExif(made(heicWithDetails(brand: 'avif')))!.imageIfd.make,
        'PhoneCam',
      );
      final video = heicWithDetails(brand: 'mp42');
      expect(
        pictureDetailSegments(PictureBytes.of(video), width: 1, height: 1),
        isEmpty,
      );
    });

    test('read from its file a window at a time', () async {
      final directory = await Directory.systemTemp.createTemp('heif-');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/IMG_0001.HEIC')
        ..writeAsBytesSync(heicWithDetails());
      final jpeg = Uint8List.fromList(
        img.encodeJpg(img.Image(width: 1536, height: 2048)),
      );
      final sent = withDetailsOfFile((jpeg, file.path));
      expect(img.decodeJpgExif(sent)!.gpsIfd.gpsLatitudeRef, 'N');
    });

    test('a cut or crafted one gives what it can, at once', () {
      final heic = heicWithDetails();
      for (var length = 0; length < heic.length; length += 7) {
        pictureDetailSegments(
          PictureBytes.of(Uint8List.sublistView(heic, 0, length)),
          width: 1,
          height: 1,
        );
      }
      // An iloc of 65535 items of 65535 empty extents each: no extent is
      // read, and the walk ends at once.
      final crafted = Uint8List.fromList([
        ...isoBox('ftyp', [...ascii.encode('heic'), 0, 0, 0, 0]),
        ...isoBox('meta', [
          0, 0, 0, 0, //
          ...isoBox('iloc', [
            0, 0, 0, 0, 0, 0, //
            0xFF, 0xFF,
            for (var i = 0; i < 1000; i++) ...[0, 1, 0, 0, 0xFF, 0xFF],
          ]),
        ]),
      ]);
      final watch = Stopwatch()..start();
      expect(
        pictureDetailSegments(PictureBytes.of(crafted), width: 1, height: 1),
        isEmpty,
      );
      expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
    });
  });

  group('the copier', () {
    final original = _fixture('gps_wide.jpg');

    test('replaces the made JPEG\'s own EXIF and keeps its profile', () {
      final made = img.Image(width: 8, height: 8)
        ..exif.imageIfd.make = 'Encoder'
        ..iccProfile = img.IccProfile(
          'icc',
          img.IccProfileCompression.none,
          Uint8List.fromList(utf8.encode('own profile')),
        );
      final jpeg = img.encodeJpg(made);
      final details = pictureDetailSegments(
        PictureBytes.of(original),
        width: 8,
        height: 8,
      );
      final sent = withPictureDetails(Uint8List.fromList(jpeg), details);
      expect(img.decodeJpgExif(sent)!.imageIfd.make, 'PillowCam');
      expect(_payloads(sent, 0xE1, 'Exif'), hasLength(1));
      expect(_payloads(sent, 0xE2, 'ICC_PROFILE'), hasLength(1));
      expect(
        _payloads(sent, 0xE2, 'ICC_PROFILE').single,
        endsWith('own profile'),
      );
      expect(jpegParts(sent).$2, jpegParts(Uint8List.fromList(jpeg)).$2);
      expect(withPictureDetails(Uint8List.fromList(jpeg), const []), jpeg);
    });

    test('reads a file a window at a time, as the phone path does', () async {
      final directory = await Directory.systemTemp.createTemp('details-');
      addTearDown(() => directory.delete(recursive: true));
      for (final name in ['gps_wide.jpg', 'gps_wide.png', 'gps_wide.webp']) {
        final file = File('${directory.path}/$name')
          ..writeAsBytesSync(_fixture(name));
        final made = Uint8List.fromList(
          img.encodeJpg(img.Image(width: 293, height: 2048)),
        );
        final sent = withDetailsOfFile((made, file.path));
        _expectExif(sent, 293, 2048);
        _expectXmp(sent);
      }
    });

    test('a damaged or hostile file gives what it holds, and no more', () {
      // Cut inside the IPTC segment: what came before stays.
      final cut = Uint8List.sublistView(original, 0, original.length ~/ 50);
      final details = pictureDetailSegments(
        PictureBytes.of(Uint8List.fromList(cut)),
        width: 1,
        height: 1,
      );
      expect(details, isNotEmpty);
      // A compressed text that inflates to 200 MB is left out.
      final bomb = Uint8List.fromList([
        ...img.encodePng(img.Image(width: 1, height: 1)).take(33),
        ...chunkOf('zTXt', [
          ...ascii.encode('Bomb'),
          0,
          0,
          ...zlib.encode(Uint8List(200 * 1024 * 1024)),
        ], png: true),
        ...img.encodePng(img.Image(width: 1, height: 1)).skip(33),
      ]);
      expect(
        pictureDetailSegments(PictureBytes.of(bomb), width: 1, height: 1),
        isEmpty,
      );
    });
  });
}
