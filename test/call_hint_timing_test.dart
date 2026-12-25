import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// WHEN the reply hints appear — the half of the feature that is about timing
/// rather than wording.
///
/// The rule is narrow and easy to get wrong in either direction: offer too
/// eagerly and you interrupt someone who was composing a sentence; never
/// cancel and you leave suggestions hanging over someone already talking.
void main() {
  late AppDatabase db;
  late _ScriptedSpeech speech;
  late _CountingLlm llm;
  late ProviderContainer c;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    speech = _ScriptedSpeech(db);
    llm = _CountingLlm();
    // Most tests in this file are about hints, not topics. Let the higher-
    // priority offer fail immediately so those tests exercise the fallback
    // they name; the topic groups opt back in explicitly.
    llm.failTopics = true;
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        audioSourceProvider.overrideWithValue(_SilentAudioSource()),
        speechServiceProvider.overrideWithValue(speech),
        llmServiceProvider.overrideWithValue(llm),
        callReplyModelRefProvider.overrideWith(_StubRef.new),
        callGrammarModelRefProvider.overrideWith(_StubGrammarRef.new),
      ],
    );
  });
  tearDown(() async {
    await speech.close();
    c.dispose();
    await db.close();
  });

  bool inlineHintsWereAsked() => llm.inlineHintCalls > 0;

  test(
    'Pause cancels pending topic HTTP and does not start fallback hints',
    () async {
      llm.failTopics = false;
      llm.topicGate = Completer<void>();
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();
      ctl.pause();
      expect(llm.topicToken?.isCancelled, isTrue);
      llm.topicGate!.complete();
      await pumpEventQueue();
      expect(c.read(callProvider).topics, isEmpty);
      expect(llm.hintCalls, 0);
    },
  );

  test(
    'Pause cancels pending hint HTTP and discards its late result',
    () async {
      llm.hintGate = Completer<void>();
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();
      ctl.pause();
      expect(llm.hintToken?.isCancelled, isTrue);
      llm.hintGate!.complete();
      await pumpEventQueue();
      expect(c.read(callProvider).hints, isEmpty);
    },
  );

  /// Runs [body] in virtual time with a call already listening, so the quiet
  /// window can be advanced instead of waited out.
  void withTime(void Function(FakeAsync a) body) => fakeAsync((a) {
    c.read(callProvider.notifier).start();
    a.flushMicrotasks();
    a.elapse(const Duration(seconds: 1)); // let the opener settle
    body(a);
    c.read(callProvider.notifier).pause();
    a.flushMicrotasks();
  });

  test('a reply with no block gets tips immediately, not after a delay', () {
    // The fallback: an older session, a model that ignored the block, or hints
    // switched on mid-call. The learner should not be left with nothing just
    // because the reply did not bring its own.
    llm.inlineHints = false; // a local model: reply only, no block
    withTime((a) {
      // NOT reset here: the fallback fires as the turn arms, which happens
      // inside start() before this body runs. Zeroing the counter first would
      // erase the very call being measured.
      a.flushMicrotasks();

      // No waiting: a learner on a local model should see tips at the same
      // point in the turn as one on a cloud model, not seven seconds later.
      expect(
        llm.hintCalls,
        greaterThan(0),
        reason: 'tips must not arrive later just because the model is local',
      );
    });
  });

  test('a short pause is thinking, not being stuck', () {
    // Someone composing a sentence in a foreign language pauses. Offering
    // instantly answers for a person who was about to speak. The wait starts
    // when voice activity STOPS (that edge arms the timer, see "hints resume
    // once the pills are gone"), so the test makes that edge first: without
    // it no timer runs and any delay would pass.
    withTime((a) {
      llm.hintCalls = 0;
      speech.emit(const SttVoiceActivity(false));
      a.flushMicrotasks();

      a.elapse(const Duration(milliseconds: 6900));
      expect(
        llm.hintCalls,
        0,
        reason: 'hints must not interrupt someone still gathering words',
      );

      a.elapse(const Duration(milliseconds: 200));
      a.flushMicrotasks();
      expect(
        llm.hintCalls,
        1,
        reason: 'seven seconds of quiet is stuck: the tips are asked for',
      );
    });
  });

  test(
    'composed resume preserves the offered hints without another request',
    () async {
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();
      speech.emit(const SttFinal('I went to Kyoto'));
      await pumpEventQueue();
      final hints = c.read(callProvider).hints;
      expect(hints, isNotEmpty);
      final requests = llm.hintCalls;
      ctl.pause();

      ctl.resume();
      await pumpEventQueue();

      expect(c.read(callProvider).hints, hints);
      expect(llm.hintCalls, requests);
    },
  );

  test('redo hints use the last uncancelled assistant turn', () async {
    final repo = CallRepo(db);
    await repo.saveSession(
      sessionId: 'hint-history',
      language: 'en',
      turns: [
        const CallTurn(id: 'u1', role: Role.user, text: 'first'),
        const CallTurn(
          id: 'a1',
          role: Role.assistant,
          text: 'The valid question',
        ),
        const CallTurn(id: 'u2', role: Role.user, text: 'second'),
        const CallTurn(
          id: 'a2',
          role: Role.assistant,
          text: 'The cancelled question',
        ),
      ],
    );
    final ctl = c.read(callProvider.notifier);
    await ctl.loadSession('hint-history');
    await ctl.start();
    await pumpEventQueue();
    llm.prompts.clear();

    ctl.cancelLastExchange();
    await pumpEventQueue();

    final prompt = llm.prompts
        .where((prompt) => prompt.contains('has gone quiet'))
        .last;
    expect(prompt, contains('The valid question'));
    expect(prompt, isNot(contains('The cancelled question')));
    await ctl.stop();
  });

  test('starting to talk cancels the pending offer', () {
    // THE cancel path: quiet for a while, then they find their words. The
    // suggestions must never land on top of someone already speaking.
    withTime((a) {
      llm.hintCalls = 0;
      speech.emit(const SttVoiceActivity(false)); // quiet: the timer starts
      a.flushMicrotasks();

      a.elapse(const Duration(seconds: 4)); // quiet, timer running
      speech.emit(const SttVoiceActivity(true)); // ...and they begin
      a.flushMicrotasks();
      a.elapse(const Duration(seconds: 30));

      expect(
        llm.hintCalls,
        0,
        reason: 'they started talking — the offer is moot',
      );
    });
  });

  test('hints already on screen are cleared the moment they speak', () {
    withTime((a) {
      a.elapse(const Duration(seconds: 10));
      a.flushMicrotasks();
      expect(
        c.read(callProvider).hints,
        isNotEmpty,
        reason: 'precondition: hints were offered',
      );

      speech.emit(const SttVoiceActivity(true));
      a.flushMicrotasks();

      expect(
        c.read(callProvider).hints,
        isEmpty,
        reason: 'suggestions must not hang over someone mid-sentence',
      );
    });
  });

  test('hints arrive with the reply, without a second request', () async {
    // The reported bug: hints came from their own call after a 7s wait, and in
    // practice never showed. They now ride along with the reply — same
    // request, no wait, and the model writes them knowing what it just asked.
    // Real async: deciding whether to inline awaits a provider-kind lookup,
    // which virtual time cannot drive.
    final ctl = c.read(callProvider.notifier);
    await ctl.start();
    await pumpEventQueue();
    // The OPENER deliberately carries no block — it would delay the greeting
    // the user is waiting on. The REPLY is where they ride along.
    speech.emit(const SttFinal('I went to Kyoto'));
    await pumpEventQueue();

    expect(
      inlineHintsWereAsked(),
      isTrue,
      reason: 'the reply prompt should carry the hints instruction',
    );
    // Topic generation failed in this fixture, so its immediate fallback asks
    // for one set; the greeting's quiet-turn path may ask for the other. What
    // matters here is that the REPLY itself carries its tips and does not add a
    // third separate request.
    expect(
      llm.hintCalls,
      lessThanOrEqualTo(2),
      reason: 'only the greeting needs its tips fetched separately',
    );
  });

  test('a stray noise does not kill hints for the rest of the turn', () {
    // What actually shipped: the VAD fires on coughs, keyboards, a door — not
    // just deliberate speech. One blip cancelled the pending hints and nothing
    // re-armed them, so in practice they never appeared at all.
    llm.failTopics = false;
    // Topics defer hints while they are up, so this test — which is about the
    // VAD, not about topics — starts by spending the offer. Tapping a pill is
    // the cheapest way to do that: it is a real user action, and it leaves the
    // turn listening rather than driving a whole reply.
    withTime((a) {
      final topic = c.read(callProvider).topics.first;
      c.read(callProvider.notifier).pickTopic(topic);
      a.elapse(const Duration(seconds: 2));
      llm.hintCalls = 0;

      a.elapse(const Duration(seconds: 2));
      speech.emit(const SttVoiceActivity(true)); // a cough
      a.flushMicrotasks();
      speech.emit(const SttVoiceActivity(false)); // ...and quiet again
      a.flushMicrotasks();

      a.elapse(const Duration(seconds: 10));

      expect(
        llm.hintCalls,
        greaterThan(0),
        reason: 'the wait must restart once the noise passes',
      );
    });
  });

  test('opening another conversation does not inherit its tips', () async {
    // Reported: reopening a call from History showed the PREVIOUS call's tips,
    // which answer a question that was never asked in the one you opened.
    //
    // Real async, not fakeAsync: loadSession awaits the database, which
    // virtual time cannot drive.
    final ctl = c.read(callProvider.notifier);
    await ctl.start();
    await pumpEventQueue();
    expect(
      c.read(callProvider).hints,
      isNotEmpty,
      reason: 'precondition: this call has tips',
    );

    await ctl.loadSession('some-other-call');

    expect(
      c.read(callProvider).hints,
      isEmpty,
      reason: 'tips belong to the conversation that produced them',
    );
  });

  test('a reopened conversation gets tips only once it is resumed', () async {
    // A real saved conversation, so reopening it actually has turns to resume.
    await CallRepo(db).saveSession(
      sessionId: 'saved',
      language: 'en',
      turns: [
        const CallTurn(id: 'u1', role: Role.user, text: 'I went to Kyoto'),
        const CallTurn(
          id: 'a1',
          role: Role.assistant,
          text: 'What did you see there?',
        ),
      ],
    );
    final ctl = c.read(callProvider.notifier);
    await ctl.loadSession('saved');

    // Idle after reopening: the learner is reading, not talking, and tips for
    // a conversation they have not rejoined are just clutter.
    expect(c.read(callProvider).hints, isEmpty);

    // Tapping to continue is the moment they need a way back in.
    llm.hintCalls = 0;
    await ctl.start();
    await pumpEventQueue();

    expect(
      llm.hintCalls,
      1,
      reason: 'ONE request for tips on the last thing that was said',
    );
    expect(c.read(callProvider).hints, isNotEmpty);
    expect(speech.listens, 1);
    speech.emit(const SttFinal('I saw a temple.'));
    await pumpEventQueue();
    expect(
      c
          .read(callProvider)
          .turns
          .any((t) => t.role == Role.user && t.text == 'I saw a temple.'),
      isTrue,
    );
  });

  test(
    'resuming does not greet over a conversation already in progress',
    () async {
      // Being greeted again by someone you are mid-conversation with is
      // nonsense, and it would bury the transcript the learner just reopened.
      await CallRepo(db).saveSession(
        sessionId: 'saved2',
        language: 'en',
        turns: [
          const CallTurn(id: 'u1', role: Role.user, text: 'I went to Kyoto'),
          const CallTurn(
            id: 'a1',
            role: Role.assistant,
            text: 'What did you see there?',
          ),
        ],
      );
      final ctl = c.read(callProvider.notifier);
      await ctl.loadSession('saved2');
      final before = c.read(callProvider).turns.length;

      await ctl.start();
      await pumpEventQueue();

      expect(
        c.read(callProvider).turns.length,
        lessThanOrEqualTo(before),
        reason: 'no fresh opener should be added to a resumed conversation',
      );
    },
  );

  test('tapping after End listens without another greeting', () async {
    final ctl = c.read(callProvider.notifier);
    await ctl.start();
    await pumpEventQueue();
    speech.emit(const SttFinal('I visited Kyoto.'));
    await pumpEventQueue();
    await ctl.endCall();
    final before = speech.listens;
    final turns = c.read(callProvider).turns.length;
    await ctl.start();
    await pumpEventQueue();
    expect(speech.listens, before + 1);
    expect(c.read(callProvider).turns.length, turns);
    speech.emit(const SttFinal('I saw a temple.'));
    await pumpEventQueue();
    expect(
      c
          .read(callProvider)
          .turns
          .any((t) => t.role == Role.user && t.text == 'I saw a temple.'),
      isTrue,
    );
  });

  test('muted language restart never opens capture until unmute', () async {
    final ctl = c.read(callProvider.notifier);
    await ctl.start();
    await pumpEventQueue();
    ctl.mute();
    final before = speech.listens;
    await ctl.newSession(language: 'zh');
    await pumpEventQueue();
    expect(c.read(callProvider).muted, isTrue);
    expect(speech.listens, before);
    ctl.unmute();
    await pumpEventQueue();
    expect(speech.listens, before + 1);
  });

  test(
    'capture route changes refresh cloud final grace and preserve the tail',
    () async {
      late CallController ctl;
      fakeAsync((a) {
        ctl = c.read(callProvider.notifier);
        ctl.start();
        a.flushMicrotasks();
        a.elapse(const Duration(seconds: 1));
        expect(c.read(callProvider).phase, CallPhase.listening);
        ctl.pause();
        a.flushMicrotasks();
        speech.backendId = 'cloud';
        ctl.resume();
        a.flushMicrotasks();
        speech.emit(const SttPartial('I visited'));
        speech.emit(const SttVoiceActivity(false));
        a.flushMicrotasks();
        a.elapse(const Duration(milliseconds: 3500));
        a.flushMicrotasks();
        expect(
          c.read(callProvider).turns.where((t) => t.role == Role.user),
          isEmpty,
        );
        speech.emit(
          SttFinal(
            'I visited Kyoto yesterday.',
            pcm16k: Uint8List.fromList(List<int>.filled(3200, 1)),
          ),
        );
        a.flushMicrotasks();
      });
      // The broadcast controller was created by setUp in the root zone; its
      // cancel future completes there, not in fakeAsync's microtask queue.
      await pumpEventQueue();
      expect(
        c
            .read(callProvider)
            .turns
            .any(
              (t) =>
                  t.role == Role.user && t.text == 'I visited Kyoto yesterday.',
            ),
        isTrue,
      );
    },
  );

  test('the tips request has room for three whole lines', () async {
    // The reported bug: a resumed conversation showed one tip. The cap fitted
    // the hints exactly, so a preamble or Chinese truncated the list.
    await CallRepo(db).saveSession(
      sessionId: 'cap',
      language: 'en',
      turns: [
        const CallTurn(id: 'u1', role: Role.user, text: 'I went to Kyoto'),
        const CallTurn(
          id: 'a1',
          role: Role.assistant,
          text: 'What did you see there?',
        ),
      ],
    );
    final ctl = c.read(callProvider.notifier);
    await ctl.loadSession('cap');

    await ctl.start();
    await pumpEventQueue();

    // No cap at all. Measured on gemini-3.6-flash with the real prompt: 2177
    // completion tokens, 2131 of them REASONING and 46 the actual lines. Any
    // number sized for the answer is spent before the answer starts.
    expect(
      llm.lastMaxTokens,
      isNull,
      reason: 'a ceiling here is a guess at how long a model will think',
    );
  });

  test('a reply gets no output ceiling', () async {
    // A thinking model's reasoning is billed to the same budget, so a cap
    // sized for the answer truncates it. Reply LENGTH is the prompt's job. A
    // budget cannot shorten a reply, only cut one off.
    final ctl = c.read(callProvider.notifier);
    await ctl.start();
    await pumpEventQueue();
    speech.emit(const SttFinal('I went to Kyoto'));
    await pumpEventQueue();

    expect(
      llm.replyMaxTokens,
      isNull,
      reason:
          'a thinking model needs room to think AND answer; measured on '
          'gemini-3.6-flash, a 220 cap yielded 208 reasoning tokens and 8 '
          'of text — the reply was just the tone tag',
    );
  });

  group('the greeting and the topic pills', () {
    setUp(() => llm.failTopics = false);
    test('the greeting speaks without waiting on any model', () async {
      // It is canned for exactly this reason: generating the first spoken line
      // cost 6-12 seconds of silence, right after the user tapped.
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      // NO pumpEventQueue: the greeting must already be under way.
      expect(c.read(callProvider).turns.where((t) => t.opener), hasLength(1));
      // Settle the topics fetch this kicked off, so it does not outlive the
      // container and touch a disposed ref.
      await ctl.stop();
      await pumpEventQueue();
    });

    test('topics arrive as pills, in parallel', () async {
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();

      expect(llm.topicCalls, 1);
      expect(c.read(callProvider).topics.map((t) => t.label), [
        'Why rainy days are underrated',
        'Plans you never actually make',
        'Cooking when you cannot be bothered',
      ]);
    });

    test('Chinese topics arrive as Chinese pills', () async {
      final ctl = c.read(callProvider.notifier);
      await ctl.start(language: 'zh');
      await pumpEventQueue();

      expect(llm.topicCalls, 1);
      expect(c.read(callProvider).topics.map((topic) => topic.label), [
        '周末在家还是出门',
        '做饭还是点外卖',
        '手机总是在关键时刻没电',
      ]);
    });

    test(
      'picking a topic replaces the greeting and starts that conversation',
      () async {
        final ctl = c.read(callProvider.notifier);
        await ctl.start();
        await pumpEventQueue();
        final topic = c.read(callProvider).topics.first;

        ctl.pickTopic(topic);

        final st = c.read(callProvider);
        // The greeting is gone: they have decided what to talk about, and
        // sitting through "nice to have you here" first would be the app
        // talking over its own user.
        final topicTurns = st.turns
            .where((t) => t.text == topic.opener)
            .toList();
        expect(topicTurns, hasLength(1));
        expect(
          topicTurns.single.opener,
          isFalse,
          reason:
              'the chosen opener is persisted conversation, not a '
              'regenerated canned greeting',
        );
        // And the pills have done their job.
        expect(st.topics, isEmpty);
      },
    );

    test(
      'topic speech ignores finals from the previous listening turn',
      () async {
        final ctl = c.read(callProvider.notifier);
        await ctl.start();
        await pumpEventQueue();
        final topic = c.read(callProvider).topics.first;

        ctl.pickTopic(topic);
        speech.emit(SttFinal(topic.opener));
        await pumpEventQueue();

        expect(
          c.read(callProvider).turns.where((turn) => turn.role == Role.user),
          isEmpty,
          reason: 'the microphone must be detached before opener playback',
        );
      },
    );

    test('mute finalization cannot end topic speech', () async {
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();
      final topic = c.read(callProvider).topics.first;
      speech.holdSpeech = true;

      fakeAsync((async) {
        ctl.mute();
        ctl.pickTopic(topic);
        async.elapse(const Duration(seconds: 2));

        expect(c.read(callProvider).phase, CallPhase.speaking);
      });
    });

    test('ignoring the pills and just talking clears them', () async {
      // A first-class way to start — the pills must get out of the way for it.
      //
      // Driven by TRANSCRIBED TEXT, not voice activity. This test used to emit
      // a bare SttVoiceActivity, which is what the code did too, and both were
      // wrong together: the VAD fires on coughs and passing traffic, so the
      // pills disappeared for people who had said nothing at all.
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();
      expect(c.read(callProvider).topics, isNotEmpty);

      speech.emit(const SttPartial('actually, I wanted to ask'));
      await pumpEventQueue();

      expect(c.read(callProvider).topics, isEmpty);
    });
  });

  // Two independent defences, and the tests below fail only if BOTH are
  // removed: _doPersist requires a real user turn, and it filters openers out
  // of what it saves, which leaves saveSession nothing to write. Either alone
  // is sufficient — that redundancy is deliberate, since a history full of
  // one-line ghosts is worse than an empty one.
  group('history is only worth keeping when someone spoke', () {
    test('a call with just the greeting saves nothing', () async {
      // Opened the tab, heard the hello, left. There is no conversation there,
      // and a history full of one-line ghosts is worse than an empty one.
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();
      expect(c.read(callProvider).turns.where((t) => t.opener), hasLength(1));

      await ctl.stop();

      expect(await CallRepo(db).listSessions(), isEmpty);
    });

    test('picking a topic but never speaking saves nothing', () async {
      // Choosing an option is not enough. History starts only when a user turn
      // is transcribed; leaving before that is treated as deliberate abandon.
      llm.failTopics = false;
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();
      ctl.pickTopic(c.read(callProvider).topics.first);
      await pumpEventQueue();

      await ctl.stop();

      expect(await CallRepo(db).listSessions(), isEmpty);
    });

    test(
      'after speech, history keeps greeting, topic opener and answer',
      () async {
        llm.failTopics = false;
        final ctl = c.read(callProvider.notifier);
        await ctl.start();
        await pumpEventQueue();
        final topic = c.read(callProvider).topics.first;
        ctl.pickTopic(topic);
        await pumpEventQueue();

        speech.emit(const SttPartial('I agree with that'));
        speech.emit(const SttFinal('I agree with that'));
        await pumpEventQueue();
        await ctl.stop();
        await pumpEventQueue();

        final sessions = await CallRepo(db).listSessions();
        expect(sessions, hasLength(1));
        final turns = await CallRepo(db).loadTurns(sessions.single.id);
        expect(turns.length, greaterThanOrEqualTo(3));
        expect(turns[0].role, Role.assistant);
        // CALL-45 line 6: a reloaded greeting is recognised by its id, so a
        // resumed call never sends it to the model as the tutor's line.
        expect(
          turns[0].opener,
          isTrue,
          reason: 'loading recognises the saved greeting',
        );
        expect(turns[1].role, Role.assistant);
        expect(turns[1].text, topic.opener);
        expect(turns[2].role, Role.user);
        expect(turns[2].text, 'I agree with that');
      },
    );

    test('one real user turn is enough to keep it', () async {
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();
      speech.emit(const SttFinal('I went to Kyoto'));
      await pumpEventQueue();

      await ctl.stop();

      final sessions = await CallRepo(db).listSessions();
      expect(sessions, hasLength(1));
      final turns = await CallRepo(db).loadTurns(sessions.single.id);
      expect(turns, isNotEmpty);
      expect(turns.first.role, Role.assistant);
      expect(
        turns.first.text,
        isNotEmpty,
        reason: 'case II preserves the greeting as seq 0',
      );
      expect(turns[1].role, Role.user);
      expect(turns[1].text, 'I went to Kyoto');
    });
  });

  test('picking a topic sends that subject with the tips request', () async {
    // Without it the tips answer the opener sentence and drift off the topic
    // the learner chose.
    llm.failTopics = false;
    final ctl = c.read(callProvider.notifier);
    await ctl.start();
    await pumpEventQueue();
    final topic = c.read(callProvider).topics.first;

    ctl.pickTopic(topic);
    await pumpEventQueue();

    final hintPrompts = llm.prompts
        .where((p) => p.contains('has gone quiet'))
        .toList();
    expect(hintPrompts, isNotEmpty, reason: 'tips should have been requested');
    expect(hintPrompts.last, contains(topic.label));
  });

  group('the language follows the learner through a restart', () {
    // Reported shape: be in an English call, switch to Chinese, start a NEW
    // call. Three separate links have to hold — the picker restarts the call
    // in the new language, stop() leaves the language alone, and newSession()
    // carries it forward rather than re-deriving it. Any one of them dropping
    // it sends the learner back to English prompts.
    String langOf(String prompt) => prompt.contains('Mandarin Chinese')
        ? 'zh'
        : prompt.contains('spoken English')
        ? 'en'
        : '?';

    test('a new session keeps the language the call was switched to', () async {
      final ctl = c.read(callProvider.notifier);
      await ctl.start(language: 'en');
      await pumpEventQueue();
      expect(c.read(callProvider).language, 'en');

      // What the options sheet does when the language is changed mid-call.
      await ctl.stop();
      await ctl.start(language: 'zh');
      await pumpEventQueue();
      expect(c.read(callProvider).language, 'zh');

      // Ending the call must not forget it either — newSession() reads
      // state.language, so a stop() that reset it would silently send the
      // next call back to English.
      await ctl.stop();
      expect(
        c.read(callProvider).language,
        'zh',
        reason: 'stop() must leave the language alone',
      );

      llm.prompts.clear();
      await ctl.newSession();
      await pumpEventQueue();

      expect(c.read(callProvider).language, 'zh');
      // And it is the language the MODEL is asked in, not just state.
      for (final p in llm.prompts) {
        expect(
          langOf(p),
          'zh',
          reason: 'every prompt after the switch should be Chinese',
        );
      }
    });

    test('the tips specifically are asked for in the new language', () async {
      // The tips are where this was noticed: they are the first thing to
      // arrive after a turn, so an English one is the visible symptom.
      final ctl = c.read(callProvider.notifier);
      await ctl.start(language: 'en');
      await pumpEventQueue();
      await ctl.stop();
      await ctl.start(language: 'zh');
      await pumpEventQueue();
      llm.prompts.clear();
      await ctl.newSession();
      await pumpEventQueue();

      final hints = llm.prompts
          .where((p) => p.contains('has gone quiet'))
          .toList();
      expect(hints, isNotEmpty, reason: 'tips should have been requested');
      expect(langOf(hints.last), 'zh');
    });
  });

  group('the opener is visible but is not conversation', () {
    test('it appears on screen as a turn', () async {
      // It used to be audio ONLY. That made a TTS failure indistinguishable
      // from the app doing nothing: no bubble, no error, just silence.
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();

      final opener = c.read(callProvider).turns.where((t) => t.opener).toList();
      expect(opener, hasLength(1));
      expect(opener.single.text, isNotEmpty);
      expect(opener.single.role, Role.assistant);
    });

    test('it is not sent back to the model as history', () async {
      // Our own scene-setting. Replaying it as assistant history would have
      // the model treat its own prompt as something it said.
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();
      speech.emit(const SttFinal('I went to Kyoto'));
      await pumpEventQueue();

      expect(llm.lastHistoryTexts, isNot(contains(contains('[hints]'))));
      final opener = c
          .read(callProvider)
          .turns
          .firstWhere((t) => t.opener)
          .text;
      expect(
        llm.lastHistoryTexts,
        isNot(contains(opener)),
        reason: 'the opener must not come back as conversation',
      );
    });

    test(
      'once the learner speaks it is saved first, still an opener',
      () async {
        // Since dfc91325 the greeting is part of a saved call's chronology once
        // a real user turn exists (a call where nothing was said saves nothing:
        // "history is only worth keeping when someone spoke"). It is saved as
        // the greeting that was shown and reloads marked as the opener, so a
        // resumed call still keeps it out of the model's history.
        final ctl = c.read(callProvider.notifier);
        await ctl.start();
        await pumpEventQueue();
        final shown = c
            .read(callProvider)
            .turns
            .singleWhere((t) => t.opener)
            .text;
        speech.emit(const SttFinal('I went to Kyoto'));
        await pumpEventQueue();
        await ctl.stop();

        final repo = CallRepo(db);
        final sessions = await repo.listSessions();
        expect(sessions, hasLength(1));
        final saved = await repo.loadTurns(sessions.single.id);
        expect(saved.where((t) => t.opener).map((t) => t.text), [
          shown,
        ], reason: 'the greeting shown is saved once, marked as the opener');
        expect(saved.first.opener, isTrue, reason: 'it opens the saved call');
        expect(saved.where((t) => t.role == Role.user).map((t) => t.text), [
          'I went to Kyoto',
        ]);
      },
    );
  });

  test('switching hints off stops them being requested at all', () {
    // The setting has to gate the WORK, not just the display: generating a
    // reply nobody will see still costs the user a model call.
    withTime((a) {
      c.read(callHintsProvider.notifier).set(false);
      a.flushMicrotasks();
      llm.hintCalls = 0;
      // The quiet that would arm the timer with hints on.
      speech.emit(const SttVoiceActivity(false));
      a.flushMicrotasks();

      a.elapse(const Duration(seconds: 20));

      expect(llm.hintCalls, 0);
    });
  });

  group('the topic pills outlive noise', () {
    setUp(() => llm.failTopics = false);
    test('a cough does not take the offer away', () {
      // THE reported bug. Voice activity fired the same cancel as a spoken
      // turn, and VAD fires on coughs, keyboards and passing traffic — so the
      // pills vanished seconds after appearing, with nothing to bring them
      // back, since topics are generated once per call.
      withTime((a) {
        a.elapse(const Duration(seconds: 2));
        expect(
          c.read(callProvider).topics,
          isNotEmpty,
          reason: 'precondition: the pills are up',
        );

        speech.emit(const SttVoiceActivity(true)); // a noise, no words
        a.flushMicrotasks();
        speech.emit(const SttVoiceActivity(false));
        a.flushMicrotasks();

        expect(
          c.read(callProvider).topics,
          isNotEmpty,
          reason:
              'a sound that produced no text is not the learner choosing '
              'to talk instead',
        );
      });
    });

    test('actually starting to talk does', () {
      // The honest signal: the recogniser decided the sound was speech and
      // produced words for it. They are talking instead of choosing.
      withTime((a) {
        a.elapse(const Duration(seconds: 2));
        expect(c.read(callProvider).topics, isNotEmpty);

        speech.emit(const SttPartial('I wanted to ask about'));
        a.flushMicrotasks();

        expect(c.read(callProvider).topics, isEmpty);
      });
    });

    test('an empty partial is not speech', () {
      // Some backends emit a partial with no text when they start listening.
      withTime((a) {
        a.elapse(const Duration(seconds: 2));
        expect(c.read(callProvider).topics, isNotEmpty);

        speech.emit(const SttPartial('   '));
        a.flushMicrotasks();

        expect(c.read(callProvider).topics, isNotEmpty);
      });
    });

    test('muting does not spend the topic offer', () {
      // Mute finalises the current STT turn, but it does not mean the learner
      // ignored the pills — people mute to read, change a setting, or stop a
      // noisy room being captured. Only a pill tap or transcribed words spend
      // the offer.
      withTime((a) {
        a.elapse(const Duration(seconds: 2));
        expect(c.read(callProvider).topics, isNotEmpty);

        c.read(callProvider.notifier).mute();
        a.flushMicrotasks();
        a.elapse(const Duration(seconds: 2));

        expect(
          c.read(callProvider).topics,
          isNotEmpty,
          reason: 'mute is not a choice of conversation subject',
        );
      });
    });
  });

  group('pronunciation scoring receives captured audio', () {
    test('a final with PCM leaves pronunciation off when unset', () async {
      final ctl = c.read(callProvider.notifier);
      await ctl.start();
      await pumpEventQueue();

      speech.emit(
        SttFinal(
          'I went hiking',
          pcm16k: Uint8List.fromList(List<int>.filled(3200, 1)),
        ),
      );
      await pumpEventQueue();

      final user = c
          .read(callProvider)
          .turns
          .lastWhere((t) => t.role == Role.user);
      expect(
        user.pronModelRef,
        isNull,
        reason: 'no cloud model means pronunciation is off',
      );
      expect(user.pronCritique, isNull);
    });

    test(
      'disabling cloud scoring affects the next turn, not the current one',
      () async {
        final ctl = c.read(callProvider.notifier);
        await c.read(callPronModelRefProvider.notifier).set('cloud/pron');
        await ctl.start();
        await pumpEventQueue();

        speech.emit(
          SttFinal(
            'First utterance',
            pcm16k: Uint8List.fromList(List<int>.filled(3200, 1)),
          ),
        );
        await pumpEventQueue();

        await c.read(callPronModelRefProvider.notifier).set(null);
        final first = c
            .read(callProvider)
            .turns
            .lastWhere((t) => t.role == Role.user);
        expect(first.pronModelRef, 'cloud/pron');
      },
    );
  });

  test('hints wait while topics are still on offer', () {
    // Both run on the SAME model, and on-device that is one engine with a
    // single live generation. A learner reading three unanswered pills is not
    // stuck for something to say — they are choosing — so hints would both
    // clutter that choice and contend for the engine behind it.
    llm.failTopics = false;
    withTime((a) {
      llm.hintCalls = 0;
      expect(
        c.read(callProvider).topics,
        isNotEmpty,
        reason: 'precondition: the pills are up',
      );
      // The learner goes quiet, as a stuck one would.
      speech.emit(const SttVoiceActivity(false));
      a.flushMicrotasks();

      a.elapse(const Duration(seconds: 20)); // well past the quiet window

      expect(
        llm.hintCalls,
        0,
        reason: 'topics outrank hints while they are still unanswered',
      );
    });
  });

  test('hints resume once the pills are gone', () {
    // The other half: deferring to topics must not disable hints for the rest
    // of the call.
    llm.failTopics = false;
    withTime((a) {
      expect(
        c.read(callProvider).topics,
        isNotEmpty,
        reason: 'precondition: the pills are up',
      );

      // Taking one spends the offer and starts that conversation. Counted on
      // the SEPARATE request, which is what the quiet timer fires: the topic
      // opener is spoken text, not a model reply, so nothing carries tips
      // along with it.
      c
          .read(callProvider.notifier)
          .pickTopic(c.read(callProvider).topics.first);
      a.elapse(const Duration(seconds: 2));
      expect(c.read(callProvider).topics, isEmpty);
      final before = llm.hintCalls;

      // Now the learner goes quiet, with no pills left to defer to. The
      // silence edge is what arms the wait — the timer is started when voice
      // activity STOPS, not merely by time passing.
      speech.emit(const SttVoiceActivity(false));
      a.flushMicrotasks();
      a.elapse(const Duration(seconds: 20));

      expect(
        llm.hintCalls,
        greaterThan(before),
        reason: 'with no pills left to defer to, tips are offered again',
      );
    });
  });

  test(
    'picking a topic starts hints while its opener is still speaking',
    () async {
      llm.failTopics = false;
      await c.read(callProvider.notifier).start();
      await pumpEventQueue();
      final topic = c.read(callProvider).topics.first;
      llm.hintCalls = 0;
      final before = llm.hintCalls;

      c.read(callProvider.notifier).pickTopic(topic);
      await pumpEventQueue();

      expect(
        llm.hintCalls,
        greaterThan(before),
        reason: 'the helper request should overlap opener TTS',
      );
    },
  );

  test('separate hints request minimal reasoning', () async {
    llm.failTopics = true;
    await c.read(callProvider.notifier).start();
    await pumpEventQueue();

    expect(llm.hintReasoning, ReasoningEffort.minimal);
  });

  test(
    'inline reply hints survive speech and avoid a fallback request',
    () async {
      llm.inlineHints = true;
      llm.failTopics = true;
      llm.hintCalls = 0;
      await c.read(callProvider.notifier).start();
      await pumpEventQueue();
      speech.emit(const SttFinal('I stayed home.'));
      await pumpEventQueue();

      expect(llm.inlineHintCalls, greaterThan(0));
      final fallbackAfterReply = llm.hintCalls;
      await pumpEventQueue();
      expect(
        llm.hintCalls,
        fallbackAfterReply,
        reason: 'speech completion must not add another fallback request',
      );
      expect(c.read(callProvider).hints, isNotEmpty);
    },
  );

  test(
    'slow topic hints are not requested twice when opener TTS ends',
    () async {
      llm.failTopics = false;
      llm.hintGate = Completer<void>();
      await c.read(callProvider.notifier).start();
      await pumpEventQueue();
      final topic = c.read(callProvider).topics.first;
      llm.hintCalls = 0;

      c.read(callProvider.notifier).pickTopic(topic);
      await pumpEventQueue();
      expect(llm.hintCalls, 1);

      // The fake TTS ends immediately, re-arming listening while the first hint
      // request is still blocked. That transition must not start a duplicate.
      await pumpEventQueue();
      expect(llm.hintCalls, 1);

      llm.hintGate!.complete();
      await pumpEventQueue();
    },
  );

  group('topics own the helper priority while pending', () {
    test('hints do not race a topic HTTP request', () async {
      // Both requests could run at the same time, so the pending flag — not
      // provider mechanics — establishes which offer wins.
      llm.failTopics = false;
      llm.topicGate = Completer<void>();

      final ctl = c.read(callProvider.notifier);
      final start = ctl.start();
      await pumpEventQueue();
      expect(llm.helperOrder, ['topics']);

      // Let the greeting finish and the quiet window elapse while topics are
      // still waiting on the provider.
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        llm.hintCalls,
        0,
        reason: 'a second cloud request must not race the pending topic one',
      );

      llm.topicGate!.complete();
      await start;
      await pumpEventQueue();
    });

    test('topic failure falls back to hints immediately', () async {
      llm.failTopics = true;
      final ctl = c.read(callProvider.notifier);

      await ctl.start();
      await pumpEventQueue();

      expect(llm.helperOrder.take(2).toList(), ['topics', 'hints']);
      expect(
        llm.hintCalls,
        greaterThan(0),
        reason:
            'the failed request already cost the wait; no 7s timer after it',
      );
    });
  });
}

