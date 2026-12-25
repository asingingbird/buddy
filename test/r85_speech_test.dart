import 'package:buddy/services/speech/tts_segmenter.dart';
import 'package:flutter_test/flutter_test.dart';

/// SPEECH-43 line 1: an emoji drawn in colour ends in VS16 (U+FE0F), a
/// combining mark, so a * after one counted as inside a word and was sent to
/// the voice once the emoji was stripped ("❤️*a" sent "*a"). A * stays only
/// after a letter or digit, with any marks on it, as SPEECH-41.3 A has it.
void main() {
  group('SPEECH-43 line 1: a * after an emoji', () {
    test('is dropped, as after any other symbol', () {
      for (final (text, spoken) in [
        ('❤️*a', 'a'),
        ('❤️**Great**', 'Great'),
        ('Done ✔️*nice', 'Done nice'),
        ('☺️*smile*', 'smile'),
      ]) {
        expect(sanitizeForSpeech(text), spoken, reason: text);
      }
    });

    test('after a keycap, a digit with its marks, stays as before', () {
      expect(sanitizeForSpeech('1️⃣*a'), '1⃣*a');
    });

    test('inside a word, with or without marks, it stays as before', () {
      for (final (text, spoken) in [
        ('a*b', 'a*b'),
        ('é*b', 'é*b'),
        ('é*b', 'é*b'),
        ('का*ख', 'का*ख'),
        ('имя*файла', 'имя*файла'),
        ('5*3', '5 × 3'),
        ('2*x', '2*x'),
      ]) {
        expect(sanitizeForSpeech(text), spoken, reason: text);
      }
    });

    test('a long run of marks is not searched again at each of them', () {
      // Chinese, so the hardening keeps it whole, with 40,000 marks before a
      // star: looking back over the marks from every one of them took
      // seconds; from the star alone it takes milliseconds.
      final text = '${'中' * 50000}${'\u0301' * 40000}*文';
      final clock = Stopwatch()..start();
      final spoken = sanitizeForSpeech(text);
      clock.stop();
      expect(spoken, endsWith('\u0301*文'), reason: 'inside a word: kept');
      expect(clock.elapsedMilliseconds, lessThan(2000));
    });
  });
}
