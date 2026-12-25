// SPEECH-50 line 2 A (owner, 2026-11-25): a model download whose mirror
// answers with a whole body of the wrong size, a proxy's or a captive
// portal's own page, ended "Failed to download PP-OCRv6: Something went
// wrong.", where the same check's checksum failure says "The download was
// damaged. Try again." (SPEECH-38.9 A). Both now say it was damaged.
// BD-SPEECH-57.1 C (owner, 2026-12-01): the toast says that; the copy kept
// in Notifications also says where to choose another mirror.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/mirror/mirror_resolver.dart';
import 'package:buddy/services/models/mirror/resumable_download.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';

/// A raw HTTP server that answers 200 with [body] and its own correct
/// Content-Length, and counts the requests.
Future<(ServerSocket, List<int>)> _server(List<int> body) async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final hits = <int>[0];
  server.listen((socket) async {
    final request = StringBuffer();
    await for (final chunk in socket) {
      request.write(latin1.decode(chunk));
      if (request.toString().contains('\r\n\r\n')) break;
    }
    hits[0]++;
    socket.add(
      latin1.encode(
        'HTTP/1.1 200 OK\r\nContent-Length: ${body.length}\r\n'
        'Content-Type: text/html\r\n\r\n',
      ),
    );
    socket.add(body);
    await socket.flush();
    await socket.close();
  });
  return (server, hits);
}

void main() {
  final model = Uint8List.fromList(List.generate(4096, (i) => i % 251));
  final modelSha = sha256.convert(model).toString();

  Future<Object?> download(List<int> body, Directory dir) async {
    final (server, _) = await _server(body);
    addTearDown(server.close);
    try {
      await resumableDownload(
        dio: Dio(),
        resolved: ResolvedDownload(
          urls: ['http://127.0.0.1:${server.port}/model.bin'],
          expectedBytes: model.length,
          sha256: modelSha,
        ),
        destPath: '${dir.path}/model.bin',
        token: CancelToken(),
      );
    } catch (e) {
      return e;
    }
    return null;
  }

  for (final (name, body) in [
    (
      'a short page',
      utf8.encode('<html><body>Sign in to the network</body></html>'),
    ),
    ('a body too large', List<int>.filled(model.length * 3, 7)),
  ]) {
    test('$name fails as a damaged download, its bytes thrown away', () async {
      final dir = Directory.systemTemp.createTempSync('model-size-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final error = await download(body, dir);
      expect(error, isA<DownloadSizeMismatch>());
      expect(File('${dir.path}/model.bin.part').existsSync(), isFalse);
      expect(File('${dir.path}/model.bin.part.json').existsSync(), isFalse);
      expect(File('${dir.path}/model.bin').existsSync(), isFalse);
    });
  }

  test('a right-sized body with the wrong bytes is still a checksum '
      'mismatch', () async {
    final dir = Directory.systemTemp.createTempSync('model-size-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final error = await download(List<int>.filled(model.length, 1), dir);
    expect(error, isA<ChecksumMismatch>());
  });

  test('verifyDownload names a wrong size as a size mismatch', () async {
    final dir = Directory.systemTemp.createTempSync('model-size-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/short.bin')..writeAsStringSync('short');
    await expectLater(
      verifyDownload(
        file: file,
        resolved: ResolvedDownload(
          urls: const ['https://example.test/x'],
          expectedBytes: 999,
          sha256: modelSha,
        ),
      ),
      throwsA(isA<DownloadSizeMismatch>()),
    );
    expect(file.existsSync(), isFalse);
  });

  for (final (locale, toast, kept) in const [
    (
      Locale('en'),
      'Failed to download PP-OCRv6: The download was damaged. Try again.',
      'Failed to download PP-OCRv6: The download was damaged. Try again, '
          'or choose another mirror in Settings → General → Model downloads.',
    ),
    (
      Locale('zh'),
      'PP-OCRv6 下载失败：下载的文件已损坏，请重试。',
      'PP-OCRv6 下载失败：下载的文件已损坏。请重试，或在“设置 → 通用 → 模型下载”中选择其他镜像。',
    ),
  ]) {
    test('the notice says the download was damaged '
        '(${locale.languageCode})', () {
      final l10n = lookupAppLocalizations(locale);
      const error = DownloadSizeMismatch(
        'model.bin.part is 53 bytes, '
        'expected 4096',
      );
      final notice = describeErrorNotice(
        l10n,
        error,
        context: ErrorContext.tool,
      );
      // As the download coordinator words a failed download: the toast's
      // text, and the copy kept in Notifications.
      expect(l10n.modelDownloadFailed('PP-OCRv6', notice.summary!), toast);
      expect(l10n.modelDownloadFailed('PP-OCRv6', notice.message), kept);
    });
  }
}
