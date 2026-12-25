import 'dart:async';

import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:flutter_test/flutter_test.dart';

import 'r2_d_call_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late CallHarness h;
  setUp(() => h = CallHarness());
  tearDown(() => h.dispose());

  test('delete preserves a history load started during close', () async {
    await h.save('old');
    await h.save('other');
    await h.ctl.loadSession('old');
    await h.ctl.start();
    await pumpEventQueue();
    final gate = Completer<void>();
    final voice = StreamController<TtsEvent>(onCancel: () => gate.future);
    h.speech.heldSpeech = voice.stream;
    h.ctl.pickTopic(
      const CallTopic(label: 'Food', opener: 'What do you cook?'),
    );
    await pumpEventQueue();
    var deleted = false;
    final deletion = h.ctl.deleteSession('old').then((_) => deleted = true);
    await pumpEventQueue();
    expect(deleted, isFalse);
    await h.ctl.loadSession('other');
    gate.complete();
    await deletion;
    expect(h.state.turns.map((t) => t.text), contains('other words'));
    expect(await h.container.read(callRepoProvider).sessionById('old'), isNull);
  });

  test(
    'Stop keeps session-owned title and History preserves its completion',
    () async {
      h.llm.titleGate = Completer<void>();
      await h.ctl.start();
      await pumpEventQueue();
      final oldId = h.ctl.currentSessionId!;
      for (var i = 0; i < 3; i++) {
        h.speech.events.add(SttFinal('old turn $i'));
        await pumpEventQueue();
      }
      await h.llm.titleEntered.future;
      final titleCall = h.llm.calls.singleWhere(
        (call) => call.request.maxOutputTokens == 128,
      );
      await h.ctl.stop();
      expect(titleCall.cancel?.isCancelled, isFalse);
      expect(h.state.phase, CallPhase.idle);
      expect(h.state.requestPending, isFalse);
      await h.save('other');
      await h.ctl.loadSession('other');
      h.llm.titleGate!.complete();
      h.llm.titleGate = null;
      final repo = h.container.read(callRepoProvider);
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      String? title;
      while (title != 'Weekend cooking' && DateTime.now().isBefore(deadline)) {
        title = (await repo.sessionById(oldId))?.title;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(title, 'Weekend cooking');
      expect(h.state.turns.single.text, 'other words');
    },
  );

  test('later turns do not retry earlier failed grammar', () async {
    h.llm.failGrammar = true;
    await h.ctl.start();
    await pumpEventQueue();
    for (var i = 0; i < 5; i++) {
      h.speech.events.add(SttFinal('utterance $i'));
      await pumpEventQueue();
      await h.container.read(callRepoProvider).listSessions();
    }
    expect(h.llm.grammarRequests, 5);
  });

  test('failed grammar budget survives a fresh controller reload', () async {
    h.llm.failGrammar = true;
    h.llm.grammarError = const LlmError(
      LlmErrorKind.authInvalid,
      'Key rejected',
    );
    await h.save('history');
    await h.ctl.loadSession('history');
    await pumpEventQueue();
    for (var attempt = 0; attempt < 4; attempt++) {
      await h.ctl.reviewCorrections(turnId: 'history-user');
      await pumpEventQueue();
    }
    expect(h.llm.grammarRequests, 3);
    await h.ctl.stop();
    h.container.invalidate(callProvider);

    await h.ctl.loadSession('history');
    await pumpEventQueue();
    await h.ctl.reviewCorrections(turnId: 'history-user');

    expect(h.state.turns.single.grammarFailed, isTrue);
    expect(h.state.turns.single.grammarAttempts, 3);
    expect(h.state.turns.single.reviewed, isFalse);
    expect(
      presentStoredError(
        h.container.read(appLocalizationsProvider),
        h.state.turns.single.grammarError!,
        context: ErrorContext.tool,
      ),
      h.container.read(appLocalizationsProvider).errorAuth,
    );
    expect(h.llm.grammarRequests, 3);
  });

  test(
    'three explicit review attempts cap one failed turn and expose failure',
    () async {
      h.llm.failGrammar = true;
      await h.save('history');
      await h.ctl.loadSession('history');
      await pumpEventQueue();
      for (var i = 0; i < 5; i++) {
        await h.ctl.reviewCorrections(turnId: 'history-user');
      }
      expect(h.llm.grammarRequests, 3);
      expect(h.state.turns.single.grammarFailed, isTrue);
      expect(h.state.turns.single.reviewed, isFalse);
    },
  );

  test(
    'reply failure remains after capture rearms and removes empty turn',
    () async {
      h.llm.failReply = true;
      await h.ctl.start();
      await pumpEventQueue();
      h.speech.events.add(const SttFinal('hello'));
      await pumpEventQueue();
      expect(h.state.phase, CallPhase.listening);
      expect(h.state.error, isNotNull);
      expect(
        h.state.turns.where((t) => t.role == Role.assistant && !t.opener),
        isEmpty,
      );
    },
  );
}
