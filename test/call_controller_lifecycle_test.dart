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
import 'package:buddy/services/screen_awake.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// A microphone that never touches a platform channel, so the controller's
/// lifecycle is the only thing under test.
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

/// [CallController] holds a reference to the speech service so teardown can stop
/// the mic and the voice — `ref.read` is illegal once `onDispose` is running, so
/// the reference has to be obtained while the provider is still alive.
///
/// Caching it in a `late final` field assigned in `build()` looked like the way
/// to do that, but Riverpod REUSES the Notifier instance across rebuilds: the
/// second `build()` (any dependency change, or an explicit invalidate) assigns
/// the same `late final` twice and throws `LateInitializationError`, which
/// leaves the provider permanently in an error state — the Call screen then
/// cannot read its own state at all. This pins the lifecycle instead.
void main() {
  late AppDatabase db;
  late ProviderContainer container;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        audioSourceProvider.overrideWithValue(_SilentAudioSource()),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  test('the controller survives a rebuild', () {
    final first = container.read(callProvider.notifier);
    container.read(callProvider);

    container.invalidate(callProvider);

    final second = container.read(callProvider.notifier);
    // Riverpod keeps the same Notifier across rebuilds — which is exactly why a
    // `late final` assigned in build() cannot be used for the teardown handle.
    expect(identical(first, second), isTrue);
    expect(
      () => container.read(callProvider),
      returnsNormally,
      reason:
          'a rebuild must not put the provider in an error state — the Call '
          'screen reads this state on every frame',
    );
    expect(container.read(callProvider).active, isFalse);
  });

  test('repeated rebuilds keep the state readable', () {
    container.read(callProvider);
    for (var i = 0; i < 3; i++) {
      container.invalidate(callProvider);
      expect(container.read(callProvider), isA<CallState>());
    }
  });

  test('disposing after a rebuild tears down without throwing', () async {
    container.read(callProvider);
    container.invalidate(callProvider);
    container.read(callProvider);

    // The teardown stops the mic + voice through the cached handle. If the
    // rebuild left that handle unset, this is where it would blow up.
    expect(container.dispose, returnsNormally);
    // Let the async teardown drain so an unhandled rejection would surface.
    await Future<void>.delayed(Duration.zero);
  });

  test('disposing without ever rebuilding tears down without throwing', () {
    container.read(callProvider);
    expect(container.dispose, returnsNormally);
  });

  group('leaving the tab silences the call', () {
    late _SpySpeech speech;
    late ProviderContainer c;

    setUp(() {
      speech = _SpySpeech(db);
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          audioSourceProvider.overrideWithValue(_SilentAudioSource()),
          speechServiceProvider.overrideWithValue(speech),
          // Pinned so the controller never falls back to the chat model, which
          // would pull the whole LLM stack into a test about the VOICE.
          callReplyModelRefProvider.overrideWith(_StubReplyRef.new),
          callGrammarModelRefProvider.overrideWith(_StubGrammarRef.new),
        ],
      );
    });
    tearDown(() => c.dispose());

    test(
      'composed Call refusal names microphone permission and settings recovery',
      () async {
        speech.denyMicrophone = true;
        await c.read(callProvider.notifier).start();
        expect(
          c.read(callProvider).error,
          'Voice input needs microphone permission. Enable it in system settings.',
        );
        expect(c.read(callProvider).active, isFalse);
        expect(speech.spoken, isEmpty);
      },
    );

    test('a call abandoned before it goes active never greets', () async {
      // The accidental tap: open the tab and leave immediately. start() awaits
      // two availability checks before greeting, and during that window the
      // call is NOT yet `active` — so the screen's `if (st.active) pause()`
      // did nothing and the greeting spoke to an empty room.
      final ctl = c.read(callProvider.notifier);
      final started = ctl.start(); // deliberately not awaited
      c.read(callProvider.notifier).pause(); // user leaves the tab
      await started;
      // Settle the generated-opener path too: abandoning must not merely
      // delay the greeting into an empty room.
      await pumpEventQueue();

      expect(
        speech.spoken,
        isEmpty,
        reason: 'nobody is listening — the greeting must be abandoned',
      );
      expect(c.read(callProvider).active, isFalse);
    });

    test('pause stops audio already playing', () async {
      // Leaving mid-greeting (or mid-reply) must cut the voice, not just stop
      // the subscription — the audio keeps playing otherwise.
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      // The opener is generated behind start() so the UI can settle into
      // listening immediately; pump until it (or its fallback) has spoken.
      await pumpEventQueue();
      expect(speech.spoken, hasLength(1), reason: 'the greeting should play');

      ctl.pause();

      expect(
        speech.cancelledUtterances,
        1,
        reason: 'cancelling the owned stream must silence its playing audio',
      );
      expect(speech.playing, isFalse);
      expect(speech.stopSpeakingCalls, 0, reason: 'never stop unrelated audio');
    });

    test('pause on an idle call is harmless', () async {
      // The screen now pauses unconditionally on leaving, so this runs for a
      // tab the user never started a call in.
      final ctl = c.read(callProvider.notifier);
      expect(ctl.pause, returnsNormally);
      expect(speech.spoken, isEmpty);
    });

    test('a start that was abandoned can still start again later', () async {
      // The cancel must not wedge the controller: coming back to the tab has
      // to greet normally.
      final ctl = c.read(callProvider.notifier);
      final abandoned = ctl.start();
      ctl.pause();
      await abandoned;
      await pumpEventQueue();
      expect(speech.spoken, isEmpty);

      await ctl.start();
      await pumpEventQueue();

      expect(speech.spoken, hasLength(1), reason: 'returning must work');
      // Park the call before teardown: the greeting's onDone callback would
      // otherwise touch the provider while the container is disposing.
      await ctl.stop();
    });

    // SPEECH-50 line 3 A (owner, 2026-11-25): the on-device recognizer and
    // voice unload after 3 idle minutes, never during a call.
    test('a call holds the speech engines while it is on, and lets them go '
        'when it stops', () async {
      final holds = c.read(speechEngineHoldsProvider);
      final ctl = c.read(callProvider.notifier);
      expect(holds.held, isFalse);
      await ctl.start();
      await pumpEventQueue();
      expect(c.read(callProvider).active, isTrue);
      expect(holds.held, isTrue);
      ctl.pause();
      await pumpEventQueue();
      expect(c.read(callProvider).phase, CallPhase.paused);
      expect(
        holds.held,
        isFalse,
        reason:
            'a paused call holds the engines no more: they unload after '
            'the 3 idle minutes (owner, 2026-11-26, SPEECH-50.3 B)',
      );
      ctl.resume();
      await pumpEventQueue();
      expect(c.read(callProvider).phase, isNot(CallPhase.paused));
      expect(holds.held, isTrue, reason: 'resumed, the call holds them again');
      await ctl.stop();
      await pumpEventQueue();
      expect(c.read(callProvider).active, isFalse);
      expect(holds.held, isFalse);
    });

    // SPEECH-50.3 B: resuming after the engines unloaded shows the existing
    // Warming up (the circle's spinner) until the recognizer is ready.
    test('the circle shows Warming up while the recognizer loads, and not '
        'after a pause', () async {
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();
      // Left and come back: the paused call listens again, its recognizer
      // loading anew once the 3 idle minutes let it unload.
      ctl.pause();
      ctl.resume();
      await pumpEventQueue();
      expect(speech.sessions, isNotEmpty);
      final first = speech.sessions.last;
      expect(c.read(callProvider).warmingUp, isFalse);
      first.add(const SttStateChanged(SttListenState.preparing));
      await pumpEventQueue();
      expect(c.read(callProvider).warmingUp, isTrue);
      first.add(const SttStateChanged(SttListenState.listening));
      await pumpEventQueue();
      expect(c.read(callProvider).warmingUp, isFalse);

      first.add(const SttStateChanged(SttListenState.preparing));
      await pumpEventQueue();
      expect(c.read(callProvider).warmingUp, isTrue);
      ctl.pause();
      expect(c.read(callProvider).warmingUp, isFalse);
      await ctl.stop();
    });

    test('a call that never starts takes no hold', () async {
      speech.denyMicrophone = true;
      await c.read(callProvider.notifier).start();
      expect(c.read(speechEngineHoldsProvider).held, isFalse);
    });
  });

  // CALL-57 A (owner, 2026-11-30): on a phone the screen stays on while a
  // call is live and not paused, so the auto-lock doesn't pause a
  // hands-free call mid-conversation; it may sleep again as soon as the
  // call pauses (a hide or leaving Call pauses it too) or ends.
  group('a live call keeps the screen on', () {
    late _SpySpeech speech;
    late _Awake awake;
    late ProviderContainer c;

    setUp(() {
      speech = _SpySpeech(db);
      awake = _Awake();
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          audioSourceProvider.overrideWithValue(_SilentAudioSource()),
          speechServiceProvider.overrideWithValue(speech),
          screenAwakeProvider.overrideWithValue(awake),
          callReplyModelRefProvider.overrideWith(_StubReplyRef.new),
          callGrammarModelRefProvider.overrideWith(_StubGrammarRef.new),
        ],
      );
    });
    tearDown(() => c.dispose());

    test('on while live, off at a pause, on again at resume, off at '
        'End', () async {
      final ctl = c.read(callProvider.notifier);
      expect(awake.calls, isEmpty, reason: 'an idle call keeps nothing on');
      await ctl.start();
      await pumpEventQueue();
      expect(c.read(callProvider).active, isTrue);
      expect(awake.calls, [true]);
      ctl.pause();
      await pumpEventQueue();
      expect(c.read(callProvider).phase, CallPhase.paused);
      expect(awake.calls, [true, false]);
      ctl.resume();
      await pumpEventQueue();
      expect(awake.calls, [true, false, true]);
      await ctl.stop();
      await pumpEventQueue();
      expect(c.read(callProvider).active, isFalse);
      expect(awake.calls, [true, false, true, false]);
    });

    test('a hide lets the screen sleep', () async {
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();
      ctl.pause(hidden: true);
      await pumpEventQueue();
      expect(awake.calls, [true, false]);
    });

    test('a call that never starts keeps nothing on', () async {
      speech.denyMicrophone = true;
      await c.read(callProvider.notifier).start();
      await pumpEventQueue();
      expect(awake.calls, isEmpty);
    });

    test('a live call whose controller goes lets the screen sleep', () async {
      await c.read(callProvider.notifier).start();
      await pumpEventQueue();
      expect(awake.calls, [true]);
      c.dispose();
      expect(awake.calls, [true, false]);
    });
  });
}

