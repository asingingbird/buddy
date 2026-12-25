// Sample files with hidden details where cameras, phones and apps write
// them, built here so each test knows exactly what they hold (DATA-59).

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:image/image.dart' as img;

/// The place, time and camera every sample hides.
const hiddenPlace = '40.7829';
const hiddenTime = '20261126';
const hiddenCamera = 'PrivateCam';
const hiddenAuthor = 'Jane Q. Example';

/// Whether [bytes] hold [text], as Latin-1 or UTF-16 (big-endian, as PDF's
/// hex strings hold it).
bool holds(List<int> bytes, String text) {
  bool find(List<int> needle) {
    outer:
    for (var i = 0; i + needle.length <= bytes.length; i++) {
      for (var j = 0; j < needle.length; j++) {
        if (bytes[i + j] != needle[j]) continue outer;
      }
      return true;
    }
    return false;
  }

  final hex = [
    for (final unit in text.codeUnits) unit.toRadixString(16).padLeft(4, '0'),
  ].join();
  return find(latin1.encode(text)) ||
      find([
        for (final unit in text.codeUnits) ...[unit >> 8, unit & 0xff],
      ]) ||
      find(ascii.encode(hex)) ||
      find(ascii.encode(hex.toUpperCase()));
}

/// Which of the hidden details [bytes] still hold.
List<String> detailsIn(List<int> bytes) => [
  for (final text in [
    hiddenPlace,
    hiddenTime,
    hiddenCamera,
    hiddenAuthor,
    '2026:11:26',
    '2026-11-26',
    'New York',
  ])
    if (holds(bytes, text)) text,
];

List<int> u32(int value) => [
  value >> 24 & 0xff,
  value >> 16 & 0xff,
  value >> 8 & 0xff,
  value & 0xff,
];

List<int> u16(int value) => [value >> 8 & 0xff, value & 0xff];

// --- Pictures ---

/// A JPEG segment with [marker] holding [payload].
List<int> jpegSegment(int marker, List<int> payload) => [
  0xff,
  marker,
  ...u16(payload.length + 2),
  ...payload,
];

/// The JUMBF type a C2PA manifest store's description box names: "c2pa",
/// then ISO's suffix.
const c2paType = [
  0x63, 0x32, 0x70, 0x61, 0x00, 0x11, 0x00, 0x10, //
  0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71,
];

/// A JUMBF box as a JPEG carries it, in APP11 segments (ISO 18477-3): each
/// "JP", the box's instance number [instance], the packet's sequence number,
/// then the box's LBox and TBox ("jumb"), and the next part of its content.
/// The content is a description box ("jumd") naming [type] and [label],
/// then a stand-in content box holding [content], split over [packets]
/// segments. [c2paSegments] is a C2PA manifest store (content credentials).
List<int> jumbfSegments({
  required int instance,
  required List<int> type,
  required String label,
  required String content,
  int packets = 2,
}) {
  final labelBytes = [...utf8.encode(label), 0];
  final description = [
    ...u32(8 + 16 + 1 + labelBytes.length),
    ...ascii.encode('jumd'),
    ...type,
    0x03, // requestable, with a label
    ...labelBytes,
  ];
  final body = [
    ...description,
    ...u32(8 + utf8.encode(content).length),
    ...ascii.encode('cbor'),
    ...utf8.encode(content),
  ];
  final size = 8 + body.length;
  // The first packet holds the whole description box.
  final first =
      description.length + (body.length - description.length) ~/ packets;
  final cuts = [
    0,
    first,
    for (var p = 2; p < packets; p++)
      first + (body.length - first) * (p - 1) ~/ (packets - 1),
    body.length,
  ];
  return [
    for (var p = 0; p < packets; p++)
      ...jpegSegment(0xeb, [
        ...ascii.encode('JP'),
        ...u16(instance),
        ...u32(p + 1),
        ...u32(size),
        ...ascii.encode('jumb'),
        ...body.sublist(cuts[p], cuts[p + 1]),
      ]),
  ];
}

/// A C2PA manifest store (content credentials) in two APP11 segments.
List<int> c2paSegments({int instance = 1}) => jumbfSegments(
  instance: instance,
  type: c2paType,
  label: 'c2pa',
  content: 'c2pa claim made 2026-11-26',
);

/// The 64x48 picture the samples hold.
img.Image samplePicture() {
  final picture = img.Image(width: 64, height: 48);
  for (var y = 0; y < 48; y++) {
    for (var x = 0; x < 64; x++) {
      picture.setPixelRgb(x, y, x * 4, y * 5, (x + y) * 2);
    }
  }
  return picture;
}

