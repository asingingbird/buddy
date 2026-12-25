import 'dart:async';

import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'r2_d_call_support.dart';

/// The owner, 2026-11-07: the tutor's voice must never be interrupted by
/// voice, which background noise could fire. Call is half-duplex: the
/// microphone is closed while the tutor thinks and speaks, so sound in the
/// room cannot reach it. Only a tap on the circle stops the tutor.
void main() {
  late CallHarness h;
  setUp(() => h = CallHarness());
  tearDown(() => h.dispose());

  /// What a noisy room would send if a capture were open.
  Future<void> noise() async {
    h.speech.events
      ..add(const SttVoiceActivity(true))
      ..add(const SttPartial('stop'))
      ..add(const SttFinal('stop talking'));
    await pumpEventQueue();
  }

  int learnerTurns() =>
      h.state.turns.where((turn) => turn.role == Role.user).length;

  test(
    'no capture runs while the tutor speaks, and noise cannot stop it',
    () async {
      final voice = StreamController<TtsEvent>();
      h.speech.heldSpeech = voice.stream;
      await h.ctl.start();
      await pumpEventQueue();
      expect(h.state.phase, CallPhase.speaking);
      expect(h.speech.listens, 0, reason: 'the mic stays closed for the tutor');

      await noise();

      expect(h.state.phase, CallPhase.speaking);
      expect(h.state.partialTranscript, isEmpty);
      expect(learnerTurns(), 0);
      expect(h.speech.listens, 0);

      await voice.close();
      await pumpEventQueue();
      expect(h.state.phase, CallPhase.listening);
      expect(h.speech.listens, 1, reason: 'the learner speaks after the tutor');
    },
  );

  test(
    'no capture runs while the tutor thinks, and noise cannot stop it',
    () async {
      final reply = StreamController<LlmStreamEvent>();
      h.llm.heldReply = reply.stream;
      await h.ctl.start();
      await pumpEventQueue();
      expect(h.speech.listens, 1);
      h.speech.events.add(const SttFinal('I cooked dinner for my friends'));
      await pumpEventQueue();
      expect(h.state.phase, CallPhase.thinking);
      expect(learnerTurns(), 1);

      await noise();

      expect(h.state.phase, CallPhase.thinking);
      expect(learnerTurns(), 1, reason: 'noise is never a second turn');
      expect(h.speech.listens, 1, reason: 'no capture opened for the reply');
      await reply.close();
    },
  );

  test('a tap stops the speaking tutor and re-arms listening', () async {
    final voice = StreamController<TtsEvent>();
    var cancelled = false;
    voice.onCancel = () => cancelled = true;
    h.speech.heldSpeech = voice.stream;
    await h.ctl.start();
    await pumpEventQueue();
    expect(h.state.phase, CallPhase.speaking);

    h.ctl.interrupt();
    await pumpEventQueue();

    expect(cancelled, isTrue, reason: 'the tutor stops speaking');
    expect(h.state.phase, CallPhase.listening);
    expect(h.speech.listens, 1);
    await voice.close();
  });

  test('a tap stops the thinking tutor and re-arms listening', () async {
    final reply = StreamController<LlmStreamEvent>();
    h.llm.heldReply = reply.stream;
    await h.ctl.start();
    await pumpEventQueue();
    h.speech.events.add(const SttFinal('I cooked dinner for my friends'));
    await pumpEventQueue();
    expect(h.state.phase, CallPhase.thinking);
    final replyCall = h.llm.calls.singleWhere(
      (call) =>
          call.request.modelRef == 'test/reply' &&
          call.request.messages.any((message) => message.role == Role.system),
    );

    h.ctl.interrupt();
    await pumpEventQueue();

    expect(replyCall.cancel?.isCancelled, isTrue);
    expect(h.state.phase, CallPhase.listening);
    expect(h.speech.listens, 2, reason: 'a fresh capture for the learner');
    await reply.close();
  });
}
