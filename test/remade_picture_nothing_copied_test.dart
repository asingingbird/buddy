import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:buddy/features/chat/chat_attachment_policy.dart';
import 'package:buddy/features/chat/chat_image_picker.dart';
import 'package:buddy/ui/widgets/picture_paste.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';

import 'support/hidden_details_samples.dart';
import 'support/photo_samples.dart';

// The owner, 2026-11-27: "when a photo Buddy can't read itself and turned
// into Buddy's own 2048 px JPEG by the phone, we should not copy anything to
// that photo. the rule is we should not edit the attachment, just add what's
// handed to us." A file that can go as it is goes exactly as handed over (a
// JPEG, PNG or WebP of at most 2048 px and 3.75 MB, PHOTO-DETAILS-UNREAD B,
// which reversed PHOTO-ASIS-SIZE B's 8000 px); a picture Buddy makes again
// (too large, a camera's photo among them, a kind models don't take,
// marked up, fitted to a vision model's limits) is its pixels only, turned
// upright: no EXIF, XMP, IPTC, comment, C2PA record or PNG text. Only the
// original's colour profile stays, when it describes those pixels
// (COLOUR-PROFILE B).
//
// The fixtures in test/fixtures/pictures (see picture_details_test.dart)
// hold EXIF with orientation 6, GPS, times, make and model; XMP; an sRGB
// profile; and, in the JPEGs, IPTC and a comment; in the PNG, text,
// compressed text, an eXIf chunk and a time.

Uint8List _fixture(String name) =>
    File('test/fixtures/pictures/$name').readAsBytesSync();

/// What the fixtures and samples hold, as text, none of which a picture
/// Buddy makes may hold.
const _details = [
  'PillowCam',
  'Jane Q. Example',
  'Harlem',
  'New York',
  'Shot at the river',
  'c2pa',
  'Exif',
  'http://ns.adobe.com/xap',
  'Photoshop',
  'ftypmp42',
  hiddenCamera,
  hiddenPlace,
];

/// Comments enough to make a JPEG heavier than every vision provider takes
/// ([visionImageBytesLimit]).
final _heavy = [
  for (var i = 0; i < 70; i++)
    ...jpegSegment(0xFE, List<int>.filled(60000, 0x41)),
];

/// A JPEG of [width] by [height] with GPS and a camera in its EXIF.
Uint8List _gpsJpeg(int width, int height) => Uint8List.fromList(
  img.encodeJpg(
    img.Image(width: width, height: height)
      ..exif.gpsIfd.setGpsLocation(latitude: 40.7829, longitude: -73.9654)
      ..exif.imageIfd.make = hiddenCamera,
  ),
);

/// [jpeg] with [segments] after its start marker, and [tail] after its end.
Uint8List _withSegments(
  List<int> jpeg,
  List<int> segments, [
  List<int> tail = const [],
]) => Uint8List.fromList([
  ...jpeg.take(2),
  ...segments,
  ...jpeg.skip(2),
  ...tail,
]);

/// Whether [payload], an APP2 segment's, holds a part of a colour profile.
bool _profilePart(List<int> payload) =>
    payload.length > 12 &&
    latin1.decode(payload.sublist(0, 12)) == 'ICC_PROFILE\x00';

/// That [jpeg] is a JPEG of its pixels and [profile] only: before its
/// picture only its JFIF header, what draws it and [profile]'s APP2
/// segments (no other APP1 to APP15, no comment), no EXIF, the colour
/// profile the image package reads exactly [profile] (none when null),
/// nothing after its end marker, and none of [_details] anywhere.
void _expectPixelsOnly(Uint8List jpeg, {Uint8List? profile}) {
  expect(jpeg.sublist(0, 3), [0xFF, 0xD8, 0xFF]);
  final (segments, scan) = jpegParts(jpeg);
  expect(segments.first.$1, 0xE0, reason: 'its JFIF header first');
  expect([
    for (final (marker, payload) in segments)
      if (((marker >= 0xE1 && marker <= 0xEF) || marker == 0xFE) &&
          !(profile != null && marker == 0xE2 && _profilePart(payload)))
        marker.toRadixString(16),
  ], isEmpty);
  expect(
    scan.offsetInBytes + scan.length,
    jpeg.offsetInBytes + jpeg.length,
    reason: 'nothing after its end',
  );
  expect(img.decodeJpgExif(jpeg)?.isEmpty ?? true, isTrue);
  expect(profileOf(jpeg), profile);
  if (profile == null) expect(latin1.decode(jpeg), isNot(contains('ICC_')));
  final text = latin1.decode(jpeg);
  for (final detail in _details) {
    expect(text, isNot(contains(detail)), reason: detail);
  }
}

