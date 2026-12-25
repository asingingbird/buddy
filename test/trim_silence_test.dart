import 'dart:math' as math;
import 'dart:typed_data';

import 'package:buddy/features/call/trim_silence.dart';
import 'package:flutter_test/flutter_test.dart';

/// Dropping the dead air in front of a captured turn.
///
/// Capture begins when the user taps the mic; speech begins when they do. The
/// gap between made a replay open on silence and gave the scorer a clip whose
/// duration was mostly nothing.
void main() {
  const rate = 16000;

  /// [ms] of near-silence: a low-level hiss, as a real room has.
  List<int> silence(int ms, {int amplitude = 40}) {
    final rnd = math.Random(7);
    final samples = rate * ms ~/ 1000;
    final out = <int>[];
    for (var i = 0; i < samples; i++) {
      out.add(rnd.nextInt(amplitude * 2) - amplitude);
    }
    return out;
  }

  /// [ms] of speech-like signal: a loud 200 Hz tone.
  List<int> speech(int ms, {int amplitude = 9000}) {
    final samples = rate * ms ~/ 1000;
    final out = <int>[];
    for (var i = 0; i < samples; i++) {
      out.add((amplitude * math.sin(2 * math.pi * 200 * i / rate)).round());
    }
    return out;
  }

  Uint8List pcm(List<int> samples) {
    final b = Int16List.fromList(samples);
    return Uint8List.view(b.buffer);
  }

  int msOf(Uint8List bytes) => (bytes.lengthInBytes ~/ 2) * 1000 ~/ rate;

  test('a long lead-in is removed', () {
    // The reported case: two seconds of nothing, then a word.
    final clip = pcm([...silence(2000), ...speech(800)]);

    final out = trimSilence(clip);

    expect(
      msOf(out),
      lessThan(1100),
      reason: 'the two seconds of dead air are still in there',
    );
    expect(
      msOf(out),
      greaterThanOrEqualTo(800),
      reason: 'the speech itself must survive intact',
    );
  });

  test('trailing silence is removed too', () {
    final clip = pcm([...speech(600), ...silence(2000)]);

    expect(msOf(trimSilence(clip)), lessThan(1000));
  });

  test('silence on both sides is removed, speech kept', () {
    final clip = pcm([...silence(1500), ...speech(700), ...silence(1500)]);

    final ms = msOf(trimSilence(clip));
    expect(ms, greaterThanOrEqualTo(700));
    expect(ms, lessThan(1200));
  });

  test('a little room tone is kept, so the clip does not start mid-word', () {
    final clip = pcm([...silence(1000), ...speech(500)]);

    // Strictly longer than the speech alone: the pad is deliberate.
    expect(msOf(trimSilence(clip)), greaterThan(500));
  });

  test('a pause mid-sentence is NOT cut out', () {
    // Only the ends are trimmed; removing an internal pause would change how
    // the utterance sounds and make the recording misrepresent the speaker.
    final clip = pcm([
      ...silence(800),
      ...speech(400),
      ...silence(300), // a breath between words
      ...speech(400),
    ]);

    final ms = msOf(trimSilence(clip));
    expect(
      ms,
      greaterThanOrEqualTo(1100),
      reason: 'speech + the internal pause must all remain',
    );
  });

  test('a clip that is already tight is returned unchanged', () {
    final clip = pcm(speech(700));

    expect(trimSilence(clip).lengthInBytes, clip.lengthInBytes);
  });

  group('never destroys a recording', () {
    test('all-silence input is returned as-is', () {
      // Keeping a quiet recording beats handing back nothing.
      final clip = pcm(silence(1500));
      expect(trimSilence(clip).lengthInBytes, clip.lengthInBytes);
    });

    test('a very quiet speaker is not mistaken for silence', () {
      // 3x a near-zero floor is still near-zero, which is what the absolute
      // minimum threshold guards against.
      final clip = pcm([
        ...silence(800, amplitude: 5),
        ...speech(600, amplitude: 400),
      ]);

      final out = trimSilence(clip);
      expect(out.lengthInBytes, greaterThan(0));
      expect(
        msOf(out),
        greaterThanOrEqualTo(600),
        reason: 'the quiet speech must survive',
      );
    });

    test('empty and tiny input do not throw', () {
      expect(trimSilence(Uint8List(0)).lengthInBytes, 0);
      expect(() => trimSilence(Uint8List(2)), returnsNormally);
      expect(() => trimSilence(pcm(speech(5))), returnsNormally);
    });
  });

  test('the output stays sample-aligned', () {
    // An odd byte count would shift every sample by one byte and turn the clip
    // into noise.
    final clip = pcm([...silence(900), ...speech(600), ...silence(900)]);

    expect(trimSilence(clip).lengthInBytes.isEven, isTrue);
  });
}
