import 'dart:convert';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'hidden_details_samples.dart';

/// [value] as an ICC s15Fixed16Number.
List<int> _s15(double value) {
  final fixed = (value * 65536).round();
  return [
    fixed >> 24 & 0xff,
    fixed >> 16 & 0xff,
    fixed >> 8 & 0xff,
    fixed & 0xff,
  ];
}

/// An ICC XYZType of [x], [y] and [z].
List<int> _xyz(double x, double y, double z) => [
  ...ascii.encode('XYZ '),
  0, 0, 0, 0, //
  ..._s15(x),
  ..._s15(y),
  ..._s15(z),
];

/// An ICC version 2 textDescriptionType naming [text].
List<int> _desc(String text) => [
  ...ascii.encode('desc'),
  0, 0, 0, 0, //
  ...u32(text.length + 1),
  ...ascii.encode(text),
  0,
  ...u32(0),
  ...u32(0),
  0, 0, 0, //
  ...List<int>.filled(67, 0),
];

/// An ICC curveType of one [gamma].
List<int> _gamma(double gamma) => [
  ...ascii.encode('curv'),
  0, 0, 0, 0, //
  ...u32(1),
  ...u16((gamma * 256).round()),
];

/// The sRGB curve as an ICC parametricCurveType (function 3).
List<int> _srgbCurve() => [
  ...ascii.encode('para'),
  0, 0, 0, 0, //
  ...u16(3),
  0, 0, //
  ..._s15(2.4),
  ..._s15(1 / 1.055),
  ..._s15(0.055 / 1.055),
  ..._s15(1 / 12.92),
  ..._s15(0.04045),
];

/// An ICC profile (version 2.1) of [deviceClass] for [colourSpace] pixels
/// with [tags], each a signature and its data; tags with the same data
/// share it.
Uint8List _profile(
  String deviceClass,
  String colourSpace,
  String connection,
  List<(String, List<int>)> tags,
) {
  final table = <List<int>>[];
  final data = <int>[];
  final placed = <String, int>{};
  final dataStart = 128 + 4 + 12 * tags.length;
  for (final (signature, bytes) in tags) {
    final key = base64.encode(bytes);
    final offset = placed.putIfAbsent(key, () {
      final at = dataStart + data.length;
      data.addAll(bytes);
      while (data.length % 4 != 0) {
        data.add(0);
      }
      return at;
    });
    table.add([
      ...ascii.encode(signature),
      ...u32(offset),
      ...u32(bytes.length),
    ]);
  }
  final size = dataStart + data.length;
  return Uint8List.fromList([
    ...u32(size),
    0, 0, 0, 0, // preferred CMM
    0x02, 0x10, 0, 0, // version 2.1
    ...ascii.encode(deviceClass),
    ...ascii.encode(colourSpace),
    ...ascii.encode(connection),
    ...u16(2026), ...u16(11), ...u16(27), ...u16(0), ...u16(0), ...u16(0),
    ...ascii.encode('acsp'),
    ...List<int>.filled(24, 0), // platform, flags, maker, model, attributes
    0, 0, 0, 0, // perceptual
    ..._s15(0.9642), ..._s15(1), ..._s15(0.8249), // D50
    ...List<int>.filled(48, 0), // creator, ID, reserved
    ...u32(tags.length),
    for (final entry in table) ...entry,
    ...data,
  ]);
}

/// A display profile for RGB pixels with the D50 colorants [red], [green]
/// and [blue] and the tone curve [curve], as Skia reads one.
Uint8List _rgbProfile(
  String description,
  List<double> red,
  List<double> green,
  List<double> blue,
  List<int> curve,
) => _profile('mntr', 'RGB ', 'XYZ ', [
  ('desc', _desc(description)),
  ('wtpt', _xyz(0.9642, 1, 0.8249)),
  ('rXYZ', _xyz(red[0], red[1], red[2])),
  ('gXYZ', _xyz(green[0], green[1], green[2])),
  ('bXYZ', _xyz(blue[0], blue[1], blue[2])),
  ('rTRC', curve),
  ('gTRC', curve),
  ('bTRC', curve),
]);

