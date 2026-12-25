// Round 78 (the seventeenth review's fix round): speech engine fixes.
import 'dart:async';
import 'dart:io';
import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:buddy/core/buddy_temp_dir.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_tts.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/tts_backend.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// Answers like the four audioplayers plugins: every call on a disposed (or
/// never created) player throws the plugins' PlatformException. Playback never
/// completes on its own unless [autoComplete] is set.
class _PluginLikeAudio extends AudioplayersPlatformInterface {
  bool autoComplete = false;
  final Map<String, StreamController<AudioEvent>> _events = {};
  final disposed = <String>[];
  final played = <String>[];
  final stopped = <String>[];

  void _check(String id) {
    if (!_events.containsKey(id)) {
      throw PlatformException(
        code: 'LinuxAudioError',
        message:
            'Player has not yet been created or has already been disposed.',
      );
    }
  }

  @override
  Future<void> create(String playerId) async {
    _events[playerId] = StreamController<AudioEvent>.broadcast();
  }

  @override
  Future<void> dispose(String playerId) async {
    _check(playerId);
    disposed.add(playerId);
    await _events.remove(playerId)?.close();
  }

  @override
  Future<void> setSourceUrl(
    String playerId,
    String url, {
    bool? isLocal,
    String? mimeType,
  }) async {
    _check(playerId);
    _events[playerId]!.add(
      const AudioEvent(eventType: AudioEventType.prepared, isPrepared: true),
    );
  }

  @override
  Future<void> resume(String playerId) async {
    _check(playerId);
    played.add(playerId);
    if (autoComplete) {
      scheduleMicrotask(
        () => _events[playerId]?.add(
          const AudioEvent(eventType: AudioEventType.complete),
        ),
      );
    }
  }

  @override
  Future<void> stop(String playerId) async {
    stopped.add(playerId);
    _check(playerId);
  }

  @override
  Future<void> release(String playerId) async => _check(playerId);
  @override
  Future<void> pause(String playerId) async => _check(playerId);
  @override
  Stream<AudioEvent> getEventStream(String playerId) =>
      _events[playerId]!.stream;
  @override
  Future<void> setVolume(String playerId, double volume) async {}
  @override
  Future<void> seek(String playerId, Duration position) async {}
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

class _PathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _PathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationCachePath() async => dir;
}

class _ClipAdapter extends CloudTtsAdapter {
  @override
  String get id => 'fake';
  @override
  Future<CloudAudioClip> synthesize(
    String text,
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
    String? instruct,
  }) async => CloudAudioClip(Uint8List.fromList([1, 2, 3]), 'audio/wav');
}

CloudTts _voice() => CloudTts(
  adapter: _ClipAdapter(),
  config: const CloudSpeechConfig(
    baseUrl: 'https://example.test',
    apiKey: 'k',
    apiName: 'model',
  ),
  backendId: 'cloud:fake/model',
);

/// As the real resolver does for a cloud model: read-aloud's key and Call's
/// key differ (each starts with its own speed key), so each switch between
/// them swaps the one cached voice.
class _CloudResolver implements SpeechBackendResolver {
  final built = <TtsBackend>[];

  /// Builds the read-aloud voice instead of a [CloudTts] when set.
  TtsBackend Function()? readVoice;

  ({TtsBackend backend, String key, String modelId}) _build(
    String key, [
    TtsBackend Function()? make,
  ]) {
    final voice = make?.call() ?? _voice();
    built.add(voice);
    return (backend: voice, key: key, modelId: 'model');
  }

  @override
  Future<({TtsBackend backend, String key, String modelId})?> readAloudTts({
    bool wantChinese = false,
    String language = 'en',
  }) async => _build('read|cloud:fake/model', readVoice);

  @override
  Future<({TtsBackend backend, String key, String modelId})?> callTts({
    bool wantChinese = false,
    String language = 'en',
  }) async => _build('call|cloud:fake/model');