/// A camera's JPEG: EXIF with a GPS position, capture time, make and model
/// and orientation 6, then XMP, IPTC, C2PA, MPF, a comment and a colour
/// profile and Adobe's transform segment, and a motion photo's video after
/// the picture's end.
Uint8List jpegWithDetails() {
  final picture = samplePicture();
  picture.exif.gpsIfd.setGpsLocation(latitude: 40.7829, longitude: -73.9654);
  picture.exif.imageIfd.orientation = 6;
  picture.exif.imageIfd.make = hiddenCamera;
  picture.exif.imageIfd.model = 'Model 9';
  picture.exif.imageIfd['DateTime'] = img.IfdValueAscii('2026:11:26 20:30:00');
  final encoded = img.encodeJpg(picture, quality: 90);
  // Where the camera's scan starts: the segments go before it.
  var scan = 2;
  while (encoded[scan + 1] != 0xda) {
    scan += 2 + ((encoded[scan + 2] << 8) | encoded[scan + 3]);
  }
  return Uint8List.fromList([
    ...encoded.take(2),
    ...jpegSegment(0xe2, [
      ...ascii.encode('ICC_PROFILE\x00'),
      1,
      1,
      ...ascii.encode('a stand-in colour profile'),
    ]),
    ...jpegSegment(0xee, [...ascii.encode('Adobe'), 0, 100, 0, 0, 0, 0, 1]),
    ...encoded.sublist(2, scan),
    ...jpegSegment(0xe1, [
      ...ascii.encode('http://ns.adobe.com/xap/1.0/\x00'),
      ...utf8.encode('<x:xmpmeta>GPS $hiddenPlace at 2026-11-26</x:xmpmeta>'),
    ]),
    ...jpegSegment(0xed, [
      ...ascii.encode('Photoshop 3.0\x008BIM'),
      ...ascii.encode('City: New York'),
    ]),
    ...c2paSegments(),
    ...jpegSegment(0xe2, [...ascii.encode('MPF\x00'), 0, 0, 0, 0]),
    ...jpegSegment(0xfe, ascii.encode('$hiddenCamera comment')),
    ...encoded.sublist(scan),
    // A motion photo's video, after the picture.
    ...u32(24), ...ascii.encode('ftypmp42 $hiddenPlace!!'),
  ]);
}

/// The segments of a JPEG up to its first scan, as (marker, payload), and
/// the bytes from that scan to its end marker.
(List<(int, Uint8List)>, Uint8List) jpegParts(Uint8List bytes) {
  final segments = <(int, Uint8List)>[];
  var at = 2;
  while (at + 4 <= bytes.length) {
    final marker = bytes[at + 1];
    final length = (bytes[at + 2] << 8) | bytes[at + 3];
    if (marker == 0xda) {
      // A literal FF in a scan is followed by 00, so the first FFD9 ends it.
      var end = at;
      while (!(bytes[end] == 0xff && bytes[end + 1] == 0xd9)) {
        end++;
      }
      return (segments, Uint8List.sublistView(bytes, at, end + 2));
    }
    segments.add((
      marker,
      Uint8List.sublistView(bytes, at + 4, at + 2 + length),
    ));
    at += 2 + length;
  }
  throw StateError('no scan');
}

/// A PNG or a RIFF chunk of [type] holding [data].
Uint8List chunkOf(String type, List<int> data, {required bool png}) {
  final length = ByteData(4)
    ..setUint32(0, data.length, png ? Endian.big : Endian.little);
  final body = [...ascii.encode(type), ...data];
  final crc = ByteData(4)..setUint32(0, getCrc32(body));
  return Uint8List.fromList([
    if (png) ...length.buffer.asUint8List(),
    ...ascii.encode(type),
    if (!png) ...length.buffer.asUint8List(),
    ...data,
    if (png) ...crc.buffer.asUint8List(),
    if (!png && data.length.isOdd) 0,
  ]);
}

/// A PNG with its place in a text chunk, XMP in an international text
/// chunk, a compressed author, EXIF with a GPS position, a time, a C2PA
/// manifest, a colour profile and the bytes a tool left after its end.
Uint8List pngWithDetails() {
  final png = img.encodePng(samplePicture());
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
      ...ZLibEncoder().encodeBytes(ascii.encode('profile')),
    ], png: true),
    ...chunkOf('tEXt', [
      ...ascii.encode('Location'),
      0,
      ...ascii.encode('GPS $hiddenPlace -73.9654'),
    ], png: true),
    ...chunkOf('iTXt', [
      ...ascii.encode('XML:com.adobe.xmp'),
      0,
      0,
      0,
      0,
      0,
      ...utf8.encode('<x:xmpmeta>taken 2026-11-26 in New York</x:xmpmeta>'),
    ], png: true),
    ...chunkOf('zTXt', [
      ...ascii.encode('Author'),
      0,
      0,
      ...ZLibEncoder().encodeBytes(ascii.encode(hiddenAuthor)),
    ], png: true),
    ...chunkOf('eXIf', exifBytes.getBytes(), png: true),
    ...chunkOf('tIME', [0x07, 0xea, 11, 26, 20, 30, 0], png: true),
    ...chunkOf('caBX', ascii.encode('c2pa $hiddenTime'), png: true),
    ...png.skip(33),
    ...ascii.encode('tail $hiddenPlace'),
  ]);
}