/// An Adobe RGB (1998) colour profile, as many cameras save photos with.
final adobeRgbProfile = _rgbProfile(
  'Adobe RGB (1998)',
  [0.6097, 0.3111, 0.0195],
  [0.2053, 0.6257, 0.0609],
  [0.1492, 0.0632, 0.7446],
  _gamma(563 / 256),
);

/// A Display P3 colour profile, as iPhones save photos with.
final displayP3Profile = _rgbProfile(
  'Display P3',
  [0.5151, 0.2412, -0.0011],
  [0.2920, 0.6922, 0.0419],
  [0.1571, 0.0666, 0.7841],
  _srgbCurve(),
);

/// A colour profile for greyscale pixels, gamma 2.2.
final greyProfile = _profile('mntr', 'GRAY', 'XYZ ', [
  ('desc', _desc('Gray Gamma 2.2')),
  ('wtpt', _xyz(0.9642, 1, 0.8249)),
  ('kTRC', _gamma(2.2)),
]);

/// A printer's colour profile for CMYK pixels (its header and name only).
final cmykProfile = _profile('prtr', 'CMYK', 'Lab ', [
  ('desc', _desc('Coated FOGRA39')),
]);

/// [picture] tagged with [profile] as the image package writes it: in a
/// JPEG's APP2 segments, or a PNG's iCCP chunk.
img.Image tagged(img.Image picture, Uint8List profile) => picture
  ..iccProfile = img.IccProfile(
    'ICC Profile',
    img.IccProfileCompression.none,
    Uint8List.fromList(profile),
  );

/// The colour profile the image package reads from [bytes], or null.
Uint8List? profileOf(Uint8List bytes) =>
    img.decodeImage(bytes)?.iccProfile?.decompressed();

/// The size of a phone camera's photo [cameraPhoto] stands for.
const cameraPhotoWidth = 4000, cameraPhotoHeight = 3000;

/// A phone camera's photo as it saves one: 4000 x 3000 px and 2.5 MB, with
/// EXIF (a GPS position, the time it was taken and the camera), XMP and an
/// Adobe RGB colour profile. Its size comes from its XMP, as a photo's
/// previews and edit history make it: a picture as many camera photos are,
/// over 2048 px and within 3.75 MB, so Buddy makes it again
/// (PHOTO-DETAILS-UNREAD B).
final Uint8List cameraPhoto = () {
  final picture = img.Image(width: cameraPhotoWidth, height: cameraPhotoHeight);
  img.fillRect(
    picture,
    x1: 0,
    y1: 0,
    x2: cameraPhotoWidth ~/ 2,
    y2: cameraPhotoHeight,
    color: img.ColorRgb8(60, 180, 90),
  );
  picture.exif.gpsIfd.setGpsLocation(latitude: 40.7829, longitude: -73.9654);
  picture.exif.imageIfd.make = hiddenCamera;
  picture.exif.imageIfd['DateTime'] = img.IfdValueAscii('2026:11:26 20:30:00');
  final encoded = img.encodeJpg(
    tagged(picture, adobeRgbProfile),
    quality: 90,
    chroma: img.JpegChroma.yuv420,
  );
  final xmp = jpegSegment(0xe1, [
    ...ascii.encode('http://ns.adobe.com/xap/1.0/\x00'),
    ...utf8.encode('<x:xmpmeta>taken in New York, 2026-11-26</x:xmpmeta>'),
  ]);
  const target = 2621440; // 2.5 MB
  final filler = <int>[];
  final note = [
    ...ascii.encode('http://ns.adobe.com/xmp/extension/\x00'),
    ...List<int>.filled(60000, 0x20),
  ];
  while (encoded.length + xmp.length + filler.length < target) {
    filler.addAll(jpegSegment(0xe1, note));
  }
  return Uint8List.fromList([
    ...encoded.take(2),
    ...xmp,
    ...filler,
    ...encoded.skip(2),
  ]);
}();
