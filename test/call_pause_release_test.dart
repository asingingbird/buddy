import 'dart:async';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'r2_d_call_support.dart';

/// Holds every save at [gate] while it is set, as a slow disk would.
class _HeldSaveRepo extends CallRepo {
  _HeldSaveRepo(super.db);
  Completer<void>? gate;

  @override
  Future<void> saveSession({
    required String sessionId,
    required String language,
    required List<CallTurn> turns,
    String? topic,
  }) async {
    await gate?.future;
    await super.saveSession(
      sessionId: sessionId,
      language: language,
      turns: turns,
      topic: topic,
    );
  }
}

/// A paused call writes nothing until it resumes, so pausing saves it as End
/// does and it stops counting as running work: Back up and Restore are
/// available and quitting doesn't ask (owner, 2026-11-08, REG-215).
void main() {
  late _HeldSaveRepo repo;
  late CallHarness h;
  setUp(() {
    h = CallHarness(callRepoFactory: (db) => repo = _HeldSaveRepo(db));
  });
  tearDown(() async {
    final gate = repo.gate;
    if (gate != null && !gate.isCompleted) gate.complete();
    await h.dispose();
    ActivityRegistry.instance.reset();
  });

  List<Activity> running() => ActivityRegistry.instance.running;

  Future<void> say(String text) async {
    h.speech.events.add(SttFinal(text));
    await pumpEventQueue();
  }

  test('REG-215 pausing saves the call, then it counts no more until it '
      'resumes', () async {
    final reply = StreamController<LlmStreamEvent>();
    addTearDown(reply.close);
    h.llm.heldReply = reply.stream;
    await h.ctl.start();
    await pumpEventQueue();
    await say('We made dumplings');
    reply.add(const TextDelta('Lovely, which filling'));
    await pumpEventQueue();
    expect(running(), [Activity.call]);

    repo.gate = Completer<void>();
    h.ctl.pause();
    await pumpEventQueue();
    expect(h.state.phase, CallPhase.paused);
    // Still counted while End's save is on its way to disk.
    expect(running(), [Activity.call]);
    repo.gate!.complete();
    await pumpEventQueue();
    expect(running(), isEmpty);
    // A backup taken now has every turn, the reply the pause cut short too.
    final saved = await h.container
        .read(callRepoProvider)
        .loadTurns(h.ctl.currentSessionId!);
    expect(
      saved.map((turn) => turn.text),
      containsAllInOrder(['We made dumplings', 'Lovely, which filling']),
    );
    expect(
      h.llm.titleRequests,
      0,
      reason: 'one learner turn: the title waits for a third, or for End',
    );

    h.ctl.resume();
    expect(h.state.phase, CallPhase.listening);
    expect(running(), [Activity.call]);
  });

  test('REG-215 a paused call is titled once a title is due', () async {
    await h.ctl.start();
    await pumpEventQueue();
    await say('We made dumplings');
    await say('Pork and cabbage');
    expect(h.llm.titleRequests, 0);
    // The third learner turn is still being saved when the call pauses.
    repo.gate = Completer<void>();
    await say('My grandmother taught me');
    h.ctl.pause();
    repo.gate!.complete();
    await pumpEventQueue();
    expect(h.state.phase, CallPhase.paused);
    expect(h.llm.titleRequests, 1);
    expect(running(), isEmpty);
  });
}
