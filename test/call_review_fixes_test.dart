import 'dart:async';

import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Locale;

import 'r2_d_call_support.dart';

class _DelayedLevelSettings extends SettingsRepo {
  _DelayedLevelSettings(super.db);
  final level = Completer<String?>();
  @override
  Future<String?> getString(String key) =>
      key == 'call.level' ? level.future : super.getString(key);
}

class _DeleteFailsRepo extends CallRepo {
  _DeleteFailsRepo(super.db);
  @override
  Future<void> deleteSession(String id) async =>
      throw StateError('delete failed');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final locale in ['en', 'zh']) {
    test(
      'Call reply and grammar failures use localized advice in $locale',
      () async {
        final l10n = lookupAppLocalizations(Locale(locale));
        final h = CallHarness(l10n: l10n);
        addTearDown(h.dispose);
        h.llm.failReply = true;
        await h.ctl.start();
        await pumpEventQueue();
        h.speech.events.add(const SttFinal('Hello there'));
        await pumpEventQueue();
        expect(h.state.error, l10n.callErrorReplyFailed(l10n.errorGeneral));
        expect(
          h.container
              .read(notificationServiceProvider)
              .any((notice) => notice.message.contains('reply unavailable')),
          isFalse,
        );
        await h.ctl.endCall();
        h.llm.grammarError = const LlmError(
          LlmErrorKind.authInvalid,
          '{"error":"private JSON"}',
        );
        await h.save('grammar-error');
        await h.ctl.loadSession('grammar-error');
        await pumpEventQueue();
        expect(
          presentStoredError(
            l10n,
            h.state.turns.single.grammarError!,
            context: ErrorContext.tool,
          ),
          l10n.errorAuth,
        );
        await h.ctl.loadSession('grammar-error');
        expect(
          presentStoredError(
            l10n,
            h.state.turns.single.grammarError!,
            context: ErrorContext.tool,
          ),
          l10n.errorAuth,
        );
      },
    );
    test('Call thrown reply failure is localized in $locale', () async {
      final l10n = lookupAppLocalizations(Locale(locale));
      final h = CallHarness(l10n: l10n);
      addTearDown(h.dispose);
      h.llm.replyException = StateError('private DioException detail');
      await h.ctl.start();
      await pumpEventQueue();
      h.speech.events.add(const SttFinal('Hello there'));
      await pumpEventQueue();
      expect(h.state.error, l10n.callErrorReplyFailed(l10n.errorGeneral));
      expect(
        h.container
            .read(notificationServiceProvider)
            .any((notice) => notice.message.contains('DioException')),
        isFalse,
      );
    });
  }

  test(
    'failed deferred deletion makes the original call available to reopen',
    () async {
      final h = CallHarness(callRepoFactory: _DeleteFailsRepo.new);
      addTearDown(h.dispose);
      await h.save('failed');
      await h.ctl.loadSession('failed');
      await h.ctl.detachSessionForDeletion('failed');
      await expectLater(h.ctl.deleteSession('failed'), throwsStateError);
      expect(h.ctl.pendingDeletionIds, isNot(contains('failed')));
      await h.ctl.loadSession('failed');
      expect(h.ctl.currentSessionId, 'failed');
      expect(h.state.turns.single.text, 'failed words');
    },
  );

  test('a muted call stays muted through pause and resume', () async {
    final h = CallHarness();
    addTearDown(h.dispose);
    await h.ctl.start();
    await pumpEventQueue();
    h.ctl.mute();
    await pumpEventQueue();
    final listens = h.speech.listens;
    h.ctl.pause();
    h.ctl.resume();
    await pumpEventQueue();
    expect(h.state.muted, isTrue);
    expect(h.state.phase, CallPhase.listening);
    expect(h.speech.listens, listens);
  });

  test(
    'End automatically completes interrupted grammar feedback across reload',
    () async {
      final h = CallHarness();
      addTearDown(h.dispose);
      h.llm.grammarGate = Completer<void>();
      await h.save('held');
      await h.ctl.loadSession('held');
      await pumpEventQueue();
      expect(h.llm.grammarRequests, 1);
      final ending = h.ctl.endCall();
      await pumpEventQueue();
      expect(h.llm.grammarRequests, 2);
      h.llm.grammarGate!.complete();
      await ending;
      await h.ctl.loadSession('held');
      expect(h.state.turns.single.grammarFailed, isFalse);
      expect(h.state.turns.single.reviewed, isTrue);
      expect(h.state.turns.single.grammarAttempts, 1);
    },
  );

  test('failed grammar checks keep their three-result retry budget', () async {
    final h = CallHarness();
    addTearDown(h.dispose);
    h.llm.failGrammar = true;
    await h.save('fail');
    await h.ctl.loadSession('fail');
    await pumpEventQueue();
    final id = h.state.turns.single.id;
    await h.ctl.reviewCorrections();
    expect(h.llm.grammarRequests, 1);
    await h.ctl.reviewCorrections(turnId: id);
    await h.ctl.reviewCorrections(turnId: id);
    await h.ctl.loadSession('fail');
    await h.ctl.reviewCorrections(turnId: id);
    expect(h.llm.grammarRequests, 3);
    expect(h.state.turns.single.grammarFailed, isTrue);
    expect(h.state.turns.single.grammarAttempts, 3);
  });

  test('targeted Retry does not invalidate another turn in flight', () async {
    final h = CallHarness();
    addTearDown(h.dispose);
    h.llm.failGrammar = true;
    await h.save('first');
    await h.ctl.loadSession('first');
    await pumpEventQueue();
    final first = h.state.turns.single;
    await h.container
        .read(callRepoProvider)
        .saveSession(
          sessionId: 'first',
          language: 'en',
          turns: [
            first,
            const CallTurn(id: 'second', role: Role.user, text: 'I goes home'),
          ],
        );
    h.llm.failGrammar = false;
    h.llm.grammarGate = Completer<void>();
    await h.ctl.loadSession('first');
    await pumpEventQueue();
    final retry = h.ctl.reviewCorrections(turnId: first.id);
    await pumpEventQueue();
    h.llm.grammarGate!.complete();
    await retry;
    await pumpEventQueue();
    expect(h.state.turns.every((turn) => turn.reviewed), isTrue);
  });

  test(
    'a permanent STT failure remains visible at idle until History loads',
    () async {
      final h = CallHarness();
      addTearDown(h.dispose);
      await h.ctl.start();
      await pumpEventQueue();
      h.speech.events.add(const SttError('capture failed', permanent: true));
      await pumpEventQueue();
      expect(h.state.phase, CallPhase.idle);
      expect(h.state.error, isNotNull);
      await h.save('saved');
      await h.ctl.loadSession('saved');
      expect(h.state.error, isNull);
    },
  );

  test('missing reply model remains explained after automatic stop', () async {
    final h = CallHarness();
    addTearDown(h.dispose);
    await h.container.read(callReplyModelRefProvider.notifier).set(null);
    await h.ctl.start();
    await pumpEventQueue();
    h.speech.events.add(const SttFinal('Hello there'));
    await pumpEventQueue();
    expect(h.state.phase, CallPhase.idle);
    expect(h.state.error, isNotNull);
  });

  for (final level in [CallLevel.beginner, CallLevel.advanced]) {
    test('first start waits for saved ${level.name} level', () async {
      late _DelayedLevelSettings settings;
      final h = CallHarness(
        settingsFactory: (db) => settings = _DelayedLevelSettings(db),
      );
      addTearDown(h.dispose);
      final starting = h.ctl.start();
      await pumpEventQueue();
      expect(h.speech.spoken, 0);
      expect(h.speech.listens, 0);
      settings.level.complete(level.name);
      await starting;
      await pumpEventQueue();
      expect(h.container.read(callLevelProvider), level);
      expect(h.speech.listens, 1);
    });
  }

  test(
    'level chosen during preference load wins over stale saved level',
    () async {
      late _DelayedLevelSettings settings;
      final h = CallHarness(
        settingsFactory: (db) => settings = _DelayedLevelSettings(db),
      );
      addTearDown(h.dispose);
      final notifier = h.container.read(callLevelProvider.notifier);
      await notifier.set(CallLevel.advanced);
      settings.level.complete('beginner');
      await notifier.ready;
      expect(h.container.read(callLevelProvider), CallLevel.advanced);
    },
  );

  test(
    'deleting the open call detaches before awaiting and new work survives',
    () async {
      final h = CallHarness();
      addTearDown(h.dispose);
      await h.save('doomed');
      await h.ctl.loadSession('doomed');
      final detaching = h.ctl.detachSessionForDeletion('doomed');
      expect(h.ctl.currentSessionId, isNull);
      expect(h.state.turns, isEmpty);
      await detaching;
      await h.ctl.start();
      await pumpEventQueue();
      h.speech.events.add(const SttFinal('This belongs to the new call'));
      await pumpEventQueue();
      final newId = h.ctl.currentSessionId;
      await h.ctl.deleteSession('doomed');
      expect(h.ctl.currentSessionId, newId);
      expect(h.state.active, isTrue);
      expect(
        h.state.turns.any(
          (turn) => turn.text == 'This belongs to the new call',
        ),
        isTrue,
      );
      expect(
        await h.container.read(callRepoProvider).sessionById('doomed'),
        isNull,
      );
    },
  );

  test('Undo can reopen a detached call with its original turns', () async {
    final h = CallHarness();
    addTearDown(h.dispose);
    await h.save('undo');
    await h.ctl.loadSession('undo');
    await h.ctl.detachSessionForDeletion('undo');
    h.ctl.cancelSessionDeletion('undo');
    await h.ctl.loadSession('undo');
    expect(h.ctl.currentSessionId, 'undo');
    expect(h.state.turns.single.text, 'undo words');
  });
}
