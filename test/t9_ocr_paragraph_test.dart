import 'dart:typed_data';

import 'package:buddy/services/ocr/ocr_line_join.dart';
import 'package:buddy/services/ocr/ocr_postprocess.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final fixture in [
    (['一起去公园', '散步吧。'], '一起去公园散步吧。'),
    (['日本語の', '文章です。'], '日本語の文章です。'),
    (['transla-', 'tion works'], 'translation works'),
  ]) {
    test('joins recognized lines ${fixture.$2}', () {
      expect(joinOcrLines(fixture.$1), fixture.$2);
    });
  }

  test('postprocessors read typed buffers without mutating them', () {
    final logits = Float32List.fromList([0, 1, 0, 1, 0, 0, 0, 0, 1]);
    final probabilities = Float32List.fromList([0, 1, 1, 0, 1, 1]);
    final before = logits.toList();
    final mapBefore = probabilities.toList();

    final text = ctcDecode(logits, 3, 3, ['<blank>', 'a', 'b']);
    final boxes = dbBoxes(probabilities, 3, 2, minArea: 1);

    expect(text, 'ab');
    expect(boxes.map((b) => [b.left, b.top, b.right, b.bottom]), [
      [1, 0, 2, 1],
    ]);
    expect(logits, before);
    expect(probabilities, mapBefore);
  });
}
