import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:buddy/core/buddy_temp_dir.dart';
import 'package:buddy/services/dictionary/pronunciation_clip_player.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/weather/tool_service_failure.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/self_signed_cert.dart';

/// PA-api-1: a pronunciation recording is downloaded by Buddy's own client,
/// the one its Youdao lookups use, and the player is handed the local copy.
/// The platform media players fetched the URL themselves, with a User-Agent
/// naming the OS media stack (Linux: "GStreamer souphttpsrc ... libsoup"),
/// and on Linux without checking the certificate. The copy is kept for the
/// run (pronunciation_clip_cache_test.dart).

/// A self-signed certificate for 127.0.0.1, made for this run (the
/// repository holds no key): no client trusts it, so a download from a
/// server presenting it must fail.
final _untrusted = selfSignedCertificate();

/// The bytes the fake Youdao serves as a recording.
final _mp3 = Uint8List.fromList([0x49, 0x44, 0x33, 4, 0, 0, 1, 2, 3, 4]);

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationCachePath() async => dir;
}

/// A local stand-in for dict.youdao.com that keeps every request's headers.
class _Youdao {
  _Youdao._(this.server, this.secure);

  static Future<_Youdao> start({bool secure = false}) async {
    final server = secure
        ? await HttpServer.bindSecure(
            InternetAddress.loopbackIPv4,
            0,
            SecurityContext()
              ..useCertificateChainBytes(_untrusted.certificate.codeUnits)
              ..usePrivateKeyBytes(_untrusted.privateKey.codeUnits),
          )
        : await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final youdao = _Youdao._(server, secure);
    server.listen((request) {
      final headers = <String, String>{};
      request.headers.forEach((name, values) {
        headers[name] = values.join(', ');
      });
      youdao.requests.add((request.uri.toString(), headers));
      request.response.headers.contentType = ContentType('audio', 'mpeg');
      request.response.add(_mp3);
      request.response.close();
    });
    return youdao;
  }

  final HttpServer server;
  final bool secure;
  final requests = <(String, Map<String, String>)>[];

  String get clipUrl =>
      '${secure ? 'https' : 'http'}://127.0.0.1:${server.port}'
      '/dictvoice?audio=hello&type=2';
}

/// The audioplayers platform: records the sources it is given, and lets a
/// test finish or break the clip.
class _Audio extends AudioplayersPlatformInterface {
  final _events = <String, StreamController<AudioEvent>>{};
  String? player;
  final sources = <(String, bool?)>[];
  int resumed = 0;

  void finishPlayback() => _events[player]!.add(
    const AudioEvent(eventType: AudioEventType.complete),
  );

  void breakPlayback() => _events[player]!.addError(
    PlatformException(code: 'LinuxAudioError', message: 'stream broke off'),
  );

  @override
  Future<void> create(String playerId) async {
    player = playerId;
    _events[playerId] = StreamController<AudioEvent>.broadcast();
  }

  @override
  Stream<AudioEvent> getEventStream(String playerId) =>
      _events[playerId]!.stream;

  @override
  Future<void> dispose(String playerId) async =>
      _events.remove(playerId)?.close();

  @override
  Future<void> setSourceUrl(
    String playerId,
    String url, {
    bool? isLocal,
    String? mimeType,
  }) async {
    sources.add((url, isLocal));
    _events[playerId]!.add(
      const AudioEvent(eventType: AudioEventType.prepared, isPrepared: true),
    );
  }

  @override
  Future<void> resume(String playerId) async => resumed++;
  @override
  Future<void> stop(String playerId) async {}
  @override
  Future<void> pause(String playerId) async {}
  @override
  Future<void> release(String playerId) async {}
  @override
  Future<void> seek(String playerId, Duration position) async {}
  @override
  Future<void> setVolume(String playerId, double volume) async {}
  @override
  Future<void> setAudioContext(String playerId, AudioContext ctx) async {}
  @override
  Future<void> setBalance(String playerId, double balance) async {}
  @override
  Future<void> setPlaybackRate(String playerId, double rate) async {}
  @override
  Future<void> setPlayerMode(String playerId, PlayerMode mode) async {}
  @override
  Future<void> setReleaseMode(String playerId, ReleaseMode mode) async {}
  @override
  Future<void> setSourceBytes(
    String playerId,
    Uint8List bytes, {
    String? mimeType,
  }) async {}
  @override
  Future<int?> getDuration(String playerId) async => null;
  @override
  Future<int?> getCurrentPosition(String playerId) async => null;
  @override
  Future<void> emitLog(String playerId, String message) async {}
  @override
  Future<void> emitError(String playerId, String code, String message) async {}
}

class _GlobalAudio extends GlobalAudioplayersPlatformInterface {
  @override
  Future<void> init() async {}
  @override
  Future<void> setGlobalAudioContext(AudioContext ctx) async {}
  @override
  Future<void> emitGlobalLog(String message) async {}
  @override
  Future<void> emitGlobalError(String code, String message) async {}
  @override
  Stream<GlobalAudioEvent> getGlobalEventStream() => const Stream.empty();
}

