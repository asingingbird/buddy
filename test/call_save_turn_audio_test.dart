import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' hide CallTurn;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/call/turn_audio_seam.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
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
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// [CallController._saveTurnAudio] runs off the hot path: the WAV write can
/// finish after the call was stopped (or the session replaced). These pin the
/// two guarantees that keep the repo row and the stored clip in agreement:
/// a stop that races the save still gets the audioPath persisted, and a save
/// that outlives its turn deletes the clip it just wrote instead of leaving
/// an orphan.
void main() {
  late AppDatabase db;
  late _ScriptedSpeech speech;
  late _GatedAudioSeam audio;
  late _RecordingSweep sweep;
  late ProviderContainer c;
  late _FakeLlm llm;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    speech = _ScriptedSpeech(db);
    audio = _GatedAudioSeam();
    sweep = _RecordingSweep();
    llm = _FakeLlm();
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        audioSourceProvider.overrideWithValue(_SilentAudioSource()),
        speechServiceProvider.overrideWithValue(speech),
        llmServiceProvider.overrideWithValue(llm),
        callReplyModelRefProvider.overrideWith(_StubReplyRef.new),
        callGrammarModelRefProvider.overrideWith(_StubGrammarRef.new),
        callPronModelRefProvider.overrideWith(_StubPronRef.new),
        turnAudioSeamProvider.overrideWithValue(audio),
        callRepoProvider.overrideWithValue(
          CallRepo(db, sweepAudio: sweep.call),
        ),
      ],
    );
  });

  tearDown(() async {
    await speech.close();
    c.dispose();
    await db.close();
  });

  /// Starts a call and commits one user utterance with captured PCM, leaving
  /// the audio save parked on [audio]'s gate.
  Future<String> commitTurnWithGatedSave() async {
    final ctl = c.read(callProvider.notifier);
    await ctl.start();
    await pumpEventQueue();
    speech.emit(const SttFinal('hello there', pcm16k: [1, 2, 3, 4]));
    await pumpEventQueue();
    final turn = c
        .read(callProvider)
        .turns
        .singleWhere((t) => t.role == Role.user);
    expect(
      audio.savedTurnIds,
      contains(turn.id),
      reason: 'the save must have STARTED (it is parked on the test gate)',
    );
    return turn.id;
  }

  test('a stop that races the save still persists the audioPath', () async {
    final turnId = await commitTurnWithGatedSave();
    final ctl = c.read(callProvider.notifier);

    // The stop snapshots the session while the save is still parked: the row
    // is written WITHOUT the audio ref.
    await ctl.stop();
    final repo = c.read(callRepoProvider);
    final sessions = await repo.listSessions();
    expect(sessions, hasLength(1));
    final before = await repo.loadTurns(sessions.single.id);
    expect(
      before.singleWhere((t) => t.id == turnId).audioPath,
      isNull,
      reason: 'the snapshot ran before the save landed — this is the race',
    );

    // When the save lands, the ref must reach the already-written row.
    audio.completeSaves();
    await pumpEventQueue();

    final after = await repo.loadTurns(sessions.single.id);
    expect(
      after.singleWhere((t) => t.id == turnId).audioPath,
      'ref-$turnId',
      reason: 'a quick stop must not lose the recording to the race',
    );
    expect(
      c.read(callProvider).turns.singleWhere((t) => t.id == turnId).audioPath,
      'ref-$turnId',
    );
    expect(audio.deleted, isEmpty, reason: 'the turn lives — nothing to undo');
  });

  test('the call-start orphan sweep waits out an in-flight save', () async {
    final turnId = await commitTurnWithGatedSave();
    final ctl = c.read(callProvider.notifier);
    // The first start's sweep ran against an empty store; it is not what
    // this test is about.
    sweep.keepSets.clear();

    // stop() persists the session while the save is still parked: the row
    // goes in WITHOUT the audio ref — the exact interleaving the next
    // call's sweep must not race.
    await ctl.stop();
    final repo = c.read(callRepoProvider);
    final sessionId = (await repo.listSessions()).single.id;

    final restarted = ctl.start();
    await pumpEventQueue();
    expect(
      sweep.keepSets,
      isEmpty,
      reason:
          'the sweep must not read the rows while a save is still in '
          'flight — its keep-set would lack the ref the save is about to '
          'write, and the just-written clip would be swept under its row',
    );

    audio.completeSaves();
    await pumpEventQueue();
    await restarted;

    expect(
      sweep.keepSets.single,
      contains('ref-$turnId'),
      reason:
          'the save landed before the sweep read the rows, so the row '
          'named its ref and the sweep keeps the clip',
    );
    final turns = await repo.loadTurns(sessionId);
    expect(turns.singleWhere((t) => t.id == turnId).audioPath, 'ref-$turnId');
  });

  test(
    'a save that outlives the visible turn retains its persisted clip',
    () async {
      final turnId = await commitTurnWithGatedSave();
      final ctl = c.read(callProvider.notifier);

      // endCall stops (persisting without the ref) and replaces the turns with
      // a fresh session's, so the parked save finishes into a state where its
      // turn no longer exists.
      final ended = ctl.endCall();
      await pumpEventQueue();
      audio.completeSaves();
      await ended;
      await pumpEventQueue();

      expect(audio.deleted, isEmpty);
      final repo = c.read(callRepoProvider);
      final sessions = await repo.listSessions();
      expect(sessions, hasLength(1));
      final turns = await repo.loadTurns(sessions.single.id);
      expect(
        turns.singleWhere((t) => t.id == turnId).audioPath,
        'ref-$turnId',
        reason: 'leaving the session must not discard its recording',
      );
    },
  );

  test(
    'pronunciation survives switching away from the captured turn',
    () async {
      final turnId = await commitTurnWithGatedSave();
      final ended = c.read(callProvider.notifier).endCall();
      await pumpEventQueue();
      audio.completeSaves();
      await ended;
      await pumpEventQueue();

      final repo = c.read(callRepoProvider);
      final session = (await repo.listSessions()).single;
      final turn = (await repo.loadTurns(
        session.id,
      )).singleWhere((turn) => turn.id == turnId);
      expect(turn.pronCritique?.overall, 'Clear.');
    },
  );

  test(
    'a cloud critique finishing after a session switch updates its row',
    () async {
      llm.audioGate = Completer<void>();
      final turnId = await commitTurnWithGatedSave();
      audio.completeSaves();
      await pumpEventQueue();
      expect(llm.audioReviewRequests, 1);
      final ctl = c.read(callProvider.notifier);
      await c
          .read(callRepoProvider)
          .saveSession(
            sessionId: 'next',
            language: 'zh',
            turns: [const CallTurn(id: 'next-u', role: Role.user, text: '你好')],
          );
      await ctl.loadSession('next');

      llm.audioGate!.complete();
      await pumpEventQueue();

      final rows = await c.read(callRepoProvider).allTurnRows();
      expect(
        rows.singleWhere((row) => row.id == turnId).pronCritique,
        isNotNull,
      );
      expect(c.read(callProvider).turns.single.id, 'next-u');
      await ctl.stop();
    },
  );

  test('a late clip and critique never recreate a deleted session', () async {
    final turnId = await commitTurnWithGatedSave();
    final ctl = c.read(callProvider.notifier);
    await ctl.stop();
    final repo = c.read(callRepoProvider);
    final session = (await repo.listSessions()).single;
    await ctl.deleteSession(session.id);

    audio.completeSaves();
    await pumpEventQueue();

    expect(await repo.listSessions(), isEmpty);
    expect(audio.deleted, contains('ref-$turnId'));
    expect(llm.audioReviewRequests, 0);
  });

  test('deleting the visible session retires pending snapshots', () async {
    await commitTurnWithGatedSave();
    audio.completeSaves();
    final ctl = c.read(callProvider.notifier);
    await ctl.stop();
    final repo = c.read(callRepoProvider);
    final session = (await repo.listSessions()).single;

    await ctl.deleteSession(session.id);
    await ctl.stop();

    expect(await repo.listSessions(), isEmpty);
    expect(c.read(callProvider).turns, isEmpty);
  });

  test('pause finalizes the exact partially streamed assistant turn', () async {
    final ctl = c.read(callProvider.notifier);
    final replies = StreamController<LlmStreamEvent>();
    llm.reply = replies.stream;
    await ctl.start();
    await pumpEventQueue();
    speech.emit(const SttFinal('hello there'));
    await pumpEventQueue();
    replies.add(const TextDelta('A partial reply'));
    await pumpEventQueue();

    ctl.pause();

    final turn = c.read(callProvider).turns.last;
    expect(turn.text, 'A partial reply');
    expect(turn.streaming, isFalse);
    await replies.close();
  });

  test('interrupt removes an empty assistant placeholder', () async {
    final ctl = c.read(callProvider.notifier);
    final replies = StreamController<LlmStreamEvent>();
    llm.reply = replies.stream;
    await ctl.start();
    await pumpEventQueue();
    speech.emit(const SttFinal('hello there'));
    await pumpEventQueue();

    ctl.interrupt();

    expect(c.read(callProvider).turns.where((turn) => turn.streaming), isEmpty);
    expect(
      c.read(callProvider).turns.where((turn) => turn.text.isEmpty),
      isEmpty,
    );
    await replies.close();
  });

  test('a thrown reply stream error before TTS returns to listening', () async {
    final ctl = c.read(callProvider.notifier);
    final replies = StreamController<LlmStreamEvent>();
    llm.reply = replies.stream;
    await ctl.start();
    await pumpEventQueue();
    speech.emit(const SttFinal('hello there'));
    await pumpEventQueue();

    replies.addError(StateError('reply unavailable'));
    await pumpEventQueue();

    expect(c.read(callProvider).phase, CallPhase.listening);
    expect(c.read(callProvider).turns.where((turn) => turn.streaming), isEmpty);
    await replies.close();
  });

  test('background grammar result survives a database reload', () async {
    final turnId = await commitTurnWithGatedSave();
    audio.completeSaves();
    await pumpEventQueue();
    await c.read(callProvider.notifier).stop();

    final repo = c.read(callRepoProvider);
    final sessionId = (await repo.listSessions()).single.id;
    final reloaded = (await repo.loadTurns(
      sessionId,
    )).singleWhere((turn) => turn.id == turnId);

    expect(reloaded.reviewed, isTrue);
    expect(reloaded.grammarScore, 84);
    expect(reloaded.grammarAlternatives.single.text, 'Hi there!');
  });

  test(
    'idle history review completes and persists after loadSession',
    () async {
      final repo = c.read(callRepoProvider);
      await repo.saveSession(
        sessionId: 'history',
        language: 'en',
        turns: [
          const CallTurn(
            id: 'history-u1',
            role: Role.user,
            text: 'hello there',
          ),
        ],
      );

      await c.read(callProvider.notifier).loadSession('history');
      await pumpEventQueue();

      final reloaded = (await repo.loadTurns('history')).single;
      expect(reloaded.reviewed, isTrue);
      expect(reloaded.grammarScore, 84);
      expect(reloaded.grammarAlternatives.single.text, 'Hi there!');
    },
  );

  test('composed turn audio triggers pronunciation review', () async {
    await commitTurnWithGatedSave();
    audio.completeSaves();
    await pumpEventQueue();

    expect((c.read(llmServiceProvider) as _FakeLlm).audioReviewRequests, 1);
  });

  testWidgets('a finished composed turn has no pronunciation when unset', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await c.read(callPronModelRefProvider.notifier).set(null);
      await c.read(callProvider.notifier).start();
      await pumpEventQueue();
      speech.emit(
        const SttFinal(
          'hello there',
          tokens: [
            SttToken('hello', 0),
            SttToken('there', 0.5),
            SttToken('today', 1),
          ],
          pcm16k: [1, 2, 3, 4],
        ),
      );
      await pumpEventQueue();
      audio.completeSaves();
      await pumpEventQueue();
    });
    final turn = c
        .read(callProvider)
        .turns
        .singleWhere((t) => t.role == Role.user);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: CallBubble(turn: turn)),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Pronunciation'), findsNothing);
    expect(turn.pronCritique, isNull);
    expect(llm.audioReviewRequests, 0);
    expect(
      turn.audioPath,
      isNotNull,
      reason: 'Replay is independent of scoring',
    );
    await tester.pumpWidget(const SizedBox());
  });

  test('a backend that cannot re-decode does not hold up pronunciation '
      'review for the rescore timeout', () async {
    speech.canRescore = false;
    await commitTurnWithGatedSave();
    final started = DateTime.now();
    audio.completeSaves();
    await pumpEventQueue();

    expect((c.read(llmServiceProvider) as _FakeLlm).audioReviewRequests, 1);
    expect(
      DateTime.now().difference(started),
      lessThan(const Duration(seconds: 2)),
      reason: 'no 3-second wait for an answer that never comes',
    );
  });

  test('history load clears a prior session error', () async {
    speech.microphone = false;
    final ctl = c.read(callProvider.notifier);
    await ctl.start();
    expect(c.read(callProvider).error, isNotNull);
    await c
        .read(callRepoProvider)
        .saveSession(
          sessionId: 'other',
          language: 'zh',
          turns: [const CallTurn(id: 'other-u', role: Role.user, text: '你好')],
        );

    await ctl.loadSession('other');

    expect(c.read(callProvider).error, isNull);
    expect(c.read(callProvider).language, 'zh');
  });

  test(
    'old review cannot clear the newly loaded session review flag',
    () async {
      final repo = c.read(callRepoProvider);
      for (final id in ['first', 'second']) {
        await repo.saveSession(
          sessionId: id,
          language: 'en',
          turns: [CallTurn(id: '$id-u', role: Role.user, text: '$id sentence')],
        );
      }
      final first = StreamController<LlmStreamEvent>();
      final second = StreamController<LlmStreamEvent>();
      llm.grammarReplies.addAll([first.stream, second.stream]);
      final ctl = c.read(callProvider.notifier);
      await ctl.loadSession('first');
      await pumpEventQueue();
      expect(c.read(callProvider).reviewing, isTrue);

      await ctl.loadSession('second');
      await pumpEventQueue();
      first.add(const TextDelta('GRAMMAR: 100\nOK'));
      await first.close();
      await pumpEventQueue();

      expect(c.read(callProvider).reviewing, isTrue);
      second.add(const TextDelta('GRAMMAR: 90\nOK'));
      await second.close();
      await pumpEventQueue();
      expect(c.read(callProvider).reviewing, isFalse);
      expect(c.read(callProvider).turns.single.grammarScore, 90);
    },
  );

  test('grammar failure stays unreviewed and can be retried', () async {
    final failed = StreamController<LlmStreamEvent>();
    llm.grammarReplies.add(failed.stream);
    await c
        .read(callRepoProvider)
        .saveSession(
          sessionId: 'review',
          language: 'en',
          turns: [
            const CallTurn(
              id: 'review-u',
              role: Role.user,
              text: 'hello there',
            ),
          ],
        );
    final ctl = c.read(callProvider.notifier);
    await ctl.loadSession('review');
    await pumpEventQueue();

    failed.addError(StateError('offline'));
    await failed.close();
    await pumpEventQueue();

    expect(c.read(callProvider).turns.single.reviewed, isFalse);
    expect(
      (await c.read(callRepoProvider).loadTurns('review')).single.reviewed,
      isFalse,
    );
    await ctl.reviewCorrections(turnId: 'review-u');
    expect(c.read(callProvider).turns.single.grammarScore, 84);
    await ctl.stop();
  });

  test('a grammar check reads the line it answers, and judges only the '
      'answer', () async {
    await c
        .read(callRepoProvider)
        .saveSession(
          sessionId: 'context',
          language: 'en',
          turns: const [
            CallTurn(id: 'a0', role: Role.assistant, text: 'Hi! Ready?'),
            CallTurn(id: 'u0', role: Role.user, text: 'Yes I am ready.'),
            CallTurn(
              id: 'a1',
              role: Role.assistant,
              text: 'Have you been to Japan?',
            ),
            CallTurn(
              id: 'u1-redone',
              role: Role.user,
              text: 'I go there last year',
              cancelled: true,
            ),
            CallTurn(id: 'u1', role: Role.user, text: 'Yes, twice.'),
          ],
        );
    final ctl = c.read(callProvider.notifier);
    // Opening a saved session reviews its unchecked turns.
    await ctl.loadSession('context');
    await pumpEventQueue();

    final prompt = llm.grammarPrompts.singleWhere(
      (p) => p.endsWith('"Yes, twice."'),
    );
    // The question it answers and the learner's turn before it, not the
    // greeting, and never a turn that was redone.
    expect(prompt, contains('Tutor: "Have you been to Japan?"'));
    expect(prompt, contains('Learner: "Yes I am ready."'));
    expect(prompt, isNot(contains('Hi! Ready?')));
    expect(prompt, isNot(contains('I go there last year')));
    expect(prompt, endsWith('Utterance to judge: "Yes, twice."'));
    await ctl.stop();
  });

  test(
    'rescore invalidates grammar and rejects an older text result',
    () async {
      speech.rescoreText = null;
      final old = StreamController<LlmStreamEvent>();
      final updated = StreamController<LlmStreamEvent>();
      llm.grammarReplies.addAll([old.stream, updated.stream]);
      final id = await commitTurnWithGatedSave();

      speech.rescoreResult('I have an apple');
      await pumpEventQueue();
      updated.add(const TextDelta('GRAMMAR: 100\nOK'));
      await updated.close();
      old.add(const TextDelta('GRAMMAR: 20\nFIX: Old correction\nWHY: Wrong'));
      await old.close();
      audio.completeSaves();
      await pumpEventQueue();

      final turn = c
          .read(callProvider)
          .turns
          .singleWhere((turn) => turn.id == id);
      expect(turn.text, 'I have an apple');
      expect(turn.grammarScore, 100);
      expect(turn.correction, isNull);
    },
  );

  group("the turn's one-pass re-decode (SttRescored)", () {
    // What the controller does with the recognizer's reply (stt_rescore_test
    // pins the event itself): an empty or unchanged one leaves the turn and
    // asks no new grammar check; a better one replaces the transcript, which
    // is then checked again.
    Future<String> turnAwaitingRescore() async {
      speech.rescoreText = null; // the reply comes when the test sends it
      final id = await commitTurnWithGatedSave();
      await pumpEventQueue();
      expect(llm.grammarPrompts, hasLength(1), reason: 'checked as streamed');
      return id;
    }

    CallTurn turnOf(String id) =>
        c.read(callProvider).turns.singleWhere((turn) => turn.id == id);

    Future<void> settle() async {
      audio.completeSaves();
      await pumpEventQueue();
    }

    test('an empty result leaves the streamed transcript', () async {
      final id = await turnAwaitingRescore();
      speech.rescoreResult('   ');
      await pumpEventQueue();
      expect(turnOf(id).text, 'hello there');
      expect(llm.grammarPrompts, hasLength(1), reason: 'nothing to recheck');
      await settle();
    });

    test('an unchanged result changes nothing and asks no new check', () async {
      final id = await turnAwaitingRescore();
      speech.rescoreResult(' hello there ');
      await pumpEventQueue();
      expect(turnOf(id).text, 'hello there');
      expect(llm.grammarPrompts, hasLength(1), reason: 'nothing to recheck');
      await settle();
    });

    test('a better result replaces the transcript and is checked', () async {
      final id = await turnAwaitingRescore();
      speech.rescoreResult('Hello there!');
      await pumpEventQueue();
      expect(turnOf(id).text, 'Hello there!');
      expect(llm.grammarPrompts, hasLength(2));
      expect(llm.grammarPrompts.last, contains('Hello there!'));
      await settle();
    });
  });

  test('a Call start sets aside, never deletes, the recordings no turn of '
      'the open database names (DATA-56 A)', () async {
    // The real start() with the real sweep and a real call_audio/ folder:
    // the clips of another database's calls.
    final root = Directory.systemTemp.createTempSync('call-start-sweep-');
    final paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _SupportAt(root.path);
    addTearDown(() {
      PathProviderPlatform.instance = paths;
      root.deleteSync(recursive: true);
    });
    final folder = Directory('${root.path}/call_audio')..createSync();
    const theirs = {'old-turn-1.wav', 'old-turn-2.wav'};
    for (final name in theirs) {
      File('${folder.path}/$name').writeAsBytesSync(List.filled(64, 1));
    }
    Set<String> names(String dir) => {
      for (final entity in Directory(dir).listSync())
        if (entity is File) entity.uri.pathSegments.last,
    };
    final real = AppDatabase(NativeDatabase.memory());
    final realSpeech = _ScriptedSpeech(real);
    final calls = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(real),
        audioSourceProvider.overrideWithValue(_SilentAudioSource()),
        speechServiceProvider.overrideWithValue(realSpeech),
        llmServiceProvider.overrideWithValue(_FakeLlm()),
        callReplyModelRefProvider.overrideWith(_StubReplyRef.new),
        callGrammarModelRefProvider.overrideWith(_StubGrammarRef.new),
        callPronModelRefProvider.overrideWith(_StubPronRef.new),
        turnAudioSeamProvider.overrideWithValue(_GatedAudioSeam()),
      ],
    );
    addTearDown(() async {
      await realSpeech.close();
      calls.dispose();
      await real.close();
    });
    final ctl = calls.read(callProvider.notifier);

    // No turn of this database has a recording: nothing moves.
    await ctl.start();
    await pumpEventQueue();
    expect(calls.read(callProvider).active, isTrue);
    await ctl.stop();
    expect(names(folder.path), theirs);

    // Once one has, the others are set aside, not deleted.
    File('${folder.path}/mine.wav').writeAsBytesSync(List.filled(64, 2));
    await CallRepo(real).saveSession(
      sessionId: 'mine',
      language: 'en',
      turns: const [
        CallTurn(id: 'u', role: Role.user, text: 'hi', audioPath: 'mine.wav'),
      ],
    );
    await ctl.start();
    await pumpEventQueue();
    await ctl.stop();
    expect(names(folder.path), {'mine.wav'});
    expect(names('${folder.path}/.unused'), theirs);
  });
}

