import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_reading_order.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('confidence ordering is corrected before multi-column ordering', () {
    OcrLayoutRegion block(String id, List<double> rect) => OcrLayoutRegion(
      id: id,
      kind: OcrRegionKind.unknown,
      rect: rect,
      lineIds: const [],
      readingOrder: 0,
    );
    final result = orderOcrRegions([
      block('right bottom', const [0.6, 0.4, 0.3, 0.1]),
      block('heading', const [0.1, 0.05, 0.8, 0.1]),
      block('left bottom', const [0.1, 0.4, 0.3, 0.1]),
      block('right top', const [0.6, 0.2, 0.3, 0.1]),
      block('left top', const [0.1, 0.2, 0.3, 0.1]),
    ]);
    expect(result.map((region) => region.id), [
      'heading',
      'left top',
      'left bottom',
      'right top',
      'right bottom',
    ]);
  });
}
