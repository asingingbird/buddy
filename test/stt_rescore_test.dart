import 'package:buddy/domain/speech/speech.dart';
import 'package:flutter_test/flutter_test.dart';

/// Re-decoding a finished utterance in one pass.
///
/// Streaming decodes phrase-by-phrase as silence arrives — that is what makes
/// text appear live — but each phrase is decoded without the context of its
/// neighbours. In Call that matters twice: the user cannot correct the
/// transcript by hand, and it doubles as the reference the pronunciation scorer
/// measures against, so a transcription error becomes a pronunciation "error".
///
/// These pin the event the Call controller relies on. What the controller
/// does with a reply (an empty or unchanged one ignored, a better one applied
/// and checked again) is tested on the real controller in
/// call_save_turn_audio_test, "the turn's one-pass re-decode".
void main() {
  test('a rescore result carries the id of the turn that asked', () {
    // Without this a late reply could overwrite a NEWER turn's transcript —
    // the user would watch an old sentence replace what they just said.
    const a = SttRescored('first utterance', 1);
    const b = SttRescored('second utterance', 2);

    expect(a.requestId, isNot(b.requestId));
    expect(a.text, 'first utterance');
  });

  test('it is an SttEvent, so every consumer must decide what to do with it', () {
    // Dart's sealed-class exhaustiveness is what forces each listener to handle
    // or explicitly ignore it, rather than silently dropping it.
    const SttEvent e = SttRescored('text', 1);

    final handled = switch (e) {
      SttRescored(:final text) => text,
      _ => 'unhandled',
    };
    expect(handled, 'text');
  });
}
