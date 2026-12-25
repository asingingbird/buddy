// Round 78: the seventeenth review's Call fixes (CALL-43, CALL-44, CALL-45
// lines 1, 2, 5 and 6, and UNC-389), and CALL-43's idle-call paths (CALL-56).
import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/call/turn_audio_seam.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/services/speech/tts_backend.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart' show StandardMethodCodec;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';

/// One speaker with the rule both real backends have: a new utterance closes
/// the one still playing.
class _Player {
  StreamController<TtsEvent>? current;
  final played = <String>[];

  Stream<TtsEvent> play(String label) {
    final previous = current;
    current = null;
    previous?.close();
    final c = current = StreamController<TtsEvent>();
    played.add(label);
    c.add(const TtsStarted());
    return c.stream;
  }

  bool get playing => current != null && !current!.isClosed;

  void finish() {
    final c = current;
    current = null;
    c?.close();
  }
}

class _OneVoiceBackend extends TtsBackend {
  _OneVoiceBackend(this.player);
  final _Player player;
  @override
  String get id => 'one';
  @override
  String get label => 'one';
  @override
  bool get providesWordBoundaries => false;
  @override
  Future<bool> isSupported() async => true;
  @override
  Future<List<String>> languages() async => const [];
  @override
  Stream<TtsEvent> speak(String text, {String? localeId, String? instruct}) =>
      player.play(text);
  @override
  Stream<TtsEvent> speakStream(
    Stream<String> chunks, {
    String? localeId,
    String? instruct,
  }) {
    chunks.listen((_) {});
    return player.play('<stream>');
  }

  @override
  Future<void> stop() async => player.finish();
  @override
  void dispose() {}
}

class _OneVoiceResolver extends SpeechBackendResolver {
  _OneVoiceResolver(AppDatabase db, this.player)
    : super(
        settings: SettingsRepo(db),
        manager: SpeechModelManager(ProviderRepo(db)),
        providers: ProviderRepo(db),
        keys: TestKeys(),
      );
  final _Player player;
  @override
  Future<({TtsBackend backend, String key, String modelId})?> callTts({
    String language = 'en',
  }) async => (backend: _OneVoiceBackend(player), key: 'one', modelId: 'one');
}

/// The real speech path (speakCall → owned speech → backend) on the shared
/// one-voice speaker; capture is counted.
class _RealSpeakSpeech extends SpeechService {
  _RealSpeakSpeech(AppDatabase db, this.player)
    : super(
        resolver: _OneVoiceResolver(db, player),
        settings: SettingsRepo(db),
        audioSource: TestAudio(),
      );
  final _Player player;
  int listens = 0;
  final sttEvents = StreamController<SttEvent>.broadcast();
  @override
  Future<bool> hasVoiceInputDevice() async => true;
  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async => const SpeechAvailability.available('test');
  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async =>
      const SpeechAvailability.available('test');
  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) {
    listens++;
    return SpeechInputSession(
      events: sttEvents.stream,
      stop: () async {},
      cancel: () async {},
      pause: () async {},
      resume: () async {},
    );
  }
}

/// [TestSpeech] with one event stream per listen session, so one can end.
class _SessionSpeech extends TestSpeech {
  _SessionSpeech(super.db);
  final sessions = <StreamController<SttEvent>>[];
  StreamController<SttEvent> get current => sessions.last;
  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) {
    listens++;
    final c = StreamController<SttEvent>.broadcast();
    sessions.add(c);
    return SpeechInputSession(
      events: c.stream,
      stop: () async {},
      cancel: () async {},
      pause: () async {},
      resume: () async {},
    );
  }
}

class _PronRef extends CallPronModelRefNotifier {
  @override
  String? build() => 'test/pron';
}

class _Seam extends TurnAudioSeam {
  Completer<void>? saveGate;
  @override
  Future<String?> save(String turnId, List<int> pcm) async {
    await saveGate?.future;
    return '$turnId.wav';
  }

  @override
  Future<Uint8List?> read(String audioRef) async => Uint8List(64);
  @override
  Future<void> delete(String audioRef) async {}
}

