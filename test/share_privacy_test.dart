import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:buddy/core/photo_metadata.dart';
import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_html.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart';
import 'package:image/image.dart' as img;

const _labels = ShareLabels(
  subtitle: '',
  disclaimer: '',
  footer: '',
  sources: '',
  codeTitle: '',
  stopped: '',
  pictureLeftOut: '',
);

/// What a shared page holds for [bytes] as a prompt's picture (or, when not
/// [thumbnail], as one of Draw's results): the bytes its `<img>` carries, or
/// null when the page leaves it out; and the `<img>`'s style.
({Uint8List? bytes, String? style}) _shared(
  Uint8List bytes, {
  bool thumbnail = true,
}) {
  final image = ShareImage.inMemory(bytes);
  final page = parse(
    shareHtml(
      ShareConversation(
        title: 'Photos',
        date: DateTime(2026),
        turns: [
          ShareTurn(
            messageIds: const {'1'},
            promptImages: [if (thumbnail) image],
            pictures: [if (!thumbnail) image],
          ),
        ],
      ),
      labels: _labels,
      images: {image: bytes},
    ),
  );
  final box = page.querySelector(thumbnail ? '.media' : '.pictures')!;
  final img = box.querySelector('img');
  if (img == null) {
    expect(box.querySelector('.missing'), isNotNull);
    return (bytes: null, style: null);
  }
  final src = img.attributes['src']!;
  expect(src, startsWith('data:${shareImageMime(bytes)};base64,'));
  return (
    bytes: base64Decode(src.substring(src.indexOf(',') + 1)),
    style: img.attributes['style'],
  );
}

Uint8List? _kept(Uint8List bytes) => _shared(bytes).bytes;

Uint8List _chunk(String type, List<int> data, {bool png = true}) {
  final size = ByteData(4)
    ..setUint32(0, data.length, png ? Endian.big : Endian.little);
  final body = [...ascii.encode(type), ...data];
  final crc = ByteData(4)..setUint32(0, getCrc32(body));
  return Uint8List.fromList([
    ...size.buffer.asUint8List().take(png ? 4 : 0),
    ...ascii.encode(type),
    if (!png) ...size.buffer.asUint8List(),
    ...data,
    if (png) ...crc.buffer.asUint8List(),
    if (!png && data.length.isOdd) 0,
  ]);
}

