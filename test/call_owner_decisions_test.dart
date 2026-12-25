import 'dart:convert';

import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_grammar_storage.dart';
import 'package:buddy/services/settings/title_model_provider.dart';
import 'package:flutter_test/flutter_test.dart';

import 'r2_d_call_support.dart';

void main() {
  Future<void> startCall(CallHarness h) async {
    await h.ctl.start();
    await pumpEventQueue();
  }

  Future<void> say(CallHarness h, String text) async {
    h.speech.events.add(SttFinal(text));
    await pumpEventQueue();
  }

  Future<void> reachTitle(CallHarness h) async {
    for (var i = 0; i < 3; i++) {
      await say(h, 'Cooking turn $i');
    }
  }

  test('NONE titles are not retried by later snapshots', () async {
    final harness = CallHarness();
    addTearDown(harness.dispose);
    harness.llm.noTitle = true;
    await startCall(harness);
    await reachTitle(harness);
    await harness.ctl.stop();
    await pumpEventQueue();
    await harness.ctl.stop();
    await pumpEventQueue();
    expect(harness.llm.titleRequests, 1);
    expect(harness.llm.titleTurns.single.modelRef, 'test/reply');
  });

  test('Call waits for three non-empty non-cancelled learner turns', () async {
    final h = CallHarness();
    addTearDown(h.dispose);
    await startCall(h);
    await say(h, 'Hi');
    expect(h.llm.titleRequests, 0);
    await say(h, 'I enjoy cooking');
    expect(h.llm.titleRequests, 0);
    h.ctl.state = h.state.copyWith(
      turns: [
        ...h.state.turns,
        const CallTurn(
          id: 'cancelled',
          role: Role.user,
          text: 'Discard this',
          cancelled: true,
        ),
        const CallTurn(id: 'empty', role: Role.user, text: '   '),
      ],
    );
    await say(h, 'Sichuan food especially');
    expect(h.llm.titleRequests, 1);
    final transcript = h.llm.titleTurns.single.messages[1].text;
    expect(transcript, contains('Sichuan food especially'));
    expect(transcript, isNot(contains('Discard this')));
    await h.ctl.endCall();
    await pumpEventQueue();
    expect(h.llm.titleRequests, 1);
  });

  for (final finish in ['End', 'New', 'History']) {
    test('short Call titles its final snapshot on $finish', () async {
      final h = CallHarness();
      addTearDown(h.dispose);
      await startCall(h);
      await say(h, 'Cooking today');
      expect(h.llm.titleRequests, 0);
      switch (finish) {
        case 'End':
          await h.ctl.endCall();
        case 'New':
          await h.ctl.newSession(restart: false);
        case 'History':
          await h.save('other');
          await h.ctl.loadSession('other');
      }
      await pumpEventQueue();
      expect(h.llm.titleRequests, 1);
    });
  }

  test('a failed title still consumes the Call attempt', () async {
    final h = CallHarness();
    addTearDown(h.dispose);
    h.llm.failTitle = true;
    await startCall(h);
    await reachTitle(h);
    await h.ctl.endCall();
    await pumpEventQueue();
    await h.ctl.endCall();
    await pumpEventQueue();
    expect(h.llm.titleRequests, 1);
  });

  test('Call Title model overrides the existing call reply fallback', () async {
    final h = CallHarness();
    addTearDown(h.dispose);
    final providers = h.container.read(providerRepoProvider);
    await providers.upsertProvider(
      const ent.Provider(
        id: 'title',
        name: 'Title',
        kind: ProviderKind.openai,
        baseUrl: 'https://example.test',
        keyRef: 'k',
      ),
    );
    await providers.upsertModel(
      const ent.Model(
        id: 'small',
        providerId: 'title',
        apiName: 'small',
        displayName: 'Small title model',
      ),
    );
    await h.container.read(titleModelRefProvider.notifier).set('title/small');
    await startCall(h);
    await reachTitle(h);
    await h.ctl.endCall();
    await pumpEventQueue();
    expect(h.llm.titleTurns.single.modelRef, 'title/small');
  });

  test('End and History continue the displayed ID; New resets it', () async {
    final h = CallHarness();
    addTearDown(h.dispose);
    await startCall(h);
    await say(h, 'Cooking');
    final id = h.ctl.currentSessionId;
    await h.ctl.endCall();
    expect(h.ctl.willContinueConversation, true);
    await h.ctl.start();
    expect(h.ctl.currentSessionId, id);
    expect(h.state.turns.any((turn) => turn.text == 'Cooking'), true);
    await h.ctl.endCall();
    await h.ctl.newSession(restart: false);
    expect(h.ctl.willContinueConversation, false);
    await h.ctl.loadSession(id!);
    expect(h.ctl.willContinueConversation, true);
    expect(h.ctl.currentSessionId, id);
  });

  test('Call leaves manual titles unchanged', () async {
    final h = CallHarness();
    addTearDown(h.dispose);
    await startCall(h);
    await say(h, 'Cooking');
    await h.ctl.renameSession(h.ctl.currentSessionId!, 'My lesson');
    await h.ctl.endCall();
    await pumpEventQueue();
    expect(h.llm.titleRequests, 0);
    expect(
      (await h.container
              .read(callRepoProvider)
              .sessionById(h.ctl.currentSessionId!))!
          .title,
      'My lesson',
    );
  });
  test('End clears stale errors', () async {
    final harness = CallHarness();
    addTearDown(harness.dispose);
    harness.ctl.state = harness.state.copyWith(error: 'Old error');
    await harness.ctl.endCall();
    expect(harness.state.error, null);
  });

  test('a genuine pass persists explicit review state', () {
    final raw = encodeGrammarState(
      const CallTurn(
        id: 'user',
        role: Role.user,
        text: 'Hello',
        reviewed: true,
      ),
    );
    expect(decodeGrammarState(raw).reviewed, true);
  });

  test('an unreviewed turn also writes the complete map form', () {
    final raw = encodeGrammarState(
      const CallTurn(id: 'u', role: Role.user, text: 'Hello'),
    );
    expect(jsonDecode(raw!), {
      'attempts': 0,
      'failed': false,
      'reviewed': false,
      'error': null,
      'alternatives': <Object?>[],
    });
  });
}