/// The chunks of a PNG ([png]) or a WebP, as (type, whole chunk).
List<(String, Uint8List)> chunksOf(Uint8List bytes, {required bool png}) {
  final data = ByteData.sublistView(bytes);
  final end = png ? bytes.length : data.getUint32(4, Endian.little) + 8;
  final chunks = <(String, Uint8List)>[];
  var at = png ? 8 : 12;
  while (at + 8 <= end) {
    final length = data.getUint32(
      at + (png ? 0 : 4),
      png ? Endian.big : Endian.little,
    );
    final next = at + length + (png ? 12 : 8 + length % 2);
    if (next > end) break;
    final typeAt = at + (png ? 4 : 0);
    chunks.add((
      ascii.decode(bytes.sublist(typeAt, typeAt + 4)),
      Uint8List.sublistView(bytes, at, next),
    ));
    at = next;
  }
  return chunks;
}

/// An extended WebP, the sample picture stored turned, with EXIF holding
/// orientation 6, a GPS position, a camera and a time, XMP, a colour profile
/// and a C2PA chunk.
Uint8List webpWithDetails() {
  final stored = img.copyRotate(samplePicture(), angle: -90);
  final simple = img.encodeWebP(stored);
  final exif = img.ExifData()
    ..imageIfd.orientation = 6
    ..imageIfd.make = hiddenCamera
    ..imageIfd['DateTime'] = img.IfdValueAscii('2026:11:26 20:30:00')
    ..gpsIfd.setGpsLocation(latitude: 40.7829, longitude: -73.9654);
  final exifBytes = img.OutputBuffer();
  exif.write(exifBytes);
  final w = stored.width - 1, h = stored.height - 1;
  final body = [
    ...ascii.encode('WEBP'),
    ...chunkOf('VP8X', [
      0x2c,
      0,
      0,
      0,
      w & 0xff,
      (w >> 8) & 0xff,
      (w >> 16) & 0xff,
      h & 0xff,
      (h >> 8) & 0xff,
      (h >> 16) & 0xff,
    ], png: false),
    ...chunkOf('ICCP', ascii.encode('stand-in profile'), png: false),
    ...simple.skip(12),
    ...chunkOf('EXIF', exifBytes.getBytes(), png: false),
    ...chunkOf(
      'XMP ',
      utf8.encode('<x:xmpmeta>New York 2026-11-26</x:xmpmeta>'),
      png: false,
    ),
    ...chunkOf('C2PA', ascii.encode('claim $hiddenTime'), png: false),
  ];
  final size = ByteData(4)..setUint32(0, body.length, Endian.little);
  return Uint8List.fromList([
    ...ascii.encode('RIFF'),
    ...size.buffer.asUint8List(),
    ...body,
  ]);
}

/// A looping GIF with an XMP application extension and a comment.
Uint8List gifWithDetails() {
  final gif = img.encodeGif(samplePicture());
  final colours = gif[10] & 0x80 != 0 ? 3 << ((gif[10] & 7) + 1) : 0;
  final head = 13 + colours;
  final xmp = utf8.encode('<x:xmpmeta>New York $hiddenTime</x:xmpmeta>');
  return Uint8List.fromList([
    ...gif.take(head),
    0x21,
    0xff,
    11,
    ...ascii.encode('NETSCAPE2.0'),
    3,
    1,
    0,
    0,
    0,
    0x21,
    0xff,
    11,
    ...ascii.encode('XMP DataXMP'),
    ...xmp,
    1,
    for (var i = 255; i >= 0; i--) i,
    0,
    0x21,
    0xfe,
    10,
    ...ascii.encode(hiddenCamera),
    0,
    ...gif.skip(head),
  ]);
}

// --- Videos ---

/// An ISO media box: its size, [type] and [content].
Uint8List isoBox(String type, List<int> content) => Uint8List.fromList([
  ...u32(8 + content.length),
  ...latin1.encode(type),
  ...content,
]);

/// A recorded time: 2026-11-26 12:30 UTC, in seconds since 1904.
const recorded = 3847005000;

/// A movie, track or media header with [recorded] as its creation and
/// modification times: version 0 or 1 ([wide]), then [rest].
Uint8List timedHeader(String type, List<int> rest, {bool wide = false}) =>
    isoBox(type, [
      wide ? 1 : 0,
      0,
      0,
      0,
      if (wide) ...[
        ...u32(0),
        ...u32(recorded),
        ...u32(0),
        ...u32(recorded),
      ] else ...[
        ...u32(recorded),
        ...u32(recorded),
      ],
      ...rest,
    ]);

Uint8List handler(String type) => isoBox('hdlr', [
  ...u32(0),
  ...u32(0),
  ...latin1.encode(type),
  ...List.filled(12, 0),
  ...ascii.encode('handler'),
  0,
]);

