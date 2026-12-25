import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/call/pronunciation_critic.dart';
import 'package:buddy/features/call/turn_audio_seam.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';
import 'support/idle_call_speech.dart';
import 'support/l10n_host.dart';

CallRepo _safeRepo(AppDatabase db) =>
    CallRepo(db, deleteAudio: (_) async {}, sweepAudio: (_) async {});

Future<void> _settle([int rounds = 12]) async {
  for (var i = 0; i < rounds; i++) {
    await pumpEventQueue();
  }
}

/// Records each piece of a streamed reply as Call hands it to the voice; with
/// [failResume], the mic pauses for a clip but can't resume.
class _PieceSpeech extends TestSpeech {
  _PieceSpeech(super.db, {this.failResume = false});
  final bool failResume;
  final pieces = <String>[];
  @override
  Stream<TtsEvent> speakCallStream(
    Stream<String> sentences, {
    String? languageHint,
    String? instruct,
  }) => super.speakCallStream(
    sentences.map((piece) {
      pieces.add(piece);
      return piece;
    }),
    languageHint: languageHint,
    instruct: instruct,
  );

  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) {
    if (!failResume) return super.listenSession(localeId: localeId);
    listens++;
    return SpeechInputSession(
      events: events.stream,
      stop: () async {},
      cancel: () async {},
      pause: () async {},
      resume: () async => throw StateError('resume failed'),
    );
  }
}

/// The real controller with the repo's Call test classes.
class _Call {
  _Call({
    bool failResume = false,
    TestLlm? llm,
    List<Override> overrides = const [],
  }) : llm = llm ?? TestLlm() {
    speech = _PieceSpeech(db, failResume: failResume);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        settingsRepoProvider.overrideWithValue(SettingsRepo(db)),
        callRepoProvider.overrideWithValue(_safeRepo(db)),
        audioSourceProvider.overrideWithValue(TestAudio()),
        speechServiceProvider.overrideWithValue(speech),
        llmServiceProvider.overrideWithValue(this.llm),
        callReplyModelRefProvider.overrideWith(ReplyRef.new),
        callGrammarModelRefProvider.overrideWith(GrammarRef.new),
        ...overrides,
      ],
    );
  }
  final db = AppDatabase(NativeDatabase.memory());
  final TestLlm llm;
  late final _PieceSpeech speech;
  late final ProviderContainer container;
  CallController get ctl => container.read(callProvider.notifier);
  CallState get state => container.read(callProvider);

  int get tipRequests => llm.calls
      .where(
        (call) => call.request.messages
            .expand((message) => message.parts)
            .whereType<TextPart>()
            .any((part) => part.text.contains('has gone quiet')),
      )
      .length;

  Future<void> dispose() async {
    await ctl.stop();
    await pumpEventQueue();
    await close();
  }

  /// For a call stopped under fake time: its futures never complete outside.
  Future<void> close() async {
    container.dispose();
    await speech.events.close();
    await db.close();
  }
}

class _Pron extends CallPronModelRefNotifier {
  @override
  String? build() => 'test/pron';
}

class _Audio extends TurnAudioSeam {
  Completer<void>? gate;
  @override
  Future<String?> save(String turnId, List<int> pcm) async => '$turnId.wav';
  @override
  Future<Uint8List?> read(String audioRef) async {
    await gate?.future;
    return Uint8List(64);
  }

  @override
  Future<void> delete(String audioRef) async {}
}

/// Pronunciation requests wait for [gate], then fail.
class _PronLlm extends TestLlm {
  Completer<void>? gate;
  int pronRequests = 0;
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    if (request.modelRef == 'test/pron') {
      pronRequests++;
      await gate?.future;
      yield const StreamError(LlmError(LlmErrorKind.authInvalid, 'revoked'));
      return;
    }
    yield* super.chat(request, cancel: cancel);
  }
}

