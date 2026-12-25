// DATA-60: a crafted video or PDF of a few kilobytes made the upload
// cleaners, which run on an isolate Stop can't end, fill memory or run for
// hours. Each such file is now cleaned or given up within what its size
// allows: a video given up is refused, a PDF goes as it is, as one Buddy
// can't read does.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:buddy/core/pdf_metadata.dart';
import 'package:buddy/core/video_metadata.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/hidden_details_samples.dart';

/// [clean] run on [input] on an isolate of its own, as Buddy runs it: what
/// came of it ('same' for [input] itself, the copy it made, or the error it
/// threw), how long it took, and by how many megabytes the process grew at
/// most meanwhile.
Future<({Object? result, Duration time, int peakMb})> measure(
  Uint8List input,
  Uint8List Function(Uint8List) clean,
) async {
  final before = ProcessInfo.currentRss;
  var peak = before;
  final sampler = Timer.periodic(const Duration(milliseconds: 2), (_) {
    peak = max(peak, ProcessInfo.currentRss);
  });
  final watch = Stopwatch()..start();
  final Object? result;
  try {
    result = await Isolate.run(() {
      try {
        final out = clean(input);
        return identical(out, input) ? 'same' : out;
      } catch (error) {
        return error;
      }
    });
  } finally {
    sampler.cancel();
  }
  return (
    result: result,
    time: watch.elapsed,
    peakMb: (max(peak, ProcessInfo.currentRss) - before) >> 20,
  );
}

/// An MP4 whose video track claims [perChunk] one-byte samples in each of
/// [chunks] chunks, every one at the start of its 100,000 bytes of media
/// data, and, with [timecode], a timecode track of one sample there too.
Uint8List claimingMp4({
  required int chunks,
  required int perChunk,
  bool timecode = false,
}) {
  final ftyp = isoBox('ftyp', [
    ...latin1.encode('isom'),
    ...u32(512),
    ...latin1.encode('isom'),
  ]);
  final first = ftyp.length + 8;
  Uint8List track(String kind, int chunks, int perChunk, int size) => isoBox(
    'trak',
    isoBox('mdia', [
      ...handler(kind),
      ...isoBox(
        'minf',
        isoBox('stbl', [
          ...isoBox('stsc', [
            ...u32(0),
            ...u32(1),
            ...u32(1),
            ...u32(perChunk),
            ...u32(1),
          ]),
          ...isoBox('stsz', [...u32(0), ...u32(size), ...u32(0xffffffff)]),
          ...isoBox('stco', [
            ...u32(0),
            ...u32(chunks),
            for (var i = 0; i < chunks; i++) ...u32(first),
          ]),
        ]),
      ),
    ]),
  );
  return Uint8List.fromList([
    ...ftyp,
    ...isoBox('mdat', List.filled(100000, 7)),
    ...isoBox('moov', [
      ...track('vide', chunks, perChunk, 1),
      if (timecode) ...track('tmcd', 1, 1, 4),
    ]),
  ]);
}

/// A PDF of [objects] (each a body after `N 0 obj`, its number from 1),
/// listed in a classic cross-reference whose trailer holds [trailer].
Uint8List classicFile(List<List<int>> objects, {String trailer = ''}) {
  final out = BytesBuilder()..add(latin1.encode('%PDF-1.4\n'));
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(out.length);
    out
      ..add(latin1.encode('${i + 1} 0 obj\n'))
      ..add(objects[i])
      ..add(latin1.encode('\nendobj\n'));
  }
  final xref = out.length;
  final table = StringBuffer('xref\n0 ${objects.length + 1}\n')
    ..write('0000000000 65535 f \n');
  for (final offset in offsets) {
    table.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  table.write(
    'trailer\n<< /Size ${objects.length + 1} $trailer >>\n'
    'startxref\n$xref\n%%EOF\n',
  );
  out.add(latin1.encode(table.toString()));
  return out.toBytes();
}

/// A PDF whose only object is a cross-reference stream with [dict] and
/// [data].
Uint8List xrefStreamFile(String dict, List<int> data) {
  final head = latin1.encode('%PDF-1.5\n');
  return Uint8List.fromList([
    ...head,
    ...latin1.encode(
      '1 0 obj\n<< /Type /XRef $dict /Length ${data.length} >>\nstream\n',
    ),
    ...data,
    ...latin1.encode('\nendstream\nendobj\nstartxref\n${head.length}\n%%EOF\n'),
  ]);
}

