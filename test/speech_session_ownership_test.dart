import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/stt_backend.dart';
import 'package:flutter_test/flutter_test.dart';

class _Settings implements SettingsRepo {
  Completer<void>? writeGate;
  @override
  Future<String?> getString(String key) async => null;
  @override
  Future<void> setString(String key, String value) async {
    await writeGate?.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Audio implements AudioSource {
  final chunks = StreamController<Uint8List>.broadcast();
  @override
  Stream<Uint8List> start({int sampleRate = 16000}) {
    starts++;
    return chunks.stream;
  }

  int starts = 0;
  int stops = 0;
  Completer<void>? stopGate;
  @override
  Future<void> stop() async {
    stops++;
    await stopGate?.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Backend extends SttBackend {
  final started = StreamController<void>.broadcast();
  StreamController<SttEvent>? events;
  StreamSubscription<Uint8List>? capture;
  int stops = 0;
  int listens = 0;
  Object? cancelError;
  final languages = <String>[];
  @override
  Stream<SttEvent> listen({String? localeId, AudioSource? audioSource}) {
    listens++;
    events = StreamController<SttEvent>();
    capture = audioSource!.start().listen((_) {});
    started.add(null);
    return events!.stream;
  }

  @override
  Future<void> cancel() async {
    if (cancelError case final error?) throw error;
    await capture?.cancel();
    unawaited(events?.close());
  }

  @override
  Future<void> stop() async {
    stops++;
  }

  @override
  void setLanguage(String language) {
    languages.add(language);
  }

  @override
  String get id => 'test';
  @override
  String get label => id;
  @override
  bool get capturesOwnAudio => false;
  @override
  Future<bool> isSupported() async => true;
  @override
  Future<bool> hasPermission() async => true;
  @override
  Future<bool> requestPermission() async => true;
  @override
  Future<List<SttLocale>> locales() async => [];
}

class _Resolver implements SpeechBackendResolver {
  _Resolver(this.backend);
  SttBackend backend;
  Completer<void>? resolveGate;
  @override
  Future<SttBackend?> dictationStt({String? language}) async {
    final selected = backend;
    await resolveGate?.future;
    return selected;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SlowBackend extends _Backend {
  final cancelled = Completer<void>();
  final release = Completer<void>();
  AudioSource? source;
  @override
  Stream<SttEvent> listen({String? localeId, AudioSource? audioSource}) {
    source = audioSource;
    return super.listen(localeId: localeId, audioSource: audioSource);
  }

  @override
  Future<void> cancel() async {
    final owned = source;
    if (!cancelled.isCompleted) cancelled.complete();
    await release.future;
    await owned?.stop();
    await super.cancel();
  }
}

void main() {
  late _Backend backend;
  late _Audio audio;
  late SpeechService service;
  setUp(() {
    backend = _Backend();
    audio = _Audio();
    service = SpeechService(
      resolver: _Resolver(backend),
      settings: _Settings(),
      audioSource: audio,
    );
  });
  tearDown(() async {
    await service.cancelListening();
    await backend.started.close();
    await audio.chunks.close();
  });

  test('early warmup capture waits for the previous device to stop', () async {
    final ready = backend.started.stream.first;
    final old = service.listenSession().listen((_) {});
    await ready;
    audio.stopGate = Completer<void>();
    final nextReady = backend.started.stream.first;
    final next = service.listenSession().listen((_) {});
    await pumpEventQueue();
    expect(audio.starts, 1);
    audio.stopGate!.complete();
    await nextReady;
    expect(audio.starts, 2);
    await old.cancel();
    await next.cancel();
  });

  test(
    'hung cleanup cannot block a new session or later stop its capture',
    () async {
      final oldBackend = _SlowBackend();
      final nextBackend = _Backend();
      final resolver = _Resolver(oldBackend);
      final audio = _Audio();
      final service = SpeechService(
        resolver: resolver,
        settings: _Settings(),
        audioSource: audio,
      );
      final oldReady = oldBackend.started.stream.first;
      final old = service.listenSession().listen((_) {});
      await oldReady;
      resolver.backend = nextBackend;
      final nextReady = nextBackend.started.stream.first;
      final next = service.listenSession().listen((_) {});
      await oldBackend.cancelled.future;
      await nextReady.timeout(const Duration(seconds: 2));
      final stops = audio.stops;
      oldBackend.release.complete();
      await pumpEventQueue();
      expect(audio.stops, stops);
      await old.cancel();
      await next.cancel();
      await oldBackend.started.close();
      await nextBackend.started.close();
      await audio.chunks.close();
    },
  );

  test(
    'superseding a session ends only its owner and stale controls cannot stop the new capture',
    () async {
      final oldEvents = <SttEvent>[];
      var ready = backend.started.stream.first;
      final old = service.listenSession();
      final oldSub = old.listen(oldEvents.add);
      await ready;
      backend.events!.add(const SttPartial('Chat draft'));
      await pumpEventQueue();

      ready = backend.started.stream.first;
      final nextEvents = <SttEvent>[];
      final next = service.listenSession();
      final nextSub = next.listen(nextEvents.add);
      await ready;
      await old.stop();
      await old.cancel();
      await old.pause();
      await old.resume();
      await old.setLanguage('zh');
      backend.events!.add(const SttFinal('Call turn'));
      await pumpEventQueue();

      expect(backend.stops, 0);
      expect(
        oldEvents.whereType<SttStateChanged>().map((event) => event.state),
        [SttListenState.done],
      );
      expect(nextEvents.whereType<SttFinal>().map((event) => event.text), [
        'Call turn',
      ]);
      expect(nextEvents.whereType<SttPartial>(), isEmpty);
      await oldSub.cancel();
      await nextSub.cancel();
    },
  );

  test(
    'cancel always releases owned microphone even when backend cancel fails',
    () async {
      backend.cancelError = StateError('backend shutdown failed');
      final ready = backend.started.stream.first;
      final input = service.listenSession();
      final sub = input.listen((_) {});
      await ready;
      await input.cancel();
      await input.cancel();
      expect(audio.stops, 1);
      await sub.cancel();
    },
  );

  test(
    'Cancel is recorded before delayed microphone shutdown and backend resolution',
    () async {
      final resolver = _Resolver(backend)..resolveGate = Completer<void>();
      final delayedAudio = _Audio()..stopGate = Completer<void>();
      final delayedService = SpeechService(
        resolver: resolver,
        settings: _Settings(),
        audioSource: delayedAudio,
      );
      final input = delayedService.listenSession();
      final sub = input.listen((_) {});
      await pumpEventQueue();
      final stop = input.cancel();
      resolver.resolveGate!.complete();
      await pumpEventQueue();
      expect(backend.listens, 0);
      delayedAudio.stopGate!.complete();
      await stop;
      await sub.cancel();
      await delayedAudio.chunks.close();
    },
  );

  test(
    'language update delayed by persistence cannot change a replacement session',
    () async {
      final settings = _Settings()..writeGate = Completer<void>();
      final languageService = SpeechService(
        resolver: _Resolver(backend),
        settings: settings,
        audioSource: audio,
      );
      var ready = backend.started.stream.first;
      final old = languageService.listenSession();
      final oldSub = old.listen((_) {});
      await ready;
      final language = old.setLanguage('zh');
      await pumpEventQueue();
      ready = backend.started.stream.first;
      final next = languageService.listenSession();
      final nextSub = next.listen((_) {});
      await ready;
      settings.writeGate!.complete();
      await language;
      expect(backend.languages, isEmpty);
      await next.setLanguage('en');
      expect(backend.languages, ['en']);
      await oldSub.cancel();
      await nextSub.cancel();
    },
  );

  test('Call controls only the speech session it opened', () {
    // Call must use its owned handle rather than cancel another screen's input.
    for (final path in ['lib/features/call/call_controller.dart']) {
      final source = File(path).readAsStringSync();
      final code = source
          .split('\n')
          .where((line) => !line.trimLeft().startsWith('//'))
          .join('\n');
      expect(
        RegExp(
          r'\.(stopListening|pauseListening|resumeListening|cancelListening)\(',
        ).hasMatch(code),
        isFalse,
        reason: '$path must use its SpeechInputSession, not the global slot',
      );
      expect(code, contains('listenSession('), reason: path);
    }
  });

  test(
    'shared PCM capture emits normalized RMS without changing audio',
    () async {
      final events = <SttEvent>[];
      final ready = backend.started.stream.first;
      final sub = service.listenSession().listen(events.add);
      await ready;
      final pcm = Uint8List(3200);
      final data = ByteData.sublistView(pcm);
      for (var offset = 0; offset < pcm.length; offset += 2) {
        data.setInt16(offset, 16384, Endian.little);
      }
      audio.chunks.add(pcm);
      audio.chunks.add(Uint8List(3200));
      await pumpEventQueue();
      expect(events.whereType<SttSoundLevel>().map((event) => event.level), [
        0.5,
        0.0,
      ]);
      await sub.cancel();
    },
  );
}
