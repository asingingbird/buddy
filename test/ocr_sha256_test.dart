import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

/// The model check hashes about 45 MB on the first readiness check of a
/// process; it runs in a background isolate so the UI isolate stays free
/// (design §5.1.3). Same digests, same failure, wherever it runs.
void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('ocr_sha256_'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> expectDigest(Uint8List bytes) async {
    final file = File('${dir.path}/f${bytes.length}')..writeAsBytesSync(bytes);
    expect(await ocrSha256OfFile(file), sha256.convert(bytes).toString());
  }

  test('digests match crypto for empty, small and 3 MB files', () async {
    await expectDigest(Uint8List(0));
    await expectDigest(Uint8List.fromList(List.generate(1000, (i) => i * 7)));
    await expectDigest(
      Uint8List.fromList(List.generate(3 << 20, (i) => (i * 31) ^ (i >> 9))),
    );
  });

  test('a missing file fails as reading it does', () async {
    await expectLater(
      ocrSha256OfFile(File('${dir.path}/missing.onnx')),
      throwsA(isA<FileSystemException>()),
    );
  });
}