/// [count] streams of [dict] whose data runs on, by their lengths or for
/// want of an `endstream`, to the one `endstream` at the end: each holds
/// what follows it.
Uint8List overlappingStreams(int count, String dict, List<int> data) {
  const placeholder = '/Length 0000000000';
  final objects = [
    for (var i = 0; i < count; i++)
      [...latin1.encode('<< $dict $placeholder >>\nstream\n'), ...data],
  ];
  final file = classicFile(objects);
  final text = latin1.decode(file);
  final end = text.lastIndexOf('\nendobj\n');
  final copy = Uint8List.fromList([
    ...file.sublist(0, end),
    ...latin1.encode('\nendstream'),
    ...file.sublist(end),
  ]);
  // Each /Length reaches the endstream; the xref offsets before it hold.
  final endstream = end + 1;
  var at = 0;
  final copyText = latin1.decode(copy);
  while ((at = copyText.indexOf(placeholder, at)) >= 0) {
    final start = copyText.indexOf('stream\n', at) + 7;
    final digits = (endstream - 1 - start).toString().padLeft(10, '0');
    copy.setAll(at + 8, latin1.encode(digits));
    at += placeholder.length;
  }
  // The cross-reference moved by the 10 bytes of endstream.
  final fixed = latin1
      .decode(copy)
      .replaceFirstMapped(
        RegExp(r'startxref\n(\d+)'),
        (m) => 'startxref\n${int.parse(m[1]!) + 10}',
      );
  return Uint8List.fromList(latin1.encode(fixed));
}