/// That [png] holds only what draws it, its header, data and end, and
/// [profile] when there is one.
void _expectPngPixelsOnly(Uint8List png, {Uint8List? profile}) {
  expect(png.sublist(0, 8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  expect(
    {for (final (type, _) in chunksOf(png, png: true)) type},
    {'IHDR', if (profile != null) 'iCCP', 'IDAT', 'IEND'},
  );
  expect(profileOf(png), profile);
  final text = latin1.decode(png);
  for (final detail in _details) {
    expect(text, isNot(contains(detail)), reason: detail);
  }
}

/// A picture of [width] by [height] of one colour, ([r], [g], [b]), with
/// [channels] channels.
img.Image _flat(
  int width,
  int height, {
  int r = 60,
  int g = 180,
  int b = 90,
  int channels = 3,
}) => img.fill(
  img.Image(width: width, height: height, numChannels: channels),
  color: img.ColorRgb8(r, g, b),
);

/// [png] with a colour profile, text, international and compressed text,
/// EXIF, a time and a C2PA chunk after its header.
Uint8List _pngWithChunks(List<int> png) {
  final exif = img.ExifData()
    ..imageIfd.make = hiddenCamera
    ..gpsIfd.setGpsLocation(latitude: 40.7829, longitude: -73.9654);
  final exifBytes = img.OutputBuffer();
  exif.write(exifBytes);
  return Uint8List.fromList([
    ...png.take(33),
    ...chunkOf('iCCP', [
      ...ascii.encode('stand-in'),
      0,
      0,
      ...ZLibEncoder().encodeBytes(ascii.encode('ICC_PROFILE profile')),
    ], png: true),
    ...chunkOf('tEXt', [
      ...ascii.encode('Location'),
      0,
      ...ascii.encode('GPS $hiddenPlace'),
    ], png: true),
    ...chunkOf('iTXt', [
      ...ascii.encode('XML:com.adobe.xmp'),
      0, 0, 0, 0, 0, //
      ...utf8.encode('<x:xmpmeta>New York</x:xmpmeta>'),
    ], png: true),
    ...chunkOf('zTXt', [
      ...ascii.encode('Author'),
      0,
      0,
      ...ZLibEncoder().encodeBytes(ascii.encode(hiddenAuthor)),
    ], png: true),
    ...chunkOf('eXIf', exifBytes.getBytes(), png: true),
    ...chunkOf('tIME', [0x07, 0xea, 11, 26, 20, 30, 0], png: true),
    ...chunkOf('caBX', ascii.encode('c2pa claim'), png: true),
    ...png.skip(33),
  ]);
}

/// [gifWithDetails] tagged with [profile] as a GIF holds one, which the
/// image package's GIF decoder skips: an ICCRGBG1012 application extension
/// before its frames, the profile in sub-blocks of at most 255 bytes.
Uint8List _gifTagged(Uint8List profile) {
  final gif = gifWithDetails();
  final colours = gif[10] & 0x80 != 0 ? 3 << ((gif[10] & 7) + 1) : 0;
  final head = 13 + colours;
  return Uint8List.fromList([
    ...gif.take(head),
    0x21,
    0xff,
    11,
    ...ascii.encode('ICCRGBG1012'),
    for (var at = 0; at < profile.length; at += 255) ...[
      (profile.length - at).clamp(0, 255),
      ...profile.skip(at).take(255),
    ],
    0,
    ...gif.skip(head),
  ]);
}

/// Answers `chat_image_thumbnail` with [made], as the phone would, and
/// records what it was asked.
List<MethodCall> _phoneMakes(Uint8List made) {
  final calls = <MethodCall>[];
  const channel = MethodChannel('chat_image_thumbnail');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    calls.add(call);
    return made;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  return calls;
}

/// A JPEG as a phone's decoder makes one: JFIF, with what the phone's own
/// encoder writes (here a colour profile and a small EXIF of its own), at
/// [width] by [height].
Uint8List _phoneJpeg(int width, int height) {
  final picture = img.Image(width: width, height: height)
    ..exif.exifIfd[0xA002] = img.IfdValueShort(width)
    ..iccProfile = img.IccProfile(
      'phone',
      img.IccProfileCompression.none,
      Uint8List.fromList(utf8.encode('the phone encoder profile')),
    );
  return Uint8List.fromList(img.encodeJpg(picture, quality: 90));
}

class _OversizedFile extends XFile {
  _OversizedFile(super.path);

  @override
  Future<int> length() async => chatImageBytesLimit + 1;

  @override
  Future<Uint8List> readAsBytes() =>
      throw StateError('Oversized originals must not be read into Dart memory');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('a photo Chat and the Workshop must make again is its pixels only', () {
    test('a JPEG over 2048 px with EXIF (GPS, orientation 6), XMP, a '
        'profile, IPTC, a comment, a C2PA record and a motion photo\'s '
        'video, turned upright', () {
      final original = _withSegments(_fixture('gps_wide.jpg'), c2paSegments(), [
        ...u32(24),
        ...ascii.encode('ftypmp42 $hiddenPlace!!'),
      ]);
      expect(latin1.decode(original), contains('c2pa'));
      // Made again for its size alone (PHOTO-DETAILS-UNREAD B).
      expect(original.length, lessThan(visionImageBytesLimit));

      final sent = normalizeChatImage(original);

      // Its sRGB profile stays (COLOUR-PROFILE B).
      _expectPixelsOnly(sent, profile: profileOf(original));
      // 2100 x 300 stored, shown turned by orientation 6, then 2048 long.
      final picture = img.decodeJpg(sent)!;
      expect(picture.height, 2048);
      expect(picture.width, closeTo(293, 1));
      // The red block, stored top-left, is shown top-right.
      final corner = picture.getPixel(picture.width - 5, 5);
      expect(
        [corner.r, corner.g, corner.b],
        [greaterThan(200), lessThan(60), lessThan(60)],
      );
    });

    test('a PNG over 2048 px with EXIF, XMP, text, compressed text, a time '
        'and a profile', () {
      final original = _fixture('gps_wide.png');
      final sent = normalizeChatImage(original);
      _expectPixelsOnly(sent, profile: profileOf(original));
      // A PNG is shown as stored (Buddy turns only JPEG and WebP).
      final picture = img.decodeJpg(sent)!;
      expect(picture.width, 2048);
      expect(picture.height, closeTo(293, 1));
    });

    test('a WebP over 2048 px with EXIF (orientation 6), XMP and a '
        'profile, turned upright', () {
      final original = _fixture('gps_wide.webp');
      final sent = normalizeChatImage(original);
      _expectPixelsOnly(sent, profile: profileOf(original));
      final picture = img.decodeJpg(sent)!;
      expect(picture.width, closeTo(293, 1));
      expect(picture.height, 2048);
    });

    test('a GIF with XMP and a comment', () {
      _expectPixelsOnly(normalizeChatImage(gifWithDetails()));
    });

    test('a JPEG within 2048 px but over 3.75 MB', () {
      final picture = img.Image(width: 64, height: 48)
        ..exif.gpsIfd.setGpsLocation(latitude: 40.7829, longitude: -73.9654)
        ..exif.imageIfd.make = hiddenCamera;
      final large = _withSegments(img.encodeJpg(picture), _heavy);
      expect(large.length, greaterThan(visionImageBytesLimit));

      final sent = normalizeChatImage(large);

      _expectPixelsOnly(sent);
      expect(img.decodeJpg(sent)!.width, 64);
    });

    // PHOTO-DETAILS-UNREAD B (owner, 2026-11-27): 2048 px is the most a
    // photo that goes as it is may have on its longer side.
    test('a JPEG of 2049 px becomes one of at most 2048 px', () {
      for (final (width, height) in [(2049, 40), (40, 2049)]) {
        final wide = _gpsJpeg(width, height);
        expect(img.decodeJpgExif(wide)?.gpsIfd.gpsLatitude, isNotNull);
        expect(wide.length, lessThan(visionImageBytesLimit));

        final sent = normalizeChatImage(wide);

        _expectPixelsOnly(sent);
        final made = img.decodeJpg(sent)!;
        expect(
          [made.width, made.height],
          width > height ? [2048, 40] : [40, 2048],
          reason: '$width x $height',
        );
      }
    });

    test('a photo every model takes still goes byte for byte, every detail '
        'in it', () {
      for (final bytes in [
        _withSegments(_fixture('gps_small.jpg'), c2paSegments()),
        pngWithDetails(),
        webpWithDetails(),
        // Exactly 2048 px on its longer side (PHOTO-DETAILS-UNREAD B).
        _gpsJpeg(2048, 40),
        _gpsJpeg(40, 2048),
        Uint8List.fromList(img.encodePng(img.Image(width: 2048, height: 4))),
      ]) {
        expect(normalizeChatImage(bytes), same(bytes));
      }
    });
  });

  // PHOTO-DETAILS-UNREAD B (owner, 2026-11-27, reversing PHOTO-ASIS-SIZE
  // B): a photo goes as it is only up to 2048 px and 3.75 MB, as a model is
  // given a photo's pixels, not its details. So a camera's photo is made
  // again at 2048 px: its colour profile stays (COLOUR-PROFILE B), its
  // place, time and camera go.
  group('a camera\'s photo is made again at 2048 px', () {
    test('the sample is a camera\'s photo with its place, XMP and colour '
        'profile', () {
      final picture = img.decodeJpg(cameraPhoto)!;
      expect((picture.width, picture.height), (4000, 3000));
      expect(cameraPhoto.length, greaterThanOrEqualTo(2621440));
      expect(cameraPhoto.length, lessThanOrEqualTo(visionImageBytesLimit));
      expect(img.decodeJpgExif(cameraPhoto)?.gpsIfd.gpsLatitude, isNotNull);
      expect(latin1.decode(cameraPhoto), contains('http://ns.adobe.com/xap'));
      expect(profileOf(cameraPhoto), adobeRgbProfile);
    });

    test('a JPEG of 4000 x 3000 px and 2.5 MB becomes one of 2048 px with '
        'its colour profile and no EXIF', () {
      final sent = normalizeChatImage(cameraPhoto);

      _expectPixelsOnly(sent, profile: adobeRgbProfile);
      final made = img.decodeJpg(sent)!;
      expect((made.width, made.height), (2048, 1536));
    });

    test('on a phone too, made by Buddy, with nothing asked of the '
        'phone', () async {
      final calls = _phoneMakes(_phoneJpeg(8, 8));

      final bytes = await readChatImage(XFile.fromData(cameraPhoto));

      expect(calls, isEmpty);
      _expectPixelsOnly(bytes, profile: adobeRgbProfile);
      final made = img.decodeJpg(bytes)!;
      expect((made.width, made.height), (2048, 1536));
    });
  });

  group('a phone\'s JPEG goes as the phone made it, nothing copied in', () {
    test('a HEIC Buddy can\'t read, made a JPEG by the phone', () async {
      final directory = await Directory.systemTemp.createTemp('nocopy-heic-');
      addTearDown(() => directory.delete(recursive: true));
      final heic = heicWithDetails();
      final file = File('${directory.path}/IMG_0001.HEIC')
        ..writeAsBytesSync(heic);
      final made = _phoneJpeg(1536, 2048);
      final calls = _phoneMakes(made);

      final bytes = await readChatImage(XFile(file.path));

      expect(calls.single.arguments, {
        'path': file.path,
        'maxDimension': 2048,
        'quality': 90,
      });
      expect(bytes, made);
      expect(latin1.decode(bytes), isNot(contains('Harlem HEIC')));
      expect(img.decodeJpgExif(bytes)?.imageIfd.make, isNull);
    });

    test('a JPEG over 10 MB, made smaller by the phone', () async {
      final directory = await Directory.systemTemp.createTemp('nocopy-big-');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/photo.jpg')
        ..writeAsBytesSync(
          _withSegments(_fixture('gps_wide.jpg'), c2paSegments()),
        );
      final made = _phoneJpeg(293, 2048);
      _phoneMakes(made);

      final bytes = await readChatImage(_OversizedFile(file.path));

      expect(bytes, made);
      expect(img.decodeJpgExif(bytes)?.gpsIfd.gpsLatitude, isNull);
    });

    test('a picture within the limits still goes byte for byte', () async {
      final picked = _withSegments(_fixture('gps_small.jpg'), c2paSegments());
      final calls = _phoneMakes(_phoneJpeg(8, 8));

      final bytes = await readChatImage(XFile.fromData(picked));

      expect(bytes, picked);
      expect(calls, isEmpty);
    });
  });

  group('OCR Vision\'s fitted picture is its pixels only', () {
    test('a JPEG over 8000 px with EXIF (GPS, camera), a stand-in profile '
        'that is no ICC profile, XMP, IPTC, a comment and a C2PA '
        'record', () {
      final picture = img.Image(width: 8001, height: 2)
        ..exif.gpsIfd.setGpsLocation(latitude: 40.7829, longitude: -73.9654)
        ..exif.imageIfd.make = hiddenCamera
        ..iccProfile = img.IccProfile(
          'icc',
          img.IccProfileCompression.none,
          Uint8List.fromList(utf8.encode('a stand-in profile')),
        );
      final original = _withSegments(img.encodeJpg(picture), [
        ...jpegSegment(0xE1, [
          ...ascii.encode('http://ns.adobe.com/xap/1.0/\x00'),
          ...utf8.encode('<x:xmpmeta>New York</x:xmpmeta>'),
        ]),
        ...jpegSegment(0xED, ascii.encode('Photoshop 3.0\x008BIM New York')),
        ...jpegSegment(0xFE, ascii.encode('$hiddenCamera comment')),
        ...c2paSegments(),
      ]);
      expect(img.decodeJpgExif(original)?.gpsIfd.gpsLatitude, isNotNull);
      expect(img.decodeImage(original)!.iccProfile, isNotNull);

      final fitted = fitVisionImage(original);

      _expectPixelsOnly(fitted);
      expect(img.decodeJpg(fitted)!.width, 8000);
    });

    test('a JPEG over 3.75 MB within 8000 px, turned upright', () {
      final picture = img.Image(width: 64, height: 32)
        ..exif.gpsIfd.setGpsLocation(latitude: 40.7829, longitude: -73.9654)
        ..exif.imageIfd.orientation = 6
        ..exif.imageIfd.make = hiddenCamera;
      final note = List<int>.filled(60000, 0x41);
      final large = _withSegments(img.encodeJpg(picture), [
        for (var i = 0; i < 70; i++) ...jpegSegment(0xFE, note),
      ]);
      expect(large.length, greaterThan(visionImageBytesLimit));

      final fitted = fitVisionImage(large);

      _expectPixelsOnly(fitted);
      final decoded = img.decodeJpg(fitted)!;
      expect((decoded.width, decoded.height), (32, 64));
    });

    test('a PNG over 8000 px keeps no text, EXIF, time, other chunk or '
        'stand-in profile that is no ICC profile', () {
      final original = _pngWithChunks(
        img.encodePng(img.Image(width: 8001, height: 2)),
      );
      expect(img.decodePng(original)!.textData, isNotEmpty);

      final fitted = fitVisionImage(original);

      _expectPngPixelsOnly(fitted);
      expect(img.decodePng(fitted)!.width, 8000);
    });

    test('a picture within the limits still goes byte for byte', () {
      for (final bytes in [
        _withSegments(_fixture('gps_small.jpg'), c2paSegments()),
        pngWithDetails(),
      ]) {
        expect(fitVisionImage(bytes), same(bytes));
      }
    });
  });

  // COLOUR-PROFILE B (owner, 2026-11-27): a picture Buddy makes again keeps
  // the original's colour profile and nothing else, so it looks as the
  // photo does. The image package decodes without converting colours, so
  // the remade pixels are still the profile's.
  group('a remade picture keeps its colour profile only', () {
    test('profiles as cameras and iPhones save them', () {
      for (final profile in [adobeRgbProfile, displayP3Profile]) {
        expect(latin1.decode(profile.sublist(16, 20)), 'RGB ');
        expect(latin1.decode(profile.sublist(36, 40)), 'acsp');
      }
    });

    test('a JPEG over 3.75 MB tagged Adobe RGB, with EXIF (GPS, camera), '
        'XMP, IPTC, a comment and a C2PA record', () {
      final picture = tagged(_flat(64, 48), adobeRgbProfile)
        ..exif.gpsIfd.setGpsLocation(latitude: 40.7829, longitude: -73.9654)
        ..exif.imageIfd.make = hiddenCamera;
      final original = _withSegments(img.encodeJpg(picture), [
        ...jpegSegment(0xE1, [
          ...ascii.encode('http://ns.adobe.com/xap/1.0/\x00'),
          ...utf8.encode('<x:xmpmeta>New York</x:xmpmeta>'),
        ]),
        ...jpegSegment(0xED, ascii.encode('Photoshop 3.0\x008BIM New York')),
        ...c2paSegments(),
        ..._heavy,
      ]);
      expect(profileOf(original), adobeRgbProfile);

      final sent = normalizeChatImage(original);

      _expectPixelsOnly(sent, profile: adobeRgbProfile);
    });

    test('its pixels keep the photo\'s colour numbers, which the profile '
        'describes', () {
      final original = img.encodePng(tagged(_flat(2049, 8), adobeRgbProfile));

      final sent = normalizeChatImage(original);

      _expectPixelsOnly(sent, profile: adobeRgbProfile);
      final pixel = img.decodeJpg(sent)!.getPixel(1000, 1);
      expect(pixel.r, closeTo(60, 4));
      expect(pixel.g, closeTo(180, 4));
      expect(pixel.b, closeTo(90, 4));
    });

    test('a PNG over 2048 px tagged Display P3 becomes a JPEG with it', () {
      final original = Uint8List.fromList(
        img.encodePng(tagged(_flat(8, 2049), displayP3Profile)),
      );
      final withText = Uint8List.fromList([
        ...original.take(33),
        ...chunkOf('tEXt', [
          ...ascii.encode('Location'),
          0,
          ...ascii.encode('GPS $hiddenPlace'),
        ], png: true),
        ...original.skip(33),
      ]);

      final sent = normalizeChatImage(withText);

      _expectPixelsOnly(sent, profile: displayP3Profile);
      expect(img.decodeJpg(sent)!.height, 2048);
    });

    // A GIF is always made a JPEG, as Gemini doesn't take it; its colour
    // profile is in an ICCRGBG1012 extension the image package skips.
    test('a GIF tagged Adobe RGB, with XMP and a comment, becomes a JPEG '
        'with that profile: in Chat and the Workshop, and on a phone (Draw '
        'too) by Buddy', () async {
      final original = _gifTagged(adobeRgbProfile);
      expect(profileOf(original), isNull);
      expect(img.decodeGif(original)!.numFrames, 1);

      _expectPixelsOnly(normalizeChatImage(original), profile: adobeRgbProfile);

      final calls = _phoneMakes(_phoneJpeg(8, 8));
      final bytes = await readChatImage(XFile.fromData(original));
      expect(calls, isEmpty);
      _expectPixelsOnly(bytes, profile: adobeRgbProfile);
    });

    test('a GIF tagged with a profile for other pixels (CMYK) becomes a '
        'JPEG without it', () {
      _expectPixelsOnly(normalizeChatImage(_gifTagged(cmykProfile)));
    });

    test('a camera\'s photo over 3.75 MB, made smaller on a phone by '
        'Buddy', () async {
      final heavy = _withSegments(cameraPhoto, _heavy);
      expect(heavy.length, inInclusiveRange(visionImageBytesLimit, 10 << 20));
      final calls = _phoneMakes(_phoneJpeg(8, 8));

      final sent = await readChatImage(XFile.fromData(heavy));

      expect(calls, isEmpty);
      _expectPixelsOnly(sent, profile: adobeRgbProfile);
      final made = img.decodeJpg(sent)!;
      expect((made.width, made.height), (2048, 1536));
    });

    test('OCR: a JPEG over 8000 px tagged Adobe RGB keeps it', () {
      final picture = tagged(_flat(8001, 2), adobeRgbProfile)
        ..exif.gpsIfd.setGpsLocation(latitude: 40.7829, longitude: -73.9654);
      final original = Uint8List.fromList(img.encodeJpg(picture));

      final fitted = fitVisionImage(original);

      _expectPixelsOnly(fitted, profile: adobeRgbProfile);
      expect(img.decodeJpg(fitted)!.width, 8000);
    });

    test('OCR: a PNG over 8000 px tagged Display P3 keeps it as its only '
        'chunk besides the picture', () {
      final original = _pngWithChunks(
        img.encodePng(tagged(_flat(8001, 2), displayP3Profile)),
      );

      final fitted = fitVisionImage(original);

      _expectPngPixelsOnly(fitted, profile: displayP3Profile);
    });

    test('an original without a profile gets none', () {
      final jpeg = Uint8List.fromList(img.encodeJpg(_flat(8001, 2)));
      final png = Uint8List.fromList(img.encodePng(_flat(8001, 2)));
      for (final sent in [
        normalizeChatImage(jpeg),
        normalizeChatImage(png),
        fitVisionImage(jpeg),
      ]) {
        _expectPixelsOnly(sent);
      }
      _expectPngPixelsOnly(fitVisionImage(png));
    });

    test('a profile for other pixels is left out: CMYK, or grey in a '
        'JPEG; grey stays in a PNG', () {
      final cmyk = Uint8List.fromList(
        img.encodeJpg(tagged(_flat(8001, 2), cmykProfile)),
      );
      expect(profileOf(cmyk), cmykProfile);
      _expectPixelsOnly(normalizeChatImage(cmyk));
      _expectPixelsOnly(fitVisionImage(cmyk));

      final grey = Uint8List.fromList(
        img.encodePng(tagged(_flat(8001, 2, channels: 1), greyProfile)),
      );
      expect(profileOf(grey), greyProfile);
      _expectPixelsOnly(normalizeChatImage(grey));
      _expectPngPixelsOnly(fitVisionImage(grey), profile: greyProfile);
      // An RGB profile on grey pixels doesn't describe them.
      final mismatched = Uint8List.fromList(
        img.encodePng(tagged(_flat(8001, 2, channels: 1), adobeRgbProfile)),
      );
      _expectPngPixelsOnly(fitVisionImage(mismatched));
      // Nor does a block that only looks like one, without ICC's 'acsp'.
      final fake = Uint8List.fromList(adobeRgbProfile)
        ..setRange(36, 40, ascii.encode('xxxx'));
      final forged = Uint8List.fromList(
        img.encodeJpg(tagged(_flat(8001, 2), fake)),
      );
      expect(profileOf(forged), fake);
      _expectPixelsOnly(normalizeChatImage(forged));
    });
  });

  test('a pasted picture made a PNG is its pixels only, turned upright', () {
    final picture = img.Image(width: 40, height: 10)
      ..exif.imageIfd.orientation = 6
      ..exif.imageIfd.make = hiddenCamera;
    final tiff = img.encodeTiff(picture);
    expect(img.decodeTiff(tiff)!.exif.imageIfd.orientation, 6);

    final png = pastedPictureAsPng(tiff);

    _expectPngPixelsOnly(png);
    final decoded = img.decodePng(png)!;
    expect((decoded.width, decoded.height), (10, 40));
  });
}
