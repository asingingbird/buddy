import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_phase_transitions.dart';
import 'package:flutter_test/flutter_test.dart';

/// Explicit legal Call half-duplex transition semantics.
///
/// [isLegalCallPhaseTransition] is the enforced contract behind
/// [CallState.copyWith]'s debug assertion — every legal edge here corresponds
/// to a real call site in [CallController], and the half-duplex property
/// (mic and TTS never both active) is what makes those edges legal in the
/// first place: entering `listening`/`transcribing` implies TTS has already
/// been stopped, and entering `speaking` implies STT capture has already been
/// stopped.
void main() {
  test(
    'same-phase is always legal (a copyWith touching an unrelated field)',
    () {
      for (final phase in CallPhase.values) {
        expect(
          isLegalCallPhaseTransition(phase, phase),
          isTrue,
          reason: '$phase -> $phase',
        );
      }
    },
  );

  group('legal half-duplex edges', () {
    const legal = <(CallPhase, CallPhase)>[
      // start(): idle -> listening before either resuming or greeting.
      (CallPhase.idle, CallPhase.listening),
      // A partial arrives; endpoint reached with no partial (mute); a topic
      // pick/greeting supersedes the user's turn; end/pause/error.
      (CallPhase.listening, CallPhase.transcribing),
      (CallPhase.listening, CallPhase.thinking),
      (CallPhase.listening, CallPhase.speaking),
      (CallPhase.listening, CallPhase.idle),
      (CallPhase.listening, CallPhase.paused),
      // A final lands with text (-> thinking); lands empty (-> re-arm
      // listening); superseded by a topic pick; end/pause/error.
      (CallPhase.transcribing, CallPhase.thinking),
      (CallPhase.transcribing, CallPhase.listening),
      (CallPhase.transcribing, CallPhase.speaking),
      (CallPhase.transcribing, CallPhase.idle),
      (CallPhase.transcribing, CallPhase.paused),
      // TTS starts; interrupted/redone; end/pause.
      (CallPhase.thinking, CallPhase.speaking),
      (CallPhase.thinking, CallPhase.listening),
      (CallPhase.thinking, CallPhase.idle),
      (CallPhase.thinking, CallPhase.paused),
      // Assistant's voice finishes and re-arms; end/pause.
      (CallPhase.speaking, CallPhase.listening),
      (CallPhase.speaking, CallPhase.idle),
      (CallPhase.speaking, CallPhase.paused),
      // resume(); end.
      (CallPhase.paused, CallPhase.listening),
      (CallPhase.paused, CallPhase.idle),
    ];

    for (final (from, to) in legal) {
      test('$from -> $to is legal', () {
        expect(isLegalCallPhaseTransition(from, to), isTrue);
      });
    }
  });

  group(
    'illegal half-duplex edges — would break the mic/TTS mutual exclusion',
    () {
      const illegal = <(CallPhase, CallPhase)>[
        // idle can only ever arm listening first — never straight to a speaking
        // reply or a transcribing/thinking phase with no turn armed.
        (CallPhase.idle, CallPhase.speaking),
        (CallPhase.idle, CallPhase.transcribing),
        (CallPhase.idle, CallPhase.thinking),
        (CallPhase.idle, CallPhase.paused),
        // speaking -> transcribing would mean a partial arrived while the
        // assistant's OWN voice was the audio source — exactly the echo this
        // half-duplex design exists to prevent.
        (CallPhase.speaking, CallPhase.transcribing),
        (CallPhase.speaking, CallPhase.thinking),
        // paused can only resume to listening or end — never jump straight into
        // the assistant speaking or the user mid-turn with no re-arm.
        (CallPhase.paused, CallPhase.speaking),
        (CallPhase.paused, CallPhase.transcribing),
        (CallPhase.paused, CallPhase.thinking),
        // thinking (waiting on the LLM) has no direct path back to
        // transcribing — the loop always returns to listening first.
        (CallPhase.thinking, CallPhase.transcribing),
      ];

      for (final (from, to) in illegal) {
        test('$from -> $to is illegal', () {
          expect(isLegalCallPhaseTransition(from, to), isFalse);
        });
      }
    },
  );

  test(
    'CallState.copyWith rejects an illegal transition via its debug assertion',
    () {
      const state = CallState(phase: CallPhase.speaking);
      expect(
        () => state.copyWith(phase: CallPhase.transcribing),
        throwsA(isA<AssertionError>()),
      );
    },
  );

  test('CallState.copyWith allows a legal transition', () {
    const state = CallState(phase: CallPhase.speaking);
    expect(() => state.copyWith(phase: CallPhase.listening), returnsNormally);
  });
}
