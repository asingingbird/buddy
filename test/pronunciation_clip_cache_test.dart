import 'dart:io';

import 'package:buddy/core/buddy_temp_dir.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/weather/tool_service_failure.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// The owner's "Recording cache" B (2026-11-26): each word's pronunciation
/// recording, per accent, is kept in Buddy's temp folder for the run, so a
/// repeat tap plays it at once with no request. A failed download is never
/// kept. Delete all data removes the folder, after which the word is fetched
/// again.

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationCachePath() async => dir;
}

/// A local stand-in for dict.youdao.com's dictvoice: each request is
/// counted, and the next ones can be made to fail.
class _Youdao {
  _Youdao._(this.server);

  static Future<_Youdao> start() async {
    final youdao = _Youdao._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    youdao.server.listen((request) {
      youdao.requests.add(request.uri.toString());
      final failure = youdao.failures.isEmpty
          ? null
          : youdao.failures.removeAt(0);
      if (failure == 500) {
        request.response.statusCode = 500;
      } else if (failure == 299) {
        // A web page answered with 200 (a captive portal, a rate limit).
        request.response.headers.contentType = ContentType.html;
        request.response.write('<html>Please sign in</html>');
      } else if (failure != 204) {
        request.response.headers.contentType = ContentType('audio', 'mpeg');
        // A different recording per word and accent.
        request.response.add([
          0x49,
          0x44,
          0x33,
          ...request.uri.query.codeUnits,
        ]);
      } else {
        // An empty answer that says it is a recording.
        request.response.headers.contentType = ContentType('audio', 'mpeg');
      }
      request.response.close();
    });
    return youdao;
  }

  final HttpServer server;
  final requests = <String>[];

  /// What the next requests get instead of the recording: 500 (a server
  /// error), 204 (an empty answer) or 299 (a web page, sent as 200).
  final failures = <int>[];

  String url(String word, {required bool us}) =>
      'http://127.0.0.1:${server.port}/dictvoice?audio=$word&type=${us ? 2 : 1}';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => HttpOverrides.global = null);

  late Directory cache;
  late _Youdao server;
  late YoudaoDictionaryService youdao;

  setUp(() async {
    cache = await Directory.systemTemp.createTemp('word-audio-cache');
    PathProviderPlatform.instance = _Paths(cache.path);
    server = await _Youdao.start();
    youdao = YoudaoDictionaryService(Dio(toolBaseOptions()));
  });

  tearDown(() async {
    await server.server.close(force: true);
    await deleteBuddyTempDir();
    await cache.delete(recursive: true);
  });

  test('a repeat tap plays the kept recording with no request', () async {
    final url = server.url('harbour', us: true);
    final first = await youdao.downloadAudio(url);
    final again = await youdao.downloadAudio(url);

    expect(server.requests, hasLength(1));
    expect(again.path, first.path);
    expect(await again.readAsBytes(), await first.readAsBytes());
    expect(first.parent.path, (await buddyTempDir()).path);
  });

  test('two taps at once send one request', () async {
    final url = server.url('harbour', us: true);
    final both = await Future.wait([
      youdao.downloadAudio(url),
      youdao.downloadAudio(url),
    ]);
    expect(server.requests, hasLength(1));
    expect(both.last.path, both.first.path);
  });

  test('each accent, and each word, is kept apart', () async {
    final us = await youdao.downloadAudio(server.url('harbour', us: true));
    final uk = await youdao.downloadAudio(server.url('harbour', us: false));
    final other = await youdao.downloadAudio(server.url('lantern', us: true));

    expect({us.path, uk.path, other.path}, hasLength(3));
    expect(await uk.readAsBytes(), isNot(await us.readAsBytes()));
    // All three are kept: none is asked for again.
    await youdao.downloadAudio(server.url('harbour', us: true));
    await youdao.downloadAudio(server.url('harbour', us: false));
    await youdao.downloadAudio(server.url('lantern', us: true));
    expect(server.requests, hasLength(3));
  });

  for (final (name, failure) in [
    ('a server error', 500),
    ('an empty answer', 204),
    ('a web page', 299),
  ]) {
    test('a download that failed with $name is not kept: the next tap asks '
        'again', () async {
      final url = server.url('harbour', us: true);
      server.failures.add(failure);

      await expectLater(youdao.downloadAudio(url), throwsA(anything));
      final file = await youdao.downloadAudio(url);
      await youdao.downloadAudio(url);

      expect(server.requests, hasLength(2));
      expect(await file.length(), greaterThan(0));
      expect(
        (await buddyTempDir()).listSync().whereType<File>().where(
          (f) => f.path.endsWith('.mp3'),
        ),
        hasLength(1),
        reason: 'nothing of the failed download is left',
      );
    });
  }

  test('after Delete all data clears the temp folder the word is fetched '
      'again', () async {
    final url = server.url('harbour', us: true);
    await youdao.downloadAudio(url);
    // Delete all data removes Buddy's temp folder (data_wipe.dart).
    await deleteBuddyTempDir();

    final file = await youdao.downloadAudio(url);

    expect(server.requests, hasLength(2));
    expect(await file.exists(), isTrue);
  });
}