/// A track of [kind] whose samples, of [sizes], start at [offset].
Uint8List isoTrack(
  String kind,
  int offset,
  List<int> sizes, {
  bool wide = false,
  List<Uint8List> extras = const [],
}) => isoBox('trak', [
  ...timedHeader('tkhd', List.filled(72, 0)),
  ...isoBox('mdia', [
    ...timedHeader('mdhd', [
      ...u32(1000),
      if (wide) ...u32(0),
      ...u32(3000),
      ...u16(0x15c7),
      0,
      0,
    ], wide: wide),
    ...handler(kind),
    ...isoBox('minf', [
      ...isoBox('stbl', [
        ...isoBox('stsd', [...u32(0), ...u32(0)]),
        ...isoBox('stts', [...u32(0), ...u32(0)]),
        ...isoBox('stsc', [
          ...u32(0),
          ...u32(1),
          ...u32(1),
          ...u32(sizes.length),
          ...u32(1),
        ]),
        ...isoBox('stsz', [
          ...u32(0),
          ...u32(0),
          ...u32(sizes.length),
          for (final size in sizes) ...u32(size),
        ]),
        ...isoBox('stco', [...u32(0), ...u32(1), ...u32(offset)]),
      ]),
    ]),
  ]),
  for (final extra in extras) ...extra,
]);

/// The frames, the sound, a GoPro-style GPS track's samples and a
/// timecode's.
final videoFrames = Uint8List.fromList([
  for (var i = 0; i < 1500; i++) (i * 37 + 11) & 0xff,
]);
final videoSound = Uint8List.fromList([
  for (var i = 0; i < 700; i++) (i * 91 + 5) & 0xff,
]);
final gpsSample = ascii.encode('GPS5 $hiddenPlace -73.9654 ');
final gpsSamples = Uint8List.fromList([...gpsSample, ...gpsSample]);
final timecode = Uint8List.fromList(u32(0x0001E240));

/// An MP4 (or a MOV, [mov]) as a phone and an action camera record one: the
/// frames, sound, GPS track and timecode in `mdat`, then `moov` with dated
/// headers, QuickTime's place and date in user data, Apple's keyed location,
/// make and creation date, and XMP in a `uuid` box; and a preview's date.
Uint8List mp4WithDetails({bool mov = false}) {
  final ftyp = isoBox('ftyp', [
    ...latin1.encode(mov ? 'qt  ' : 'isom'),
    ...u32(512),
    ...latin1.encode(mov ? 'qt  ' : 'isomiso2mp41'),
  ]);
  final samples = [...videoFrames, ...videoSound, ...gpsSamples, ...timecode];
  final first = ftyp.length + 8;
  final gpsAt = first + videoFrames.length + videoSound.length;
  final keys = [
    'com.apple.quicktime.location.ISO6709',
    'com.apple.quicktime.make',
    'com.apple.quicktime.creationdate',
  ];
  final values = [
    '+$hiddenPlace-073.9654/',
    hiddenCamera,
    '2026-11-26T20:30:00+0800',
  ];
  return Uint8List.fromList([
    ...ftyp,
    ...isoBox('mdat', samples),
    ...isoBox('moov', [
      ...timedHeader('mvhd', List.filled(88, 0)),
      ...isoTrack(
        'vide',
        first,
        [600, 500, 400],
        wide: true,
        extras: [isoBox('udta', isoBox('name', ascii.encode('New York trip')))],
      ),
      ...isoTrack('soun', first + videoFrames.length, [350, 350]),
      ...isoTrack('meta', gpsAt, [gpsSample.length, gpsSample.length]),
      ...isoTrack('tmcd', gpsAt + gpsSamples.length, [4]),
      ...isoBox('udta', [
        ...isoBox('©xyz', [
          ...u16(18),
          ...u16(0x15c7),
          ...ascii.encode('+$hiddenPlace-073.9654/'),
        ]),
        ...isoBox('©day', [
          ...u16(10),
          ...u16(0x15c7),
          ...ascii.encode('2026-11-26'),
        ]),
      ]),
      ...isoBox('meta', [
        ...handler('mdta'),
        ...isoBox('keys', [
          ...u32(0),
          ...u32(keys.length),
          for (final key in keys) ...[
            ...u32(8 + key.length),
            ...latin1.encode('mdta'),
            ...latin1.encode(key),
          ],
        ]),
        ...isoBox('ilst', [
          for (var i = 0; i < values.length; i++)
            ...isoBox(
              String.fromCharCodes(u32(i + 1)),
              isoBox('data', [...u32(1), ...u32(0), ...utf8.encode(values[i])]),
            ),
        ]),
      ]),
      ...isoBox('uuid', [
        ...List.filled(16, 0xbe),
        ...utf8.encode('<x:xmpmeta>New York 2026-11-26</x:xmpmeta>'),
      ]),
    ]),
    if (mov)
      ...isoBox('pnot', [
        ...u32(recorded),
        ...u16(0),
        ...latin1.encode('PICT'),
        ...u16(1),
      ]),
  ]);
}

