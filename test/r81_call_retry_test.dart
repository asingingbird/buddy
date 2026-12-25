import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/call/turn_audio_seam.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';
import 'support/l10n_host.dart';

class _Pron extends CallPronModelRefNotifier {
  @override
  String? build() => 'test/pron';
}

class _Audio extends TurnAudioSeam {
  Uint8List? bytes = Uint8List(64);
  Object? error;
  Completer<void>? gate;
  int reads = 0;
  @override
  Future<Uint8List?> read(String audioRef) async {
    reads++;
    await gate?.future;
    if (error != null) throw error!;
    return bytes;
  }
}

class _Llm extends TestLlm {
  Completer<void>? gate;
  bool success = false;
  int requests = 0;
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    if (request.modelRef == 'test/pron') {
      requests++;
      await gate?.future;
      if (success) {
        yield const TextDelta('{"score":90,"words":[]}');
        yield const StreamDone(FinishReason.stop);
      } else {
        yield const StreamError(LlmError(LlmErrorKind.authInvalid, 'revoked'));
      }
      return;
    }
    yield* super.chat(request, cancel: cancel);
  }
}

CallTurn _turn({String? path = 'saved.wav', int attempts = 1}) => CallTurn(
  id: 'u',
  role: Role.user,
  text: 'I visit the village.',
  audioPath: path,
  pronError: 'call.pron:failed',
  pronAttempts: attempts,
  pronModelRef: 'test/pron',
);
CallRepo _repo(AppDatabase db) =>
    CallRepo(db, deleteAudio: (_) async {}, sweepAudio: (_) async {});

class _Harness {
  _Harness(_Audio audio, _Llm llm) {
    speech = TestSpeech(db);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        callRepoProvider.overrideWithValue(_repo(db)),
        speechServiceProvider.overrideWithValue(speech),
        llmServiceProvider.overrideWithValue(llm),
        callReplyModelRefProvider.overrideWith(ReplyRef.new),
        callGrammarModelRefProvider.overrideWith(GrammarRef.new),
        callPronModelRefProvider.overrideWith(_Pron.new),
        turnAudioSeamProvider.overrideWithValue(audio),
      ],
    );
  }
  final db = AppDatabase(NativeDatabase.memory());
  late final TestSpeech speech;
  late final ProviderContainer container;
  CallController get ctl => container.read(callProvider.notifier);
  CallState get state => container.read(callProvider);
  Future<void> dispose() async {
    await ctl.stop();
    await pumpEventQueue();
    container.dispose();
    await speech.events.close();
    await db.close();
  }
}

void main() {
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets(
      'Retry availability, cached recording and Off to On ${locale.languageCode}',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final audio = _Audio();
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            callPronModelRefProvider.overrideWith(_Pron.new),
            turnAudioSeamProvider.overrideWithValue(audio),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        Future<void> show(CallTurn turn) async {
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: c,
              child: l10nHost(
                CallBubble(turn: turn),
                locale: locale,
                scaffold: true,
              ),
            ),
          );
          await tester.pump();
        }

        final l10n = lookupAppLocalizations(locale);
        final retryHint = find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.hint == l10n.actionRetry,
        );
        await show(_turn(path: null));
        expect(find.text(l10n.callPronCheckFailed), findsOneWidget);
        expect(find.byIcon(AppIcons.retry), findsNothing);
        expect(retryHint, findsNothing);
        await show(_turn());
        expect(audio.reads, 1);
        expect(find.byIcon(AppIcons.retry), findsOneWidget);
        expect(retryHint, findsOneWidget);
        final pending =
            (_turn() as dynamic).copyWith(pronPending: true) as CallTurn;
        await show(pending);
        expect(find.byIcon(AppIcons.retry), findsNothing);
        expect(retryHint, findsNothing);
        expect(find.text(l10n.callPronCheckFailed), findsOneWidget);
        final unavailable =
            (_turn() as dynamic).copyWith(pronAudioUnavailable: true)
                as CallTurn;
        await show(unavailable);
        expect(find.byIcon(AppIcons.retry), findsNothing);
        expect(retryHint, findsNothing);
        await show(_turn());
        expect(audio.reads, 1);
        await tester.runAsync(
          () => c.read(callPronModelRefProvider.notifier).set(null),
        );
        await tester.pump();
        expect(find.byIcon(AppIcons.retry), findsNothing);
        expect(retryHint, findsNothing);
        await tester.runAsync(
          () => c.read(callPronModelRefProvider.notifier).set('test/pron'),
        );
        await tester.pump();
        expect(find.byIcon(AppIcons.retry), findsOneWidget);
        expect(retryHint, findsOneWidget);
        await show(_turn(attempts: 3));
        expect(find.byIcon(AppIcons.retry), findsNothing);
        audio.bytes = null;
        await show(_turn(path: 'missing.wav'));
        expect(find.byIcon(AppIcons.retry), findsNothing);
        expect(find.text(l10n.callPronCheckFailed), findsOneWidget);
        expect(retryHint, findsNothing);
        audio.bytes = Uint8List(64);
        final replaced = unavailable.copyWith(audioPath: 'restored.wav');
        expect((replaced as dynamic).pronAudioUnavailable, isFalse);
        await show(replaced);
        expect(find.byIcon(AppIcons.retry), findsOneWidget);
        audio.error = StateError('not readable');
        await show(_turn(path: 'unreadable.wav'));
        expect(find.byIcon(AppIcons.retry), findsNothing);
        expect(retryHint, findsNothing);
      },
    );
  }
  for (final outcome in [
    'failure',
    'success',
    'read error',
    'missing',
    'teardown',
  ]) {
    test('Retry pending ownership and completion: $outcome', () async {
      final audio = _Audio();
      final llm = _Llm();
      final h = _Harness(audio, llm);
      addTearDown(h.dispose);
      await h.container
          .read(callRepoProvider)
          .saveSession(sessionId: 'saved', language: 'en', turns: [_turn()]);
      await h.ctl.loadSession('saved');
      audio.gate = Completer<void>();
      if (outcome == 'read error') audio.error = StateError('unreadable');
      if (outcome == 'missing') audio.bytes = null;
      llm.success = outcome == 'success';
      llm.gate = Completer<void>();
      final retry = h.ctl.retryPronunciation('u');
      expect((h.state.turns.single as dynamic).pronPending, isTrue);
      await h.ctl.retryPronunciation('u');
      expect(audio.reads, 1);
      audio.gate!.complete();
      await pumpEventQueue();
      if (outcome == 'teardown') {
        await h.ctl.stop();
        // The check still runs and still lands, so Retry stays away until
        // it ends (REG-291 line 2, nineteenth review).
        expect((h.state.turns.single as dynamic).pronPending, isTrue);
      }
      llm.gate!.complete();
      await retry;
      expect((h.state.turns.single as dynamic).pronPending, isFalse);
      if (outcome == 'missing') {
        expect((h.state.turns.single as dynamic).pronAudioUnavailable, isTrue);
        expect(h.state.turns.single.pronAttempts, 1);
      }
      if (outcome == 'failure' || outcome == 'read error') {
        expect(h.state.turns.single.pronAttempts, 2);
      }
      final restored =
          (await h.container.read(callRepoProvider).loadTurns('saved')).single;
      expect((restored as dynamic).pronPending, isFalse);
    });
  }
}
