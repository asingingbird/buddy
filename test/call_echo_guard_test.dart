import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// The 250ms post-playback echo guard: [SpeechService.callPostPlaybackGuard]
/// delays [CallController._afterSpeak]'s STT re-arm so the speaker/DAC's
/// acoustic tail has decayed before the mic reopens — otherwise the tail of
/// the assistant's own voice can be captured and fed back to STT as if the
/// learner had spoken (an echoed turn).
///
/// This is the property under test: STT must NOT restart the instant TTS
/// completes; it must wait the FULL guard duration first. Real async (not
/// `fakeAsync`) is used deliberately: `start()`/`_greet()` touch real
/// drift-backed providers (`callHintsProvider` et al.) on other code paths,
/// and those reads never resolve inside a faked clock.
void main() {
  late AppDatabase db;
  late _ScriptedSpeech speech;
  late ProviderContainer c;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    speech = _ScriptedSpeech(db);
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        audioSourceProvider.overrideWithValue(_SilentAudioSource()),
        speechServiceProvider.overrideWithValue(speech),
        callReplyModelRefProvider.overrideWith(_StubRef.new),
        callGrammarModelRefProvider.overrideWith(_StubGrammarRef.new),
      ],
    );
  });
  tearDown(() async {
    await speech.close();
    c.dispose();
    await db.close();
  });

  test('STT does not reopen the instant TTS completes — it waits the full '
      '250ms guard', () async {
    await c.read(callProvider.notifier).start();
    await pumpEventQueue();
    // The canned greeting is already "speaking" via the held stream.
    expect(c.read(callProvider).phase, CallPhase.speaking);
    speech.listenCalls = 0;

    speech.finishSpeaking();
    // Waits for the re-arm, then checks how long after TTS completed it
    // came. A timer never fires early, so a busy machine can only make it
    // later: racing the guard with a second timer failed whenever the
    // process stalled about 150 ms (UNC-388).
    for (var i = 0; i < 250 && speech.listenCalls == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(
      speech.listenCalls,
      1,
      reason: 'the full 250ms guard has elapsed — safe to listen again',
    );
    expect(
      speech.listenedAfter,
      greaterThanOrEqualTo(const Duration(milliseconds: 250)),
      reason:
          'the mic must stay closed for the whole guard after TTS '
          'completes — reopening it sooner is exactly the echo risk the '
          'guard exists to prevent',
    );
    expect(
      speech.listenedAfter,
      lessThan(const Duration(seconds: 1)),
      reason: 'a 250ms guard must not grow into a multi-second mic outage',
    );
  });

  test('a guard of zero (e.g. a backend reporting no acoustic tail) re-arms '
      'promptly, proving the delay tracks the guard duration rather than a '
      'separate fixed timer', () async {
    speech.guard = Duration.zero;
    await c.read(callProvider.notifier).start();
    await pumpEventQueue();
    speech.listenCalls = 0;

    speech.finishSpeaking();
    // No fixed 250ms wait needed: with a zero guard the re-arm follows the
    // very next microtask turn.
    await pumpEventQueue();

    expect(speech.listenCalls, 1);
  });
}

/// A [SpeechService] whose greeting/opener TTS is held open until the test
/// calls [finishSpeaking], and whose [listen] call count is observable.
class _ScriptedSpeech extends SpeechService {
  _ScriptedSpeech(AppDatabase db)
    : super(
        resolver: SpeechBackendResolver(
          settings: SettingsRepo(db),
          manager: SpeechModelManager(ProviderRepo(db)),
          providers: ProviderRepo(db),
          keys: _NoKeys(),
        ),
        settings: SettingsRepo(db),
        audioSource: _SilentAudioSource(),
      );

  final _events = StreamController<SttEvent>.broadcast();
  StreamController<TtsEvent>? _heldSpeech;
  int listenCalls = 0;

  /// Started by [finishSpeaking]; how long after it [listenSession] first
  /// ran.
  final _sinceSpeechEnded = Stopwatch();
  Duration? listenedAfter;

  /// Overrides the base 250ms default so a test can prove the delay tracks
  /// THIS value rather than some other hardcoded timing.
  Duration guard = const Duration(milliseconds: 250);
  @override
  Duration get callPostPlaybackGuard => guard;

  Future<void> close() async {
    await _events.close();
    await _heldSpeech?.close();
  }

  /// Completes the held opener/reply TTS stream, as if playback just finished.
  void finishSpeaking() {
    final held = _heldSpeech;
    if (held != null && !held.isClosed) held.close();
    _sinceSpeechEnded.start();
  }

  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async => const SpeechAvailability.available('scripted');

  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async =>
      const SpeechAvailability.available('scripted');

  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) {
    listenCalls++;
    if (_sinceSpeechEnded.isRunning) {
      listenedAfter ??= _sinceSpeechEnded.elapsed;
    }
    return SpeechInputSession(
      events: _events.stream,
      stop: () async {},
      cancel: () async {},
      pause: () async {},
      resume: () async {},
    );
  }

  @override
  Stream<TtsEvent> speakCall(
    String text, {
    String? localeId,
    String? instruct,
  }) {
    final held = _heldSpeech = StreamController<TtsEvent>();
    return held.stream;
  }

  @override
  Future<void> stopSpeaking() async {}
}

class _SilentAudioSource implements AudioSource {
  @override
  Stream<Uint8List> start({int sampleRate = 16000}) => const Stream.empty();
  @override
  Future<void> stop() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<bool> hasPermission() async => true;
  @override
  Future<bool> requestPermission() async => true;
}

class _StubRef extends CallReplyModelRefNotifier {
  @override
  String? build() => 'stub/model';
}

class _StubGrammarRef extends CallGrammarModelRefNotifier {
  @override
  String? build() => 'stub/model';
}

class _NoKeys implements SecureKeyStore {
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<String?> read(String keyRef) async => null;
  @override
  Future<void> delete(String keyRef) async {}
  @override
  Future<bool> has(String keyRef) async => false;
}
