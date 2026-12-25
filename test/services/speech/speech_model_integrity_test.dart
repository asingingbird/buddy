import 'dart:io';

import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('downloaded artifact verification', () {
    test('SHA-256 is computed from a file stream', () async {
      final dir = await Directory.systemTemp.createTemp('buddy-speech-hash-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final file = File('${dir.path}/chunked.bin');
      final sink = file.openWrite();
      sink.add(const [0x61]);
      sink.add(const [0x62, 0x63]);
      await sink.close();

      expect(
        await sha256OfFile(file.path),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
    });

    test('exact size passes and a truncated artifact is rejected', () {
      expect(
        () => verifyExpectedFileSize(
          label: 'model.gguf',
          expectedBytes: 3,
          actualBytes: 3,
        ),
        returnsNormally,
      );
      expect(
        () => verifyExpectedFileSize(
          label: 'model.gguf',
          expectedBytes: 3,
          actualBytes: 2,
        ),
        throwsA(
          isA<Exception>().having(
            (error) => error.toString(),
            'message',
            contains('expected 3 bytes, got 2'),
          ),
        ),
      );
    });
  });
}