void main() {
  group('videos', () {
    test('a sample table claiming a billion one-byte samples, ten thousand '
        'chunks at one place, is read a chunk at a time: with no timed '
        'metadata to zero it is not read at all; with a timecode track the '
        'file, claiming more than it holds, is refused', () async {
      for (final (chunks, perChunk) in [(40, 100000), (10000, 100000)]) {
        final plain = claimingMp4(chunks: chunks, perChunk: perChunk);
        final cleaned = await measure(plain, withoutVideoDetails);
        expect(cleaned.result, isA<Uint8List>());
        expect(cleaned.time, lessThan(const Duration(milliseconds: 500)));
        final timed = claimingMp4(
          chunks: chunks,
          perChunk: perChunk,
          timecode: true,
        );
        final refused = await measure(timed, withoutVideoDetails);
        expect(refused.result, isA<FormatException>());
        expect(refused.time, lessThan(const Duration(milliseconds: 500)));
        expect(refused.peakMb, lessThan(64));
      }
    });
  });

  group('PDFs go as they are once they cost more than their size allows', () {
    test('an XRef stream with /W [0 0 0], listing a billion objects in no '
        'bytes', () async {
      final file = xrefStreamFile('/Size 1000000000 /W [0 0 0]', const []);
      final cleaned = await measure(file, withoutPdfDetails);
      expect(cleaned.result, 'same');
      expect(cleaned.time, lessThan(const Duration(milliseconds: 500)));
    });

    test('fifteen thousand strings, each read from its own object, each '
        'running on to the end: literal ones opening where the one before is '
        'still open, closed at the end or never, and hex strings that never '
        'close', () async {
      const count = 15000;
      final literal = classicFile([
        for (var i = 0; i < count; i++) latin1.encode('('),
      ]);
      // Close them all at the end, inside the last object, and point
      // startxref at the cross-reference again.
      final last = latin1.decode(literal).lastIndexOf('(\nendobj');
      final closed = latin1
          .decode(
            Uint8List.fromList([
              ...literal.sublist(0, last + 1),
              ...List.filled(count, 0x29),
              ...literal.sublist(last + 1),
            ]),
          )
          .replaceFirstMapped(
            RegExp(r'startxref\n(\d+)'),
            (m) => 'startxref\n${int.parse(m[1]!) + count}',
          );
      final hex = classicFile([
        for (var i = 0; i < count; i++) latin1.encode('<41'),
      ]);
      for (final file in [
        Uint8List.fromList(latin1.encode(closed)),
        literal,
        hex,
      ]) {
        final cleaned = await measure(file, withoutPdfDetails);
        expect(cleaned.result, 'same');
        expect(cleaned.time, lessThan(const Duration(seconds: 1)));
      }
    });

    test('eighty thousand objects read from within one run of spaces, and '
        'from within one long number', () async {
      const count = 80000;
      for (final run in [' ' * count, '0' * count]) {
        const head = '%PDF-1.4\n';
        final body = '$head${run}1 0 obj null endobj\n';
        final table = StringBuffer('xref\n0 ${count + 1}\n')
          ..write('0000000000 65535 f \n');
        for (var i = 0; i < count; i++) {
          table.write(
            '${(head.length + i).toString().padLeft(10, '0')} 00000 n \n',
          );
        }
        table.write(
          'trailer\n<< /Size ${count + 1} >>\n'
          'startxref\n${body.length}\n%%EOF\n',
        );
        final file = Uint8List.fromList(latin1.encode('$body$table'));
        final cleaned = await measure(file, withoutPdfDetails);
        expect(cleaned.result, 'same');
        expect(cleaned.time, lessThan(const Duration(seconds: 1)));
      }
    });

    test('five hundred arrays of a thousand numbers, each read from its own '
        'object, each opening where the one before is still open', () async {
      final file = classicFile([
        for (var i = 0; i < 500; i++) latin1.encode('[${'0 ' * 1000}'),
      ]);
      final cleaned = await measure(file, withoutPdfDetails);
      expect(cleaned.result, 'same');
      expect(cleaned.time, lessThan(const Duration(milliseconds: 1500)));
    });

    test(
      'eight thousand pictures with a wrong /Length and no endstream',
      () async {
        final file = classicFile([
          for (var i = 0; i < 8000; i++)
            latin1.encode(
              '<< /Subtype /Image /Filter /DCTDecode /Length 99999999 >>\n'
              'stream\n${'x' * 54}',
            ),
        ]);
        final cleaned = await measure(file, withoutPdfDetails);
        expect(cleaned.result, 'same');
        expect(cleaned.time, lessThan(const Duration(seconds: 1)));
      },
    );

    test('six thousand XMP streams and six thousand pictures, each running '
        'by its /Length to the one endstream at the end', () async {
      for (final (dict, data) in [
        ('/Type /Metadata /Subtype /XML', ascii.encode('<x:xmpmeta/>')),
        (
          '/Subtype /Image /Filter /DCTDecode',
          [0xff, 0xd8, 0xff, 0xe1, 0, 4, 0x41, 0x41, 0xff, 0xda],
        ),
      ]) {
        final file = overlappingStreams(6000, dict, data);
        final cleaned = await measure(file, withoutPdfDetails);
        expect(cleaned.result, 'same', reason: dict);
        expect(cleaned.time, lessThan(const Duration(seconds: 1)));
      }
    });

    test('an XRef stream that inflates a thousandfold, to a gigabyte', () async {
      // Compressed a megabyte at a time, so the test holds no gigabyte itself.
      final packed = BytesBuilder();
      final encoder = ZLibCodec(level: 9).encoder.startChunkedConversion(
        ByteConversionSink.withCallback(packed.add),
      );
      final zeros = Uint8List(1 << 20);
      for (var i = 0; i < 1024; i++) {
        encoder.add(zeros);
      }
      encoder.close();
      final head = latin1.encode('%PDF-1.5\n');
      final body = packed.toBytes();
      final file = Uint8List.fromList([
        ...head,
        ...latin1.encode(
          '1 0 obj\n<< /Type /XRef /Size 2 /W [1 4 2] /Filter /FlateDecode '
          '/Length ${body.length} >>\nstream\n',
        ),
        ...body,
        ...latin1.encode(
          '\nendstream\nendobj\nstartxref\n${head.length}\n%%EOF\n',
        ),
      ]);
      expect(file.length, lessThan(2 << 20));
      final cleaned = await measure(file, withoutPdfDetails);
      expect(cleaned.result, 'same');
      expect(cleaned.time, lessThan(const Duration(seconds: 1)));
      expect(cleaned.peakMb, lessThan(128));
    });

    test('an information dictionary naming ten strings, each in an object '
        'stream that inflates to 30 MB, in a file of 8 MB: what it inflates '
        'is held at most four times the file', () async {
      final w = PdfWriter(latin1.encode('%PDF-1.5\n'));
      final keys = [for (var k = 0; k < 10; k++) '/K$k ${12 + k} 0 R'];
      w.object(1, '<< ${keys.join(' ')} >>');
      final spaces = Uint8List(30 << 20)..fillRange(0, 30 << 20, 0x20);
      for (var k = 0; k < 10; k++) {
        final head = '${12 + k} 0 ';
        final packed = ZLibEncoder().encodeBytes(
          (BytesBuilder(copy: false)
                ..add(latin1.encode('$head(x)'))
                ..add(spaces))
              .toBytes(),
        );
        w.offsets[2 + k] = w.out.length;
        w.out
          ..add(
            latin1.encode(
              '${2 + k} 0 obj\n<< /Type /ObjStm /N 1 /First ${head.length} '
              '/Filter /FlateDecode /Length ${packed.length} >>\nstream\n',
            ),
          )
          ..add(packed)
          ..add(latin1.encode('\nendstream\nendobj\n'));
      }
      // Eight megabytes of a stream nothing reads.
      w.stream(22, '', Uint8List(8 << 20));
      final xrefAt = w.out.length;
      final rows = [
        for (var n = 0; n <= 23; n++)
          if (n == 0)
            [0, ...u32(0), 0, 0]
          else if (n <= 11 || n == 22)
            [1, ...u32(w.offsets[n]!), 0, 0]
          else if (n <= 21)
            [2, ...u32(n - 10), 0, 0]
          else
            [1, ...u32(xrefAt), 0, 0],
      ].expand((row) => row).toList();
      w.out
        ..add(
          latin1.encode(
            '23 0 obj\n<< /Type /XRef /Size 24 /W [1 4 2] /Info 1 0 R '
            '/Length ${rows.length} >>\nstream\n',
          ),
        )
        ..add(rows)
        ..add(
          latin1.encode('\nendstream\nendobj\nstartxref\n$xrefAt\n%%EOF\n'),
        );
      final file = w.out.toBytes();
      final cleaned = await measure(file, withoutPdfDetails);
      expect(cleaned.result, 'same');
      expect(cleaned.time, lessThan(const Duration(seconds: 2)));
      expect(cleaned.peakMb, lessThan(200));
    });

    test('an XRef stream of ten million one-byte rows, each an object in an '
        'object stream', () async {
      final file = xrefStreamFile(
        '/Size 10000000 /W [1 0 0]',
        Uint8List(10000000)..fillRange(0, 10000000, 2),
      );
      final cleaned = await measure(file, withoutPdfDetails);
      expect(cleaned.result, 'same');
      expect(cleaned.time, lessThan(const Duration(seconds: 2)));
      expect(cleaned.peakMb, lessThan(200));
    });

    test('an array of sixteen million numbers', () async {
      final file = classicFile([latin1.encode('[${'0 ' * 16000000}]')]);
      final cleaned = await measure(file, withoutPdfDetails);
      expect(cleaned.result, 'same');
      expect(cleaned.time, lessThan(const Duration(milliseconds: 1500)));
    });

    test('two hundred and fifty-six revisions each reading again one '
        'uncompressed XRef stream of four million rows', () async {
      const rows = 4000000;
      final out = BytesBuilder()..add(latin1.encode('%PDF-1.5\n'));
      final stream = out.length;
      out
        ..add(
          latin1.encode(
            '1 0 obj\n<< /Type /XRef /Size $rows /W [1 0 0] /Length $rows >>\n'
            'stream\n',
          ),
        )
        ..add(Uint8List(rows))
        ..add(latin1.encode('\nendstream\nendobj\n'));
      // Each revision's table lists nothing and points at the one before,
      // and at the stream.
      final sections = <int>[];
      for (var i = 0; i < 256; i++) {
        sections.add(out.length);
        out.add(
          latin1.encode(
            'xref\n0 0\ntrailer\n<< /Size 1 /XRefStm $stream'
            '${i == 0 ? '' : ' /Prev ${sections[i - 1]}'} >>\n',
          ),
        );
      }
      out.add(latin1.encode('startxref\n${sections.last}\n%%EOF\n'));
      final file = out.toBytes();
      final cleaned = await measure(file, withoutPdfDetails);
      expect(cleaned.result, 'same');
      expect(cleaned.time, lessThan(const Duration(seconds: 1)));
    });
  });

  test('an object stream is read only for the members a cleaning needs: '
      'its information dictionary is blanked though twenty other members '
      'are each a million numbers', () async {
    final info = latin1.encode(infoDictionary(9));
    final big = latin1.encode('[${'0 ' * 1000000}]');
    // Member 6, the information dictionary, then twenty members all at the
    // one array.
    final header = StringBuffer('6 0 ');
    for (var n = 100; n < 120; n++) {
      header.write('$n ${info.length + 1} ');
    }
    final first = header.length;
    final data = [...latin1.encode('$header'), ...info, 0x0a, ...big];
    final packed = ZLibEncoder().encodeBytes(data);
    final w = PdfWriter(latin1.encode('%PDF-1.5\n'));
    w.offsets[10] = w.out.length;
    w.out
      ..add(
        latin1.encode(
          '10 0 obj\n<< /Type /ObjStm /N 21 /First $first '
          '/Filter /FlateDecode /Length ${packed.length} >>\nstream\n',
        ),
      )
      ..add(packed)
      ..add(latin1.encode('\nendstream\nendobj\n'));
    final xrefAt = w.out.length;
    final rows = [
      for (var n = 0; n <= 11; n++)
        switch (n) {
          6 => [2, ...u32(10), ...u16(0)],
          10 => [1, ...u32(w.offsets[10]!), 0, 0],
          11 => [1, ...u32(xrefAt), 0, 0],
          _ => [0, ...u32(0), 0, 0],
        },
    ].expand((row) => row).toList();
    w.out
      ..add(
        latin1.encode(
          '11 0 obj\n<< /Type /XRef /Size 12 /W [1 4 2] /Info 6 0 R '
          '/Length ${rows.length} >>\nstream\n',
        ),
      )
      ..add(rows)
      ..add(latin1.encode('\nendstream\nendobj\nstartxref\n$xrefAt\n%%EOF\n'));
    final file = w.out.toBytes();
    String unpacked(Uint8List bytes) => latin1.decode(
      ZLibDecoder().decodeBytes(pdfStreamData(bytes, w.offsets[10]!)),
    );
    expect(detailsIn(latin1.encode(unpacked(file))), isNotEmpty);
    final cleaned = await measure(file, withoutPdfDetails);
    expect(cleaned.result, isA<Uint8List>());
    final clean = cleaned.result! as Uint8List;
    expect(clean.length, file.length);
    expect(detailsIn(latin1.encode(unpacked(clean))), isEmpty);
    expect(cleaned.time, lessThan(const Duration(seconds: 1)));
  });

  test('random damage to the samples never makes a cleaner throw anything '
      'but FormatException for a video, or anything for a PDF, grow the '
      'file, or take long', () {
    final random = Random(60);
    Uint8List damage(Uint8List bytes) {
      final copy = Uint8List.fromList(bytes);
      switch (random.nextInt(3)) {
        case 0:
          for (var i = random.nextInt(4) + 1; i > 0; i--) {
            copy[random.nextInt(copy.length)] = random.nextInt(256);
          }
          return copy;
        case 1:
          return Uint8List.sublistView(copy, 0, random.nextInt(copy.length));
        default:
          final at = random.nextInt(copy.length);
          return Uint8List.fromList([
            ...copy.sublist(0, at),
            ...copy.sublist(min(copy.length, at + random.nextInt(16) + 1)),
          ]);
      }
    }

    final samples = <(Uint8List, Uint8List Function(Uint8List))>[
      (mp4WithDetails(), withoutVideoDetails),
      (mp4WithDetails(mov: true), withoutVideoDetails),
      (webmWithDetails(), withoutVideoDetails),
      (webmWithDetails(open: true), withoutVideoDetails),
      (classicPdf().bytes, withoutPdfDetails),
      (classicPdf(update: true).bytes, withoutPdfDetails),
      (objectStreamPdf().bytes, withoutPdfDetails),
      (objectStreamPdf(compressed: false).bytes, withoutPdfDetails),
    ];
    for (final (sample, clean) in samples) {
      for (var i = 0; i < 400; i++) {
        final input = damage(sample);
        final watch = Stopwatch()..start();
        try {
          expect(clean(input).length, input.length);
        } on FormatException {
          expect(clean, same(withoutVideoDetails));
        }
        expect(watch.elapsed, lessThan(const Duration(milliseconds: 200)));
      }
    }
  });
}