/// The boxes from [from] to [to] in [bytes], as (type, start, content, end).
List<(String, int, int, int)> isoBoxes(
  Uint8List bytes, [
  int from = 0,
  int? to,
]) {
  final end = to ?? bytes.length;
  final data = ByteData.sublistView(bytes);
  final boxes = <(String, int, int, int)>[];
  var at = from;
  while (at + 8 <= end) {
    final size = data.getUint32(at);
    if (size < 8 || at + size > end) break;
    boxes.add((
      String.fromCharCodes(bytes, at + 4, at + 8),
      at,
      at + 8,
      at + size,
    ));
    at += size;
  }
  return boxes;
}

/// The first box of [path] (types from the top) in [bytes].
(String, int, int, int)? isoFind(Uint8List bytes, List<String> path) {
  var from = 0;
  int? to;
  (String, int, int, int)? found;
  for (final type in path) {
    found = null;
    for (final box in isoBoxes(bytes, from, to)) {
      if (box.$1 == type) {
        found = box;
        break;
      }
    }
    if (found == null) return null;
    from = found.$3;
    to = found.$4;
  }
  return found;
}

/// An EBML element: [id]'s bytes, its size in [sizeLength] bytes, [data].
Uint8List ebml(int id, List<int> data, {int sizeLength = 0}) {
  final idBytes = <int>[];
  for (var v = id; v > 0; v >>= 8) {
    idBytes.insert(0, v & 0xff);
  }
  var length = sizeLength;
  if (length == 0) {
    length = 1;
    while (data.length >= (1 << (7 * length)) - 1) {
      length++;
    }
  }
  final size = <int>[];
  for (var i = 0, v = data.length; i < length; i++, v >>= 8) {
    size.insert(0, v & 0xff);
  }
  size[0] |= 0x80 >> (length - 1);
  return Uint8List.fromList([...idBytes, ...size, ...data]);
}

/// An EBML element of unknown size: [id], an all-ones size, [data].
Uint8List ebmlOpen(int id, List<int> data) {
  final idBytes = <int>[];
  for (var v = id; v > 0; v >>= 8) {
    idBytes.insert(0, v & 0xff);
  }
  return Uint8List.fromList([
    ...idBytes,
    0x01,
    0xff,
    0xff,
    0xff,
    0xff,
    0xff,
    0xff,
    0xff,
    ...data,
  ]);
}

/// The bytes of a recorded frame in the WebM.
final webmFrame = Uint8List.fromList([
  for (var i = 0; i < 300; i++) (i * 53 + 7) & 0xff,
]);

/// A WebM as a phone or ffmpeg writes one: a seek head naming the info and
/// the tags, the info with a CRC-32, its apps, date and title, a track, a
/// cluster with a frame, and tags holding where it was recorded. [open]
/// gives the segment and the cluster no size, as a live recording does.
Uint8List webmWithDetails({bool open = false}) {
  final infoRest = [
    ...ebml(0x2AD7B1, [0x0f, 0x42, 0x40]),
    ...ebml(0x4D80, ascii.encode('Lavf60.16.100')),
    ...ebml(0x5741, ascii.encode('$hiddenCamera 9 Camera')),
    ...ebml(0x4461, [...u32(0x0b2c1a00), ...u32(0x5f5e1000)]),
    ...ebml(0x7BA9, ascii.encode('New York trip')),
    ...ebml(0x7384, ascii.encode('VID_$hiddenTime.webm')),
  ];
  final crc = getCrc32(infoRest);
  final info = ebml(0x1549A966, [
    ...ebml(0xBF, [
      crc & 0xff,
      crc >> 8 & 0xff,
      crc >> 16 & 0xff,
      crc >> 24 & 0xff,
    ]),
    ...infoRest,
  ]);
  final tracks = ebml(
    0x1654AE6B,
    ebml(0xAE, [
      ...ebml(0xD7, [1]),
      ...ebml(0x73C5, [1]),
      ...ebml(0x83, [1]),
      ...ebml(0x86, ascii.encode('V_VP8')),
    ]),
  );
  final clusterBody = [
    ...ebml(0xE7, [0]),
    ...ebml(0xA3, [0x81, 0, 0, 0x80, ...webmFrame]),
  ];
  final cluster = open
      ? ebmlOpen(0x1F43B675, clusterBody)
      : ebml(0x1F43B675, clusterBody);
  final tags = ebml(
    0x1254C367,
    ebml(0x7373, [
      ...ebml(0x63C0, const []),
      ...ebml(0x67C8, [
        ...ebml(0x45A3, ascii.encode('LOCATION')),
        ...ebml(0x4487, ascii.encode('+$hiddenPlace-073.9654/')),
      ]),
    ]),
  );
  Uint8List seek(List<int> id, int position) =>
      ebml(0x4DBB, [...ebml(0x53AB, id), ...ebml(0x53AC, u32(position))]);
  final seekLength = ebml(0x114D9B74, [
    ...seek([0x15, 0x49, 0xA9, 0x66], 0),
    ...seek([0x12, 0x54, 0xC3, 0x67], 0),
  ]).length;
  final infoAt = seekLength;
  final tagsAt = infoAt + info.length + tracks.length + cluster.length;
  final seekHead = ebml(0x114D9B74, [
    ...seek([0x15, 0x49, 0xA9, 0x66], infoAt),
    ...seek([0x12, 0x54, 0xC3, 0x67], tagsAt),
  ]);
  final segmentBody = [...seekHead, ...info, ...tracks, ...cluster, ...tags];
  return Uint8List.fromList([
    ...ebml(0x1A45DFA3, [
      ...ebml(0x4282, ascii.encode('webm')),
      ...ebml(0x4287, [4]),
      ...ebml(0x4285, [2]),
    ]),
    ...open ? ebmlOpen(0x18538067, segmentBody) : ebml(0x18538067, segmentBody),
  ]);
}

