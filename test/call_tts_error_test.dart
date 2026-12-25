import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// [TtsError] is a DATA event on the TTS stream (not a stream `onError`), and
/// [CallController]'s `_ttsSub` listeners must not silently drop it: a cloud
/// voice that fails every segment otherwise finishes "successfully" in dead
/// air, with only a log line to explain it — indistinguishable from the app
/// doing nothing (see `voice_status_controller.dart`'s equivalent handling,
/// which this mirrors for Call).
void main() {
  late AppDatabase db;
  late _ErrorSpeech speech;
  late ProviderContainer c;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    speech = _ErrorSpeech(db);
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
    c.dispose();
    await db.close();
  });

  test(
    'a TtsError on the greeting surfaces as a call error, not silence',
    () async {
      // The failure remains visible even after the next listening turn opens.
      final seen = <String?>[];
      c.listen(callProvider, (_, next) => seen.add(next.error));

      await c.read(callProvider.notifier).start();
      await pumpEventQueue();

      final l10n = c.read(appLocalizationsProvider);
      expect(
        c.read(callProvider).error,
        l10n.callErrorTtsFailed(l10n.errorGeneral),
      );
      expect(
        seen.whereType<String>(),
        isNotEmpty,
        reason:
            'a voice that failed every segment must not finish as if '
            'nothing went wrong',
      );
      expect(
        seen.whereType<String>(),
        contains(l10n.callErrorTtsFailed(l10n.errorGeneral)),
      );
    },
  );

  test('a TtsError does not wedge the turn loop — the call still returns to '
      'listening', () async {
    await c.read(callProvider.notifier).start();
    await pumpEventQueue();

    expect(
      c.read(callProvider).phase,
      CallPhase.listening,
      reason:
          'the stream still closes right after TtsError (the backend '
          'always closes its controller), so _afterSpeak must still run '
          'and re-arm the mic',
    );
  });

  group('a TtsError DURING a streamed reply', ttsErrorDuringReplyTests);
}

/// A TtsError on a STREAMED reply (read-while-streaming, `speakCallStream`) is
/// a different code path from the one above: the greeting uses `speakCall`
/// (one-shot), a real conversational reply feeds a sentence-by-sentence sink
/// into `speakCallStream`. This is the path `_replyAndSpeak` builds and
/// listens to, and it is where a bare "cancel the LLM" fix can still leave the
/// half-built assistant turn "streaming" forever and the sentence sink open.
void ttsErrorDuringReplyTests() {
  late AppDatabase db;
  late _StreamErrorSpeech speech;
  late _OneDeltaThenParkedLlm llm;
  late ProviderContainer c;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    speech = _StreamErrorSpeech(db);
    llm = _OneDeltaThenParkedLlm();
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        audioSourceProvider.overrideWithValue(_SilentAudioSource()),
        speechServiceProvider.overrideWithValue(speech),
        llmServiceProvider.overrideWithValue(llm),
        callReplyModelRefProvider.overrideWith(_StubRef.new),
        callGrammarModelRefProvider.overrideWith(_StubGrammarRef.new),
      ],
    );
  });
  tearDown(() async {
    llm.release();
    await speech.close();
    c.dispose();
    await db.close();
  });

  test(
    'a TtsError mid-reply finalizes the assistant turn instead of leaving it '
    'streaming forever',
    () async {
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();

      speech.emit(const SttFinal('tell me something'));
      await pumpEventQueue();

      final assistantTurns = c
          .read(callProvider)
          .turns
          .where((t) => t.role == Role.assistant && !t.opener)
          .toList();
      expect(
        assistantTurns,
        isNotEmpty,
        reason: 'the reply must have created a turn to stream into',
      );
      final turn = assistantTurns.last;
      expect(
        turn.streaming,
        isFalse,
        reason:
            'a TtsError must finalize the half-built reply, not leave the '
            'bubble stuck showing "…" forever',
      );
      expect(
        turn.text,
        contains('Partial reply before the'),
        reason:
            'the text already generated before the failure must be '
            'preserved, not discarded',
      );
    },
  );

  test(
    'a TtsError mid-reply closes the sentence sink instead of leaking it',
    () async {
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();

      speech.emit(const SttFinal('tell me something'));
      await pumpEventQueue();

      expect(
        speech.lastSinkClosed,
        isTrue,
        reason:
            'the StreamController<String> feeding speakCallStream must be '
            'closed once the utterance ends in error, or it leaks forever',
      );
    },
  );

  test(
    'a TtsError mid-reply still returns the call to listening (re-arms)',
    () async {
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();

      speech.emit(const SttFinal('tell me something'));
      await pumpEventQueue();

      expect(
        c.read(callProvider).phase,
        CallPhase.listening,
        reason:
            'Call must re-arm the mic after a failed reply, same as any '
            'other completed turn',
      );
    },
  );
}

