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
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// When the Call tool decides the user has stopped talking.
///
/// The turn used to end 1.5s after the last TEXT partial. A partial only arrives
/// once a phrase has been decoded, so a speaker who paused between words — or
/// whose audio was still decoding — produced no new text and was cut off
/// mid-sentence. The VAD's live speech/silence signal is the only thing that can
/// distinguish "thinking mid-sentence" from "finished", so the silence window is
/// now gated on it.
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

  /// Runs [body] with virtual time, so the 1.5s silence window can be advanced
  /// deterministically instead of waited out.
  void withTime(void Function(FakeAsync a) body) => fakeAsync((a) {
    c.read(callProvider.notifier).start();
    a.flushMicrotasks();
    body(a);
    c.read(callProvider.notifier).pause();
    a.flushMicrotasks();
  });

  test(
    'SPEECH-38.12 B a cloud final followed by refusal stops without answering',
    () {
      speech.cloud = true;
      withTime((a) {
        speech.emit(const SttPartial('Heard words'));
        speech.emit(const SttFinal('Heard words', terminalErrorFollows: true));
        speech.emit(const SttError('Cloud STT failed', permanent: true));
        speech.emit(const SttStateChanged(SttListenState.done));
        a.flushMicrotasks();
        expect(c.read(callProvider).active, isFalse);
        expect(c.read(callProvider).error, isNotNull);
        expect(
          c.read(callProvider).turns.where((t) => t.text == 'Heard words'),
          isEmpty,
        );
      });
    },
  );
  test('a pause mid-sentence does not end the turn', () {
    // The reported bug: a few words, a think longer than the silence window,
    // then the rest of the sentence.
    withTime((a) {
      speech.emit(const SttVoiceActivity(true));
      speech.emit(const SttPartial('I would like to'));
      a.flushMicrotasks();

      // Still speaking, and no new text for twice the window.
      a.elapse(const Duration(seconds: 3));

      expect(
        speech.finalizeCalls,
        0,
        reason: 'the turn ended while the user was still talking',
      );
    });
  });

  test('the turn ends once speech actually stops', () {
    withTime((a) {
      speech.emit(const SttVoiceActivity(true));
      speech.emit(const SttPartial('I am done now'));
      a.flushMicrotasks();
      a.elapse(const Duration(seconds: 3));
      expect(speech.finalizeCalls, 0);

      // The VAD reports silence: the window starts HERE.
      speech.emit(const SttVoiceActivity(false));
      a.flushMicrotasks();
      a.elapse(const Duration(milliseconds: 1600));

      expect(
        speech.finalizeCalls,
        1,
        reason: 'a finished turn must still be submitted',
      );
    });
  });

  test('the silence window restarts if the user resumes', () {
    // Stopping briefly then continuing must not accumulate toward the window.
    withTime((a) {
      speech.emit(const SttVoiceActivity(true));
      speech.emit(const SttPartial('first part'));
      a.flushMicrotasks();

      speech.emit(const SttVoiceActivity(false)); // brief breath
      a.flushMicrotasks();
      a.elapse(const Duration(milliseconds: 1000)); // not yet the full window
      speech.emit(const SttVoiceActivity(true)); // ...and they carry on
      a.flushMicrotasks();
      a.elapse(const Duration(seconds: 2));

      expect(
        speech.finalizeCalls,
        0,
        reason: 'the earlier partial silence must not count',
      );
    });
  });

  test('silence with nothing said does not submit an empty turn', () {
    withTime((a) {
      speech.emit(const SttVoiceActivity(false));
      a.flushMicrotasks();
      a.elapse(const Duration(seconds: 4));

      expect(speech.finalizeCalls, 0);
    });
  });

  test('a permanent microphone failure stops instead of restarting', () {
    withTime((a) {
      speech.emit(const SttError('parecord missing', permanent: true));
      a.flushMicrotasks();

      expect(c.read(callProvider).active, isFalse);
      expect(
        speech.listenCalls,
        1,
        reason: 'a permanent source failure must not open another stream',
      );
    });
  });
}

/// A [SpeechService] whose recognition stream is driven by the test.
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
  int finalizeCalls = 0;
  int listenCalls = 0;
  bool cloud = false;

  void emit(SttEvent e) => _events.add(e);
  Future<void> close() => _events.close();

  /// This suite is about the VAD/endpoint timing, not the post-playback echo
  /// guard (covered separately in call_echo_guard_test.dart) — a non-zero
  /// guard would delay the greeting's own re-arm and desync every elapse()
  /// budget below by an extra 250ms that has nothing to do with what each
  /// test is measuring.
  @override
  Duration get callPostPlaybackGuard => Duration.zero;

  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async => SpeechAvailability.available(cloud ? 'cloud' : 'scripted');

  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async =>
      const SpeechAvailability.available('scripted');

  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) {
    listenCalls++;
    return SpeechInputSession(
      events: _events.stream,
      stop: () async {
        finalizeCalls++;
      },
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
  }) => const Stream<TtsEvent>.empty();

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