class _SupportAt extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _SupportAt(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

/// Records every keep-set the orphan sweep is asked to honor, so the test can
/// assert WHEN the sweep read the rows relative to a landing save.
class _RecordingSweep {
  final List<Set<String>> keepSets = [];

  Future<void> call(Set<String> keep) async {
    keepSets.add(keep);
  }
}

/// A [TurnAudioSeam] whose saves park on a test-owned gate, so the test
/// controls exactly when the off-hot-path write lands.
class _GatedAudioSeam extends TurnAudioSeam {
  final savedTurnIds = <String>[];
  final deleted = <String>[];
  Completer<void>? _gate = Completer<void>();

  void completeSaves() {
    _gate?.complete();
    _gate = null;
  }

  @override
  Future<String?> save(String turnId, List<int> pcm) async {
    savedTurnIds.add(turnId);
    await _gate?.future;
    return 'ref-$turnId';
  }

  @override
  Future<void> delete(String audioRef) async {
    deleted.add(audioRef);
  }

  @override
  Future<Uint8List?> read(String audioRef) async =>
      Uint8List.fromList([...List<int>.filled(44, 0), 1, 0, 2, 0]);
}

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
  final _rescoredEvents = StreamController<SttRescored>.broadcast();
  bool microphone = true;
  String? rescoreText = '';
  int? rescoreRequest;

  /// False: the backend cannot re-decode (cloud STT), so no answer will come.
  bool canRescore = true;

  @override
  Future<bool> hasVoiceInputDevice() async => microphone;

  void rescoreResult(String text) =>
      _rescoredEvents.add(SttRescored(text, rescoreRequest!));

  void emit(SttEvent e) => _events.add(e);
  Future<void> close() async {
    await _events.close();
    await _rescoredEvents.close();
  }

  @override
  Duration get callPostPlaybackGuard => Duration.zero;

  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async => const SpeechAvailability.available('scripted');

  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async =>
      const SpeechAvailability.available('scripted');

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
  }) async* {
    await for (final _ in chunks) {}
  }

  @override
  Future<void> stopSpeaking() async {}

  // The one-pass re-decode answers instantly with nothing better, so the
  // pronunciation wait never burns its real 3-second bound in a test.
  @override
  Stream<SttRescored> get rescored => _rescoredEvents.stream;

  @override
  bool rescore(Uint8List pcm16, int requestId) {
    rescoreRequest = requestId;
    if (!canRescore) return false;
    if (rescoreText != null) {
      _rescoredEvents.add(SttRescored(rescoreText!, requestId));
    }
    return true;
  }
}

