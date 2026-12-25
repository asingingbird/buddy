import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:flutter_test/flutter_test.dart';

/// SPEECH-55: a speech archive is extracted as it is read. Decoding it whole
/// held the compressed archive, its tar and every file in memory at once:
/// about 1 GB more at the peak for Kokoro's 349 MB, enough for a phone to end
/// Buddy.
///
/// Kept in a file of its own: the peak is the process's high-water mark, so
/// nothing that runs before it in the same process may raise it.
void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('speech-archive'));
  tearDown(() => dir.delete(recursive: true));

  test('extraction holds a window of the archive, not all of it', () {
    // Model weights barely compress, so the payload is random. Encoding 48
    // MiB of it would take long; bzip2 decoders read concatenated streams
    // (as pbzip2 writes), so one random MiB is encoded once and repeated.
    const mib = 1 << 20;
    const pieces = 48;
    final random = Random(55);
    final piece = Uint8List.fromList([
      for (var i = 0; i < mib; i++) random.nextInt(256),
    ]);
    final archive = File('${dir.path}/model.tar.bz2');
    final out = archive.openSync(mode: FileMode.write);
    final header = OutputMemoryStream();
    (TarFile()
          ..filename = 'sherpa-test/model.onnx'
          ..fileSize = pieces * mib
          ..typeFlag = TarFile.normalFile)
        .write(header, headerOnly: true);
    out.writeFromSync(BZip2Encoder().encodeBytes(header.getBytes()));
    final body = BZip2Encoder().encodeBytes(piece);
    for (var i = 0; i < pieces; i++) {
      out.writeFromSync(body);
    }
    // The end of the tar: two zero blocks.
    out.writeFromSync(BZip2Encoder().encodeBytes(Uint8List(1024)));
    out.closeSync();
    expect(archive.lengthSync(), greaterThan(pieces * mib));

    final before = ProcessInfo.maxRss;
    final top = extractSpeechArchive(archive.path, '${dir.path}/staging');
    final rise = ProcessInfo.maxRss - before;

    expect(top, 'sherpa-test');
    final model = File('${dir.path}/staging/sherpa-test/model.onnx');
    expect(model.lengthSync(), pieces * mib);
    final written = model.openSync();
    try {
      written.setPositionSync((pieces - 1) * mib);
      expect(written.readSync(64), piece.sublist(0, 64));
    } finally {
      written.closeSync();
    }
    // The whole-buffer decode raised the peak by 61 MiB here on Linux (it
    // held about three times the payload, above an earlier high-water
    // mark); streaming raised it by none.
    expect(
      rise,
      lessThan(pieces * mib ~/ 2),
      reason: 'the archive, its tar or a whole file was held in memory',
    );
  });

  test('a tar cut short inside a sound bzip2 stream is refused', () {
    // The sha256 vouches for these bytes; only the extractor can tell the
    // model file inside ends early.
    final random = Random(7);
    final payload = [for (var i = 0; i < 4096; i++) random.nextInt(256)];
    final tar = TarEncoder().encode(
      Archive()..addFile(
        ArchiveFile('sherpa-test/model.onnx', payload.length, payload),
      ),
    );
    final archive = File(
      '${dir.path}/cut.tar.bz2',
    )..writeAsBytesSync(BZip2Encoder().encodeBytes(tar.sublist(0, 512 + 1000)));

    expect(
      () => extractSpeechArchive(archive.path, '${dir.path}/staging'),
      throwsFormatException,
    );
  });

  test('a damaged check past the end of the tar is refused', () {
    // The tar ends before the bzip2 stream does: its checksum of the whole
    // stream comes last, and is met only when the stream is read to its end.
    final tar = TarEncoder().encode(
      Archive()
        ..addFile(ArchiveFile('sherpa-test/tokens.txt', 3, [97, 32, 49])),
    );
    final bytes = BZip2Encoder().encodeBytes(tar);
    bytes[bytes.length - 2] ^= 0xff; // inside the stream's checksum
    final archive = File('${dir.path}/tail.tar.bz2')..writeAsBytesSync(bytes);

    expect(
      () => extractSpeechArchive(archive.path, '${dir.path}/staging'),
      throwsFormatException,
    );
  });
}
