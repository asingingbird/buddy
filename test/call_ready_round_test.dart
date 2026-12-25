import 'dart:async';

import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'r2_d_call_support.dart';

Future<void> until(bool Function() outcome) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!outcome() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(outcome(), isTrue);
}

void main() {
  test(
    'History switch rejects a circle start while its row is loading',
    () async {
      late _HeldRead repo;
      final h = CallHarness(callRepoFactory: (db) => repo = _HeldRead(db));
      addTearDown(h.dispose);
      await h.save('other');
      await h.ctl.start();
      await pumpEventQueue();
      h.speech.events.add(const SttFinal('Old question'));
      await until(() => h.state.turns.any((t) => t.role == Role.user));
      repo.gate = Completer<void>();
      final loading = h.ctl.loadSession('other');
      await repo.entered.future;
      final listens = h.speech.listens;
      final spoken = h.speech.spoken;
      await h.ctl.start();
      await pumpEventQueue();
      expect(h.speech.listens, listens);
      expect(h.speech.spoken, spoken);
      repo.gate!.complete();
      await loading;
      await pumpEventQueue();
      expect(h.ctl.currentSessionId, 'other');
      expect(h.state.phase, CallPhase.idle);
      expect(h.speech.listens, listens);
    },
  );
  test('Show tips never sends a half-written tutor reply', () async {
    final h = CallHarness();
    addTearDown(h.dispose);
    final reply = StreamController<LlmStreamEvent>();
    h.llm.heldReply = reply.stream;
    await h.ctl.start();
    await pumpEventQueue();
    h.speech.events.add(const SttFinal('Tell me something'));
    await until(() => h.state.turns.any((turn) => turn.streaming));
    reply.add(const TextDelta('What do you'));
    await until(
      () =>
          h.state.turns.last.text == 'What do you' &&
          h.llm.grammarRequests == 1,
    );
    await pumpEventQueue();
    final before = h.llm.calls.length;
    h.ctl.requestHints();
    await pumpEventQueue();
    expect(h.llm.calls.length, before);
  });
  test(
    'New does not await a title and the detached call gets its title',
    () async {
      final h = CallHarness();
      addTearDown(h.dispose);
      h.llm.titleGate = Completer<void>();
      await h.ctl.start();
      await pumpEventQueue();
      h.speech.events.add(const SttFinal('Cooking'));
      await until(() => h.state.turns.any((t) => t.role == Role.user));
      final id = h.ctl.currentSessionId!;
      await h.ctl
          .newSession(restart: false)
          .timeout(const Duration(seconds: 2));
      await h.llm.titleEntered.future;
      expect(h.ctl.currentSessionId, isNull);
      h.llm.titleGate!.complete();
      final repo = h.container.read(callRepoProvider);
      String? title;
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (title != 'Weekend cooking' && DateTime.now().isBefore(deadline)) {
        title = (await repo.sessionById(id))?.title;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(title, 'Weekend cooking');
    },
  );

  test(
    'an idle History review resumes without reopening the microphone',
    () async {
      final h = CallHarness();
      addTearDown(h.dispose);
      await h.save('original');
      h.llm.grammarGate = Completer<void>();
      await h.ctl.loadSession('original');
      await until(() => h.llm.grammarRequests == 1);
      h.ctl.pause();
      h.llm.grammarGate!.complete();
      await pumpEventQueue();
      h.llm.grammarGate = null;
      h.ctl.resume();
      await until(() => h.state.turns.single.reviewed);
      expect(h.state.phase, CallPhase.idle);
      expect(h.speech.listens, 0);
    },
  );

  test(
    'End does not erase a failure from a continued call during review',
    () async {
      final h = CallHarness();
      addTearDown(h.dispose);
      h.llm.grammarGate = Completer<void>();
      await h.ctl.start();
      await pumpEventQueue();
      h.speech.events.add(const SttFinal('A sentence to review'));
      await until(() => h.llm.grammarRequests == 1);
      final ending = h.ctl.endCall();
      await until(() => h.state.reviewing);
      await h.ctl.start();
      await pumpEventQueue();
      h.speech.events.add(const SttError('Failed', permanent: true));
      await until(() => h.state.error != null);
      final error = h.state.error;
      h.llm.grammarGate!.complete();
      await ending;
      expect(h.state.error, error);
    },
  );
}

class _HeldRead extends CallRepo {
  _HeldRead(super.db);
  final entered = Completer<void>();
  Completer<void>? gate;
  @override
  Future<CallSessionInfo?> sessionById(String id) async {
    if (id == 'other' && gate != null) {
      if (!entered.isCompleted) entered.complete();
      await gate!.future;
    }
    return super.sessionById(id);
  }
}
