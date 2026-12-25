import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/services/models/mirror/mirror_resolver.dart';
import 'package:buddy/services/models/mirror/resumable_download.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

/// SET-49 line 6: the copy loop wrote whatever a server sent, so a body that
/// never ended filled the disk before the size check after it.
void main() {
  final original = HttpOverrides.current;
  late Directory root;
  late HttpServer server;
  final file = Uint8List.fromList(List.generate(1000, (i) => i % 251));
  final fileSha = sha256.convert(file).toString();

  setUp(() async {
    HttpOverrides.global = null;
    root = await Directory.systemTemp.createTemp('download-cap');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  });

  tearDown(() async {
    await server.close(force: true);
    await root.delete(recursive: true);
    HttpOverrides.global = original;
  });

  String url() => 'http://127.0.0.1:${server.port}/model.bin';

  /// Sends [chunks] of [size] bytes (64 KiB) with no Content-Length, as long
  /// as the client reads: its writes fail once the client hangs up.
  Future<void> sendEndlessly(
    HttpResponse response, {
    int chunks = 160,
    int size = 64 * 1024,
  }) async {
    try {
      for (var i = 0; i < chunks; i++) {
        response.add(Uint8List(size));
        await response.flush();
      }
      await response.close();
    } catch (_) {
      // The client stopped reading.
    }
  }

  /// Downloads into [dest], recording the largest `.part` seen on disk.
  Future<({Object? error, int largestPart})> download(String dest) async {
    var largest = 0;
    Object? error;
    void measure() {
      final part = File('$dest.part');
      if (part.existsSync() && part.lengthSync() > largest) {
        largest = part.lengthSync();
      }
    }

    try {
      await resumableDownload(
        dio: Dio(),
        resolved: ResolvedDownload(
          urls: [url()],
          expectedBytes: file.length,
          sha256: fileSha,
        ),
        destPath: dest,
        token: CancelToken(),
        onReceiveProgress: (_, _) => measure(),
        onVerifying: measure,
      );
    } catch (e) {
      error = e;
    }
    return (error: error, largestPart: largest);
  }

  test(
    'a body past the published size stops at it and fails the source',
    () async {
      server.listen((request) => sendEndlessly(request.response));
      final dest = '${root.path}/model.bin';

      final result = await download(dest);

      expect(result.largestPart, lessThanOrEqualTo(file.length));
      expect(result.error, isA<DownloadSizeMismatch>());
      expect(File('$dest.part').existsSync(), isFalse);
      expect(File(dest).existsSync(), isFalse);
    },
  );

  test('a resume whose server sends past the remaining bytes stops at the '
      'published size', () async {
    final dest = '${root.path}/model.bin';
    File('$dest.part').writeAsBytesSync(file.sublist(0, 500));
    File('$dest.part.json').writeAsStringSync(
      jsonEncode({
        'url': url(),
        'expectedBytes': file.length,
        'sha256': fileSha,
        'etag': null,
        'lastModified': null,
      }),
    );
    server.listen((request) async {
      request.response
        ..statusCode = HttpStatus.partialContent
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes 500-999/1000');
      // Chunks smaller than the 500 bytes left, so only a cap measured
      // from the bytes already on disk stops them at the published size.
      await sendEndlessly(request.response, chunks: 64, size: 100);
    });

    final result = await download(dest);

    expect(result.largestPart, lessThanOrEqualTo(file.length));
    expect(result.error, isA<DownloadSizeMismatch>());
    expect(File('$dest.part').existsSync(), isFalse);
  });

  test('a body of the published size still installs', () async {
    server.listen((request) async {
      request.response.add(file);
      await request.response.close();
    });
    final dest = '${root.path}/model.bin';

    final result = await download(dest);

    expect(result.error, isNull);
    expect(File(dest).readAsBytesSync(), file);
  });
}