  @override
  Future<void> releaseStt() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A voice whose stop() fails, as any engine's player may.
class _StopFails extends TtsBackend {
  int disposals = 0;
  @override
  String get id => 'stop-fails';
  @override
  String get label => id;
  @override
  bool get providesWordBoundaries => false;
  @override
  Future<bool> isSupported() async => true;
  @override
  Future<List<String>> languages() async => ['en'];
  @override
  Stream<TtsEvent> speak(String text, {String? localeId, String? instruct}) =>
      Stream.value(const TtsCompleted());
  @override
  Future<void> stop() async => throw StateError('player stop failed');
  @override
  void dispose() => disposals++;
}

class _Settings implements SettingsRepo {
  @override
  Future<String?> getString(String key) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Audio implements AudioSource {
  @override
  Stream<Uint8List> start({int sampleRate = 16000}) => const Stream.empty();
  @override
  Future<void> stop() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _until(bool Function() condition) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(condition(), isTrue, reason: 'condition not reached in 2 s');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _PluginLikeAudio audio;
  late String tempDir;
  late _CloudResolver resolver;
  late SpeechService service;
  final uncaught = <Object>[];

  setUp(() {
    audio = _PluginLikeAudio();
    AudioplayersPlatformInterface.instance = audio;
    GlobalAudioplayersPlatformInterface.instance = _GlobalAudio();
    tempDir = Directory.systemTemp.createTempSync('r78_speech').path;
    PathProviderPlatform.instance = _PathProvider(tempDir);
    CloudTts.resetScavengeForTesting();
    resolver = _CloudResolver();
    service = SpeechService(
      resolver: resolver,
      settings: _Settings(),
      audioSource: _Audio(),
    );
    uncaught.clear();
  });

  tearDown(() async {
    await deleteBuddyTempDir();
    final dir = Directory(tempDir);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  /// Runs [body] in a zone that records errors nothing handled, so an
  /// unawaited stop() on a disposed player fails the test instead of hiding.
  Future<void> guarded(Future<void> Function() body) {
    final done = Completer<void>();
    runZonedGuarded(
      () => body().then(done.complete, onError: done.completeError),
      (error, _) => uncaught.add(error),
    );
    return done.future;
  }

  for (final text in [
    'Type `안녕하세요` to greet someone.',
    'Here you go:\n```\n안녕하세요\n```',
    'Here you go:\n```\n你好\n```',
    'Here you go:\n```\nПривет\n```',
  ]) {
    test(
      'SPEECH-38.2 removed code does not block an English read: $text',
      () async {
        final voice = _StopFails();
        resolver.readVoice = () => voice;
        final events = await service.speak(text).toList();
        expect(events.whereType<TtsUnsupportedScript>(), isEmpty);
        expect(events.whereType<TtsCompleted>(), hasLength(1));
      },
    );
  }
  test('SPEECH-38.2 Korean prose remains unsupported on device', () async {
    resolver.readVoice = _StopFails.new;
    final events = await service.speak('안녕하세요').toList();
    expect(events.whereType<TtsUnsupportedScript>(), hasLength(1));
  });

  group('SPEECH-36', () {
    test(
      'opening Call during a cloud read leaves the read playing, and its Stop '
      'ends it',
      () => guarded(() async {
        final events = <TtsEvent>[];
        var done = false;
        final read = service
            .speak('One sentence. Two sentences.')
            .listen(events.add, onDone: () => done = true);
        await _until(() => audio.played.isNotEmpty);

        await service.warmUpCall();
        // Let a swap's (asynchronous) dispose land before looking.
        await Future<void>.delayed(const Duration(milliseconds: 300));

        expect(resolver.built, hasLength(1), reason: 'a Call voice was built');
        expect(audio.disposed, isEmpty, reason: 'the read voice was swapped');
        expect(events.whereType<TtsCancelled>(), isEmpty);
        expect(done, isFalse);

        final playing = audio.played.single;
        // Starting a clip stops its player first; only stops after the
        // read's Stop count.
        final stopsBefore = audio.stopped.where((id) => id == playing).length;
        await read.cancel();
        // Its Stop stops the playing clip, and nothing plays after it, even
        // when that clip would have ended (SPEECH-57 line 7).
        await _until(
          () => audio.stopped.where((id) => id == playing).length > stopsBefore,
        );
        audio._events[playing]?.add(
          const AudioEvent(eventType: AudioEventType.complete),
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(audio.played, [playing], reason: 'no later sentence plays');
        expect(uncaught, isEmpty);
        await service.releaseSpeechEngines();
      }),
    );

    test(
      'a Call turn spoken during a cloud read ends the read with TtsCancelled, '
      'and the read\'s Stop does not throw',
      () => guarded(() async {
        final events = <TtsEvent>[];
        final readDone = Completer<void>();
        final read = service
            .speak('One sentence. Two sentences.')
            .listen(events.add, onDone: readDone.complete);
        await _until(() => audio.played.isNotEmpty);

        audio.autoComplete = true;
        final turn = await service
            .speakCall('Hello there.')
            .toList()
            .timeout(const Duration(seconds: 3));

        await readDone.future.timeout(const Duration(seconds: 3));
        expect(events.first, isA<TtsStarted>());
        expect(events.last, isA<TtsCancelled>());
        expect(turn.last, isA<TtsCompleted>());

        await read.cancel();
        await service.stopSpeaking();
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(uncaught, isEmpty);
      }),
    );

    test(
      'CloudTts.dispose() ends a playing read; stop() after it is a no-op',
      () => guarded(() async {
        final tts = _voice();
        final events = <TtsEvent>[];
        final done = Completer<void>();
        tts.speak('Hello world.').listen(events.add, onDone: done.complete);
        await _until(() => audio.played.isNotEmpty);

        tts.dispose();
        await done.future.timeout(const Duration(seconds: 3));
        expect(events, [isA<TtsStarted>(), isA<TtsCancelled>()]);

        await tts.stop();
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(audio.disposed, hasLength(1));
        expect(uncaught, isEmpty);
      }),
    );
  });

  group('REG-281', () {
    test(
      'a read, then a Call warm-up: releasing the speech engines completes, '
      'twice, and frees the cached Call voice',
      () => guarded(() async {
        audio.autoComplete = true;
        await service.speak('Hello.').toList();
        await service.warmUpCall();
        await _until(() => audio.disposed.length == 1);

        await service.releaseSpeechEngines();
        await _until(() => audio.disposed.length == 2);
        await service.releaseSpeechEngines();
        expect(uncaught, isEmpty);
      }),
    );

    test(
      'a Call turn, then the hover warm-up: releasing the speech engines '
      'completes',
      () => guarded(() async {
        audio.autoComplete = true;
        await service.speakCall('Hello.').toList();
        await service.warmUp();
        await _until(() => audio.disposed.length == 1);

        await service.releaseSpeechEngines();
        await _until(() => audio.disposed.length == 2);
        expect(uncaught, isEmpty);
      }),
    );

    test(
      'a failed stop does not stop the release',
      () => guarded(() async {
        final voice = _StopFails();
        resolver.readVoice = () => voice;
        await service.speak('Hello.').toList();
        await service.releaseSpeechEngines();
        expect(voice.disposals, 1, reason: 'the cached voice was not freed');
        await service.releaseSpeechEngines();
        expect(uncaught, isEmpty);
      }),
    );
  });
}