/// An [LlmService] whose reply emits ONE [TextDelta] — a first sentence and
/// the start of the next, enough to flush the first into the TTS sink (a
/// sentence ends once what follows it has arrived, CALL-48) — then PARKS
/// forever (never yields [StreamDone]) until the test explicitly lets it
/// finish.
///
/// This is the shape that actually exercises the bug: a real streamed reply
/// is still generating (more sentences to come) when the TTS backend fails on
/// the FIRST one. [_handleTtsError] cancels the LLM subscription at that
/// point — so if it is the only thing to run, the reply's `consume(...,
/// done: true)` finalization NEVER fires on its own, because nothing is left
/// listening to notice the (never-arriving) rest of the stream. A single
/// error-finalization path must do that job itself instead of assuming the
/// natural "done" path will still run.
class _OneDeltaThenParkedLlm implements LlmService {
  final Completer<void> _gate = Completer<void>();

  /// Lets the parked stream finish, for tests that need to settle it (e.g. to
  /// avoid a dangling subscription after the container is disposed).
  void release() {
    if (!_gate.isCompleted) _gate.complete();
  }

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    yield const TextDelta('Partial reply before the voice fails. More');
    await _gate.future;
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A [SpeechService] whose [speakCallStream] (the read-while-streaming path
/// `_replyAndSpeak` uses for real replies) emits a [TtsError] the moment the
/// first sentence lands on the sink, mirroring what
/// `cloud_tts.dart`/`sherpa_onnx_tts.dart` do on a real failure. Also records
/// whether the sink (the `Stream<String>` the controller feeds sentences into)
/// was ever closed, so a test can catch a leaked sink.
class _StreamErrorSpeech extends SpeechService {
  _StreamErrorSpeech(AppDatabase db)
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
  bool lastSinkClosed = false;

  @override
  Duration get callPostPlaybackGuard => Duration.zero;

  void emit(SttEvent e) => _events.add(e);
  Future<void> close() async => _events.close();

  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async => const SpeechAvailability.available('stream-error-speech');

  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async =>
      const SpeechAvailability.available('stream-error-speech');

  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) =>
      SpeechInputSession(
        events: _events.stream,
        stop: () async {},
        cancel: () async {},
        pause: () async {},
        resume: () async {},
      );

  @override
  Stream<TtsEvent> speakCall(
    String text, {
    String? localeId,
    String? instruct,
  }) => const Stream<TtsEvent>.empty();

  @override
  Stream<TtsEvent> speakCallStream(
    Stream<String> chunks, {
    String? languageHint,
    String? instruct,
  }) {
    final controller = StreamController<TtsEvent>();
    lastSinkClosed = false;
    final sub = chunks.listen(
      (_) {
        // First sentence reached the sink — fail right here, exactly as the
        // real backends do mid-utterance (they always still close their OWN
        // controller right after — see sherpa_onnx_tts.dart/cloud_tts.dart).
        if (!controller.isClosed) {
          controller.add(const TtsError('stream tts failed'));
          controller.close();
        }
      },
      onDone: () => lastSinkClosed = true,
      onError: (_) => lastSinkClosed = true,
    );
    controller.onCancel = () => sub.cancel();
    return controller.stream;
  }

  @override
  Future<void> stopSpeaking() async {}
}

/// A [SpeechService] whose greeting TTS emits a [TtsError] then completes,
/// exactly as `sherpa_onnx_tts.dart` / `cloud_tts.dart` do on a real failure
/// (`controller.add(TtsError(...)); await controller.close();`).
class _ErrorSpeech extends SpeechService {
  _ErrorSpeech(AppDatabase db)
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

  @override
  Duration get callPostPlaybackGuard => Duration.zero;

  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async => const SpeechAvailability.available('error-speech');

  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async =>
      const SpeechAvailability.available('error-speech');

  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) =>
      SpeechInputSession(
        events: const Stream.empty(),
        stop: () async {},
        cancel: () async {},
        pause: () async {},
        resume: () async {},
      );

  @override
  Stream<TtsEvent> speakCall(
    String text, {
    String? localeId,
    String? instruct,
  }) async* {
    yield const TtsError('no voice installed');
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