/// [TestLlm] whose pronunciation model answers only once [pronGate] opens.
class _PronLlm extends TestLlm {
  final pronGate = Completer<void>();
  final pronEntered = Completer<void>();
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    if (request.modelRef != 'test/pron') {
      yield* super.chat(request, cancel: cancel);
      return;
    }
    calls.add((request: request, cancel: cancel));
    if (!pronEntered.isCompleted) pronEntered.complete();
    await pronGate.future;
    yield const TextDelta('{"score":80,"overall":"Clear.","words":[]}');
    yield const StreamDone(FinishReason.stop);
  }
}

ProviderContainer _container(
  AppDatabase db,
  SpeechService speech,
  LlmService llm, {
  List<Override> overrides = const [],
}) => ProviderContainer(
  overrides: [
    appDatabaseProvider.overrideWithValue(db),
    settingsRepoProvider.overrideWithValue(SettingsRepo(db)),
    callRepoProvider.overrideWithValue(CallRepo(db)),
    audioSourceProvider.overrideWithValue(TestAudio()),
    speechServiceProvider.overrideWithValue(speech),
    llmServiceProvider.overrideWithValue(llm),
    callReplyModelRefProvider.overrideWith(ReplyRef.new),
    callGrammarModelRefProvider.overrideWith(GrammarRef.new),
    ...overrides,
  ],
);

String _requestText(ChatTurnRequest r) => r.messages
    .expand((m) => m.parts)
    .whereType<TextPart>()
    .map((p) => p.text)
    .join('\n');

Iterable<ChatTurnRequest> _pronRequests(TestLlm llm) => llm.calls
    .where((c) => c.request.modelRef == 'test/pron')
    .map((c) => c.request);

