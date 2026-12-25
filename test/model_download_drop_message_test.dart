// SPEECH-45 line 3: a model download whose last mirror closes the
// connection before the body is complete fails with Dart's HttpException,
// which the shared error text read as "Something went wrong." rather than
// the network error a reset or a refused connection gets.
import 'dart:convert';
import 'dart:io';

import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/models/mirror/mirror_resolver.dart';
import 'package:buddy/services/models/mirror/resumable_download.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

final _en = AppLocalizationsEn();

/// A raw HTTP server that announces [size] bytes, sends [sent] of them and
/// then closes ([reset]: destroys) the socket.
Future<ServerSocket> _server(int size, int sent, {bool reset = false}) async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((socket) async {
    final request = StringBuffer();
    await for (final chunk in socket) {
      request.write(latin1.decode(chunk));
      if (request.toString().contains('\r\n\r\n')) break;
    }
    socket.add(
      latin1.encode(
        'HTTP/1.1 200 OK\r\nContent-Length: $size\r\n'
        'Content-Type: application/octet-stream\r\n\r\n',
      ),
    );
    socket.add(List<int>.filled(sent, 7));
    await socket.flush();
    if (reset) {
      socket.destroy();
    } else {
      await socket.close();
    }
  });
  return server;
}

/// A mirror that serves [bytes] whole, or from a requested offset with 206,
/// recording each request's Range header in [ranges].
Future<HttpServer> _goodMirror(List<int> bytes, List<String?> ranges) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    final range = request.headers.value(HttpHeaders.rangeHeader);
    ranges.add(range);
    final offset = range == null
        ? 0
        : int.parse(range.substring(6, range.length - 1));
    if (range != null) {
      request.response.statusCode = HttpStatus.partialContent;
      request.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $offset-${bytes.length - 1}/${bytes.length}',
      );
    }
    request.response.contentLength = bytes.length - offset;
    request.response.add(bytes.sublist(offset));
    await request.response.close();
  });
  return server;
}

void main() {
  // SPEECH-57.1 B (the owner, 2026-11-30): a damaged download stays on its
  // mirror, and the user changes the mirror in Settings; a connection that
  // drops still moves on to the other mirror, which nothing else pins.
  for (final reset in [false, true]) {
    test(
      'the first mirror ${reset ? 'resets' : 'closes'} the connection '
      'early: the download goes on from the second and is installed',
      () async {
        const size = 1 << 20;
        final bytes = List<int>.generate(size, (i) => i % 251);
        var firstRequests = 0;
        final first = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        first.listen((socket) async {
          firstRequests++;
          final request = StringBuffer();
          await for (final chunk in socket) {
            request.write(latin1.decode(chunk));
            if (request.toString().contains('\r\n\r\n')) break;
          }
          socket.add(
            latin1.encode(
              'HTTP/1.1 200 OK\r\nContent-Length: $size\r\n'
              'Content-Type: application/octet-stream\r\n\r\n',
            ),
          );
          socket.add(bytes.sublist(0, size ~/ 2));
          await socket.flush();
          if (reset) {
            socket.destroy();
          } else {
            await socket.close();
          }
        });
        final secondRanges = <String?>[];
        final second = await _goodMirror(bytes, secondRanges);
        addTearDown(first.close);
        addTearDown(() => second.close(force: true));
        final dir = Directory.systemTemp.createTempSync('model-fallthrough-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final dest = '${dir.path}/model.bin';

        await resumableDownload(
          dio: Dio(),
          resolved: ResolvedDownload(
            urls: [
              'http://127.0.0.1:${first.port}/model.bin',
              'http://127.0.0.1:${second.port}/model.bin',
            ],
            expectedBytes: size,
            sha256: sha256.convert(bytes).toString(),
          ),
          destPath: dest,
          token: CancelToken(),
        );

        expect(firstRequests, 1);
        expect(
          secondRanges,
          hasLength(1),
          reason: 'the second mirror was used',
        );
        expect(
          sha256.convert(File(dest).readAsBytesSync()),
          sha256.convert(bytes),
        );
        expect(File('$dest.part').existsSync(), isFalse);
      },
    );
  }

  for (final reset in [false, true]) {
    test('every mirror ${reset ? 'resets' : 'closes'} the connection early: '
        'the download fails with the network error, its bytes kept', () async {
      const size = 1 << 20;
      final a = await _server(size, size ~/ 2, reset: reset);
      final b = await _server(size, size ~/ 2, reset: reset);
      addTearDown(a.close);
      addTearDown(b.close);
      final dir = Directory.systemTemp.createTempSync('model-drop-');
      addTearDown(() => dir.deleteSync(recursive: true));
      Object? error;
      try {
        await resumableDownload(
          dio: Dio(),
          resolved: ResolvedDownload(
            urls: [
              'http://127.0.0.1:${a.port}/model.bin',
              'http://127.0.0.1:${b.port}/model.bin',
            ],
            expectedBytes: size,
            sha256: 'unused',
          ),
          destPath: '${dir.path}/model.bin',
          token: CancelToken(),
        );
      } catch (e) {
        error = e;
      }
      expect(error, isNotNull);
      expect(
        describeError(_en, error, context: ErrorContext.tool),
        _en.errorNetwork,
      );
      expect(File('${dir.path}/model.bin.part').existsSync(), isTrue);
    });
  }

  test('a dropped connection reads as the network error, also when stored; '
      'a redirect loop does not', () {
    const drop = HttpException('Connection closed while receiving data');
    const tool = ErrorContext.tool;
    expect(describeError(_en, drop, context: tool), _en.errorNetwork);
    expect(
      describeError(
        _en,
        DioException(requestOptions: RequestOptions(), error: drop),
        context: tool,
      ),
      _en.errorNetwork,
    );
    expect(
      presentStoredError(_en, storeError(drop), context: tool),
      _en.errorNetwork,
    );
    expect(
      describeError(
        _en,
        const RedirectException('Redirect loop detected', []),
        context: tool,
      ),
      _en.errorGeneral,
    );
  });
}
