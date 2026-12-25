import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart' show TestLlm;

/// A transcript Read/Replay button plays through the SAME loudspeaker the mic
/// is listening on.
///
/// The turn loop is half-duplex by construction (`call_phase_transitions.dart`:
/// entering `speaking` means STT was already stopped), but these buttons sit
/// outside it — they fire while `phase` is still `listening`/`transcribing`
/// with the mic open. That is a live feedback path: the speaker's output is
/// captured, transcribed as if the learner had spoken it, and answered.
///
/// Deterministic: the mic is a fake whose pause/resume calls are counted, and
/// the TTS stream is held open by a Completer rather than a timer, so "while
/// still playing" is an exact state and not a sleep.
void main() {
  group('the controller gate', () {
    late AppDatabase db;
    late _CountingAudioSource mic;
    late _HeldSpeech speech;
    late ProviderContainer c;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      mic = _CountingAudioSource();
      speech = _HeldSpeech(db, audio: mic);
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          audioSourceProvider.overrideWithValue(mic),
          speechServiceProvider.overrideWithValue(speech),
          llmServiceProvider.overrideWithValue(TestLlm()),
          callReplyModelRefProvider.overrideWith(_StubRef.new),
          callGrammarModelRefProvider.overrideWith(_StubGrammarRef.new),
        ],
      );
    });
    tearDown(() async {
      await c.read(callProvider.notifier).stop();
      c.dispose();
      await speech.sttEvents.close();
      await db.close();
    });

    test('capture readiness waits for the last active playback hold', () async {
      final ctl = c.read(callProvider.notifier);
      speech.captureAvailabilityGate = Completer<void>();
      await ctl.start();
      await pumpEventQueue();
      expect(c.read(callProvider).phase, CallPhase.listening);
      expect(speech.listens, 0);

      final first = (await ctl.beginLocalPlayback())!;
      final second = (await ctl.beginLocalPlayback())!;
      speech.captureAvailabilityGate!.complete();
      await pumpEventQueue();
      expect(speech.listens, 0, reason: 'playback still owns the mic');

      ctl.endLocalPlayback(first);
      await pumpEventQueue();
      expect(speech.listens, 0, reason: 'another clip is still playing');
      ctl.endLocalPlayback(second);
      await pumpEventQueue();
      expect(speech.listens, 1);

      speech.sttEvents.add(const SttPartial('The learner can speak now'));
      await pumpEventQueue();
      expect(
        c.read(callProvider).partialTranscript,
        'The learner can speak now',
      );
      await pumpEventQueue();
      expect(speech.listens, 1, reason: 'release must not start two captures');
    });

    test(
      'stopping releases a readiness waiter without opening capture',
      () async {
        final ctl = c.read(callProvider.notifier);
        speech.captureAvailabilityGate = Completer<void>();
        await ctl.start();
        await pumpEventQueue();
        final hold = (await ctl.beginLocalPlayback())!;
        speech.captureAvailabilityGate!.complete();
        await pumpEventQueue();
        await ctl.stop();
        ctl.endLocalPlayback(hold);
        await pumpEventQueue();
        expect(speech.listens, 0);
        expect(c.read(callProvider).phase, CallPhase.idle);
      },
    );

    test(
      'a transcript playback closes the mic while the call listens',
      () async {
        final ctl = c.read(callProvider.notifier);
        await ctl.start();
        await pumpEventQueue();
        // The greeting's held TTS ends; the loop re-arms the learner's turn.
        expect(c.read(callProvider).phase, CallPhase.listening);
        mic.pauses = 0;
        mic.resumes = 0;

        final hold = (await ctl.beginLocalPlayback())!;
        await pumpEventQueue();

        expect(
          mic.pauses,
          1,
          reason:
              'the mic must stop feeding STT before a clip plays out of the '
              'same speaker, or the clip is transcribed as the learner',
        );
        expect(mic.resumes, 0, reason: 'still playing');

        ctl.endLocalPlayback(hold);
        await pumpEventQueue();

        expect(
          mic.resumes,
          1,
          reason:
              'the learner is still the one being waited on — give the mic '
              'back when the clip ends',
        );
      },
    );

    test('the phase is untouched: it is still the learner\'s turn', () async {
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();

      await ctl.beginLocalPlayback();
      await pumpEventQueue();

      expect(
        c.read(callProvider).phase,
        CallPhase.listening,
        reason:
            'a replay is not the model taking a turn — moving to `speaking` '
            'would tell the UI to wait for a reply that is not coming',
      );
    });

    test(
      'overlapping playbacks reopen the mic exactly once, at the end',
      () async {
        final ctl = c.read(callProvider.notifier);
        await ctl.start();
        await pumpEventQueue();
        mic.pauses = 0;
        mic.resumes = 0;

        // Two buttons under two different turns, tapped over each other.
        final first = (await ctl.beginLocalPlayback())!;
        final second = (await ctl.beginLocalPlayback())!;
        await pumpEventQueue();
        expect(mic.pauses, 1, reason: 'already closed — do not re-pause');

        ctl.endLocalPlayback(first);
        await pumpEventQueue();
        expect(
          mic.resumes,
          0,
          reason: 'the second clip is still playing into the same mic',
        );

        ctl.endLocalPlayback(second);
        await pumpEventQueue();
        expect(mic.resumes, 1);
      },
    );

    test('an unpaired end is harmless', () async {
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();
      mic.resumes = 0;

      // A button disposed without ever having played.
      ctl.endLocalPlayback(-1);
      await pumpEventQueue();

      expect(
        mic.resumes,
        0,
        reason:
            'nothing was paused, so nothing may be resumed — an extra '
            'resume would reopen a mic the user had deliberately muted',
      );
    });

    test('an idle call is left alone', () async {
      final ctl = c.read(callProvider.notifier);
      // No start(): a replay opened from History, with no live mic at all.
      final hold = await ctl.beginLocalPlayback();
      if (hold != null) ctl.endLocalPlayback(hold);
      await pumpEventQueue();

      expect(mic.pauses, 0);
      expect(mic.resumes, 0);
    });

    test('a muted call is left alone', () async {
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();
      ctl.mute();
      await pumpEventQueue();
      mic.pauses = 0;
      mic.resumes = 0;

      final hold = await ctl.beginLocalPlayback();
      if (hold != null) ctl.endLocalPlayback(hold);
      await pumpEventQueue();

      expect(
        mic.pauses,
        0,
        reason: 'the mic is already shut; touching it here risks reopening it',
      );
      expect(mic.resumes, 0, reason: 'must NOT un-mute what the user muted');
    });

    test(
      'a playback that ends while pause is pending finishes with capture resumed',
      () async {
        final ctl = c.read(callProvider.notifier);
        await ctl.start();
        await pumpEventQueue();
        mic.pauseGate = Completer<void>();

        var acquired = false;
        final futureHold = ctl.beginLocalPlayback().then((hold) {
          acquired = true;
          return hold;
        });
        await pumpEventQueue();
        expect(acquired, isFalse);
        mic.pauseGate!.complete();
        final hold = await futureHold;
        if (hold != null) ctl.endLocalPlayback(hold);
        await pumpEventQueue();

        expect(mic.paused, isFalse);
      },
    );

    test('a release from a stopped call cannot affect the next call', () async {
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();

      final oldHold = (await ctl.beginLocalPlayback())!;
      await pumpEventQueue();
      await ctl.stop();
      await ctl.start();
      await pumpEventQueue();
      mic.pauses = 0;
      mic.resumes = 0;

      final newHold = (await ctl.beginLocalPlayback())!;
      await pumpEventQueue();
      ctl.endLocalPlayback(oldHold); // late completion from the old call
      await pumpEventQueue();

      expect(
        mic.resumes,
        0,
        reason: 'the new playback still owns the mic hold',
      );
      ctl.endLocalPlayback(newHold);
    });

    test('releasing playback cannot reopen a paused call', () async {
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();
      final hold = (await ctl.beginLocalPlayback())!;
      mic.resumes = 0;

      ctl.pause();
      await pumpEventQueue();
      ctl.endLocalPlayback(hold);
      await pumpEventQueue();

      expect(c.read(callProvider).phase, CallPhase.paused);
      expect(mic.resumes, 0);
    });

    test('pause stops capture after an in-flight resume completes', () async {
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();
      final hold = (await ctl.beginLocalPlayback())!;
      mic.resumeGate = Completer<void>();

      ctl.endLocalPlayback(hold);
      await pumpEventQueue();
      ctl.pause();
      await pumpEventQueue();
      expect(speech.stopListeningCalls, 0);
      mic.resumeGate!.complete();
      await pumpEventQueue();

      expect(c.read(callProvider).phase, CallPhase.paused);
      expect(speech.stopListeningCalls, 1);
      expect(
        mic.stopped,
        isTrue,
        reason: 'late resume must not reopen capture',
      );
    });

    test('a failed pause cannot prevent call teardown', () async {
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();
      mic.throwOnPause = true;

      unawaited(ctl.beginLocalPlayback());
      await pumpEventQueue();
      await ctl.stop();

      expect(speech.stopListeningCalls, greaterThan(0));
      expect(c.read(callProvider).phase, CallPhase.idle);
      expect(speech.activeStreams, 0);
      expect(speech.stopSpeakingCalls, 0, reason: 'no utterance owns playback');
    });

    test(
      'overlapping acquisitions both fail when their shared pause fails',
      () async {
        final ctl = c.read(callProvider.notifier);
        await ctl.start();
        await pumpEventQueue();
        mic.pauseGate = Completer<void>();
        mic.throwAfterPauseGate = true;

        final first = ctl.beginLocalPlayback();
        final second = ctl.beginLocalPlayback();
        await pumpEventQueue();
        mic.pauseGate!.complete();

        expect(await first, isNull);
        expect(await second, isNull);
      },
    );
  });

  group('the Read button', () {
    testWidgets('closes the mic while it speaks, and reopens it after', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() => tester.runAsync(db.close));
      final mic = _CountingAudioSource();
      final probe = _RecordingContainer(db: db, mic: mic);
      addTearDown(() => tester.runAsync(probe.dispose));
      // Bring the call to the learner's turn, mic open.
      await tester.runAsync(() async {
        await probe.container.read(callProvider.notifier).start();
        await pumpEventQueue();
      });
      expect(probe.speech.listens, 1);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: probe.container,
          child: const MaterialApp(
            locale: Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SingleChildScrollView(
                child: CallBubble(
                  turn: CallTurn(
                    id: 'a1',
                    role: Role.assistant,
                    text: 'How was your weekend?',
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.pump();
      await tester.pump();
      mic.pauses = 0;
      mic.resumes = 0;

      await tester.tap(find.text('Hear again'));
      await tester.pump();
      await tester.pump();
      await tester.runAsync(pumpEventQueue);
      await tester.pump();

      expect(
        mic.pauses,
        1,
        reason:
            'tapping Read while the call listens must close the mic first — '
            'otherwise the tutor line plays into it and comes back as the '
            'learner having said it',
      );

      // Playback finishes on its own.
      probe.speech.finishSpeaking();
      await tester.pump();
      await tester.pump();
      await tester.runAsync(pumpEventQueue);
      await tester.pump();

      expect(mic.resumes, 1, reason: 'the mic comes back when the clip ends');
    });

    testWidgets('reopens the mic when the button is disposed mid-playback', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() => tester.runAsync(db.close));
      final mic = _CountingAudioSource();
      final probe = _RecordingContainer(db: db, mic: mic);
      addTearDown(() => tester.runAsync(probe.dispose));
      await tester.runAsync(() async {
        await probe.container.read(callProvider.notifier).start();
        await pumpEventQueue();
      });
      expect(probe.speech.listens, 1);

      Widget app({required bool showBubble}) => UncontrolledProviderScope(
        container: probe.container,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              child: showBubble
                  ? const CallBubble(
                      turn: CallTurn(
                        id: 'a1',
                        role: Role.assistant,
                        text: 'How was your weekend?',
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
        ),
      );

      await tester.pumpWidget(app(showBubble: true));
      await tester.pump();
      await tester.pump();
      mic.pauses = 0;
      mic.resumes = 0;

      await tester.tap(find.text('Hear again'));
      await tester.pump();
      await tester.pump();
      await tester.runAsync(pumpEventQueue);
      await tester.pump();
      expect(mic.pauses, 1);

      // The turn re-renders and takes the button with it while it is talking —
      // the same path that already stops its audio (call_read_button_stop_test).
      await tester.pumpWidget(app(showBubble: false));
      await tester.pump();
      await tester.runAsync(pumpEventQueue);
      await tester.pump();

      expect(
        mic.resumes,
        1,
        reason:
            'a button that closed the mic must reopen it even when it never '
            'gets its own completion callback — otherwise the call is left '
            'listening to a mic that is switched off',
      );
    });

    testWidgets('a second tap cancels a Read waiting for the mic pause', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() => tester.runAsync(db.close));
      final mic = _CountingAudioSource()..pauseGate = Completer<void>();
      final probe = _RecordingContainer(db: db, mic: mic);
      addTearDown(() => tester.runAsync(probe.dispose));
      await tester.runAsync(() async {
        await probe.container.read(callProvider.notifier).start();
        await pumpEventQueue();
      });
      expect(probe.speech.listens, 1);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: probe.container,
          child: const MaterialApp(
            locale: Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: CallBubble(
                turn: CallTurn(
                  id: 'a1',
                  role: Role.assistant,
                  text: 'How was your weekend?',
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('Hear again'));
      await tester.pump();
      await tester.runAsync(pumpEventQueue);
      await tester.tap(find.text('Stop'));
      await tester.pump();
      mic.pauseGate!.complete();
      await tester.pump();
      await tester.pump();
      await tester.runAsync(pumpEventQueue);
      await tester.pump();

      expect(probe.speech.activeStreams, 0);
      expect(find.text('Stop'), findsNothing);
      expect(find.text('Hear again'), findsOneWidget);
    });
  });

  group('every transcript playback path is gated', () {
    // The Read button is exercised end-to-end above (its TTS is fakeable).
    // Replay (the learner's own WAV) and the pronunciation clips go through
    // `audioplayers`, so here their gating is asserted at the source level,
    // on the same begin/end pairing the controller tests above prove
    // correct; call_replay_broke_off_test drives both through a fake player
    // and disposes each mid-clip.
    final src = File('lib/features/call/call_screen.dart').readAsStringSync();

    test('the Replay button holds the mic across its own playback', () {
      final body = _classBody(src, '_ReplayButtonState');

      expect(
        body,
        contains('beginLocalPlayback'),
        reason:
            "replaying the learner's own recording into an open mic is the "
            'same feedback path as reading a tutor line',
      );
      expect(
        body,
        contains('endLocalPlayback'),
        reason: 'a hold that is never released leaves the mic switched off',
      );
      expect(
        _disposeBody(body),
        contains('_releaseMic();'),
        reason:
            'disposed mid-clip, the completion callback never fires — release '
            'from dispose too',
      );
    });

    test('the pronunciation clips hold the mic across playback', () {
      final body = _classBody(src, '_ScoreFeedbackState');

      expect(body, contains('beginLocalPlayback'));
      expect(body, contains('endLocalPlayback'));
      expect(
        _disposeBody(body),
        contains('_releaseMic();'),
        reason: 'the panel can be collapsed while a word clip is still playing',
      );
    });
  });
}