Future<void> _settle(WidgetTester tester, {int rounds = 3}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump();
    await tester.runAsync(pumpEventQueue);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CALL-43 a playback keeps the next turn\'s mic closed', () {
    testWidgets('Hear again waits unavailable during the greeting', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      final player = _Player();
      final speech = _RealSpeakSpeech(db, player);
      final c = _container(db, speech, TestLlm());
      addTearDown(
        () => tester.runAsync(() async {
          player.finish();
          await c.read(callProvider.notifier).stop();
          c.dispose();
          await speech.sttEvents.close();
          await db.close();
        }),
      );
      await tester.runAsync(() async {
        await c.read(callProvider.notifier).start();
        await pumpEventQueue();
      });
      expect(c.read(callProvider).phase, CallPhase.speaking);
      final greeting = c.read(callProvider).turns.single;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SingleChildScrollView(child: CallBubble(turn: greeting)),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Hear again'));
      await _settle(tester, rounds: 4);
      // Past the call's 250 ms post-playback guard, in real time.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)),
      );
      await _settle(tester);
      expect(player.playing, isTrue, reason: 'the tutor keeps speaking');
      expect(c.read(callProvider).phase, CallPhase.speaking);
      expect(player.played, hasLength(1), reason: 'Hear again is unavailable');
      expect(speech.listens, 0, reason: 'the tutor has not finished');

      player.finish(); // the tutor's greeting ends
      await _settle(tester, rounds: 4);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)),
      );
      await _settle(tester, rounds: 4);
      expect(
        speech.listens,
        1,
        reason: 'the mic opens once the tutor finishes',
      );
    });

    test('a hold taken while the tutor thinks outlasts the reply', () async {
      final h = CallHarness();
      addTearDown(h.dispose);
      final reply = StreamController<LlmStreamEvent>();
      h.llm.heldReply = reply.stream;
      await h.ctl.start();
      await pumpEventQueue();
      h.speech.events.add(const SttFinal('I visited my aunt'));
      await pumpEventQueue();
      expect(h.state.phase, CallPhase.thinking);
      final listens = h.speech.listens;
      final hold = await h.ctl.beginLocalPlayback();
      expect(hold, isNotNull);
      reply.add(const TextDelta('That sounds lovely. Where does she live?'));
      reply.add(const StreamDone(FinishReason.stop));
      await reply.close();
      await pumpEventQueue();
      await pumpEventQueue();
      expect(h.state.phase, CallPhase.listening);
      expect(h.speech.listens, listens, reason: 'the Replay is still playing');

      h.ctl.endLocalPlayback(hold!);
      await pumpEventQueue();
      expect(h.speech.listens, listens + 1);
    });

    test(
      'a playback still running across pause and resume keeps its hold',
      () async {
        final h = CallHarness();
        addTearDown(h.dispose);
        await h.ctl.start();
        await pumpEventQueue();
        expect(h.state.phase, CallPhase.listening);
        final listens = h.speech.listens;
        final hold = (await h.ctl.beginLocalPlayback())!;
        h.ctl.pause(hidden: true);
        await pumpEventQueue();
        h.ctl.resume();
        await pumpEventQueue();
        expect(h.state.phase, CallPhase.listening);
        expect(
          h.speech.listens,
          listens,
          reason: 'showing Call again must not open the mic under the Read',
        );

        h.ctl.endLocalPlayback(hold);
        await pumpEventQueue();
        expect(h.speech.listens, listens + 1);
      },
    );
  });

  group('CALL-56 a playback on an idle call keeps the next mic closed', () {
    Widget bubble(ProviderContainer c, CallTurn turn) =>
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SingleChildScrollView(child: CallBubble(turn: turn)),
            ),
          ),
        );

    // Runs [step] from the test's zone, as the screen's taps do, pumping
    // until it completes (bounded).
    Future<void> drive(
      WidgetTester tester,
      Future<void> Function() step,
    ) async {
      var done = false;
      unawaited(step().whenComplete(() => done = true));
      for (var i = 0; i < 200 && !done; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
      }
      expect(done, isTrue);
    }

    Future<void> settleReal(WidgetTester tester) async {
      await _settle(tester, rounds: 4);
      // Past the call's 250 ms post-playback guard, in real time.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)),
      );
      await _settle(tester, rounds: 4);
    }

    testWidgets('Hear again on a call opened from History holds Tap to '
        'continue', (tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      final player = _Player();
      final speech = _RealSpeakSpeech(db, player);
      final c = _container(db, speech, TestLlm());
      addTearDown(
        () => tester.runAsync(() async {
          player.finish();
          await c.read(callProvider.notifier).stop();
          c.dispose();
          // The voice's idle count, armed when the Read ended.
          speech.dispose();
          await speech.sttEvents.close();
          await db.close();
        }),
      );
      await tester.runAsync(() async {
        await c
            .read(callRepoProvider)
            .saveSession(
              sessionId: 'hist',
              language: 'en',
              turns: const [
                CallTurn(
                  id: 'a1',
                  role: Role.assistant,
                  text: 'Where did you go on holiday last summer?',
                  modelRef: 'test/reply',
                ),
                CallTurn(id: 'u1', role: Role.user, text: 'I went to Rome.'),
                CallTurn(
                  id: 'a2',
                  role: Role.assistant,
                  text: 'Rome in summer is hot. Did you see the Colosseum?',
                  modelRef: 'test/reply',
                ),
              ],
            );
        await c.read(callProvider.notifier).loadSession('hist');
        await pumpEventQueue();
      });
      expect(c.read(callProvider).phase, CallPhase.idle);
      final line = c.read(callProvider).turns.firstWhere((t) => t.id == 'a2');
      await tester.pumpWidget(bubble(c, line));
      await tester.pump();
      await tester.tap(find.text('Hear again'));
      await _settle(tester, rounds: 4);
      expect(player.playing, isTrue);

      // Tap to continue, as the circle does on an idle call with turns.
      await drive(tester, () => c.read(callProvider.notifier).start());
      await settleReal(tester);
      expect(c.read(callProvider).phase, CallPhase.listening);
      expect(player.playing, isTrue, reason: 'the Read goes on');
      expect(
        speech.listens,
        0,
        reason: 'the mic must not open under the Read (CALL-56)',
      );

      player.finish(); // the Read ends
      await settleReal(tester);
      expect(speech.listens, 1, reason: 'the mic opens once the Read ends');
    });

    testWidgets('Hear again across End holds Tap to continue', (tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      final player = _Player();
      final speech = _RealSpeakSpeech(db, player);
      final c = _container(db, speech, TestLlm());
      // A live call: the greeting plays, then ends; the learner's turn opens.
      await tester.runAsync(() async {
        await c.read(callProvider.notifier).start();
        await pumpEventQueue();
      });
      player.finish();
      await tester.runAsync(() async {
        await pumpEventQueue();
        await Future<void>.delayed(const Duration(milliseconds: 400));
        await pumpEventQueue();
      });
      expect(c.read(callProvider).phase, CallPhase.listening);
      final listens = speech.listens;
      await tester.pumpWidget(bubble(c, c.read(callProvider).turns.first));
      await tester.pump();
      await tester.tap(find.text('Hear again'));
      await _settle(tester, rounds: 4);
      expect(player.playing, isTrue);

      // End while the Read plays, then Tap to continue.
      await drive(tester, () => c.read(callProvider.notifier).endCall());
      await drive(tester, () => c.read(callProvider.notifier).start());
      await settleReal(tester);
      final whilePlaying = speech.listens;
      final phase = c.read(callProvider).phase;
      final stillPlaying = player.playing;

      player.finish(); // the Read ends
      await settleReal(tester);
      final afterRead = speech.listens;

      await drive(tester, () => c.read(callProvider.notifier).stop());
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      // The voice's idle count, armed when the Read ended.
      speech.dispose();
      await tester.runAsync(() async {
        await speech.sttEvents.close();
        await db.close();
      });
      expect(phase, CallPhase.listening);
      expect(stillPlaying, isTrue, reason: 'the Read goes on');
      expect(
        whilePlaying,
        listens,
        reason: 'the mic must not open again under the Read (CALL-56)',
      );
      expect(afterRead, listens + 1, reason: 'it opens once the Read ends');
    });

    test('a Replay held on an ended call holds Tap to continue', () async {
      final h = CallHarness();
      addTearDown(h.dispose);
      await h.ctl.start();
      await pumpEventQueue();
      expect(h.state.phase, CallPhase.listening);
      await h.ctl.endCall();
      await pumpEventQueue();
      expect(h.state.phase, CallPhase.idle);
      final listens = h.speech.listens;

      final hold = await h.ctl.beginLocalPlayback();
      expect(hold, isNotNull);
      await h.ctl.start();
      await pumpEventQueue();
      expect(h.state.phase, CallPhase.listening);
      expect(h.speech.listens, listens, reason: 'the Replay is still playing');

      h.ctl.endLocalPlayback(hold!);
      await pumpEventQueue();
      expect(h.speech.listens, listens + 1);
    });

    test('a Replay held on an ended call holds New\'s first turn', () async {
      final h = CallHarness();
      addTearDown(h.dispose);
      await h.ctl.start();
      await pumpEventQueue();
      await h.ctl.endCall();
      await pumpEventQueue();
      final listens = h.speech.listens;
      final spoken = h.speech.spoken;

      final hold = await h.ctl.beginLocalPlayback();
      expect(hold, isNotNull);
      await h.ctl.newSession();
      await pumpEventQueue();
      expect(h.speech.spoken, spoken + 1, reason: 'the greeting plays');
      expect(h.state.phase, CallPhase.listening);
      expect(h.speech.listens, listens, reason: 'the Replay is still playing');

      h.ctl.endLocalPlayback(hold!);
      await pumpEventQueue();
      expect(h.speech.listens, listens + 1);
    });
  });

  group('CALL-44 a recognizer that fails and ends without a final', () {
    late AppDatabase db;
    late _SessionSpeech speech;
    late ProviderContainer c;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      speech = _SessionSpeech(db);
      c = _container(db, speech, TestLlm());
    });
    tearDown(() async {
      await c.read(callProvider.notifier).stop();
      c.dispose();
      await db.close();
    });

    // What the Deepgram adapter emits on a socket error: a recoverable error
    // with a cause, then the stream ends with no final.
    Future<void> drop() async {
      speech.current.add(
        const SttError('Cloud STT failed: connection reset', cause: 'reset'),
      );
      await speech.current.close();
      await pumpEventQueue();
    }

    test('with nothing heard, the turn re-arms with a new capture', () async {
      await c.read(callProvider.notifier).start();
      await pumpEventQueue();
      expect(c.read(callProvider).phase, CallPhase.listening);
      final listens = speech.listens;
      await drop();
      expect(c.read(callProvider).phase, CallPhase.listening);
      expect(speech.listens, listens + 1, reason: 'the mic must come back');
    });

    test('what was heard is sent as the turn', () async {
      await c.read(callProvider.notifier).start();
      await pumpEventQueue();
      speech.current.add(const SttPartial('I went to'));
      await pumpEventQueue();
      await drop();
      final turns = c.read(callProvider).turns;
      expect(turns.where((t) => t.role == Role.user).map((t) => t.text), [
        'I went to',
      ]);
    });
  });

  group('CALL-45 line 1 Redo re-arms only a live call', () {
    test('after a refused start the mic stays closed', () async {
      final h = CallHarness();
      addTearDown(h.dispose);
      await h.save('s1');
      await h.ctl.loadSession('s1');
      await pumpEventQueue();
      h.speech.readAvailability = const SpeechAvailability.unavailable(
        SpeechRemedy.downloadModel,
      );
      await h.ctl.start(language: 'en');
      await pumpEventQueue();
      expect(h.state.phase, CallPhase.idle);
      expect(h.state.error, isNotNull);
      h.ctl.cancelLastExchange();
      await pumpEventQueue();
      expect(h.state.turns.single.cancelled, isTrue);
      expect(h.state.phase, CallPhase.idle);
      expect(h.speech.listens, 0);
    });

    test('after a Kokoro-refused Chinese start the mic stays closed', () async {
      final h = CallHarness();
      addTearDown(h.dispose);
      await h.container
          .read(callRepoProvider)
          .saveSession(
            sessionId: 'zh1',
            language: 'zh',
            turns: const [
              CallTurn(id: 'zh1-u', role: Role.user, text: '我喜欢旅行'),
              CallTurn(id: 'zh1-a', role: Role.assistant, text: '你去过哪里？'),
            ],
          );
      await h.ctl.loadSession('zh1');
      await pumpEventQueue();
      h.speech.kokoroOnly = true;
      await h.ctl.start(language: 'zh');
      await pumpEventQueue();
      h.ctl.cancelLastExchange();
      await pumpEventQueue();
      expect(h.state.phase, CallPhase.idle);
      expect(h.speech.listens, 0);
    });

    test('a hide-paused call stays paused and re-arms on resume', () async {
      final h = CallHarness();
      addTearDown(h.dispose);
      await h.ctl.start();
      await pumpEventQueue();
      h.speech.events.add(const SttFinal('I went hiking yesterday'));
      await pumpEventQueue();
      await pumpEventQueue();
      h.ctl.pause(hidden: true);
      await pumpEventQueue();
      final listens = h.speech.listens;
      h.ctl.cancelLastExchange();
      await pumpEventQueue();
      expect(h.state.phase, CallPhase.paused);
      expect(h.speech.listens, listens);
      h.ctl.resume();
      await pumpEventQueue();
      expect(h.state.phase, CallPhase.listening);
      expect(h.speech.listens, listens + 1);
    });
  });

  group('CALL-53 line 1 Redo is saved at once', () {
    test('on a call opened from History', () async {
      final h = CallHarness();
      addTearDown(h.dispose);
      await h.container
          .read(callRepoProvider)
          .saveSession(
            sessionId: 's1',
            language: 'en',
            turns: const [
              CallTurn(id: 's1-u1', role: Role.user, text: 'I went hiking.'),
              CallTurn(
                id: 's1-a1',
                role: Role.assistant,
                text: 'Where did you go?',
              ),
              CallTurn(
                id: 's1-u2',
                role: Role.user,
                text: 'To the moon yesterday.',
              ),
              CallTurn(
                id: 's1-a2',
                role: Role.assistant,
                text: 'The moon? Tell me more.',
              ),
            ],
          );
      await h.ctl.loadSession('s1');
      await pumpEventQueue();
      h.ctl.cancelLastExchange();
      await pumpEventQueue(times: 50);
      expect(h.state.phase, CallPhase.idle);
      final saved = await CallRepo(h.db).loadTurns('s1');
      expect([for (final t in saved) t.cancelled], [false, false, true, true]);
    });

    test('on a paused call', () async {
      final h = CallHarness();
      addTearDown(h.dispose);
      await h.ctl.start();
      await pumpEventQueue();
      h.speech.events.add(const SttFinal('I went hiking yesterday'));
      for (var i = 0; i < 5; i++) {
        await pumpEventQueue();
      }
      h.ctl.pause();
      await pumpEventQueue(times: 50);
      final id = h.ctl.currentSessionId!;
      h.ctl.cancelLastExchange();
      await pumpEventQueue(times: 50);
      expect(h.state.phase, CallPhase.paused);
      final shown = [for (final t in h.state.turns) t.cancelled];
      expect(shown.last, isTrue);
      final saved = await CallRepo(h.db).loadTurns(id);
      expect([for (final t in saved) t.cancelled], shown);
    });
  });

  group('CALL-45 line 2 a struck turn is not sent for pronunciation', () {
    test('Redo before the critique starts sends nothing', () async {
      final seam = _Seam()..saveGate = Completer<void>();
      final h = CallHarness(
        overrides: [
          callPronModelRefProvider.overrideWith(_PronRef.new),
          turnAudioSeamProvider.overrideWithValue(seam),
        ],
      );
      addTearDown(h.dispose);
      await h.ctl.start();
      await pumpEventQueue();
      h.speech.events.add(
        SttFinal('I goed to the shop', pcm16k: Uint8List(3200)),
      );
      await pumpEventQueue();
      await pumpEventQueue();
      h.ctl.cancelLastExchange();
      await pumpEventQueue();
      seam.saveGate!.complete();
      await pumpEventQueue();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await pumpEventQueue();
      expect(_pronRequests(h.llm), isEmpty);
    });

    test('Redo cancels a critique in flight and drops its result', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final speech = TestSpeech(db);
      final llm = _PronLlm();
      final c = _container(
        db,
        speech,
        llm,
        overrides: [
          callPronModelRefProvider.overrideWith(_PronRef.new),
          turnAudioSeamProvider.overrideWithValue(_Seam()),
        ],
      );
      addTearDown(() async {
        if (!llm.pronGate.isCompleted) llm.pronGate.complete();
        await c.read(callProvider.notifier).stop();
        c.dispose();
        await speech.events.close();
        await db.close();
      });
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();
      speech.events.add(SttFinal('I visited my aunt', pcm16k: Uint8List(3200)));
      await llm.pronEntered.future.timeout(const Duration(seconds: 5));
      final token = llm.calls
          .firstWhere((x) => x.request.modelRef == 'test/pron')
          .cancel;
      expect(token?.isCancelled, isFalse);
      ctl.cancelLastExchange();
      expect(token?.isCancelled, isTrue);
      llm.pronGate.complete();
      await pumpEventQueue();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await pumpEventQueue();
      final turn = c
          .read(callProvider)
          .turns
          .firstWhere((t) => t.role == Role.user);
      expect(turn.cancelled, isTrue);
      expect(turn.pronCritique, isNull);
    });
  });

  test('CALL-45 line 5 the pronunciation request names the practice '
      'language', () async {
    final h = CallHarness(
      overrides: [
        callPronModelRefProvider.overrideWith(_PronRef.new),
        turnAudioSeamProvider.overrideWithValue(_Seam()),
      ],
    );
    addTearDown(h.dispose);
    await h.ctl.start(language: 'es');
    await pumpEventQueue();
    h.speech.events.add(SttFinal('Sí', pcm16k: Uint8List(3200)));
    for (var i = 0; i < 5; i++) {
      await pumpEventQueue();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final pron = _pronRequests(h.llm).map(_requestText).toList();
    expect(pron, hasLength(1));
    expect(pron.single, contains('Practice language: Spanish.'));
  });

  group('CALL-45 line 6 a reopened call keeps its greeting out of history', () {
    test(
      'the resumed reply request has no greeting, as the live one',
      () async {
        final h = CallHarness();
        addTearDown(h.dispose);
        await h.ctl.start();
        await pumpEventQueue();
        final greeting = h.state.turns.first.text;
        h.speech.events.add(const SttFinal('Hello, I am well'));
        await pumpEventQueue();
        await pumpEventQueue();
        bool hasGreeting(ChatTurnRequest r) => r.messages.any(
          (m) =>
              m.role == Role.assistant &&
              m.parts.whereType<TextPart>().map((p) => p.text).join() ==
                  greeting,
        );
        ChatTurnRequest lastReply() => h.llm.calls
            .where(
              (c) =>
                  c.request.modelRef == 'test/reply' &&
                  c.request.maxOutputTokens != 128 &&
                  c.request.messages.any((m) => m.role == Role.system),
            )
            .last
            .request;
        expect(hasGreeting(lastReply()), isFalse);
        final id = h.ctl.currentSessionId!;
        await h.ctl.endCall();
        await h.ctl.loadSession(id);
        await pumpEventQueue();
        expect(h.state.turns.first.opener, isTrue);
        await h.ctl.start();
        await pumpEventQueue();
        h.speech.events.add(const SttFinal('Let us talk about films'));
        await pumpEventQueue();
        await pumpEventQueue();
        expect(hasGreeting(lastReply()), isFalse);
      },
    );

    test(
      'loading marks the greeting only, not a picked topic\'s opener',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final repo = CallRepo(db);
        await repo.saveSession(
          sessionId: 'ps1',
          language: 'en',
          turns: [
            // The id the greeting has been saved under since it was made
            // globally unique; rows already on disk carry it.
            const CallTurn(
              id: 'ps1_opener_0',
              role: Role.assistant,
              text: 'Hi there!',
              opener: true,
            ),
            const CallTurn(
              id: 'ps1_topic_opener_1',
              role: Role.assistant,
              text: 'Do you cook on weeknights?',
              modelRef: 'test/reply',
            ),
            const CallTurn(id: 'u1', role: Role.user, text: 'Sometimes.'),
          ],
        );
        final turns = await repo.loadTurns('ps1');
        expect(turns.map((t) => t.opener), [true, false, false]);
      },
    );
  });

  testWidgets('UNC-389 a Replay chip creates its audio player on the first '
      'tap, not with its row', (tester) async {
    var created = 0;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    // The audioplayers plugin isn't in the test engine: answer every call,
    // counting the players it is asked to create.
    messenger.allMessagesHandler = (channel, handler, message) {
      if (channel.startsWith('xyz.luan/audioplayers')) {
        if (channel == 'xyz.luan/audioplayers' &&
            message != null &&
            const StandardMethodCodec().decodeMethodCall(message).method ==
                'create') {
          created++;
        }
        return Future.value(
          const StandardMethodCodec().encodeSuccessEnvelope(null),
        );
      }
      return handler?.call(message);
    };
    addTearDown(() => messenger.allMessagesHandler = null);
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    final speech = TestSpeech(db);
    final c = _container(db, speech, TestLlm());
    addTearDown(
      () => tester.runAsync(() async {
        c.dispose();
        await speech.events.close();
      }),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: [
                  for (var i = 0; i < 6; i++)
                    CallBubble(
                      turn: CallTurn(
                        id: 'u$i',
                        role: Role.user,
                        text: 'Turn number $i.',
                        audioPath: '/nonexistent/u$i.wav',
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(pumpEventQueue);
    await tester.pump();
    expect(find.text('Replay'), findsNWidgets(6));
    expect(created, 0, reason: 'no row has been played');

    await tester.tap(find.text('Replay').first);
    await tester.pump();
    await tester.runAsync(pumpEventQueue);
    await tester.pump();
    expect(created, 1, reason: 'the tapped row only');
  });
}