/// Every caller gets the same minimal reply; the correction/hint parses reject
/// it and simply produce no feedback, which is what this test needs.
class _FakeLlm implements LlmService {
  int audioReviewRequests = 0;
  Completer<void>? audioGate;
  Stream<LlmStreamEvent>? reply;
  final grammarReplies = <Stream<LlmStreamEvent>>[];
  final grammarPrompts = <String>[];

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    if (req.messages.first.text.contains('meticulous')) {
      grammarPrompts.add(req.messages.last.text);
    }
    if (req.messages.first.text.contains('warm, curious') && reply != null) {
      yield* reply!;
      return;
    }
    if (req.messages.first.text.contains('meticulous') &&
        grammarReplies.isNotEmpty) {
      yield* grammarReplies.removeAt(0);
      return;
    }
    final hasAudio = req.messages.any(
      (message) => message.parts.any((part) => part is InlineAudioPart),
    );
    if (hasAudio) {
      audioReviewRequests++;
      await audioGate?.future;
      yield const TextDelta('{"words":[],"overall":"Clear."}');
    } else if (req.messages.first.text.contains('meticulous')) {
      yield const TextDelta(
        'GRAMMAR: 84\nFIX: Hello there.\nWHY: Add punctuation.\n'
        'ALT: Hi there! | Casual greeting.',
      );
    } else {
      yield const TextDelta('[tone: warm]\nHi there.');
    }
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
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

class _StubReplyRef extends CallReplyModelRefNotifier {
  @override
  String? build() => 'stub/model';
}

class _StubGrammarRef extends CallGrammarModelRefNotifier {
  @override
  String? build() => 'stub/model';
}

class _StubPronRef extends CallPronModelRefNotifier {
  @override
  String? build() => 'stub/pron';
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