/// The source text of [name]'s body, from its declaration to the start of the
/// next top-level declaration — enough to assert what one State class does
/// without matching a sibling widget's code.
String _classBody(String src, String name) {
  final start = src.indexOf('class $name');
  expect(start, greaterThan(-1), reason: '$name must exist');
  final next = src.indexOf('\nclass ', start + 1);
  return src.substring(start, next == -1 ? src.length : next);
}

/// The code of the `dispose()` declared in [classBody], from its opening
/// brace to the brace that closes it, its line comments left out: a call
/// found there is made by dispose itself, not by a method declared after it
/// (`void _releaseMic()` follows every dispose in call_screen.dart).
String _disposeBody(String classBody) {
  final start = classBody.indexOf('void dispose() {');
  expect(start, greaterThan(-1), reason: 'the class must have a dispose');
  final code = classBody
      .substring(start)
      .split('\n')
      .map((line) => line.replaceFirst(RegExp(r'//.*'), ''))
      .join('\n');
  var depth = 0;
  for (var i = code.indexOf('{'); i < code.length; i++) {
    if (code[i] == '{') depth++;
    if (code[i] == '}' && --depth == 0) return code.substring(0, i + 1);
  }
  fail('dispose() never closes');
}

/// Owns the container + the speech fake for the widget tests, so both can be
/// reached from the test body.
class _RecordingContainer {
  _RecordingContainer({
    required AppDatabase db,
    required _CountingAudioSource mic,
  }) : speech = _HeldSpeech(db, audio: mic) {
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        callRepoProvider.overrideWithValue(
          CallRepo(db, sweepAudio: (_) async {}),
        ),
        llmServiceProvider.overrideWithValue(TestLlm()),
        audioSourceProvider.overrideWithValue(mic),
        speechServiceProvider.overrideWithValue(speech),
        callReplyModelRefProvider.overrideWith(_StubRef.new),
        callGrammarModelRefProvider.overrideWith(_StubGrammarRef.new),
      ],
    );
  }

  final _HeldSpeech speech;
  late final ProviderContainer container;

  Future<void> dispose() async {
    container.dispose();
    await pumpEventQueue();
    await speech.sttEvents.close();
  }
}

