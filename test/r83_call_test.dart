import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/app/localization_delegates.dart';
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
import 'package:buddy/features/call/turn_audio_seam.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';
import 'support/real_fonts.dart';

Future<void> _settle([int rounds = 12]) async {
  for (var i = 0; i < rounds; i++) {
    await pumpEventQueue();
  }
}

/// [path]'s text with its line breaks folded, so a phrase is found however
/// the file wraps it.
String _prose(String path) =>
    File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');

class _Pron extends CallPronModelRefNotifier {
  @override
  String? build() => 'test/pron';
}

/// A recognizer that, with [redecodes], accepts the one-pass re-decode of a
/// finished turn and has not answered it yet, as an on-device one still
/// decoding does.
class _RedecodeSpeech extends TestSpeech {
  _RedecodeSpeech(super.db);
  bool redecodes = false;
  @override
  bool rescore(Uint8List pcm16, int requestId) => redecodes;
}

/// Each pronunciation request (the recording's upload) with its cancel
/// token; held at [gate], then answered with a critique, or refused while
/// [fail] is set.
class _PronLlm extends TestLlm {
  Completer<void>? gate;
  bool fail = false;
  final uploads = <LlmCancelToken?>[];
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    if (request.modelRef == 'test/pron') {
      uploads.add(cancel);
      await gate?.future;
      if (fail) {
        yield const StreamError(LlmError(LlmErrorKind.authInvalid, 'revoked'));
        return;
      }
      yield const TextDelta('{"score":90,"words":[]}');
      yield const StreamDone(FinishReason.stop);
      return;
    }
    yield* super.chat(request, cancel: cancel);
  }
}

/// Turn recordings, saved after [saveGate] opens.
class _Clips extends TurnAudioSeam {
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

/// The real Call controller with a pronunciation model.
class _Call {
  _Call() {
    speech = _RedecodeSpeech(db);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        settingsRepoProvider.overrideWithValue(SettingsRepo(db)),
        callRepoProvider.overrideWithValue(
          CallRepo(db, deleteAudio: (_) async {}, sweepAudio: (_) async {}),
        ),
        audioSourceProvider.overrideWithValue(TestAudio()),
        speechServiceProvider.overrideWithValue(speech),
        llmServiceProvider.overrideWithValue(llm),
        callReplyModelRefProvider.overrideWith(ReplyRef.new),
        callGrammarModelRefProvider.overrideWith(GrammarRef.new),
        callPronModelRefProvider.overrideWith(_Pron.new),
        turnAudioSeamProvider.overrideWithValue(clips),
      ],
    );
  }
  final db = AppDatabase(NativeDatabase.memory());
  final llm = _PronLlm();
  final clips = _Clips();
  late final _RedecodeSpeech speech;
  late final ProviderContainer container;
  CallController get ctl => container.read(callProvider.notifier);
  CallState get state => container.read(callProvider);

  /// Starts a call and says one sentence; returns the call's id.
  Future<String> speak() async {
    await ctl.start();
    await _settle();
    speech.events.add(
      const SttFinal(
        'I visited the village last weekend.',
        pcm16k: [1, 2, 3, 4],
      ),
    );
    await _settle();
    return ctl.currentSessionId!;
  }

  /// The learner's turn as the call's saved row has it.
  Future<CallTurn> saved(String sessionId) async =>
      (await container.read(callRepoProvider).loadTurns(sessionId)).singleWhere(
        (t) => t.role == Role.user,
      );

  Future<void> dispose() async {
    final gate = llm.gate;
    if (gate != null && !gate.isCompleted) gate.complete();
    final save = clips.saveGate;
    if (save != null && !save.isCompleted) save.complete();
    await ctl.stop();
    await _settle();
    container.dispose();
    await speech.events.close();
    await db.close();
  }
}

/// The recording check of a failed chip: counted, held at [gate].
class _Recording extends TurnAudioSeam {
  Completer<void>? gate;
  int reads = 0;
  @override
  Future<Uint8List?> read(String audioRef) async {
    reads++;
    await gate?.future;
    return Uint8List(64);
  }
}