/// Waits, in real time, for [reached].
Future<void> _until(bool Function() reached) async {
  for (var i = 0; i < 400 && !reached(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  // The player's position ticker needs the binding; its stand-in HttpClient
  // (every request answered 400) is put back to the real one, which the
  // local servers here answer.
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => HttpOverrides.global = null);

  late Directory cache;
  late _Audio audio;
  // The Youdao service as the app builds it: the lookups' own client.
  late YoudaoDictionaryService youdao;

  setUp(() async {
    cache = await Directory.systemTemp.createTemp('word-audio');
    PathProviderPlatform.instance = _Paths(cache.path);
    audio = _Audio();
    AudioplayersPlatformInterface.instance = audio;
    GlobalAudioplayersPlatformInterface.instance = _GlobalAudio();
    youdao = YoudaoDictionaryService(Dio(toolBaseOptions()));
  });

  tearDown(() async {
    await deleteBuddyTempDir();
    await cache.delete(recursive: true);
  });

  /// The recordings left in Buddy's temp folder.
  Future<List<String>> clipsLeft() async => [
    for (final entry in (await buddyTempDir()).listSync())
      if (entry.path.endsWith('.mp3')) entry.path,
  ];

  test('the recording is fetched with the lookups\' headers alone, not a '
      'media player\'s', () async {
    final server = await _Youdao.start();
    addTearDown(server.server.close);

    final file = await youdao.downloadAudio(server.clipUrl);

    expect(await file.readAsBytes(), _mp3);
    expect(file.path, endsWith('.mp3'));
    expect(file.parent.path, (await buddyTempDir()).path);
    final (path, headers) = server.requests.single;
    expect(path, '/dictvoice?audio=hello&type=2');
    // Dart's own neutral agent, the one the lookups send: no OS, device,
    // media stack or locale.
    expect(headers['user-agent'], HttpClient().userAgent);
    expect(headers.keys.toSet(), {'user-agent', 'accept-encoding', 'host'});
    for (final media in [
      'GStreamer',
      'libsoup',
      'stagefright',
      'AppleCoreMedia',
      'NSPlayer',
    ]) {
      expect(headers['user-agent'], isNot(contains(media)));
    }
  });

  test('a server whose certificate is not trusted is refused', () async {
    final server = await _Youdao.start(secure: true);
    addTearDown(server.server.close);

    await expectLater(
      youdao.downloadAudio(server.clipUrl),
      throwsA(
        isA<DioException>().having(
          (e) => e.error,
          'error',
          isA<HandshakeException>(),
        ),
      ),
    );
    expect(server.requests, isEmpty);
    expect(await clipsLeft(), isEmpty);

    // The same server, with its certificate trusted, does serve the clip: it
    // was the certificate check that refused it.
    final trusting = YoudaoDictionaryService(
      Dio(toolBaseOptions())
        ..httpClientAdapter = IOHttpClientAdapter(
          createHttpClient: () => HttpClient(
            context: SecurityContext()
              ..setTrustedCertificatesBytes(_untrusted.certificate.codeUnits),
          ),
        ),
    );
    expect(
      await (await trusting.downloadAudio(server.clipUrl)).readAsBytes(),
      _mp3,
    );
  });

  group('the clip player', () {
    late _Youdao server;
    late List<Object> failures;
    late int ended;
    late PronunciationClipPlayer clips;

    setUp(() async {
      server = await _Youdao.start();
      addTearDown(server.server.close);
      failures = [];
      ended = 0;
      clips = PronunciationClipPlayer(
        download: youdao.downloadAudio,
        onFailed: (error, _) => failures.add(error),
        onEnded: () => ended++,
      );
      addTearDown(clips.dispose);
    });

    test('plays the downloaded copy, never the URL, and keeps it: a repeat '
        'tap plays it again with no request', () async {
      expect(await clips.play(server.clipUrl), isTrue);
      final (source, isLocal) = audio.sources.single;
      expect(isLocal, isTrue);
      expect(source, isNot(contains('dictvoice')));
      expect(await File(source).readAsBytes(), _mp3);
      expect(await clipsLeft(), [source]);

      audio.finishPlayback();
      await _until(() => ended == 1);
      expect(File(source).existsSync(), isTrue);

      expect(await clips.play(server.clipUrl), isTrue);
      expect(audio.sources.last, (source, true));
      expect(server.requests, hasLength(1));
      expect(failures, isEmpty);
    });

    test('reports once a clip that breaks off while it plays, and plays the '
        'kept copy on the next tap', () async {
      expect(await clips.play(server.clipUrl), isTrue);
      final (source, _) = audio.sources.single;

      audio.breakPlayback();
      await _until(() => failures.isNotEmpty);
      expect(failures, hasLength(1));
      expect(File(source).existsSync(), isTrue);

      expect(await clips.play(server.clipUrl), isTrue);
      expect(audio.sources.last.$1, source);
      expect(server.requests, hasLength(1));
    });

    test('leaves the copy for the run when the player is disposed', () async {
      expect(await clips.play(server.clipUrl), isTrue);
      final (source, _) = audio.sources.single;
      await clips.dispose();
      await pumpEventQueue();
      expect(await clipsLeft(), [source]);
    });

    test('a clip that cannot be downloaded is reported once and nothing '
        'plays', () async {
      final url = server.clipUrl;
      await server.server.close(force: true);
      expect(await clips.play(url), isFalse);
      expect(failures, hasLength(1));
      expect(audio.sources, isEmpty);
      expect(audio.resumed, 0);
    });
  });
}
