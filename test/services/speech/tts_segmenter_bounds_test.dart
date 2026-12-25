import 'package:buddy/services/speech/tts_segmenter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('hard-wraps unspaced CJK so every synth request stays bounded', () {
    final text = List<String>.filled(80, '这是没有空格的长句').join();
    const cap = 37;
    final segments = segmentForSpeech(text, maxSegmentChars: cap);

    expect(segments.length, greaterThan(1));
    expect(segments.join(), text);
    for (final segment in segments) {
      expect(segment.length, lessThanOrEqualTo(cap));
      expect(segment, isNotEmpty);
    }
  });

  test('rejects a non-positive synth request cap', () {
    expect(
      () => segmentForSpeech('hello', maxSegmentChars: 0),
      throwsArgumentError,
    );
  });
}