/// A mic whose pause/resume traffic is the assertion.
class _CountingAudioSource implements AudioSource {
  int pauses = 0;
  int resumes = 0;
  bool paused = false;
  bool stopped = false;
  Completer<void>? pauseGate;
  Completer<void>? resumeGate;
  bool throwOnPause = false;
  bool throwAfterPauseGate = false;

  @override
  Stream<Uint8List> start({int sampleRate = 16000}) => const Stream.empty();
  @override
  Future<void> stop() async => stopped = true;

  @override
  Future<void> pause() async {
    pauses++;
    if (throwOnPause) throw StateError('pause failed');
    await pauseGate?.future;
    if (throwAfterPauseGate) throw StateError('pause failed after gate');
    paused = true;
  }

  @override
  Future<void> resume() async {
    resumes++;
    await resumeGate?.future;
    paused = false;
    stopped = false;
  }

  @override
  Future<bool> hasPermission() async => true;
  @override
  Future<bool> requestPermission() async => true;
}

/// Speech whose utterances are held open until [finishSpeaking], so "while it
/// is still playing" is a state the test controls rather than a duration it
/// waits out.
class _HeldSpeech extends SpeechService {
  _HeldSpeech(AppDatabase db, {required AudioSource audio})
    : _audio = audio,
      super(
        resolver: SpeechBackendResolver(
          settings: SettingsRepo(db),
          manager: SpeechModelManager(ProviderRepo(db)),
          providers: ProviderRepo(db),
          keys: _NoKeys(),
        ),
        settings: SettingsRepo(db),
        audioSource: audio,
      );