// --- PDFs ---

/// Writes a PDF's objects one after another, keeping where each starts.
class PdfWriter {
  PdfWriter([List<int>? start]) {
    out.add(start ?? latin1.encode('%PDF-1.7\n%\xe2\xe3\xcf\xd3\n'));
  }

  final out = BytesBuilder();
  final offsets = <int, int>{};

  void object(int number, String body) {
    offsets[number] = out.length;
    out.add(latin1.encode('$number 0 obj\n$body\nendobj\n'));
  }

  void stream(int number, String dict, List<int> data) {
    offsets[number] = out.length;
    out
      ..add(
        latin1.encode(
          '$number 0 obj\n<< $dict /Length ${data.length} >>\nstream\n',
        ),
      )
      ..add(data)
      ..add(latin1.encode('\nendstream\nendobj\n'));
  }

  /// A classic cross-reference table for the objects written since
  /// [since], and a trailer with [trailer] and /Prev [prev].
  Uint8List finish(String trailer, {int? prev, int since = 0}) {
    final at = out.length;
    final numbers = offsets.keys.where((n) => offsets[n]! >= since).toList()
      ..sort();
    final table = StringBuffer('xref\n');
    if (prev == null) table.write('0 1\n0000000000 65535 f \n');
    for (final n in numbers) {
      table
        ..write('$n 1\n')
        ..write('${offsets[n]!.toString().padLeft(10, '0')} 00000 n \n');
    }
    final size = (offsets.keys.reduce((a, b) => a > b ? a : b)) + 1;
    table.write(
      'trailer\n<< /Size $size $trailer${prev == null ? '' : ' /Prev $prev'} >>\n'
      'startxref\n$at\n%%EOF\n',
    );
    out.add(latin1.encode(table.toString()));
    return out.toBytes();
  }
}

/// The text on the samples' pages.
const pageText = 'BT /F1 24 Tf 72 700 Td (Hello page one) Tj ET';

/// An XMP packet with the author, the place and the dates.
List<int> xmpPacket() => utf8.encode(
  '<?xpacket begin="﻿" id="W5M0MpCehiHzreSzNTczkc9d"?>'
  '<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF>'
  '<dc:creator>$hiddenAuthor</dc:creator>'
  '<xmp:CreateDate>2026-11-26T20:30:00-05:00</xmp:CreateDate>'
  '<photoshop:City>New York</photoshop:City>'
  '</rdf:RDF></x:xmpmeta><?xpacket end="w"?>',
);

/// The information dictionary every sample PDF holds: the author with
/// parentheses in it, the creator as a UTF-16 hex string, the producer, the
/// dates with their offset, a custom entry, the title in another object
/// ([titleAt]), and /Trapped, a name, which stays.
String infoDictionary(int titleAt) {
  final creator = [
    'FEFF',
    for (final unit in '$hiddenCamera Writer'.codeUnits)
      unit.toRadixString(16).padLeft(4, '0'),
  ].join();
  return '<< /Author ($hiddenAuthor \\(home\\)) /Creator <$creator> '
      '/Producer (Writer 9 on $hiddenCamera) '
      "/CreationDate (D:${hiddenTime}203000+08'00') "
      "/ModDate (D:${hiddenTime}203500+08'00') "
      '/Company (New York Office) /Title $titleAt 0 R /Trapped /False >>';
}

