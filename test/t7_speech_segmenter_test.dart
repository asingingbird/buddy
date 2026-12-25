import 'package:buddy/services/speech/tts_segmenter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('packs Chinese sentences at punctuation without whitespace', () {
    const text = '今天是个好天气。我们一起去公园！你想去吗？';
    final segments = segmentForSpeech(text, maxSegmentChars: 12);
    expect(segments, ['今天是个好天气。', '我们一起去公园！', '你想去吗？']);
  });

  test('packs Japanese sentences while keeping punctuation', () {
    const text = '今日はいい天気です。公園へ行きましょう！どうですか？';
    final segments = segmentForSpeech(text, maxSegmentChars: 12);
    expect(segments, ['今日はいい天気です。', '公園へ行きましょう！', 'どうですか？']);
  });
}
