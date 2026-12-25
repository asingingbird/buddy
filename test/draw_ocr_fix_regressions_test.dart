import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/services/ocr/ocr_strips.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final width in [1, 48, 64, 65, 1080]) {
    test('OCR strips advance and cover a tall $width px source', () {
      final height = width * 8 + 17;
      final strips = ocrStrips(width, height).toList();
      expect(strips.length, lessThanOrEqualTo(height));
      expect(strips.first.top, 0);
      var covered = 0;
      var previousTop = -1;
      for (final strip in strips) {
        expect(strip.top, greaterThan(previousTop));
        expect(strip.top, lessThanOrEqualTo(covered));
        expect(strip.height, greaterThan(0));
        expect(strip.top + strip.height, lessThanOrEqualTo(height));
        covered = strip.top + strip.height;
        previousTop = strip.top;
      }
      expect(covered, height);
      expect(
        ocrStrips(100, 300).last.top + ocrStrips(100, 300).last.height,
        300,
      );
    });
  }
  test(
    'partial translation failure persists its count without localized text',
    () {
      const entry = ImageEntry(
        id: 'image',
        batchesFailed: 2,
        error: 'Old localized partial warning',
      );
      final restored = ImageEntry.fromJson(entry.toJson());
      expect(restored.batchesFailed, 2);
      expect(restored.error, isNull);
      expect(entry.toJson(), isNot(contains('error')));
    },
  );
}
