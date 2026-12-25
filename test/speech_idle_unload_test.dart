import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/stt_backend.dart';
import 'package:buddy/services/speech/tts_backend.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

/// After one use the on-device recognizer, and Kokoro, stayed loaded until
/// Buddy quit: more than 2.5 GB for Qwen3 ASR 1.7B. Built as the owner's
/// SPEECH-50 line 3 A (2026-11-25): they unload after 3 idle minutes, as
/// OCR's worker does, never during a call; the next use loads them again.

class _Settings implements SettingsRepo {
  @override
  Future<String?> getString(String key) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Audio implements AudioSource {
  final chunks = StreamController<Uint8List>.broadcast();
  @override
  Stream<Uint8List> start({int sampleRate = 16000}) => chunks.stream;
  @override
  Future<void> stop() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A recognizer whose turn ends when the test says so.
class _Stt extends SttBackend {
  StreamController<SttEvent>? events;
  @override
  Stream<SttEvent> listen({String? localeId, AudioSource? audioSource}) {
    events = StreamController<SttEvent>();
    return events!.stream;
  }

  void finish() {
    events!.add(const SttFinal('hello'));
    unawaited(events!.close());
  }

  @override
  Future<void> cancel() async => unawaited(events?.close());
  @override
  Future<void> stop() async {}
  @override
  String get id => 'stt';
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

/// A voice that speaks until the test ends it.
class _Voice extends TtsBackend {
  int disposed = 0;
  StreamController<TtsEvent>? events;
  @override
  String get id => 'kokoro';
  @override
  String get label => id;
  @override
  bool get providesWordBoundaries => false;
  @override
  Future<bool> isSupported() async => true;
  @override
  Future<List<String>> languages() async => const ['en'];
  @override
  Stream<TtsEvent> speak(String text, {String? localeId, String? instruct}) {
    events = StreamController<TtsEvent>();
    return events!.stream;
  }

  @override
  Stream<TtsEvent> speakStream(
    Stream<String> chunks, {
    String? localeId,
    String? instruct,
  }) => const Stream.empty();
  @override
  Future<void> stop() async => unawaited(events?.close());
  @override
  void dispose() => disposed++;
}

class _Resolver implements SpeechBackendResolver {
  _Resolver(this.stt);
  final _Stt stt;
  int releases = 0;
  final voices = <_Voice>[];
  @override
  Future<SttBackend?> dictationStt({String? language}) async => stt;
  @override
  Future<void> releaseStt() async => releases++;
  @override
  Future<({TtsBackend backend, String key, String modelId})?> readAloudTts({
    String language = 'en',
  }) async {
    final voice = _Voice();
    voices.add(voice);
    return (backend: voice as TtsBackend, key: 'kokoro', modelId: 'kokoro');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const idle = Duration(minutes: 3);

  ({SpeechService service, _Resolver resolver, SpeechEngineHolds holds})
  make() {
    final resolver = _Resolver(_Stt());
    final holds = SpeechEngineHolds();
    final service = SpeechService(
      resolver: resolver,
      settings: _Settings(),
      audioSource: _Audio(),
      engineHolds: holds,
    );
    return (service: service, resolver: resolver, holds: holds);
  }

  /// One dictation, ended by its final transcript. The second's start waits
  /// for the first's cleanup, which takes a little time.
  void dictate(FakeAsync async, SpeechService service, _Resolver resolver) {
    final sub = service.listen().listen((_) {});
    async.elapse(const Duration(seconds: 1));
    resolver.stt.finish();
    async.flushMicrotasks();
    unawaited(sub.cancel());
    async.flushMicrotasks();
  }

  test('the recognizer unloads 3 idle minutes after a dictation, not '
      'before', () {
    fakeAsync((async) {
      final (:service, :resolver, holds: _) = make();
      dictate(async, service, resolver);
      async.elapse(idle - const Duration(seconds: 1));
      expect(resolver.releases, 0);
      async.elapse(const Duration(seconds: 2));
      expect(resolver.releases, 1);
      service.dispose();
    });
  });

  test('a dictation before the 3 minutes are up starts them again', () {
    fakeAsync((async) {
      final (:service, :resolver, holds: _) = make();
      dictate(async, service, resolver);
      async.elapse(const Duration(minutes: 2));
      dictate(async, service, resolver);
      async.elapse(const Duration(minutes: 2));
      expect(resolver.releases, 0);
      async.elapse(const Duration(minutes: 2));
      expect(resolver.releases, 1);
      service.dispose();
    });
  });

  test('nothing unloads while a dictation runs, however long', () {
    fakeAsync((async) {
      final (:service, :resolver, holds: _) = make();
      final sub = service.listen().listen((_) {});
      async.elapse(const Duration(minutes: 10));
      expect(resolver.releases, 0);
      resolver.stt.finish();
      async.flushMicrotasks();
      unawaited(sub.cancel());
      async.elapse(idle + const Duration(seconds: 1));
      expect(resolver.releases, 1);
      service.dispose();
    });
  });

  test('never during a call: a hold keeps them loaded; its release starts '
      'the 3 minutes', () {
    fakeAsync((async) {
      final (:service, :resolver, :holds) = make();
      final release = holds.hold();
      dictate(async, service, resolver);
      async.elapse(const Duration(minutes: 30));
      expect(resolver.releases, 0);
      release();
      async.elapse(idle - const Duration(seconds: 1));
      expect(resolver.releases, 0);
      async.elapse(const Duration(seconds: 2));
      expect(resolver.releases, 1);
      service.dispose();
    });
  });

  // SPEECH-50.3 B (owner, 2026-11-26): a paused call gives its hold back, so
  // the engines go after the 3 idle minutes; resuming holds them again and
  // the next listen loads the recognizer anew.
  test('a paused call lets the engines go after 3 minutes, a resumed one '
      'holds them again', () {
    fakeAsync((async) {
      final (:service, :resolver, :holds) = make();
      var release = holds.hold(); // the call is on
      dictate(async, service, resolver); // it listened
      async.elapse(const Duration(minutes: 30));
      expect(resolver.releases, 0, reason: 'an active call never unloads');
      release(); // paused
      async.elapse(idle - const Duration(seconds: 1));
      expect(resolver.releases, 0);
      async.elapse(const Duration(seconds: 2));
      expect(resolver.releases, 1, reason: 'paused 3 minutes: unloaded');
      release = holds.hold(); // resumed
      dictate(async, service, resolver);
      async.elapse(const Duration(minutes: 30));
      expect(resolver.releases, 1, reason: 'resumed, held again');
      release();
      service.dispose();
    });
  });

  test('a call resumed within the 3 minutes keeps the engines', () {
    fakeAsync((async) {
      final (:service, :resolver, :holds) = make();
      var release = holds.hold();
      dictate(async, service, resolver);
      release(); // paused
      async.elapse(const Duration(minutes: 2));
      release = holds.hold(); // resumed
      async.elapse(const Duration(minutes: 10));
      expect(resolver.releases, 0);
      release();
      service.dispose();
    });
  });

  // Real time, at a short idle limit: a finished read's stream settles
  // through futures fake time doesn't run.
  test('Kokoro unloads after the idle limit following a read, and the next '
      'read loads a voice again', () async {
    final resolver = _Resolver(_Stt());
    const limit = Duration(seconds: 1);
    final service = SpeechService(
      resolver: resolver,
      settings: _Settings(),
      audioSource: _Audio(),
      idleTimeout: limit,
    );
    addTearDown(service.dispose);
    final done = Completer<void>();
    service.speak('Hello there.').listen((_) {}, onDone: done.complete);
    await pumpEventQueue();
    final voice = resolver.voices.single;
    await Future<void>.delayed(limit * 2);
    expect(voice.disposed, 0, reason: 'still reading');
    await voice.events!.close();
    await done.future;
    await Future<void>.delayed(limit ~/ 5);
    expect(voice.disposed, 0, reason: 'not idle long enough');
    await Future<void>.delayed(limit * 1.2);
    expect(voice.disposed, 1);

    final again = service.speak('Hello again.').listen((_) {});
    await pumpEventQueue();
    expect(resolver.voices, hasLength(2));
    expect(resolver.voices.last.disposed, 0);
    await again.cancel();
  });

  // A screen that takes and releases the engines' hold (Weather's page over
  // the Tools hub on Android) loaded nothing: no 3-minute timer may run, or a
  // test's tree ends with it pending (found by the full suite).
  test('a hold released with nothing loaded starts no count', () {
    fakeAsync((async) {
      final (service: _, resolver: _, :holds) = make();
      final release = holds.hold();
      release();
      async.flushMicrotasks();
      expect(async.pendingTimers, isEmpty);
    });
  });

  test('a disposed service starts no count', () {
    fakeAsync((async) {
      final (:service, :resolver, holds: _) = make();
      service.dispose();
      dictate(async, service, resolver);
      async.elapse(idle * 2);
      expect(resolver.releases, 0);
      expect(async.pendingTimers, isEmpty);
    });
  });
}