/// A Call controller for widgets alone: Retry is recorded.
class _Retries extends CallController {
  final retried = <String>[];
  @override
  CallState build() => const CallState();
  @override
  Future<void> retryPronunciation(String turnId) async => retried.add(turnId);
}

/// The turn of the card's renders: a failed pronunciation check that may be
/// retried, and a Grammar score.
CallTurn _failed({bool pending = false}) => CallTurn(
  id: 'u',
  role: Role.user,
  text: 'I visited the village last weekend.',
  audioPath: 'saved.wav',
  pronError: 'call.pron:failed',
  pronAttempts: 1,
  pronModelRef: 'test/pron',
  pronPending: pending,
  reviewed: true,
  grammarAttempts: 1,
  grammarScore: 85,
);

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  group('CALL-49.1 A deleting a call stops its pronunciation check', () {
    test('a check still waiting for the recording sends nothing after '
        'Delete', () async {
      final call = _Call();
      addTearDown(call.dispose);
      call.clips.saveGate = Completer<void>();
      final id = await call.speak();
      await call.ctl.detachSessionForDeletion(id);
      call.clips.saveGate!.complete();
      await _settle();
      expect(call.container.read(callPendingDeletionIdsProvider), {id});
      expect(call.llm.uploads, isEmpty);
    });

    test('a check still waiting for the on-device re-decode sends nothing '
        'after Delete', () async {
      final call = _Call();
      addTearDown(call.dispose);
      call.speech.redecodes = true;
      final id = await call.speak();
      expect(call.llm.uploads, isEmpty);
      await call.ctl.detachSessionForDeletion(id);
      // The wait for the re-decode is bounded at 3 s.
      await Future<void>.delayed(const Duration(milliseconds: 3300));
      await _settle();
      expect(call.container.read(callPendingDeletionIdsProvider), {id});
      expect(call.llm.uploads, isEmpty);
    });

    test('a running check is stopped at once and writes nothing; Undo '
        'brings the turn back with no feedback and no Retry', () async {
      final call = _Call();
      addTearDown(call.dispose);
      call.llm.gate = Completer<void>();
      final id = await call.speak();
      expect(call.llm.uploads, hasLength(1));
      final detach = call.ctl.detachSessionForDeletion(id);
      expect(call.llm.uploads.single!.isCancelled, isTrue);
      await detach;
      call.llm.gate!.complete();
      await _settle();
      final saved = await call.saved(id);
      expect(saved.pronCritique, isNull);
      expect(saved.pronError, isNull);
      expect(saved.pronAttempts, 0);
      // Undo: the call opens again as it was.
      call.ctl.cancelSessionDeletion(id);
      await call.ctl.loadSession(id);
      await _settle();
      final turn = call.state.turns.singleWhere((t) => t.role == Role.user);
      expect(turn.text, 'I visited the village last weekend.');
      expect(turn.audioPath, isNotNull);
      expect(turn.pronCritique, isNull);
      expect(turn.pronError, isNull, reason: 'no failed chip, so no Retry');
      expect(turn.pronPending, isFalse);
      expect(call.llm.uploads, hasLength(1));
    });

    test('Undo while the check still waits for the recording: it does not '
        'start after', () async {
      final call = _Call();
      addTearDown(call.dispose);
      call.clips.saveGate = Completer<void>();
      final id = await call.speak();
      await call.ctl.detachSessionForDeletion(id);
      call.ctl.cancelSessionDeletion(id);
      await call.ctl.loadSession(id);
      call.clips.saveGate!.complete();
      await _settle();
      expect(call.llm.uploads, isEmpty);
      final turn = call.state.turns.singleWhere((t) => t.role == Role.user);
      expect(turn.audioPath, isNotNull, reason: 'Replay keeps its recording');
      expect(turn.pronCritique, isNull);
      expect(turn.pronError, isNull);
    });

    test('a call deleted without Undo stops its running check too', () async {
      final call = _Call();
      addTearDown(call.dispose);
      call.llm.gate = Completer<void>();
      final id = await call.speak();
      expect(call.llm.uploads, hasLength(1));
      final delete = call.ctl.deleteSession(id);
      expect(call.llm.uploads.single!.isCancelled, isTrue);
      await delete;
    });

    test('a call no longer open, deleted from History, stops its check '
        'too', () async {
      final call = _Call();
      addTearDown(call.dispose);
      call.llm.gate = Completer<void>();
      final id = await call.speak();
      expect(call.llm.uploads, hasLength(1));
      // End, then a new call: the check outlives the call it belongs to.
      await call.ctl.stop();
      await call.ctl.newSession(restart: false);
      expect(call.ctl.currentSessionId, isNot(id));
      await call.ctl.detachSessionForDeletion(id);
      expect(call.llm.uploads.single!.isCancelled, isTrue);
      call.llm.gate!.complete();
      await _settle();
      expect((await call.saved(id)).pronCritique, isNull);
    });

    // Control: a call nobody deletes keeps its check, and its result.
    test('a call that is not deleted still gets its feedback', () async {
      final call = _Call();
      addTearDown(call.dispose);
      call.llm.gate = Completer<void>();
      final id = await call.speak();
      await call.ctl.detachSessionForDeletion('another');
      expect(call.llm.uploads.single!.isCancelled, isFalse);
      call.llm.gate!.complete();
      await _settle();
      expect((await call.saved(id)).pronCritique, isNotNull);
    });

    test('a Retry stopped by Delete: after Undo its turn keeps the earlier '
        'failure and Retry', () async {
      final call = _Call();
      addTearDown(call.dispose);
      call.llm.fail = true;
      final id = await call.speak();
      var turn = call.state.turns.singleWhere((t) => t.role == Role.user);
      expect(turn.pronError, isNotNull);
      expect(turn.pronAttempts, 1);
      // Its Retry runs; the call is deleted meanwhile.
      call.llm
        ..fail = false
        ..gate = Completer<void>();
      unawaited(call.ctl.retryPronunciation(turn.id));
      await _settle();
      expect(call.llm.uploads, hasLength(2));
      await call.ctl.detachSessionForDeletion(id);
      expect(call.llm.uploads.last!.isCancelled, isTrue);
      call.llm.gate!.complete();
      await _settle();
      expect((await call.saved(id)).pronCritique, isNull);
      // Undo: the earlier failure is back, with Retry.
      call.ctl.cancelSessionDeletion(id);
      await call.ctl.loadSession(id);
      await _settle();
      turn = call.state.turns.singleWhere((t) => t.role == Role.user);
      expect(turn.pronError, isNotNull);
      expect(turn.pronAttempts, 1);
      expect(turn.pronPending, isFalse);
      call.llm.gate = null;
      await call.ctl.retryPronunciation(turn.id);
      await _settle();
      expect(call.llm.uploads, hasLength(3));
      expect(
        call.state.turns.singleWhere((t) => t.role == Role.user).pronCritique,
        isNotNull,
      );
    });

    test('DESIGN.md says what Undo brings back', () {
      final design = _prose('DESIGN.md');
      expect(
        design,
        isNot(contains('Undo brings those turns back with no pronunciation')),
      );
      expect(
        design,
        contains(
          'After Undo, a turn whose first check was stopped has no '
          'pronunciation feedback and no Retry; a turn whose Retry was '
          'stopped keeps its earlier failure and Retry (owner, 2026-11-18, '
          'CALL-49.1 A).',
        ),
      );
    });
  });

  group('REG-303.12 A the failed Pronunciation chip keeps the Retry arrow\'s '
      'space', () {
    Future<ProviderContainer> host(
      WidgetTester tester,
      _Recording audio,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          callProvider.overrideWith(_Retries.new),
          callPronModelRefProvider.overrideWith(_Pron.new),
          turnAudioSeamProvider.overrideWithValue(audio),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      return c;
    }

    /// The card's view: the turn under a dark Call page (with no turn, the
    /// page alone).
    Future<void> show(
      WidgetTester tester,
      ProviderContainer c,
      CallTurn? turn,
      Locale locale,
    ) async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            locale: locale,
            theme: AppTheme.dark(),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              backgroundColor: AppColors.canvas(Brightness.dark),
              body: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: turn == null
                      ? const SizedBox()
                      : CallBubble(turn: turn),
                ),
              ),
            ),
          ),
        ),
      );
    }

    /// Every chip's width and left edge: one width, one left edge.
    List<double> chips(WidgetTester tester, AppLocalizations l10n) {
      Rect chip(String label) => tester.getRect(
        find
            .ancestor(of: find.text(label), matching: find.byType(Material))
            .first,
      );
      final pron = chip(l10n.callPronCheckFailed);
      final grammar = chip(l10n.callGrammar);
      final play = tester.getRect(find.byKey(const ValueKey('play')));
      return [
        for (final r in [pron, grammar, play]) ...[r.left, r.width],
      ];
    }

    for (final (locale, width, chipWidth) in [
      (const Locale('en'), 390.0, 229.5),
      (const Locale('en'), 360.0, 229.5),
      (const Locale('zh'), 390.0, 155.4),
      (const Locale('zh'), 360.0, 155.4),
    ]) {
      testWidgets('nothing moves while the recording is checked or a Retry '
          'runs, ${locale.languageCode} $width', (tester) async {
        tester.view.physicalSize = Size(width * 3, 844 * 3);
        tester.view.devicePixelRatio = 3;
        addTearDown(tester.view.reset);
        final l10n = lookupAppLocalizations(locale);
        final retryHint = find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.hint == l10n.actionRetry,
        );
        final audio = _Recording()..gate = Completer<void>();
        final c = await host(tester, audio);
        final retries = c.read(callProvider.notifier) as _Retries;

        // The chip appears: Buddy checks the recording.
        await show(tester, c, _failed(), locale);
        await tester.pump();
        final checking = chips(tester, l10n);
        expect(find.byIcon(AppIcons.retry), findsNothing);
        expect(retryHint, findsNothing);
        await tester.tap(find.text(l10n.callPronCheckFailed));
        expect(retries.retried, isEmpty);

        // Checked: ↻ in its place, Retry offered.
        audio.gate!.complete();
        await tester.runAsync(pumpEventQueue);
        await tester.pump();
        final offered = chips(tester, l10n);
        expect(find.byIcon(AppIcons.retry), findsOneWidget);
        expect(retryHint, findsOneWidget);
        expect(offered[1], closeTo(chipWidth, 0.05));

        // A Retry runs: no ↻, no hint, no tap; the place stays.
        await show(tester, c, _failed(pending: true), locale);
        await tester.pump();
        final running = chips(tester, l10n);
        expect(find.byIcon(AppIcons.retry), findsNothing);
        expect(retryHint, findsNothing);
        await tester.tap(find.text(l10n.callPronCheckFailed));
        expect(retries.retried, isEmpty);

        expect(checking, offered);
        expect(running, offered);

        // The check ends: ↻ is back, and Retry works.
        await show(tester, c, _failed(), locale);
        await tester.pump();
        expect(chips(tester, l10n), offered);
        await tester.tap(find.text(l10n.callPronCheckFailed));
        expect(retries.retried, ['u']);
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('each recording is checked once, not each time its chip '
        'appears', (tester) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      const locale = Locale('en');
      final l10n = lookupAppLocalizations(locale);
      final audio = _Recording();
      final c = await host(tester, audio);
      await show(tester, c, _failed(), locale);
      await tester.runAsync(pumpEventQueue);
      await tester.pump();
      expect(audio.reads, 1);
      final shown = chips(tester, l10n);
      // The turn scrolls away in History, or the call closes; it is back
      // later.
      await show(tester, c, null, locale);
      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(pumpEventQueue);
      await tester.pump(const Duration(seconds: 1));
      await show(tester, c, _failed(), locale);
      // Its first frame already has ↻: the check is remembered.
      expect(find.byIcon(AppIcons.retry), findsOneWidget);
      expect(chips(tester, l10n), shown);
      await tester.runAsync(pumpEventQueue);
      await tester.pump();
      expect(audio.reads, 1);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