/// A Call controller for widgets alone: the chips' actions are recorded.
class _Recorded extends CallController {
  final retried = <String>[];
  final reviewed = <String?>[];
  @override
  CallState build() => const CallState();
  @override
  Future<void> retryPronunciation(String turnId) async => retried.add(turnId);
  @override
  Future<void> reviewCorrections({String? turnId}) async =>
      reviewed.add(turnId);
}

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'test/chat');
  @override
  String get currentSessionId => 'none';
  void flip() => state = state.copyWith(sending: !state.sending);
  void pick(String modelRef) => state = state.copyWith(modelRef: modelRef);
}

CallTurn _failedTurn({
  bool pronPending = false,
  int pronAttempts = 1,
  PronCritique? critique,
  bool grammarFailed = false,
  bool grammarPending = false,
  bool reviewed = true,
  int grammarAttempts = 1,
}) => CallTurn(
  id: 'u',
  role: Role.user,
  text: 'I visit the village.',
  audioPath: 'saved.wav',
  pronError: critique == null ? 'call.pron:failed' : null,
  pronCritique: critique,
  pronAttempts: pronAttempts,
  pronModelRef: 'test/pron',
  pronPending: pronPending,
  reviewed: reviewed,
  correction: reviewed ? 'I visited the village.' : null,
  grammarScore: reviewed ? 70 : null,
  grammarFailed: grammarFailed,
  grammarPending: grammarPending,
  grammarError: grammarFailed ? 'call.grammar:interrupted' : null,
  grammarAttempts: grammarAttempts,
);