/// Records what the call asked of the screen.
class _Awake implements ScreenAwake {
  final calls = <bool>[];
  @override
  Future<void> keepOn(bool on) async => calls.add(on);
}

/// A [SpeechService] that reports both capabilities available and records what
/// it was asked to say, without touching a platform channel.
class _SpySpeech extends SpeechService {
  _SpySpeech(AppDatabase db)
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

  final spoken = <String>[];
  int stopSpeakingCalls = 0;
  int cancelledUtterances = 0;
  bool playing = false;
  bool denyMicrophone = false;

  /// The event streams of the sessions [listenSession] gave out.
  final sessions = <StreamController<SttEvent>>[];

  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) {
    final events = StreamController<SttEvent>();
    sessions.add(events);
    return SpeechInputSession(
      events: events.stream,
      stop: () async {},
      cancel: () async {},
      pause: () async {},
      resume: () async {},
    );
  }

  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async => denyMicrophone
      ? const SpeechAvailability.unavailable(SpeechRemedy.grantPermission)
      : const SpeechAvailability.available('spy');

  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async =>
      const SpeechAvailability.available('spy');

  @override
  Stream<TtsEvent> speakCall(
    String text, {
    String? localeId,
    String? instruct,
  }) {
    spoken.add(text);
    playing = true;
    late final StreamController<TtsEvent> utterance;
    utterance = StreamController<TtsEvent>(
      onCancel: () {
        playing = false;
        cancelledUtterances++;
        unawaited(utterance.close());
      },
    );
    return utterance.stream;
  }

  @override
  Future<void> stopSpeaking() async => stopSpeakingCalls++;
}

/// Pin the model refs to a non-null stub, so the controller never falls back to
/// `chatControllerProvider` — that fallback drags the whole LLM stack into a
/// test about the VOICE, and its async build outlives the container.
class _StubReplyRef extends CallReplyModelRefNotifier {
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
