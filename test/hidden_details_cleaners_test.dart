// DATA-59 lines 8 and 9: what goes to a model of a picture, a video or a
// PDF loses the details hidden in it, and keeps every pixel, frame, sound and
// page (owner, 2026-11-26, "Photo and video details" A, "PDF details" A).

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:buddy/core/pdf_metadata.dart';
import 'package:buddy/core/photo_metadata.dart';
import 'package:buddy/core/upload_metadata.dart';
import 'package:buddy/core/video_metadata.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'support/hidden_details_samples.dart';

/// The PDF objects at [offsets] in [bytes], each from `N 0 obj` to its
/// `endobj`.
Map<int, String> pdfObjects(Uint8List bytes, Map<int, int> offsets) => {
  for (final MapEntry(key: number, value: at) in offsets.entries)
    number: latin1.decode(
      bytes.sublist(at, latin1.decode(bytes).indexOf('endobj', at) + 6),
    ),
};

void main() {
  group('pictures keep their pixels and lose their details', () {
    test('a JPEG: only its orientation, colour profile, JFIF and Adobe '
        'segments stay; the scan is the same bytes', () {
      final original = jpegWithDetails();
      final kept = Uint8List.fromList(original);
      expect(detailsIn(original), isNotEmpty);
      final clean = withoutPictureDetails(original);
      expect(original, kept, reason: 'the original is never changed');
      expect(detailsIn(clean), isEmpty);
      final (segments, scan) = jpegParts(clean);
      final (originalSegments, originalScan) = jpegParts(original);
      expect(scan, originalScan);
      expect(clean.sublist(clean.length - 2), [0xff, 0xd9]);
      // Only one EXIF segment, holding nothing but the orientation.
      final exif = img.decodeJpgExif(clean)!;
      expect(exif.imageIfd.orientation, 6);
      expect(exif.imageIfd.make, isNull);
      expect(exif.gpsIfd.gpsLatitude, isNull);
      expect(segments.where((s) => s.$1 == 0xe1), hasLength(1));
      // Every segment a decoder reads is kept byte for byte.
      final kinds = {for (final (marker, _) in segments) marker};
      expect(kinds.intersection({0xed, 0xeb, 0xfe}), isEmpty);
      for (final (marker, payload) in originalSegments) {
        final keep =
            marker < 0xe0 ||
            marker == 0xe0 ||
            marker == 0xee ||
            (marker == 0xe2 &&
                ascii.decode(payload.take(4).toList()) == 'ICC_');
        if (!keep) continue;
        expect(
          segments.any((s) => s.$1 == marker && listEquals(s.$2, payload)),
          isTrue,
          reason: 'segment ${marker.toRadixString(16)}',
        );
      }
      expect(
        img.decodeJpg(clean)!.getBytes(),
        img.decodeJpg(original)!.getBytes(),
      );
    });

    test('a PNG: its critical chunks and colour profile stay byte for byte; '
        'text, XMP, EXIF, time, C2PA and the tail go', () {
      final original = pngWithDetails();
      expect(detailsIn(original), isNotEmpty);
      final clean = withoutPictureDetails(original);
      expect(detailsIn(clean), isEmpty);
      final chunks = chunksOf(clean, png: true);
      expect(
        [for (final (type, _) in chunks) type],
        ['IHDR', 'iCCP', 'IDAT', 'IEND'],
      );
      for (final (type, chunk) in chunks) {
        expect(
          chunksOf(
            original,
            png: true,
          ).any((c) => c.$1 == type && listEquals(c.$2, chunk)),
          isTrue,
          reason: type,
        );
      }
      expect(
        img.decodePng(clean)!.getBytes(),
        img.decodePng(original)!.getBytes(),
      );
    });

    test('a WebP: its image and colour profile stay byte for byte, and an '
        'EXIF chunk holds only its orientation', () {
      final original = webpWithDetails();
      expect(detailsIn(original), isNotEmpty);
      final clean = withoutPictureDetails(original);
      expect(detailsIn(clean), isEmpty);
      final chunks = chunksOf(clean, png: false);
      expect(
        [for (final (type, _) in chunks) type],
        ['VP8X', 'ICCP', 'VP8L', 'EXIF'],
      );
      for (final (type, chunk) in chunks.skip(1).take(2)) {
        expect(
          chunksOf(
            original,
            png: false,
          ).any((c) => c.$1 == type && listEquals(c.$2, chunk)),
          isTrue,
          reason: type,
        );
      }
      // VP8X announces the profile and EXIF, no XMP.
      expect(clean[20], 0x28);
      expect(webpOrientation(clean), 6);
      expect(
        img.decodeWebP(clean)!.getBytes(),
        img.decodeWebP(original)!.getBytes(),
      );
    });

    test('a GIF: its comment and XMP go; its frames and loop stay', () {
      final original = gifWithDetails();
      expect(detailsIn(original), isNotEmpty);
      final clean = withoutPictureDetails(original);
      expect(detailsIn(clean), isEmpty);
      expect(latin1.decode(clean), contains('NETSCAPE2.0'));
      expect(
        img.decodeGif(clean)!.getBytes(),
        img.decodeGif(original)!.getBytes(),
      );
    });

    test('pictures a decoder reads are read through (REG-300): a JPEG with '
        'no end, and one padded before a marker', () {
      final jpeg = jpegWithDetails();
      final (_, scan) = jpegParts(jpeg);
      // Cut before its end marker.
      final unended = Uint8List.sublistView(
        jpeg,
        0,
        scan.offsetInBytes + scan.length - 2,
      );
      final cleanUnended = withoutPictureDetails(unended);
      expect(detailsIn(cleanUnended), isEmpty);
      expect(jpegParts(cleanUnended).$2, scan);
      // Two zero bytes before the second segment, as some writers pad.
      final second = 4 + ((jpeg[4] << 8) | jpeg[5]);
      final padded = Uint8List.fromList([
        ...jpeg.take(second),
        0,
        0,
        ...jpeg.skip(second),
      ]);
      expect(detailsIn(withoutPictureDetails(padded)), isEmpty);
    });

    test('a picture in another format, or one with no picture in it, is '
        'refused rather than sent with its details', () {
      for (final bytes in [
        img.encodeBmp(samplePicture()),
        Uint8List.fromList([
          ...u32(24),
          ...ascii.encode('ftypheic'),
          ...u32(0),
          ...ascii.encode('mif1heic'),
          ...ascii.encode('Exif $hiddenPlace'),
        ]),
        Uint8List.fromList([
          0xff,
          0xd8,
          ...jpegSegment(0xfe, [1, 2]),
        ]),
        Uint8List(0),
      ]) {
        expect(() => withoutPictureDetails(bytes), throwsFormatException);
      }
    });

    test('a PDF picture loses its metadata segments in place, keeping its '
        'length and scan', () {
      final original = jpegWithDetails();
      final (_, scan) = jpegParts(original);
      final copy = Uint8List.fromList(original);
      blankJpegDetails(copy, 0, copy.length);
      expect(copy.length, original.length);
      expect(jpegParts(copy).$2, scan);
      // What follows its end isn't a PDF picture's.
      expect(
        detailsIn(copy.sublist(0, scan.offsetInBytes + scan.length)),
        isEmpty,
      );
    });
  });

  group('videos keep every frame and sound and lose their details', () {
    for (final mov in [false, true]) {
      test('${mov ? 'a MOV' : 'an MP4'}: user data, metadata, uuid'
          '${mov ? ', the preview' : ''} become free space, the header '
          'times zero, the GPS and timecode samples zeros', () {
        final original = mp4WithDetails(mov: mov);
        final kept = Uint8List.fromList(original);
        expect(detailsIn(original), isNotEmpty);
        final clean = withoutVideoDetails(original);
        expect(original, kept, reason: 'the original is never changed');
        expect(clean.length, original.length);
        expect(detailsIn(clean), isEmpty);
        final mdat = isoFind(clean, ['mdat'])!;
        final frames = mdat.$3;
        final sound = frames + videoFrames.length;
        final gps = sound + videoSound.length;
        expect(clean.sublist(frames, sound), videoFrames);
        expect(clean.sublist(sound, gps), videoSound);
        expect(clean.sublist(gps, mdat.$4), everyElement(0));
        expect(isoFind(clean, ['moov', 'udta']), isNull);
        expect(isoFind(clean, ['moov', 'meta']), isNull);
        expect(isoFind(clean, ['moov', 'uuid']), isNull);
        expect(isoFind(clean, ['pnot']), isNull);
        expect(
          isoBoxes(
            clean,
            isoFind(clean, ['moov'])!.$3,
            isoFind(clean, ['moov'])!.$4,
          ).where((b) => b.$1 == 'free'),
          hasLength(3),
        );
        // Every time in the headers is zero; nothing else in them changed.
        final mvhd = isoFind(clean, ['moov', 'mvhd'])!;
        expect(clean.sublist(mvhd.$3 + 4, mvhd.$3 + 12), everyElement(0));
        expect(
          clean.sublist(mvhd.$3 + 12, mvhd.$4),
          original.sublist(mvhd.$3 + 12, mvhd.$4),
        );
        for (final trak in isoBoxes(
          clean,
          mvhd.$4,
          isoFind(clean, ['moov'])!.$4,
        ).where((b) => b.$1 == 'trak')) {
          final tkhd = isoBoxes(clean, trak.$3, trak.$4).first;
          expect(clean.sublist(tkhd.$3 + 4, tkhd.$3 + 12), everyElement(0));
          final mdia = isoBoxes(clean, trak.$3, trak.$4)[1];
          final mdhd = isoBoxes(clean, mdia.$3, mdia.$4).first;
          final wide = clean[mdhd.$3] == 1;
          expect(
            clean.sublist(mdhd.$3 + 4, mdhd.$3 + (wide ? 20 : 12)),
            everyElement(0),
          );
          expect(
            clean.sublist(mdhd.$3 + (wide ? 20 : 12), mdhd.$4),
            original.sublist(mdhd.$3 + (wide ? 20 : 12), mdhd.$4),
          );
          // The sample tables are untouched.
          final minf = isoBoxes(clean, mdia.$3, mdia.$4).last;
          expect(
            clean.sublist(minf.$2, minf.$4),
            original.sublist(minf.$2, minf.$4),
          );
        }
      });
    }

    test('a timed-metadata track sharing bytes with the frames keeps them, '
        'and the frames stay whole', () {
      final original = mp4WithDetails();
      final copy = Uint8List.fromList(original);
      // Point the GPS track's chunk at the first frame.
      final mdat = isoFind(copy, ['mdat'])!;
      final moov = isoFind(copy, ['moov'])!;
      final traks = isoBoxes(
        copy,
        moov.$3,
        moov.$4,
      ).where((b) => b.$1 == 'trak').toList();
      final stco = isoFind(
        Uint8List.sublistView(copy, traks[2].$2, traks[2].$4),
        ['trak', 'mdia', 'minf', 'stbl', 'stco'],
      )!;
      ByteData.sublistView(copy).setUint32(traks[2].$2 + stco.$3 + 8, mdat.$3);
      final clean = withoutVideoDetails(copy);
      expect(clean.sublist(mdat.$3, mdat.$3 + 1500), videoFrames);
    });

    for (final open in [false, true]) {
      test('a WebM${open ? ' recorded live, with no sizes' : ''}: the tags '
          'and the seek entry naming them become Void; the date, title and '
          'file name go; the apps are left empty; the CRC holds', () {
        final original = webmWithDetails(open: open);
        expect(detailsIn(original), isNotEmpty);
        final clean = withoutVideoDetails(original);
        expect(clean.length, original.length);
        expect(detailsIn(clean), isEmpty);
        final text = latin1.decode(clean);
        expect(text, isNot(contains('LOCATION')));
        expect(text, isNot(contains('Lavf')));
        // The frame is the same bytes, where it was.
        final frame = latin1.decode(webmFrame);
        expect(text.indexOf(frame), latin1.decode(original).indexOf(frame));
        // The seek entry for the info stays; the one for the tags is Void.
        expect(
          holds(clean, latin1.decode([0x53, 0xab, 0x84, 0x15, 0x49])),
          isTrue,
        );
        expect(
          holds(clean, latin1.decode([0x53, 0xab, 0x84, 0x12, 0x54])),
          isFalse,
        );
        // The info's CRC-32 is right for what it now holds.
        final crcAt = text.indexOf(latin1.decode([0xbf, 0x84])) + 2;
        final infoAt = crcAt - 7;
        final infoEnd = infoAt + 5 + (clean[infoAt + 4] & 0x7f);
        expect(
          ByteData.sublistView(clean).getUint32(crcAt, Endian.little),
          getCrc32(clean.sublist(crcAt + 4, infoEnd)),
        );
      });
    }

    test('a video in another format is refused', () {
      expect(
        () => withoutVideoDetails(
          Uint8List.fromList([
            ...ascii.encode('RIFF'),
            ...u32(4),
            ...ascii.encode('AVI LIST $hiddenPlace'),
          ]),
        ),
        throwsFormatException,
      );
    });

    test(
      'GPS that dashcams keep outside the user data goes too: a movie '
      "'gps ' index, a top-level 'GPS ' box, NMEA and LIGOGPSINFO in "
      "'free' and 'skip' boxes; so does a producer's clock time. The boxes "
      'a player needs stay, the frames and sound byte for byte (DATA-62)',
      () {
        final nmea = ascii.encode(
          r'$GPRMC,123000.00,A,3113.824,N,12128.422,E,0.0,0.0,261126,,,A*00',
        );
        final sample = mp4WithDetails();
        final moov = isoFind(sample, ['moov'])!;
        final original = Uint8List.fromList([
          ...sample.sublist(0, moov.$2),
          // Novatek: a list of where its GPS blocks are.
          ...isoBox('moov', [
            ...sample.sublist(moov.$3, moov.$4),
            ...isoBox('gps ', [...u32(0x101), ...u32(1), ...u32(0), ...u32(0)]),
          ]),
          ...sample.sublist(moov.$4),
          // Novatek's block, 70mai's box, LigoGPS cameras' and BlackVue's.
          ...isoBox('free', [
            ...ascii.encode('GPS '),
            ...nmea,
            ...ascii.encode(' $hiddenPlace'),
          ]),
          ...isoBox('GPS ', [...nmea, ...ascii.encode(' $hiddenPlace')]),
          ...isoBox(
            'skip',
            ascii.encode('LIGOGPSINFO\x00 $hiddenPlace -73.9654'),
          ),
          ...isoBox(
            'free',
            isoBox('gps ', [...nmea, ...ascii.encode(' $hiddenPlace')]),
          ),
          ...isoBox('prft', [
            ...u32(0),
            ...u32(1),
            ...u32(0xeb0e5a00),
            ...u32(0),
          ]),
        ]);
        expect(detailsIn(original), contains(hiddenPlace));
        final clean = withoutVideoDetails(original);
        expect(clean.length, original.length);
        expect(detailsIn(clean), isEmpty);
        final top = isoBoxes(clean);
        expect(
          [for (final box in top) box.$1],
          ['ftyp', 'mdat', 'moov', 'free', 'free', 'free', 'free', 'free'],
        );
        for (final box in top.skip(3)) {
          expect(clean.sublist(box.$3, box.$4), everyElement(0));
        }
        expect(clean.sublist(0, top[0].$4), original.sublist(0, top[0].$4));
        final mdat = top[1];
        expect(
          clean.sublist(
            mdat.$3,
            mdat.$3 + videoFrames.length + videoSound.length,
          ),
          [...videoFrames, ...videoSound],
        );
        final movie = isoBoxes(clean, top[2].$3, top[2].$4);
        expect(
          [for (final box in movie) box.$1],
          [
            'mvhd',
            'trak',
            'trak',
            'trak',
            'trak',
            'free',
            'free',
            'free',
            'free',
          ],
        );
      },
    );

    test('in a track, its references, edits and QuickTime aperture stay '
        "byte for byte; a camera's own box goes; in a fragmented file the "
        'segment type, fragments, indexes and random-access table stay', () {
      final sample = mp4WithDetails(mov: true);
      final moov = isoFind(sample, ['moov'])!;
      final kept = [
        isoBox('tref', isoBox('tmcd', u32(4))),
        isoBox(
          'edts',
          isoBox('elst', [
            ...u32(0),
            ...u32(1),
            ...u32(3000),
            ...u32(0),
            ...u32(0x10000),
          ]),
        ),
        isoBox(
          'tapt',
          isoBox('clef', [...u32(0), ...u32(64 << 16), ...u32(48 << 16)]),
        ),
      ];
      final own = isoBox('cam1', ascii.encode('$hiddenCamera serial 1234'));
      final traks = isoBoxes(
        sample,
        moov.$3,
        moov.$4,
      ).where((b) => b.$1 == 'trak');
      final first = traks.first;
      final original = Uint8List.fromList([
        ...sample.sublist(0, first.$2),
        ...isoBox('trak', [
          ...sample.sublist(first.$3, first.$4),
          for (final box in kept) ...box,
          ...own,
        ]),
        ...sample.sublist(first.$4, moov.$4),
      ]);
      // moov's size grew with the track.
      final grown =
          moov.$4 -
          moov.$2 +
          [for (final box in kept) ...box].length +
          own.length;
      ByteData.sublistView(original).setUint32(moov.$2, grown);
      final fragments = [
        isoBox('styp', ascii.encode('msdhmsdh')),
        isoBox('sidx', List.filled(24, 3)),
        isoBox('ssix', List.filled(12, 4)),
        isoBox('moof', isoBox('mfhd', [...u32(0), ...u32(1)])),
        isoBox('mdat', List.filled(40, 5)),
        isoBox('mfra', isoBox('mfro', [...u32(0), ...u32(16)])),
      ];
      final file = Uint8List.fromList([
        ...original,
        for (final box in fragments) ...box,
      ]);
      final clean = withoutVideoDetails(file);
      expect(detailsIn(clean), isEmpty);
      final trak = isoFind(clean, ['moov', 'trak'])!;
      final inTrak = isoBoxes(clean, trak.$3, trak.$4);
      for (final box in kept) {
        final type = latin1.decode(box.sublist(4, 8));
        final found = inTrak.singleWhere((b) => b.$1 == type);
        expect(clean.sublist(found.$2, found.$4), box, reason: type);
      }
      expect(inTrak.last.$1, 'free');
      expect(clean.sublist(file.length - fragments.expand((b) => b).length), [
        for (final box in fragments) ...box,
      ]);
    });

    test('a compressed movie header, which Buddy can\'t clean, is refused', () {
      final sample = mp4WithDetails();
      final moov = isoFind(sample, ['moov'])!;
      final file = Uint8List.fromList([
        ...sample.sublist(0, moov.$2),
        ...isoBox(
          'moov',
          isoBox('cmov', [
            ...isoBox('dcom', ascii.encode('zlib')),
            ...isoBox('cmvd', [
              ...u32(moov.$4 - moov.$2),
              ...ZLibEncoder().encodeBytes(sample.sublist(moov.$2, moov.$4)),
            ]),
          ]),
        ),
      ]);
      expect(() => withoutVideoDetails(file), throwsFormatException);
    });
  });

  group('a video Buddy can\'t walk through to its end is refused rather than '
      'sent with what lies past the break (DATA-62)', () {
    test('a box too short to be one, or bytes that are no box, before what '
        'follows; a box or an element larger than the one holding it; an MP4 '
        'with no movie (cut inside its media data, or its first box claiming '
        'the whole file); and WebMs with an element that can\'t be read, or '
        'whose end can\'t be told, before their tags', () {
      final mp4 = mp4WithDetails();
      final moov = isoFind(mp4, ['moov'])!;
      final mdat = isoFind(mp4, ['mdat'])!;
      final tkhd = isoFind(mp4, ['moov', 'trak', 'tkhd'])!;
      final trak = isoFind(mp4, ['moov', 'trak'])!;
      Uint8List withSize(Uint8List bytes, int at, int size) =>
          Uint8List.fromList(bytes)..buffer.asByteData().setUint32(at, size);
      // A zero where an element's ID starts, which no ID does.
      Uint8List zeroAt(Uint8List bytes, int at) =>
          Uint8List.fromList(bytes)..[at] = 0;
      final webm = webmWithDetails();
      final open = webmWithDetails(open: true);
      // The block's ID, size and track, time and flags come before the frame.
      final block = latin1.decode(open).indexOf(latin1.decode(webmFrame)) - 7;
      expect(open[block], 0xa3);
      // The same box in the movie, before its user data.
      final udta = isoFind(mp4, ['moov', 'udta'])!;
      final shortInMovie = Uint8List.fromList([
        ...mp4.sublist(0, udta.$2),
        ...u32(4),
        ...ascii.encode('junk'),
        ...mp4.sublist(udta.$2),
      ]);
      ByteData.sublistView(
        shortInMovie,
      ).setUint32(moov.$2, moov.$4 - moov.$2 + 8);
      // A MOV whose movie ends with seven bytes that are no box.
      final mov = mp4WithDetails(mov: true);
      final movie = isoFind(mov, ['moov'])!;
      final movTail = Uint8List.fromList([
        ...mov.sublist(0, movie.$4),
        ...ascii.encode(hiddenPlace),
        ...mov.sublist(movie.$4),
      ]);
      ByteData.sublistView(
        movTail,
      ).setUint32(movie.$2, movie.$4 - movie.$2 + hiddenPlace.length);
      // A box claiming more than 4 GB in that movie, before its user data.
      final movUdta = isoFind(mov, ['moov', 'udta'])!;
      final hugeInMovie = Uint8List.fromList([
        ...mov.sublist(0, movUdta.$2),
        ...u32(1),
        ...ascii.encode('junk'),
        ...u32(1),
        ...u32(16),
        ...mov.sublist(movUdta.$2),
      ]);
      ByteData.sublistView(
        hugeInMovie,
      ).setUint32(movie.$2, movie.$4 - movie.$2 + 16);
      final tracksAt = latin1
          .decode(webm)
          .indexOf(latin1.decode([0x16, 0x54, 0xae, 0x6b]));
      // The seek head given one byte more, the first of a four-byte ID, and
      // the segment's two-byte size one more with it.
      final seekAt = latin1
          .decode(webm)
          .indexOf(latin1.decode([0x11, 0x4d, 0x9b, 0x74]));
      final seekEnd = seekAt + 5 + (webm[seekAt + 4] & 0x7f);
      final cutChild = Uint8List.fromList([
        ...webm.sublist(0, seekEnd),
        0x1a,
        ...webm.sublist(seekEnd),
      ]);
      cutChild[seekAt + 4]++;
      final segmentAt = latin1
          .decode(webm)
          .indexOf(latin1.decode([0x18, 0x53, 0x80, 0x67]));
      expect(cutChild[segmentAt + 4] & 0xc0, 0x40);
      ByteData.sublistView(cutChild).setUint16(
        segmentAt + 4,
        ByteData.sublistView(cutChild).getUint16(segmentAt + 4) + 1,
      );
      // The seek head's one-byte size, set to "unknown".
      final unknownSeekHead = Uint8List.fromList(webm)..[seekAt + 4] = 0xff;
      // The cluster's two-byte size, past the segment, a Void after it.
      final longCluster = Uint8List.fromList([...webm, 0xec, 0x80]);
      final cluster = latin1
          .decode(webm)
          .indexOf(latin1.decode([0x1f, 0x43, 0xb6, 0x75]));
      expect(longCluster[cluster + 4] & 0xc0, 0x40);
      longCluster
        ..[cluster + 4] = 0x7f
        ..[cluster + 5] = 0xfe;

      for (final (name, file) in [
        (
          'a 4-byte box before moov',
          Uint8List.fromList([
            ...mp4.sublist(0, moov.$2),
            ...u32(4),
            ...ascii.encode('junk'),
            ...mp4.sublist(moov.$2),
          ]),
        ),
        ('a 4-byte box in the movie before its user data', shortInMovie),
        ('a 64-bit size past 4 GB in the movie', hugeInMovie),
        (
          'a track header larger than its track',
          withSize(mp4, tkhd.$2, trak.$4 - tkhd.$2 + 8),
        ),
        ('cut inside mdat', Uint8List.sublistView(mp4, 0, mdat.$3 + 100)),
        ('ftyp claiming the file', withSize(mp4, 0, mp4.length)),
        ('the WebM\'s tracks', zeroAt(webm, tracksAt)),
        ('a block in a live WebM\'s cluster', zeroAt(open, block)),
        ('the WebM\'s tracks\' size', zeroAt(webm, tracksAt + 4)),
        ('a WebM seek head ending in part of an ID', cutChild),
        ('seven bytes after the movie\'s last box', movTail),
        ('a WebM\'s seek head of unknown size', unknownSeekHead),
        ('a WebM cluster larger than its segment', longCluster),
      ]) {
        expect(
          () => withoutVideoDetails(file),
          throwsFormatException,
          reason: name,
        );
      }
    });

    test('a file cut short is cleaned as far as it holds: an MP4 and a WebM '
        'cut at their last byte, or with zeros after them; a fast-start MP4 '
        'cut inside its GPS samples, which lose what is left of them; and an '
        'MP4 cut inside its movie, before its GPS track or in it, whose media '
        'data no track left refers to become zeros, its frames and sound '
        'kept byte for byte', () {
      final mp4 = mp4WithDetails();
      final webm = webmWithDetails();
      // The movie first: each track's chunk moves on by the movie's size.
      final moov = isoFind(mp4, ['moov'])!;
      final movie = Uint8List.fromList(mp4.sublist(moov.$2, moov.$4));
      final text = latin1.decode(movie);
      for (
        var at = text.indexOf('stco');
        at >= 0;
        at = text.indexOf('stco', at + 4)
      ) {
        final view = ByteData.sublistView(movie);
        view.setUint32(at + 12, view.getUint32(at + 12) + movie.length);
      }
      final ftyp = isoFind(mp4, ['ftyp'])!;
      final fastStart = Uint8List.fromList([
        ...mp4.sublist(0, ftyp.$4),
        ...movie,
        ...mp4.sublist(ftyp.$4, moov.$2),
      ]);
      final gps = latin1.decode(fastStart).indexOf('GPS5');
      final gpsTrack = isoBoxes(
        mp4,
        moov.$3,
        moov.$4,
      ).where((box) => box.$1 == 'trak').elementAt(2);
      final mdat = isoFind(mp4, ['mdat'])!;
      for (final (name, file) in [
        (
          'cut before the GPS track',
          Uint8List.sublistView(mp4, 0, gpsTrack.$2),
        ),
        (
          'cut in the GPS track',
          Uint8List.sublistView(mp4, 0, gpsTrack.$2 + 40),
        ),
      ]) {
        expect(detailsIn(file), contains(hiddenPlace), reason: name);
        final clean = withoutVideoDetails(file);
        expect(clean.length, file.length, reason: name);
        expect(detailsIn(clean), isEmpty, reason: name);
        expect(
          clean.sublist(
            mdat.$3,
            mdat.$3 + videoFrames.length + videoSound.length,
          ),
          [...videoFrames, ...videoSound],
          reason: name,
        );
        expect(
          clean.sublist(
            mdat.$3 + videoFrames.length + videoSound.length,
            mdat.$4,
          ),
          everyElement(0),
          reason: name,
        );
      }
      for (final (name, file) in [
        ('MP4 cut', Uint8List.sublistView(mp4, 0, mp4.length - 1)),
        ('MP4 and zeros', Uint8List.fromList([...mp4, 0, 0, 0, 0])),
        ('WebM cut', Uint8List.sublistView(webm, 0, webm.length - 1)),
        ('WebM and zeros', Uint8List.fromList([...webm, 0, 0, 0, 0])),
        ('fast start cut', Uint8List.sublistView(fastStart, 0, gps + 20)),
      ]) {
        expect(detailsIn(file), isNotEmpty, reason: name);
        final clean = withoutVideoDetails(file);
        expect(clean.length, file.length, reason: name);
        expect(detailsIn(clean), isEmpty, reason: name);
      }
    });

    test('a WebM keeps only what players read: a camera\'s own element in '
        'the segment or after it becomes Void, and bytes missing from its '
        'frame, which throw the walk off, never leave its tags in', () {
      final webm = webmWithDetails();
      final own = ebml(0x1F0A0B0C, ascii.encode('$hiddenCamera serial 1234'));
      final after = Uint8List.fromList([...webm, ...own]);
      // In the segment: its two-byte size grows by the element's.
      final segmentAt = latin1
          .decode(webm)
          .indexOf(latin1.decode([0x18, 0x53, 0x80, 0x67]));
      final inSegment = Uint8List.fromList(after);
      final view = ByteData.sublistView(inSegment);
      view.setUint16(segmentAt + 4, view.getUint16(segmentAt + 4) + own.length);
      for (final file in [inSegment, after]) {
        expect(detailsIn(file), contains(hiddenCamera));
        final clean = withoutVideoDetails(file);
        expect(clean.length, file.length);
        expect(detailsIn(clean), isEmpty);
      }
      final frame = latin1.decode(webm).indexOf(latin1.decode(webmFrame));
      for (var at = frame - 8; at < frame + webmFrame.length; at++) {
        for (var n = 1; n <= 16; n++) {
          final file = Uint8List.fromList([
            ...webm.sublist(0, at),
            ...webm.sublist(at + n),
          ]);
          try {
            final clean = withoutVideoDetails(file);
            expect(detailsIn(clean), isEmpty, reason: '$at, $n bytes');
          } on FormatException {
            // Refused, which keeps them as well.
          }
        }
      }
    });
  });

  group('PDFs keep their pages and lose their document details', () {
    test('a classic PDF: the information dictionary, the XMP streams and the '
        'picture\'s EXIF are blanked in place; every page object is the '
        'same bytes, every offset still holds', () {
      final (:bytes, :offsets) = classicPdf();
      final kept = Uint8List.fromList(bytes);
      expect(detailsIn(bytes), isNotEmpty);
      final clean = withoutPdfDetails(bytes);
      expect(bytes, kept, reason: 'the original is never changed');
      expect(clean.length, bytes.length);
      expect(detailsIn(clean), isEmpty);
      final before = pdfObjects(bytes, offsets);
      final after = pdfObjects(clean, offsets);
      for (final number in [1, 2, 3, 4, 5]) {
        expect(after[number], before[number], reason: 'object $number');
      }
      expect(
        after[6],
        matches(
          RegExp(
            r'^6 0 obj\n<< /Author \(\) +/Creator \(\) +/Producer \(\) +'
            r'/CreationDate \(\) +/ModDate \(\) +/Company \(\) +/Title \(\) +'
            r'/Trapped /False >>\nendobj$',
          ),
        ),
      );
      expect(after[9], matches(RegExp(r'^9 0 obj\n\(\) +\nendobj$')));
      // The XMP streams hold an empty packet, no longer compressed: the
      // compressed one's /Filter and its name are spaces, leaving its
      // dictionary only names and values.
      for (final number in [7, 10]) {
        expect(
          after[number],
          matches(
            RegExp(
              '^$number 0 obj\\n<< /Type /Metadata /Subtype /XML +'
              '/Length \\d+ >>\\nstream\\n',
            ),
          ),
        );
        expect(
          latin1.decode(pdfStreamData(clean, offsets[number]!)).trim(),
          '<?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>'
          '<x:xmpmeta xmlns:x="adobe:ns:meta/"/><?xpacket end="w"?>',
        );
      }
      // The picture: the same scan, its EXIF gone, its length the same.
      final picture = pdfStreamData(clean, offsets[8]!);
      expect(
        jpegParts(picture).$2,
        jpegParts(pdfStreamData(bytes, offsets[8]!)).$2,
      );
      expect(img.decodeJpgExif(picture)?.gpsIfd.gpsLatitude, isNull);
      expect(
        img.decodeJpg(picture)!.getBytes(),
        img.decodeJpg(pdfStreamData(bytes, offsets[8]!))!.getBytes(),
      );
    });

    test('an incrementally updated PDF: every revision\'s information '
        'dictionary is blanked', () {
      final (:bytes, :offsets) = classicPdf(update: true);
      expect(detailsIn(bytes), isNotEmpty);
      final clean = withoutPdfDetails(bytes);
      expect(clean.length, bytes.length);
      expect(detailsIn(clean), isEmpty);
      final after = pdfObjects(clean, offsets);
      expect(after[6], contains('/Author ()'));
      expect(after[11], contains('/Author ()'));
      expect(after[12], matches(RegExp(r'^12 0 obj\n\(\) +\nendobj$')));
    });

    test('a PDF 1.5 with its information dictionary in a compressed object '
        'stream: the stream is compressed again into its space, its other '
        'objects the same text; the cross-reference stream is untouched', () {
      final (:bytes, :offsets, :members) = objectStreamPdf();
      String unpacked(Uint8List file) => latin1.decode(
        ZLibDecoder().decodeBytes(pdfStreamData(file, offsets[10]!)),
      );
      expect(detailsIn(latin1.encode(unpacked(bytes))), isNotEmpty);
      final clean = withoutPdfDetails(bytes);
      expect(clean.length, bytes.length);
      final text = unpacked(clean);
      expect(detailsIn(latin1.encode(text)), isEmpty);
      for (final member in [...members.take(4)]) {
        expect(text, contains(member));
      }
      expect(text.length, unpacked(bytes).length);
      expect(text, contains('/Trapped /False'));
      // Its length object now holds the new, shorter length, which ends
      // where the compressed data ends (its Adler-32 last); blank lines fill
      // the rest before endstream. Nothing moved.
      int length(Uint8List file) => int.parse(
        RegExp(
          r'^11 0 obj\n(\d+) *\nendobj$',
        ).firstMatch(pdfObjects(file, {11: offsets[11]!})[11]!)![1]!,
      );
      expect(length(clean), lessThan(length(bytes)));
      final packed = pdfStreamData(clean, offsets[10]!);
      final adler = ByteData(4)
        ..setUint32(0, getAdler32(ZLibDecoder().decodeBytes(packed)));
      expect(packed.sublist(packed.length - 4), adler.buffer.asUint8List());
      final gap = clean.sublist(
        packed.offsetInBytes + packed.length,
        latin1.decode(clean).indexOf('endstream', packed.offsetInBytes),
      );
      expect(gap, everyElement(0x0a));
      for (final number in [4, 11, 12]) {
        expect(
          latin1.decode(clean.sublist(offsets[number]!, offsets[number]! + 8)),
          startsWith('$number 0 obj'),
        );
      }
      expect(
        clean.sublist(offsets[12]!),
        bytes.sublist(offsets[12]!),
        reason: 'the cross-reference stream',
      );
      expect(
        pdfObjects(clean, {4: offsets[4]!})[4],
        pdfObjects(bytes, {4: offsets[4]!})[4],
      );
      expect(
        latin1.decode(pdfStreamData(clean, offsets[7]!)),
        startsWith('<?xpacket begin=""'),
      );
    });

    test('a PDF 1.5 with its information dictionary in an uncompressed '
        'object stream: the values are blanked where they are and the stream '
        'stays uncompressed, as its dictionary says (DATA-62 line 12)', () {
      final (:bytes, :offsets, :members) = objectStreamPdf(compressed: false);
      final data = pdfStreamData(bytes, offsets[10]!);
      expect(detailsIn(data), isNotEmpty);
      final clean = withoutPdfDetails(bytes);
      expect(clean.length, bytes.length);
      expect(detailsIn(clean), isEmpty);
      // From the object stream on, only the blanked values changed: its
      // dictionary (no /Filter), its length object and the cross-reference
      // stream are the same bytes. Before it, the page's text is.
      final start = data.offsetInBytes;
      for (var i = offsets[10]!; i < bytes.length; i++) {
        if (clean[i] != bytes[i]) {
          expect(i, inInclusiveRange(start, start + data.length - 1));
        }
      }
      expect(
        pdfObjects(clean, {4: offsets[4]!})[4],
        pdfObjects(bytes, {4: offsets[4]!})[4],
      );
      final text = latin1.decode(pdfStreamData(clean, offsets[10]!));
      expect(text.length, data.length);
      for (final member in [...members.take(4)]) {
        expect(text, contains(member));
      }
      expect(
        text,
        matches(
          RegExp(
            r'<< /Author \(\) +/Creator \(\) +/Producer \(\) +'
            r'/CreationDate \(\) +/ModDate \(\) +/Company \(\) +/Title \(\) +'
            r'/Trapped /False >>\n\(\) +\n$',
          ),
        ),
      );
    });

    test('an encrypted PDF, a file whose cross-reference can\'t be read, and '
        'bytes that aren\'t a PDF go as they are', () {
      final (:bytes, offsets: _) = classicPdf();
      final encrypted = Uint8List.fromList(
        latin1.encode(
          latin1.decode(bytes).replaceFirst('/ID [', '/Encrypt 5 0 R /ID ['),
        ),
      );
      expect(withoutPdfDetails(encrypted), same(encrypted));
      final broken = Uint8List.fromList(
        latin1.encode(
          latin1
              .decode(bytes)
              .replaceFirst(RegExp(r'startxref\n\d+'), 'startxref\n7'),
        ),
      );
      expect(withoutPdfDetails(broken), same(broken));
      final text = Uint8List.fromList(utf8.encode('not a PDF $hiddenAuthor'));
      expect(withoutPdfDetails(text), same(text));
    });
  });

  group('what decides the walk', () {
    test('text goes as it is; a picture named as a PDF is still a picture', () {
      final note = Uint8List.fromList(utf8.encode('GPS $hiddenPlace'));
      expect(withoutHiddenDetails(note, 'text/plain'), same(note));
      expect(
        detailsIn(withoutHiddenDetails(jpegWithDetails(), 'application/pdf')),
        isEmpty,
      );
      expect(
        detailsIn(withoutHiddenDetails(jpegWithDetails(), 'image/png')),
        isEmpty,
      );
    });
  });
}
