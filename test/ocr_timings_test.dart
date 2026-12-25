import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ui_ocr_cleanup.dart';
import 'package:flutter_test/flutter_test.dart';

/// Per-stage OCR timings travel with the document from the worker to the
/// log (design §5.1.1): durations and counts only, never text.
void main() {
  test('describe names every stage', () {
    expect(
      const OcrTimings(
        decodeMs: 12,
        detectMs: 30,
        recognizeMs: 400,
        layoutMs: 9,
        lines: 7,
      ).describe(),
      'decode 12 ms, detect 30 ms, recognize 400 ms (7 lines), layout 9 ms',
    );
  });

  test('a document without timings reports zeros', () {
    expect(
      const OcrDocument.empty().timings.describe(),
      'decode 0 ms, detect 0 ms, recognize 0 ms (0 lines), layout 0 ms',
    );
  });

  test('cleanup keeps the timings', () {
    const line = OcrTextLine(
      id: 'l0',
      text: 'Settings',
      rect: [0.1, 0.1, 0.3, 0.05],
      readingOrder: 0,
      estimatedLineHeight: 0.05,
      regionId: 'r0',
    );
    // A duplicate of the same text in the same place, so cleanup rebuilds the
    // document rather than handing back the one it was given.
    const twin = OcrTextLine(
      id: 'l1',
      text: 'Settings',
      rect: [0.1, 0.1, 0.3, 0.05],
      readingOrder: 1,
      estimatedLineHeight: 0.05,
      regionId: 'r0',
    );
    const document = OcrDocument(
      width: 100,
      height: 100,
      lines: [line, twin],
      regions: [
        OcrLayoutRegion(
          id: 'r0',
          kind: OcrRegionKind.text,
          rect: [0.1, 0.1, 0.3, 0.05],
          lineIds: ['l0', 'l1'],
          readingOrder: 0,
        ),
      ],
      timings: OcrTimings(
        decodeMs: 3,
        detectMs: 5,
        recognizeMs: 8,
        layoutMs: 2,
        lines: 2,
      ),
    );
    final cleaned = UiOcrCleanup.clean(document);
    expect(cleaned.lines, hasLength(1), reason: 'the twin is dropped');
    expect(
      cleaned.timings.describe(),
      'decode 3 ms, detect 5 ms, recognize 8 ms (2 lines), layout 2 ms',
    );
  });
}