/// An [LlmService] that counts hint requests and returns three openings.
class _CountingLlm implements LlmService {
  int hintCalls = 0;
  int topicCalls = 0;

  /// Every prompt this stub was sent, so a test can assert what reached it.
  final List<String> prompts = [];
  int inlineHintCalls = 0;
  int? lastMaxTokens;
  ReasoningEffort? hintReasoning;

  /// Whether replies carry their own `[hints]` block. False exercises the
  /// separate-request fallback.
  bool inlineHints = true;

  /// Holds the topic request open, so tests can observe what tries to start
  /// while the better offer is still pending.
  Completer<void>? topicGate;
  LlmCancelToken? topicToken;
  Completer<void>? hintGate;
  LlmCancelToken? hintToken;

  /// The order the two optional helpers reached the service.
  final List<String> helperOrder = [];

  /// Makes topic generation fail after it owns the helper priority.
  bool failTopics = false;

  /// Whether the REPLY prompt (not the opener) contained hint instructions.
  bool? replyPromptHadHints;

  /// The output budget the REPLY request asked for.
  int? replyMaxTokens;

  /// The non-system message texts of the most recent request.
  List<String> lastHistoryTexts = const [];

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    // Title generation may share the configured reply model. It is a distinct
    // task and must not overwrite the reply/hint request observations below.
    if (req.maxOutputTokens == 128 && req.reasoningEnabled == false) {
      yield const TextDelta('NONE');
      yield const StreamDone(FinishReason.stop);
      return;
    }
    lastMaxTokens = req.maxOutputTokens;
    lastHistoryTexts = req.messages
        .where((m) => m.role != Role.system)
        .expand((m) => m.parts)
        .whereType<TextPart>()
        .map((p) => p.text)
        .toList();
    if (req.messages.any((m) => m.role == Role.system)) {
      // The REPLY is the only request with a system prompt; the hint and
      // opener requests are single user messages. Recorded separately so a
      // later request cannot overwrite what the reply asked for.
      replyMaxTokens = req.maxOutputTokens;
      replyPromptHadHints = req.messages
          .expand((m) => m.parts)
          .whereType<TextPart>()
          .any((p) => p.text.contains('[hints]'));
    }
    final prompt = req.messages
        .expand((m) => m.parts)
        .whereType<TextPart>()
        .map((p) => p.text)
        .join('\n');
    prompts.add(prompt);
    // Keyed on the STABLE framing sentence rather than a rule's wording: the
    // rules get reworded, and a stale match here silently turns every hint
    // assertion into a test of nothing.
    if (prompt.contains('[hints]') && inlineHints) {
      // The normal path: hints ride along with the reply (or the opener).
      inlineHintCalls++;
      yield const TextDelta(
        'Hello there.\n'
        '[hints]\n'
        "- I'd probably go with the second one\n"
        '- It reminds me of when I moved\n'
        "- Honestly I've never tried that",
      );
    } else if (prompt.contains('has gone quiet')) {
      hintToken = cancel;
      // The FALLBACK path: a separate request, used only when the reply
      // carried no block.
      hintCalls++;
      hintReasoning = req.reasoning;
      helperOrder.add('hints');
      final gate = hintGate;
      if (gate != null) await gate.future;
      // Real hints: the parser rejects content-free scaffolding, so a fixture
      // of bare "I think" would be dropped and prove nothing.
      yield TextDelta(
        prompt.contains('Mandarin Chinese')
            ? '- 我更喜欢在家休息，因为\n- 我想去山里走走，所以\n- 我通常会临时决定，不过'
            : "- I'd probably go with the second one\n"
                  '- It reminds me of when I moved\n'
                  "- Honestly I've never tried that",
      );
    } else if (prompt.contains('Suggest THREE things to talk about')) {
      topicToken = cancel;
      topicCalls++;
      helperOrder.add('topics');
      final gate = topicGate;
      if (gate != null) await gate.future;
      if (failTopics) throw StateError('topic generation failed');
      yield TextDelta(
        prompt.contains('Mandarin Chinese')
            ? '话题：周末在家还是出门 | 我周末总想出门，但最后常常待在家，你呢？\n'
                  '话题：做饭还是点外卖 | 我下班后经常懒得做饭，你通常会怎么选？\n'
                  '话题：手机总是在关键时刻没电 | 我的手机总在最需要时没电，你也会这样吗？'
            : 'TOPIC: Why rainy days are underrated | I love a downpour, you '
                  'probably do not.\n'
                  'TOPIC: Plans you never actually make | I keep meaning to hike and '
                  'never do.\n'
                  'TOPIC: Cooking when you cannot be bothered | I burned rice '
                  'yesterday, which surprised me.',
      );
    } else {
      yield const TextDelta('Hello there.');
    }
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A [SpeechService] whose recognition stream is driven by the test.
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
  final _heldSpeech = StreamController<TtsEvent>.broadcast();
  bool holdSpeech = false;
  int listens = 0;
  String backendId = 'scripted';

  @override
  Duration get callPostPlaybackGuard => Duration.zero;

  void emit(SttEvent e) => _events.add(e);
  Future<void> close() async {
    await _events.close();
    await _heldSpeech.close();
  }

  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async => SpeechAvailability.available(backendId);

  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async =>
      const SpeechAvailability.available('scripted');

  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) {
    listens++;
    return SpeechInputSession(
      events: _events.stream,
      stop: () async {},
      cancel: () async {},
      pause: () async {},
      resume: () async {},
    );
  }

  @override
  Stream<TtsEvent> speakCall(
    String text, {
    String? localeId,
    String? instruct,
  }) => holdSpeech ? _heldSpeech.stream : const Stream<TtsEvent>.empty();

  @override
  Future<void> stopSpeaking() async {}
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

class _StubRef extends CallReplyModelRefNotifier {
  @override
  String? build() => 'stub/model';
}

class _StubGrammarRef extends CallGrammarModelRefNotifier {
  @override
  String? build() => 'stub/model';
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