void main() {
  group('CALL-48 a streamed reply is cut only where read-aloud ends a '
      'sentence', () {
    const reply =
        "Let's meet at 5 p.m. tomorrow. The park is 3.5 km away. "
        'Dr. Smith will be there, e.g. at the gate.';
    const pieces = [
      "Let's meet at 5 p.m. tomorrow.",
      'The park is 3.5 km away.',
      'Dr. Smith will be there, e.g. at the gate.',
    ];
    for (final size in [reply.length, 1, 3]) {
      test('in deltas of $size characters', () async {
        final call = _Call();
        addTearDown(call.dispose);
        await call.ctl.start();
        await _settle();
        final stream = StreamController<LlmStreamEvent>();
        call.llm.heldReply = stream.stream;
        call.speech.events.add(const SttFinal('Where shall we meet?'));
        await _settle();
        for (var i = 0; i < reply.length; i += size) {
          final end = i + size < reply.length ? i + size : reply.length;
          stream.add(TextDelta(reply.substring(i, end)));
          await pumpEventQueue();
        }
        stream.add(const StreamDone(FinishReason.stop));
        await stream.close();
        await _settle();
        expect(call.speech.pieces, pieces);
        expect(
          call.state.turns.where((t) => t.role == Role.assistant).last.text,
          reply,
        );
      });
    }
    test('the first piece breaks at a clause, never inside "3,000" or '
        '"5:30"', () async {
      final call = _Call();
      addTearDown(call.dispose);
      await call.ctl.start();
      await _settle();
      call.llm.reply = 'It costs 3,000 yen, about 5:30 by bus.';
      call.speech.events.add(const SttFinal('How much is it?'));
      await _settle(30);
      expect(call.speech.pieces, ['It costs 3,000 yen,', 'about 5:30 by bus.']);
    });
    // Control (as before the fix): latency and CJK cuts are kept.
    test('a first clause still starts the voice early, CJK marks at once, '
        'and the end of the stream ends the last piece', () async {
      final call = _Call();
      addTearDown(call.dispose);
      await call.ctl.start();
      await _settle();
      final stream = StreamController<LlmStreamEvent>();
      call.llm.heldReply = stream.stream;
      call.speech.events.add(const SttFinal('Is it far?'));
      await _settle();
      for (final delta in [
        'Well,',
        ' it costs 3,000 yen, ',
        'about 5:30 by bus. ',
        '好的。',
        '我们走吧',
      ]) {
        stream.add(TextDelta(delta));
        await pumpEventQueue();
      }
      // "Well," waits for what follows the comma; "3,000" and "5:30" don't
      // end a piece, and only the first piece breaks at a clause.
      expect(call.speech.pieces, [
        'Well,',
        'it costs 3,000 yen, about 5:30 by bus.',
        '好的。',
      ]);
      stream.add(const StreamDone(FinishReason.stop));
      await stream.close();
      await _settle();
      expect(call.speech.pieces.last, '我们走吧');
    });
  });

  group('CALL-48 follow-up (round 82 check)', () {
    /// Streams [deltas] into a fresh call's reply; [between] runs after each.
    Future<(_Call, StreamController<LlmStreamEvent>)> reply(
      List<String> deltas, {
      Future<void> Function()? between,
    }) async {
      final call = _Call();
      addTearDown(call.dispose);
      await call.ctl.start();
      await _settle();
      final stream = StreamController<LlmStreamEvent>();
      addTearDown(() {
        if (!stream.isClosed) unawaited(stream.close());
      });
      call.llm.heldReply = stream.stream;
      call.speech.events.add(const SttFinal('Tell me.'));
      await _settle();
      for (final delta in deltas) {
        stream.add(TextDelta(delta));
        await _settle(3);
        await between?.call();
      }
      return (call, stream);
    }

    test('a cut at "?\\n\\n" before the tips marker no longer throws at '
        'the next deltas, and the reply finishes', () async {
      final (call, stream) = await reply([
        'What did you do?',
        '\n\n',
        '[',
        'hints',
        ']\n- I went hiking because',
      ]);
      stream.add(const StreamDone(FinishReason.stop));
      await stream.close();
      await _settle();
      expect(call.speech.pieces, ['What did you do?']);
      final last = call.state.turns.where((t) => t.role == Role.assistant).last;
      expect(last.text, 'What did you do?');
      expect(last.streaming, isFalse);
      expect(call.state.phase, CallPhase.listening);
    });

    for (final end in ['StreamError', 'a thrown error']) {
      test('a reply that stalls after its sentences, then ends in $end, '
          'still speaks them', () async {
        final (call, stream) = await reply(['Hello there. How are you.']);
        await Future<void>.delayed(const Duration(seconds: 1));
        await _settle();
        expect(call.speech.pieces, ['Hello there.', 'How are you.']);
        if (end == 'StreamError') {
          stream.add(const StreamError(LlmError(LlmErrorKind.unknown, 'boom')));
        } else {
          stream.addError(StateError('socket died'));
        }
        await _settle();
        expect(call.speech.pieces, ['Hello there.', 'How are you.']);
      });
    }
    for (final deltas in [
      ['What did you do?\n\n[hints]\n- I went hiking because'],
      ['Sounds fun. What did you do?', '\n\n[hints]\n- I went hiking'],
    ]) {
      test('the last sentence is spoken once the tips marker arrives, not at '
          'the end of the tips (${deltas.length} deltas)', () async {
        final (call, stream) = await reply(deltas);
        expect(call.speech.pieces.last, 'What did you do?');
        // The reply itself goes on until it ends.
        expect(call.state.turns.last.streaming, isTrue);
        stream.add(const TextDelta('\n- I stayed home since'));
        stream.add(const StreamDone(FinishReason.stop));
        await stream.close();
        await _settle();
        expect(call.speech.pieces.last, 'What did you do?');
        expect(call.state.turns.last.streaming, isFalse);
        expect(call.state.phase, CallPhase.listening);
      });
    }
    test(
      'Chinese written with Latin marks is cut at each mark, as before',
      () async {
        final (call, stream) = await reply([
          '好的.',
          '我们走吧.',
          '你想去哪里?',
          '我觉得公园不错.',
        ]);
        expect(call.speech.pieces, ['好的.', '我们走吧.', '你想去哪里?']);
        stream.add(const StreamDone(FinishReason.stop));
        await stream.close();
        await _settle();
        expect(call.speech.pieces.last, '我觉得公园不错.');
      },
    );
    // Control: an abbreviation or a decimal before a Chinese letter stays.
    test('"Dr.王" and "3.5公里" are not cut', () async {
      final (call, stream) = await reply(['Dr.王说那里有3.5公里远。', '我们走吧']);
      expect(call.speech.pieces, ['Dr.王说那里有3.5公里远。']);
      stream.add(const StreamDone(FinishReason.stop));
      await stream.close();
      await _settle();
      expect(call.speech.pieces.last, '我们走吧');
    });
    test('a first clause that stalls and then fails is still spoken', () async {
      final (call, stream) = await reply(['Well,']);
      await Future<void>.delayed(const Duration(milliseconds: 800));
      await _settle();
      expect(call.speech.pieces, ['Well,']);
      stream.add(const StreamError(LlmError(LlmErrorKind.unknown, 'boom')));
      await _settle();
      expect(call.speech.pieces, ['Well,']);
    });
    test(
      'a first clause closed by a quote that stalls is spoken whole',
      () async {
        final (call, stream) = await reply(['He said "Wait,"']);
        await Future<void>.delayed(const Duration(milliseconds: 800));
        await _settle();
        expect(call.speech.pieces, ['He said "Wait,"']);
        stream.add(const StreamError(LlmError(LlmErrorKind.unknown, 'boom')));
        await _settle();
        expect(call.speech.pieces, ['He said "Wait,"']);
      },
    );
    // Control: only the first piece ends at a clause; a later one waits for
    // its sentence, stalled or not.
    test('a later clause that stalls waits for its sentence', () async {
      final (call, stream) = await reply(['Hello there. Well,']);
      await Future<void>.delayed(const Duration(milliseconds: 800));
      await _settle();
      expect(call.speech.pieces, ['Hello there.']);
      stream.add(const TextDelta(' I think so.'));
      stream.add(const StreamDone(FinishReason.stop));
      await stream.close();
      await _settle();
      expect(call.speech.pieces, ['Hello there.', 'Well, I think so.']);
    });
    test('a sentence closed by a quote that stalls is spoken', () async {
      final (call, stream) = await reply(['He said "Stop."']);
      await Future<void>.delayed(const Duration(milliseconds: 800));
      await _settle();
      expect(call.speech.pieces, ['He said "Stop."']);
      stream.add(const TextDelta(' Then he left.'));
      stream.add(const StreamDone(FinishReason.stop));
      await stream.close();
      await _settle();
      expect(call.speech.pieces, ['He said "Stop."', 'Then he left.']);
    });
    // Control: a pause shorter than the wait still keeps "3.5" whole.
    test('a short pause after "3." keeps "3.5" whole', () async {
      final (call, stream) = await reply(
        ['The park is 3.'],
        between: () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      stream.add(const TextDelta('5 km away.'));
      await _settle(3);
      expect(call.speech.pieces, isEmpty);
      stream.add(const StreamDone(FinishReason.stop));
      await stream.close();
      await _settle();
      expect(call.speech.pieces, ['The park is 3.5 km away.']);
    });
  });

  group('REG-303 line 11 a clip on a silent turn gives the tips countdown '
      'back', () {
    test('the tips come 7 s after the clip ends', () {
      final call = _Call();
      addTearDown(call.close);
      fakeAsync((time) {
        call.ctl.start();
        time.elapse(const Duration(milliseconds: 100));
        expect(call.state.phase, CallPhase.listening);
        call.speech.events.add(const SttVoiceActivity(true));
        call.speech.events.add(const SttVoiceActivity(false));
        time.elapse(const Duration(seconds: 2));
        int? hold;
        call.ctl.beginLocalPlayback().then((value) => hold = value);
        time.elapse(const Duration(milliseconds: 400));
        expect(hold, isNotNull);
        call.ctl.endLocalPlayback(hold!);
        final asked = call.tipRequests;
        time.elapse(const Duration(milliseconds: 6800));
        expect(call.tipRequests, asked);
        time.elapse(const Duration(milliseconds: 400));
        expect(call.tipRequests, asked + 1);
        call.ctl.stop();
        time.elapse(const Duration(seconds: 1));
      });
    });
    // Control: tips already asked for are not asked for again after a clip.
    test('tips already asked for are not asked again', () {
      final call = _Call();
      addTearDown(call.close);
      fakeAsync((time) {
        call.ctl.start();
        time.elapse(const Duration(milliseconds: 100));
        final greeted = call.tipRequests;
        call.speech.events.add(const SttVoiceActivity(true));
        call.speech.events.add(const SttVoiceActivity(false));
        time.elapse(const Duration(milliseconds: 7200));
        expect(call.tipRequests, greeted + 1);
        int? hold;
        call.ctl.beginLocalPlayback().then((value) => hold = value);
        time.elapse(const Duration(milliseconds: 400));
        call.ctl.endLocalPlayback(hold!);
        time.elapse(const Duration(seconds: 8));
        expect(call.tipRequests, greeted + 1);
        call.ctl.stop();
        time.elapse(const Duration(seconds: 1));
      });
    });
  });

  test('REG-303 line 13 a clip whose mic fails to resume still ends the '
      'turn', () async {
    final call = _Call(failResume: true);
    addTearDown(call.dispose);
    await call.ctl.start();
    await _settle();
    call.speech.events.add(const SttPartial('Sorry, can you'));
    call.speech.events.add(const SttVoiceActivity(false));
    await _settle();
    final hold = await call.ctl.beginLocalPlayback();
    expect(hold, isNotNull);
    call.ctl.endLocalPlayback(hold!);
    await _settle();
    // The silence window (1.5 s) and the wait for a final (1.2 s).
    await Future<void>.delayed(const Duration(milliseconds: 3200));
    await _settle();
    expect(
      call.state.turns.where((t) => t.role == Role.user).single.text,
      'Sorry, can you',
    );
  });

  test('REG-291 line 2 End, New and a History load keep a running Retry '
      'pending until its check ends', () async {
    final audio = _Audio();
    final llm = _PronLlm();
    final call = _Call(
      llm: llm,
      overrides: [
        callPronModelRefProvider.overrideWith(_Pron.new),
        turnAudioSeamProvider.overrideWithValue(audio),
      ],
    );
    addTearDown(call.dispose);
    await call.container
        .read(callRepoProvider)
        .saveSession(
          sessionId: 'saved',
          language: 'en',
          turns: [_failedTurn(reviewed: false, grammarAttempts: 0)],
        );
    await call.ctl.loadSession('saved');
    llm.gate = Completer<void>();
    final retry = call.ctl.retryPronunciation('u');
    expect(call.state.turns.single.pronPending, isTrue);
    await _settle();
    expect(llm.pronRequests, 1);
    // End while the check runs: Retry stays away.
    await call.ctl.stop();
    expect(call.state.turns.single.pronPending, isTrue);
    // New, then the call again from History.
    await call.ctl.newSession(restart: false);
    expect(call.state.turns, isEmpty);
    await call.ctl.loadSession('saved');
    expect(call.state.turns.single.pronPending, isTrue);
    // The check ends: its failure lands, and Retry is back.
    llm.gate!.complete();
    await retry;
    await _settle();
    expect(call.state.turns.single.pronPending, isFalse);
    expect(call.state.turns.single.pronAttempts, 2);
  });

  group('focus comes back to a chip whose check started from the keyboard', () {
    late ProviderContainer c;
    late AppDatabase db;
    late _Recorded calls;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          callProvider.overrideWith(_Recorded.new),
          callPronModelRefProvider.overrideWith(_Pron.new),
          turnAudioSeamProvider.overrideWithValue(_Audio()),
        ],
      );
      calls = c.read(callProvider.notifier) as _Recorded;
    });
    tearDown(() async {
      c.dispose();
      await db.close();
    });

    Future<void> show(WidgetTester tester, CallTurn turn) async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: l10nHost(
            Column(
              children: [
                TextButton(onPressed: () {}, child: const Text('Before')),
                CallBubble(turn: turn),
                TextButton(onPressed: () {}, child: const Text('Other')),
              ],
            ),
            scaffold: true,
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(pumpEventQueue);
      await tester.pump();
    }

    bool focused(WidgetTester tester, String label) =>
        Focus.of(tester.element(find.text(label))).hasPrimaryFocus;

    /// Tabs from the button above the bubble to the chip [label].
    Future<void> tabTo(WidgetTester tester, String label) async {
      Focus.of(tester.element(find.text('Before'))).requestFocus();
      await tester.pump();
      for (var i = 0; i < 12 && !focused(tester, label); i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      expect(focused(tester, label), isTrue);
    }

    final l10n = lookupAppLocalizations(const Locale('en'));

    testWidgets('REG-303 line 14 Pronunciation: back on the chip, or on the '
        'score that replaced it', (tester) async {
      await show(tester, _failedTurn());
      Focus.of(
        tester.element(find.text(l10n.callPronCheckFailed)),
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(calls.retried, ['u']);
      await show(tester, _failedTurn(pronPending: true));
      expect(focused(tester, l10n.callPronCheckFailed), isFalse);
      await show(tester, _failedTurn(pronAttempts: 2));
      expect(focused(tester, l10n.callPronCheckFailed), isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await show(tester, _failedTurn(pronPending: true, pronAttempts: 2));
      await show(
        tester,
        _failedTurn(
          pronAttempts: 2,
          critique: const PronCritique(words: [], overall: 'Clear.', score: 80),
        ),
      );
      expect(focused(tester, l10n.callPronunciation), isTrue);
    });

    testWidgets('CALL-49 line 2 Grammar: back on the chip that returns, '
        'unless focus moved meanwhile', (tester) async {
      final failed = _failedTurn(
        reviewed: false,
        grammarFailed: true,
        grammarAttempts: 1,
      );
      await show(tester, failed);
      Focus.of(
        tester.element(find.text(l10n.callGrammarCheckFailed)),
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(calls.reviewed, ['u']);
      await show(
        tester,
        _failedTurn(reviewed: false, grammarFailed: true, grammarPending: true),
      );
      expect(find.text(l10n.callGrammarCheckFailed), findsNothing);
      // The check ends with a score: the Grammar chip that replaced it.
      await show(tester, _failedTurn());
      expect(focused(tester, l10n.callGrammar), isTrue);

      // Moved meanwhile: left where it is.
      await show(tester, failed);
      Focus.of(
        tester.element(find.text(l10n.callGrammarCheckFailed)),
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await show(
        tester,
        _failedTurn(reviewed: false, grammarFailed: true, grammarPending: true),
      );
      Focus.of(tester.element(find.text('Other'))).requestFocus();
      await tester.pump();
      await show(tester, failed);
      expect(focused(tester, 'Other'), isTrue);
      expect(focused(tester, l10n.callGrammarCheckFailed), isFalse);
    });

    // Reached by Tab, a chip that leaves hands focus to the control focused
    // before it, not to the page (round 82 check).
    testWidgets('REG-303 line 14 Pronunciation reached by Tab from another '
        'control', (tester) async {
      await show(tester, _failedTurn());
      await tabTo(tester, l10n.callPronCheckFailed);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(calls.retried, ['u']);
      await show(tester, _failedTurn(pronPending: true));
      expect(focused(tester, l10n.callPronCheckFailed), isFalse);
      await show(tester, _failedTurn(pronAttempts: 2));
      expect(focused(tester, l10n.callPronCheckFailed), isTrue);
    });

    testWidgets('CALL-49 line 2 Grammar reached by Tab from another control', (
      tester,
    ) async {
      await show(tester, _failedTurn(reviewed: false, grammarFailed: true));
      await tabTo(tester, l10n.callGrammarCheckFailed);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(calls.reviewed, ['u']);
      await show(
        tester,
        _failedTurn(reviewed: false, grammarFailed: true, grammarPending: true),
      );
      expect(find.text(l10n.callGrammarCheckFailed), findsNothing);
      await show(tester, _failedTurn());
      expect(focused(tester, l10n.callGrammar), isTrue);
    });

    // Control: a check started with the mouse leaves focus alone.
    testWidgets('a check started with the mouse leaves focus where it is', (
      tester,
    ) async {
      final failed = _failedTurn(reviewed: false, grammarFailed: true);
      await show(tester, failed);
      Focus.of(tester.element(find.text('Other'))).requestFocus();
      await tester.pump();
      await tester.tap(find.text(l10n.callGrammarCheckFailed));
      await tester.pump();
      expect(calls.reviewed, ['u']);
      await show(
        tester,
        _failedTurn(reviewed: false, grammarFailed: true, grammarPending: true),
      );
      await show(tester, _failedTurn());
      expect(focused(tester, 'Other'), isTrue);
    });
  });

  testWidgets('CALL-49 line 3 the mic level rebuilds only the circle', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final call = _Call();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      call.container.dispose();
      await tester.pump();
      await tester.runAsync(() async {
        await pumpEventQueue();
        await call.speech.events.close();
        await call.db.close();
      });
    });
    Future<void> frame([int ms = 16]) async {
      await tester.runAsync(pumpEventQueue);
      await tester.pump(Duration(milliseconds: ms));
    }

    await tester.runAsync(() async {
      await call.container
          .read(callRepoProvider)
          .saveSession(
            sessionId: 'long',
            language: 'en',
            turns: [
              for (var i = 0; i < 40; i++)
                CallTurn(
                  id: 't$i',
                  role: i.isEven ? Role.assistant : Role.user,
                  text: 'Line $i of the call.',
                  reviewed: i.isOdd,
                ),
            ],
          );
      await call.ctl.loadSession('long');
      await call.ctl.start();
      await _settle();
    });
    await tester.pumpWidget(
      l10nProviderHost(call.container, const CallScreen(), scaffold: true),
    );
    for (var i = 0; i < 10; i++) {
      await frame(100);
    }
    expect(call.state.phase, CallPhase.listening);

    var screens = 0;
    var elements = 0;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      elements++;
      if (element.widget is CallScreen) screens++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    for (var i = 0; i < 15; i++) {
      call.speech.events.add(SttSoundLevel(i.isEven ? 0.2 : 0.8));
      await frame(66);
    }
    debugOnRebuildDirtyWidget = null;
    expect(screens, 0);
    expect(elements / 15, lessThan(20));
  });

  testWidgets('CALL-49 line 4 Chat changes rebuild Call Options only for '
      'its model', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechServiceProvider.overrideWithValue(IdleCallSpeech()),
        chatControllerProvider.overrideWith(_Chat.new),
      ],
    );
    addTearDown(container.dispose);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      l10nProviderHost(container, const CallScreen(), scaffold: true),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.runAsync(() => pumpEventQueue(times: 30));
    await tester.tap(find.text(_l10nOf(tester).chatOptions));
    await tester.runAsync(() => pumpEventQueue(times: 30));
    await tester.pumpAndSettle();
    var sheets = 0;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      if (element.widget.runtimeType.toString() == '_CallOptionsSheet') {
        sheets++;
      }
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    final chat = container.read(chatControllerProvider.notifier) as _Chat;
    for (var i = 0; i < 30; i++) {
      chat.flip();
      await tester.pump();
    }
    expect(sheets, 0);
    chat.pick('test/other');
    await tester.pump();
    expect(sheets, greaterThan(0));
    debugOnRebuildDirtyWidget = null;
  });
}

AppLocalizations _l10nOf(WidgetTester tester) =>
    AppLocalizations.of(tester.element(find.byType(CallScreen)));