/// A one-page PDF as a word processor writes one, with a classic
/// cross-reference: its information dictionary, a document XMP stream, and a
/// JPEG picture with EXIF and its own compressed XMP. With [update], an
/// incremental update follows with a second information dictionary,
/// leaving the first in the file.
({Uint8List bytes, Map<int, int> offsets}) classicPdf({bool update = false}) {
  final picture = img.encodeJpg(
    samplePicture()
      ..exif.gpsIfd.setGpsLocation(latitude: 40.7829, longitude: -73.9654)
      ..exif.imageIfd.make = hiddenCamera,
  );
  final w = PdfWriter()
    ..object(1, '<< /Type /Catalog /Pages 2 0 R /Metadata 7 0 R >>')
    ..object(2, '<< /Type /Pages /Kids [3 0 R] /Count 1 >>')
    ..object(
      3,
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R '
      '/Resources << /Font << /F1 5 0 R >> /XObject << /Im1 8 0 R >> >> >>',
    )
    ..stream(4, '', latin1.encode('$pageText q 64 0 0 48 72 500 cm /Im1 Do Q'))
    ..object(5, '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>')
    ..object(6, infoDictionary(9))
    ..stream(7, '/Type /Metadata /Subtype /XML', xmpPacket())
    ..stream(
      8,
      '/Type /XObject /Subtype /Image /Width 64 /Height 48 /ColorSpace '
      '/DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Metadata 10 0 R',
      picture,
    )
    ..object(9, '(New York notes)')
    ..stream(
      10,
      '/Type /Metadata /Subtype /XML /Filter /FlateDecode',
      ZLibEncoder().encodeBytes(xmpPacket()),
    );
  final first = w.finish('/Root 1 0 R /Info 6 0 R /ID [<00ff> <00ff>]');
  if (!update) return (bytes: first, offsets: Map.of(w.offsets));
  final startxref = int.parse(
    RegExp(r'startxref\n(\d+)').allMatches(latin1.decode(first)).last[1]!,
  );
  final next = PdfWriter(first)
    ..offsets.addAll(w.offsets)
    ..object(11, infoDictionary(12))
    ..object(12, '(New York notes, again)');
  final bytes = next.finish(
    '/Root 1 0 R /Info 11 0 R',
    prev: startxref,
    since: first.length,
  );
  return (bytes: bytes, offsets: Map.of(next.offsets));
}

/// A PDF as a PDF 1.5 writer makes one: the catalog, the page tree, the page,
/// the font, the information dictionary and the title it refers to in an
/// object stream, Flate-compressed unless [compressed] is false, whose length
/// is another object, the page's text and a compressed XMP stream on their
/// own, and a compressed cross-reference stream with a PNG predictor.
({Uint8List bytes, Map<int, int> offsets, List<String> members})
objectStreamPdf({bool compressed = true}) {
  final members = [
    '<< /Type /Catalog /Pages 2 0 R /Metadata 7 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R '
        '/Resources << /Font << /F1 5 0 R >> >> >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    infoDictionary(9),
    '(New York notes)',
  ];
  const numbers = [1, 2, 3, 5, 6, 9];
  final body = StringBuffer();
  final header = StringBuffer();
  for (var i = 0; i < members.length; i++) {
    header.write('${numbers[i]} ${body.length} ');
    body.write('${members[i]}\n');
  }
  final first = header.length;
  final data = latin1.encode('$header$body');
  final packed = compressed ? ZLibEncoder().encodeBytes(data) : data;
  final w = PdfWriter(latin1.encode('%PDF-1.5\n%\xe2\xe3\xcf\xd3\n'));
  w
    ..stream(4, '', latin1.encode(pageText))
    ..stream(
      7,
      '/Type /Metadata /Subtype /XML /Filter /FlateDecode',
      ZLibEncoder().encodeBytes(xmpPacket()),
    );
  w.offsets[10] = w.out.length;
  w.out.add(
    latin1.encode(
      '10 0 obj\n<< /Type /ObjStm /N ${members.length} /First $first '
      '${compressed ? '/Filter /FlateDecode ' : ''}/Length 11 0 R >>\n'
      'stream\n',
    ),
  );
  w.out
    ..add(packed)
    ..add(latin1.encode('\nendstream\nendobj\n'));
  w.object(11, '${packed.length}');
  // The cross-reference stream: type, offset (or object stream), index.
  final xrefAt = w.out.length;
  final rows = <List<int>>[];
  for (var n = 0; n <= 12; n++) {
    final index = numbers.indexOf(n);
    if (n == 0) {
      rows.add([0, ...u32(0), 0xff, 0xff]);
    } else if (index >= 0) {
      rows.add([2, ...u32(10), ...u16(index)]);
    } else if (n == 12) {
      rows.add([1, ...u32(xrefAt), 0, 0]);
    } else if (w.offsets.containsKey(n)) {
      rows.add([1, ...u32(w.offsets[n]!), 0, 0]);
    } else {
      rows.add([0, ...u32(0), 0, 0]);
    }
  }
  // PNG's Up predictor, each row less the one above it.
  final predicted = <int>[];
  for (var r = 0; r < rows.length; r++) {
    predicted.add(2);
    for (var i = 0; i < 7; i++) {
      predicted.add((rows[r][i] - (r == 0 ? 0 : rows[r - 1][i])) & 0xff);
    }
  }
  final xref = ZLibEncoder().encodeBytes(predicted);
  w.offsets[12] = xrefAt;
  w.out
    ..add(
      latin1.encode(
        '12 0 obj\n<< /Type /XRef /Size 13 /W [1 4 2] /Root 1 0 R /Info 6 0 R '
        '/Filter /FlateDecode /DecodeParms << /Predictor 12 /Columns 7 >> '
        '/Length ${xref.length} >>\nstream\n',
      ),
    )
    ..add(xref)
    ..add(latin1.encode('\nendstream\nendobj\nstartxref\n$xrefAt\n%%EOF\n'));
  return (bytes: w.out.toBytes(), offsets: Map.of(w.offsets), members: members);
}