  final AudioSource _audio;
  final _held = <StreamController<TtsEvent>>[];
  int stopListeningCalls = 0;
  int stopSpeakingCalls = 0;
  int get activeStreams => _held.length;
  int listens = 0;
  int availabilityQueries = 0;
  Completer<void>? captureAvailabilityGate;
  final sttEvents = StreamController<SttEvent>.broadcast();

  @override
  Duration get callPostPlaybackGuard => Duration.zero;

  void finishSpeaking() {
    for (final c in [..._held]) {
      if (!c.isClosed) c.close();
    }
    _held.clear();
  }

  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async {
    if (++availabilityQueries > 1) await captureAvailabilityGate?.future;
    return const SpeechAvailability.available('held');
  }

  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async =>
      const SpeechAvailability.available('held');

  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) {
    listens++;
    return SpeechInputSession(
      events: sttEvents.stream,
      stop: () async {
        stopListeningCalls++;
        await _audio.stop();
      },
      cancel: () async {
        stopListeningCalls++;
        await _audio.stop();
      },
      pause: _audio.pause,
      resume: _audio.resume,
    );
  }

  @override
  Stream<TtsEvent> speakCall(
    String text, {
    String? localeId,
    String? instruct,
  }) {
    // The greeting must COMPLETE so the loop reaches the learner's turn (that
    // is the state under test); only the button's own playback is held.
    if (!_greeted) {
      _greeted = true;
      return const Stream<TtsEvent>.empty();
    }
    final c = StreamController<TtsEvent>();
    _held.add(c);
    c.onCancel = () {
      _held.remove(c);
      unawaited(c.close());
    };
    return c.stream;
  }

  bool _greeted = false;

  @override
  Future<void> stopSpeaking() async {
    stopSpeakingCalls++;
    finishSpeaking();
  }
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