void main() {
  for (final url in [
    'https://example.com/image?private=secret&reader=1',
    'http://example.com/image',
    '//example.com/image',
    'javascript:alert(1)',
    'data:image/svg+xml;base64,PHN2Zz4=',
  ]) {
    test('never loads markdown images when the source is $url', () {
      final conversation = ShareConversation(
        title: 'Private',
        date: DateTime(2026),
        turns: [
          ShareTurn(messageIds: const {'1'}, reply: '![Photo]($url)'),
        ],
      );

      final page = parse(
        shareHtml(conversation, labels: _labels, images: const {}),
      );

      expect(page.querySelectorAll('.md img'), isEmpty);
      expect(page.querySelector('.md')!.text, contains('Photo'));
      if (url.startsWith('http')) {
        expect(page.querySelector('.md a')!.attributes['href'], url);
      } else {
        expect(page.querySelectorAll('.md a[href]'), isEmpty);
      }
    });
  }

  // ORIG-SHARE B (owner, 2026-11-27): a shared page and its PDF take each
  // picture as it is stored, its details with it: "the attachment is added
  // / uploaded by user, we just accept, we do not take the responsibility to
  // remove the sensitive data, leave that to user". These pictures once lost
  // their details there (CHAT-51, CHAT-56).
  for (final type in ['eXIf', 'tEXt', 'iTXt', 'zTXt']) {
    test('a PNG keeps its $type in a shared page', () async {
      final image = img.Image(width: 2, height: 1, numChannels: 4)
        ..setPixelRgba(0, 0, 10, 20, 30, 40)
        ..setPixelRgba(1, 0, 50, 60, 70, 80);
      final png = img.encodePng(image);
      final chunk = _chunk(
        type,
        type == 'eXIf'
            ? [0x49, 0x49, 42, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0]
            : utf8.encode('GPS\x00private location'),
      );
      final input = Uint8List.fromList([
        ...png.take(33),
        ...chunk,
        ...png.skip(33),
      ]);

      expect(_kept(input), input);
    });
  }

  test('a WebP keeps its EXIF and XMP in a shared page', () async {
    final image = img.Image(width: 2, height: 1, numChannels: 4)
      ..setPixelRgba(0, 0, 10, 20, 30, 40)
      ..setPixelRgba(1, 0, 50, 60, 70, 80);
    final webp = img.encodeWebP(image);
    final chunks = [
      ...webp.skip(12),
      ..._chunk('EXIF', utf8.encode('private GPS'), png: false),
      ..._chunk('XMP ', utf8.encode('private location'), png: false),
    ];
    final size = ByteData(4)..setUint32(0, chunks.length + 4, Endian.little);
    final input = Uint8List.fromList([
      ...ascii.encode('RIFF'),
      ...size.buffer.asUint8List(),
      ...ascii.encode('WEBP'),
      ...chunks,
    ]);

    expect(_kept(input), input);
    expect(img.decodeWebP(input)!.getBytes(), image.getBytes());
  });

  test('an extended WebP keeps its header as it is', () async {
    final image = img.Image(width: 1, height: 1, numChannels: 4)
      ..setPixelRgb(0, 0, 20, 30, 40);
    final webp = img.encodeWebP(image);
    final extended = _chunk('VP8X', [
      0x0c,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
    ], png: false);
    final chunks = [
      ...extended,
      ...webp.skip(12),
      ..._chunk('EXIF', [
        0x49,
        0x49,
        42,
        0,
        8,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
      ], png: false),
      ..._chunk('XMP ', utf8.encode('private location'), png: false),
    ];
    final size = ByteData(4)..setUint32(0, chunks.length + 4, Endian.little);
    final input = Uint8List.fromList([
      ...ascii.encode('RIFF'),
      ...size.buffer.asUint8List(),
      ...ascii.encode('WEBP'),
      ...chunks,
    ]);

    final output = _kept(input)!;

    expect(output, input);
    expect(output[20] & 0x0c, 0x0c);
  });

  // CHAT-56 line 4 once removed a PNG's C2PA chunk (caBX) and any other
  // unknown one, and a WebP's; ORIG-SHARE B keeps them, and what follows IEND.
  test('a PNG keeps every chunk and what follows IEND', () async {
    final image = img.Image(width: 2, height: 1, numChannels: 4)
      ..setPixelRgba(0, 0, 10, 20, 30, 40)
      ..setPixelRgba(1, 0, 50, 60, 70, 80);
    final png = img.encodePng(image);
    final pixelSize = _chunk('pHYs', [0, 0, 11, 19, 0, 0, 11, 19, 1]);
    final input = Uint8List.fromList([
      ...png.take(33),
      ..._chunk('caBX', utf8.encode('c2pa GPS 51.5007,-0.1246 by Jane Doe')),
      ..._chunk('prVt', utf8.encode('PrivateCam serial 1234')),
      ...pixelSize,
      ..._chunk('tIME', [7, 234, 11, 26, 12, 0, 0]),
      ...png.skip(33),
      // Kept after the picture's end, where phones keep more.
      ...utf8.encode('trailing GPS 40.7829'),
    ]);

    final output = _kept(input)!;

    expect(output, input);
    final text = latin1.decode(output);
    for (final detail in ['c2pa', 'PrivateCam', 'GPS']) {
      expect(text, contains(detail));
    }
  });

  test('a WebP keeps its C2PA and unknown chunks', () async {
    final image = img.Image(width: 2, height: 1, numChannels: 4)
      ..setPixelRgba(0, 0, 10, 20, 30, 40)
      ..setPixelRgba(1, 0, 50, 60, 70, 80);
    final webp = img.encodeWebP(image);
    final chunks = [
      ...webp.skip(12),
      ..._chunk('C2PA', utf8.encode('claim 20261126 GPS'), png: false),
      ..._chunk('abcd', utf8.encode('PrivateCam'), png: false),
    ];
    final size = ByteData(4)..setUint32(0, chunks.length + 4, Endian.little);
    final input = Uint8List.fromList([
      ...ascii.encode('RIFF'),
      ...size.buffer.asUint8List(),
      ...ascii.encode('WEBP'),
      ...chunks,
    ]);

    expect(_kept(input), input);
  });

  test('a JPEG keeps its EXIF, GPS among it, byte for byte', () {
    final input = File(
      'test/fixtures/pictures/gps_small.jpg',
    ).readAsBytesSync();
    expect(img.decodeJpgExif(input)!.gpsIfd.gpsLatitudeRef, 'N');

    final shared = _shared(input);

    expect(shared.bytes, input);
    // A browser turns a JPEG by its own orientation, as Buddy does.
    expect(shared.style, isNull);
  });

  test('a BMP goes in as it is', () {
    final input = img.encodeBmp(img.Image(width: 3, height: 2));
    expect(_kept(input), input);
    expect(shareImageMime(input), 'image/bmp');
  });

  // A picture no browser can show is left out, its place marked (CHAT-56.5
  // A): a file cut before its size, or another type, such as an iPhone's
  // HEIC.
  test('a picture no browser can show is left out', () {
    // A PNG cut off inside its header chunk, and a JPEG header with nothing
    // after it.
    final png = img.encodePng(img.Image(width: 1, height: 1));
    expect(_kept(Uint8List.fromList(png.take(20).toList())), isNull);
    expect(
      _kept(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE1, 0x00, 0x10])),
      isNull,
    );
    final heic = Uint8List.fromList([
      0, 0, 0, 24, ...ascii.encode('ftypheic'), 0, 0, 0, 0, //
      ...ascii.encode('mif1heic'),
    ]);
    expect(_kept(heic), isNull);
    expect(_kept(Uint8List.fromList([1, 2, 3, 4, 5, 6])), isNull);
  });

  // CHAT-54 line 4: four bytes make it a PNG, and its header is eight.
  test('a PNG cut to 4 to 7 bytes is left out, not a failed share', () {
    final png = img.encodePng(img.Image(width: 1, height: 1));
    for (var length = 4; length < 8; length++) {
      final cut = Uint8List.fromList(png.take(length).toList());
      expect(shareImageMime(cut), 'image/png');
      expect(_kept(cut), isNull, reason: '$length bytes');
    }
  });

  // The page writer's follow-up to the owner's 2026-11-27 attachments answer:
  // a Chat photo kept as a WebP with an EXIF orientation showed unturned in a
  // shared page. Its orientation now stays, but Chromium (Chrome, and
  // Android's WebView, which prints the PDF) ignores a WebP's, so the page
  // turns the thumbnail as Buddy does, the browser's own turning off.
  test('a WebP thumbnail is turned by its EXIF orientation', () {
    final input = File(
      'test/fixtures/pictures/gps_wide.webp',
    ).readAsBytesSync();
    expect(webpOrientation(input), 6);

    final shared = _shared(input);

    expect(shared.bytes, input);
    expect(shared.style, 'image-orientation:none;transform:rotate(90deg)');
  });

  test('every EXIF orientation of a WebP thumbnail has its own turn', () {
    const turns = {
      1: null,
      2: 'scaleX(-1)',
      3: 'rotate(180deg)',
      4: 'scaleY(-1)',
      5: 'rotate(90deg) scaleY(-1)',
      6: 'rotate(90deg)',
      7: 'rotate(270deg) scaleY(-1)',
      8: 'rotate(270deg)',
    };
    final original = File(
      'test/fixtures/pictures/gps_wide.webp',
    ).readAsBytesSync();
    for (final MapEntry(key: orientation, value: turn) in turns.entries) {
      final input = _withWebpOrientation(original, orientation);
      expect(webpOrientation(input), orientation);
      final style = _shared(input).style;
      expect(
        style,
        turn == null ? isNull : 'image-orientation:none;transform:$turn',
        reason: 'orientation $orientation',
      );
    }
  });

  test('a JPEG thumbnail and a Draw result are left to the browser', () {
    final webp = File('test/fixtures/pictures/gps_wide.webp').readAsBytesSync();
    final jpeg = File('test/fixtures/pictures/gps_small.jpg').readAsBytesSync();
    expect(_shared(jpeg).style, isNull);
    final result = _shared(webp, thumbnail: false);
    expect(result.bytes, webp);
    expect(result.style, isNull);
  });

  test('stripping a file shorter than its header is a FormatException', () {
    final png = img.encodePng(img.Image(width: 1, height: 1));
    final webp = img.encodeWebP(img.Image(width: 1, height: 1));
    for (var length = 0; length < 8; length++) {
      expect(
        () => stripImageChunks(
          Uint8List.fromList(png.take(length).toList()),
          png: true,
        ),
        throwsFormatException,
        reason: 'PNG of $length bytes',
      );
    }
    for (var length = 0; length < 12; length++) {
      expect(
        () => stripImageChunks(
          Uint8List.fromList(webp.take(length).toList()),
          png: false,
        ),
        throwsFormatException,
        reason: 'WebP of $length bytes',
      );
    }
  });

  // CHAT-51 line 5 once removed a GIF's comment and XMP from a shared page;
  // ORIG-SHARE B keeps them.
  group('a GIF in a shared page', () {
    Uint8List gif() {
      final first = img.Image(width: 2, height: 1)
        ..setPixelRgb(0, 0, 255, 0, 0)
        ..setPixelRgb(1, 0, 0, 255, 0);
      final second = img.Image(width: 2, height: 1)
        ..setPixelRgb(0, 0, 0, 0, 255)
        ..setPixelRgb(1, 0, 255, 255, 0);
      final animation = img.Image.from(first)..frameDuration = 10;
      animation.addFrame(second..frameDuration = 10);
      return img.encodeGif(animation);
    }

    List<int> subBlocks(List<int> data) => [
      for (var i = 0; i < data.length; i += 255) ...[
        data.skip(i).take(255).length,
        ...data.skip(i).take(255),
      ],
      0,
    ];
    List<int> comment(String text) => [
      0x21,
      0xFE,
      ...subBlocks(utf8.encode(text)),
    ];
    List<int> application(String name, List<int> data) => [
      0x21,
      0xFF,
      11,
      ...ascii.encode(name),
      ...subBlocks(data),
    ];

    /// [bytes] with [extra] after the header and the global colour table.
    Uint8List withBlocks(Uint8List bytes, List<int> extra) {
      var at = 13;
      if (bytes[10] & 0x80 != 0) at += 3 * (1 << ((bytes[10] & 7) + 1));
      return Uint8List.fromList([
        ...bytes.take(at),
        ...extra,
        ...bytes.skip(at),
      ]);
    }

    test('keeps its comment and XMP', () async {
      final plain = gif();
      final input = withBlocks(plain, [
        ...comment('taken at 48.85N 2.35E'),
        ...application(
          'XMP DataXMP',
          utf8.encode('<x:xmpmeta>private</x:xmpmeta>'),
        ),
      ]);
      expect(utf8.decode(input, allowMalformed: true), contains('private'));

      final output = _kept(input)!;

      expect(output, input);
      expect(utf8.decode(output, allowMalformed: true), contains('48.85N'));
      expect(img.decodeGif(output)!.frames.length, 2);
    });

    // A browser shows the frames a cut GIF holds; one cut before its size
    // is left out.
    test('cut inside a block goes in as it is', () async {
      final input = withBlocks(gif(), comment('secret'));
      final cut = Uint8List.sublistView(input, 0, input.length - 12);
      expect(_kept(cut), cut);
      expect(_kept(Uint8List.fromList(ascii.encode('GIF89a'))), isNull);
    });
  });
}

/// [webp], an extended WebP whose first chunk after VP8X is its EXIF, with
/// its EXIF orientation set to [orientation].
Uint8List _withWebpOrientation(Uint8List webp, int orientation) {
  final copy = Uint8List.fromList(webp);
  final data = ByteData.sublistView(copy);
  var at = 12;
  while (at + 8 <= copy.length) {
    final length = data.getUint32(at + 4, Endian.little);
    if (ascii.decode(copy.sublist(at, at + 4)) == 'EXIF') {
      var tiff = at + 8;
      if (ascii.decode(copy.sublist(tiff, tiff + 4)) == 'Exif') tiff += 6;
      final endian = copy[tiff] == 0x49 ? Endian.little : Endian.big;
      final ifd = tiff + data.getUint32(tiff + 4, endian);
      for (var i = 0; i < data.getUint16(ifd, endian); i++) {
        final entry = ifd + 2 + 12 * i;
        if (data.getUint16(entry, endian) == 0x0112) {
          data.setUint16(entry + 8, orientation, endian);
          return copy;
        }
      }
    }
    at += 8 + length + length % 2;
  }
  throw StateError('No EXIF orientation');
}