/// The data of the stream object [number] at [offset] in [bytes]: from after
/// `stream` to the length its dictionary, or the object it names, gives.
Uint8List pdfStreamData(Uint8List bytes, int offset) {
  final text = latin1.decode(bytes.sublist(offset, offset + 400));
  final start = offset + text.indexOf('stream\n') + 7;
  var length = RegExp(r'/Length (\d+)( 0 R)?').firstMatch(text)!;
  var value = int.parse(length[1]!);
  if (length[2] != null) {
    // The object holding the length.
    final all = latin1.decode(bytes);
    final match = RegExp('\n$value 0 obj\n\\s*(\\d+)').firstMatch(all)!;
    value = int.parse(match[1]!);
  }
  return Uint8List.sublistView(bytes, start, start + value);
}

/// A HEIC as an iPhone writes it, without its pictures (Buddy's decoder
/// can't read one anyway; the device does): `ftyp`, then a `meta` box whose
/// `iinf` names an EXIF item (1) and an XMP item (2) and whose `iloc` puts
/// them in the `mdat` box after it, the EXIF in two extents. With [idat],
/// the XMP is in the `meta` box's `idat` instead (construction method 1,
/// `iloc` version 1). [brand] is the `ftyp` box's major and only other
/// brand.
Uint8List heicWithDetails({bool idat = false, String brand = 'heic'}) {
  final picture = img.Image(width: 8, height: 4)
    ..exif.imageIfd.make = 'PhoneCam'
    ..exif.imageIfd.orientation = 6
    ..exif.gpsIfd.setGpsLocation(latitude: 40.7829, longitude: -73.9654);
  final exif = jpegParts(
    img.encodeJpg(picture),
  ).$1.firstWhere((s) => s.$1 == 0xE1).$2; // "Exif\0\0" and the TIFF
  final exifItem = [...u32(6), ...exif];
  final xmp = utf8.encode(
    '<x:xmpmeta><rdf:Description tiff:Orientation="6" '
    'photoshop:City="Harlem HEIC"/></x:xmpmeta>',
  );
  List<int> fullBox(String type, int version, List<int> body) =>
      isoBox(type, [version, 0, 0, 0, ...body]);
  List<int> infe(int id, String type, [List<int> extra = const []]) =>
      fullBox('infe', 2, [...u16(id), 0, 0, ...ascii.encode(type), ...extra]);
  final iinf = fullBox('iinf', 0, [
    ...u16(2),
    ...infe(1, 'Exif', [0]),
    ...infe(2, 'mime', [0, ...ascii.encode('application/rdf+xml'), 0]),
  ]);
  final ftyp = isoBox('ftyp', [
    ...ascii.encode(brand),
    0, 0, 0, 0, //
    ...ascii.encode(brand == 'heic' ? 'mif1heic' : brand),
  ]);
  final half = exifItem.length ~/ 2;
  // iloc: offset and length 4 bytes, base 0; offsets filled in once the
  // boxes' sizes are known.
  List<int> iloc(int mdatBody) => fullBox('iloc', idat ? 1 : 0, [
    0x44,
    0x00,
    ...u16(2),
    // Item 1, the EXIF: in the file, in two extents.
    ...u16(1),
    if (idat) ...u16(0),
    ...u16(0),
    ...u16(2),
    ...u32(mdatBody),
    ...u32(half),
    ...u32(mdatBody + half),
    ...u32(exifItem.length - half),
    // Item 2, the XMP: after it, or at the start of idat.
    ...u16(2),
    if (idat) ...u16(1),
    ...u16(0),
    ...u16(1),
    ...u32(idat ? 0 : mdatBody + exifItem.length),
    ...u32(xmp.length),
  ]);
  List<int> meta(int mdatBody) => fullBox('meta', 0, [
    ...isoBox('hdlr', [
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      ...ascii.encode('pict'),
      ...List.filled(13, 0),
    ]),
    ...iinf,
    ...iloc(mdatBody),
    if (idat) ...isoBox('idat', xmp),
  ]);
  final metaLength = meta(0).length;
  final mdatBody = ftyp.length + metaLength + 8;
  return Uint8List.fromList([
    ...ftyp,
    ...meta(mdatBody),
    ...isoBox('mdat', [...exifItem, if (!idat) ...xmp]),
  ]);
}
