import 'package:buddy/services/ocr/layout_analyzer.dart';
import 'package:flutter_test/flutter_test.dart';

/// Review 2026-11-23: what the layout model's blocks hold.
void main() {
  LayoutBlock block(int cls, List<double> rect, [double score = 0.9]) =>
      LayoutBlock(cls: cls, score: score, rect: rect);

  group('dropNestedLayoutBlocks', () {
    test('a block inside another of its class goes; the larger stays', () {
      final outer = block(8, [0.05, 0.24, 0.86, 0.35]);
      final inner = block(8, [0.05, 0.24, 0.86, 0.11], 0.95);
      expect(dropNestedLayoutBlocks([inner, outer]), [outer]);
    });

    test('of a text block and a figure almost alike, the text stays', () {
      final figure = block(2, [0.146, 0.129, 0.82, 0.723], 0.95);
      final text = block(0, [0.147, 0.129, 0.813, 0.718], 0.6);
      expect(dropNestedLayoutBlocks([figure, text]), [text]);
    });

    test('a title inside a text block goes; a table keeps text inside it', () {
      final body = block(0, [0.05, 0.2, 0.9, 0.4]);
      final title = block(1, [0.05, 0.3, 0.9, 0.1]);
      expect(dropNestedLayoutBlocks([title, body]), [body]);
      final table = block(4, [0.1, 0.5, 0.8, 0.3], 0.5);
      final cell = block(0, [0.12, 0.55, 0.3, 0.05]);
      expect(dropNestedLayoutBlocks([cell, table]), [table]);
    });

    test('blocks that only touch or overlap a little both stay', () {
      final a = block(0, [0.1, 0.1, 0.8, 0.2]);
      final b = block(1, [0.1, 0.28, 0.8, 0.2]);
      expect(dropNestedLayoutBlocks([a, b]), [a, b]);
    });
  });

  group('layoutBlockContinued', () {
    const above = [0.1, 0.2, 0.6, 0.3];
    test('a line just under a block, across it, continues it', () {
      expect(layoutBlockContinued([0.1, 0.51, 0.4, 0.02], [above]), 0);
    });

    test('not one farther than its height below, beside it, or above it', () {
      expect(layoutBlockContinued([0.1, 0.53, 0.4, 0.02], [above]), -1);
      expect(layoutBlockContinued([0.75, 0.51, 0.2, 0.02], [above]), -1);
      expect(
        layoutBlockContinued([0.1, 0.17, 0.4, 0.02], [above]),
        -1,
        reason:
            'a sentence\'s end just over the next block stays with '
            'the lines above it',
      );
    });

    test('of two blocks above it, the nearer', () {
      const nearer = [0.1, 0.52, 0.6, 0.1];
      expect(layoutBlockContinued([0.1, 0.63, 0.4, 0.02], [above, nearer]), 1);
    });
  });
}
