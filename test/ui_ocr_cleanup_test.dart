import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ui_ocr_cleanup.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  OcrTextLine line(
    String id,
    String text,
    List<double> rect,
    int order, {
    String? regionId = 'r0',
    double confidence = 1,
  }) => OcrTextLine(
    id: id,
    text: text,
    rect: rect,
    readingOrder: order,
    estimatedLineHeight: rect[3],
    regionId: regionId,
    confidence: confidence,
  );

  OcrDocument document(List<OcrTextLine> lines) => OcrDocument(
    width: 1000,
    height: 1000,
    lines: lines,
    regions: [
      OcrLayoutRegion(
        id: 'r0',
        kind: OcrRegionKind.text,
        rect: const [0.05, 0.05, 0.9, 0.9],
        lineIds: [for (final l in lines) l.id],
        readingOrder: 0,
      ),
    ],
  );

  List<String> idsOf(OcrDocument d) => [for (final l in d.lines) l.id];

  // IMG-10 B (owner, 2026-11-22): a document's frames and rules are the
  // walls its translation stays inside; dropping lines keeps them.
  test('cleaning, and dropping unsure lines, keep the document\'s rules', () {
    final lines = document([
      line('l0', 'Continue', [0.10, 0.10, 0.20, 0.04], 0),
      line('l1', 'Continue', [0.101, 0.1005, 0.199, 0.0402], 1),
      line('l2', 'Cancel', [0.10, 0.20, 0.18, 0.04], 2, confidence: 0.2),
    ]);
    const rules = [
      [0.05, 0.3, 0.9, 0.004],
    ];
    final doc = OcrDocument(
      width: lines.width,
      height: lines.height,
      lines: lines.lines,
      regions: lines.regions,
      rules: rules,
    );
    final cleaned = UiOcrCleanup.clean(doc);
    expect(idsOf(cleaned), ['l0', 'l2']);
    expect(cleaned.rules, rules);
    final sure = doc.withoutLinesBelow(0.5);
    expect(idsOf(sure), ['l0', 'l1']);
    expect(sure.rules, rules);
  });

  group('UiOcrCleanup duplicate suppression', () {
    test('drops an exact duplicate detection of the same box', () {
      final doc = document([
        line('l0', 'Continue', [0.10, 0.10, 0.20, 0.04], 0),
        line('l1', 'Continue', [0.101, 0.1005, 0.199, 0.0402], 1),
        line('l2', 'Cancel', [0.10, 0.20, 0.18, 0.04], 2),
      ]);

      final cleaned = UiOcrCleanup.clean(doc);

      expect(idsOf(cleaned), ['l0', 'l2']);
      expect(cleaned.regions.single.lineIds, ['l0', 'l2']);
    });

    test('normalizes surrounding and repeated whitespace before comparing', () {
      final doc = document([
        line('l0', 'Save   changes', [0.10, 0.10, 0.30, 0.04], 0),
        line('l1', '  Save changes ', [0.102, 0.101, 0.298, 0.0402], 1),
      ]);

      expect(idsOf(UiOcrCleanup.clean(doc)), ['l0']);
    });

    test('keeps the higher-confidence duplicate regardless of order', () {
      final doc = document([
        line('l0', 'Continue', [0.10, 0.10, 0.20, 0.04], 0, confidence: 0.4),
        line(
          'l1',
          'Continue',
          [0.101, 0.1005, 0.199, 0.0405],
          1,
          confidence: 0.9,
        ),
      ]);

      expect(idsOf(UiOcrCleanup.clean(doc)), ['l1']);
    });

    test('falls back to the larger box when confidence is equal', () {
      final doc = document([
        line('l0', 'Continue', [0.10, 0.10, 0.20, 0.040], 0),
        line('l1', 'Continue', [0.099, 0.099, 0.215, 0.043], 1),
      ]);

      expect(idsOf(UiOcrCleanup.clean(doc)), ['l1']);
    });

    test('falls back to reading order when confidence and area are equal', () {
      final doc = document([
        line('l0', 'Continue', [0.10, 0.10, 0.20, 0.04], 0),
        line('l1', 'Continue', [0.1005, 0.1005, 0.20, 0.04], 1),
      ]);

      expect(idsOf(UiOcrCleanup.clean(doc)), ['l0']);
    });

    test('keeps repeated identical labels at different screen positions', () {
      final doc = document([
        line('l0', 'Edit', [0.10, 0.10, 0.10, 0.04], 0),
        line('l1', 'Edit', [0.10, 0.30, 0.10, 0.04], 1),
        line('l2', 'Edit', [0.70, 0.10, 0.10, 0.04], 2),
      ]);

      expect(idsOf(UiOcrCleanup.clean(doc)), ['l0', 'l1', 'l2']);
    });

    test('keeps slightly touching identical labels in a dense list', () {
      final doc = document([
        line('l0', 'Rename', [0.10, 0.100, 0.16, 0.040], 0),
        line('l1', 'Rename', [0.10, 0.138, 0.16, 0.040], 1),
      ]);

      expect(idsOf(UiOcrCleanup.clean(doc)), ['l0', 'l1']);
    });

    test('keeps overlapping detections with different text', () {
      final doc = document([
        line('l0', 'Download', [0.10, 0.10, 0.22, 0.04], 0),
        line('l1', 'Download now', [0.101, 0.1005, 0.219, 0.0402], 1),
      ]);

      expect(idsOf(UiOcrCleanup.clean(doc)), ['l0', 'l1']);
    });

    test('drops a nested duplicate fully contained in a larger box', () {
      final doc = document([
        line('l0', 'Settings', [0.10, 0.10, 0.20, 0.050], 0),
        line('l1', 'Settings', [0.115, 0.105, 0.170, 0.040], 1),
      ]);

      expect(idsOf(UiOcrCleanup.clean(doc)), ['l0']);
    });
  });

  group('UiOcrCleanup icon-noise rejection', () {
    OcrDocument withGlyph(String glyph, {List<double>? rect}) => document([
      line('l0', 'Downloads', [0.10, 0.10, 0.30, 0.040], 0),
      line('l1', 'Recent files', [0.10, 0.20, 0.30, 0.040], 1),
      line('l2', glyph, rect ?? const [0.88, 0.86, 0.022, 0.022], 2),
    ]);

    test('drops an isolated tiny geometric icon glyph', () {
      expect(idsOf(UiOcrCleanup.clean(withGlyph('★'))), ['l0', 'l1']);
      expect(idsOf(UiOcrCleanup.clean(withGlyph('□'))), ['l0', 'l1']);
      expect(idsOf(UiOcrCleanup.clean(withGlyph('▶'))), ['l0', 'l1']);
      expect(idsOf(UiOcrCleanup.clean(withGlyph('\u{f101}'))), ['l0', 'l1']);
    });

    test('keeps currency, percent and math symbols', () {
      for (final glyph in ['\$', '%', '+', '€', '¥', '=', '#']) {
        expect(idsOf(UiOcrCleanup.clean(withGlyph(glyph))), [
          'l0',
          'l1',
          'l2',
        ], reason: 'symbol $glyph carries meaning');
      }
    });

    test('keeps sentence punctuation captured as its own detection', () {
      for (final glyph in ['.', ':', '?', '!', '。']) {
        expect(idsOf(UiOcrCleanup.clean(withGlyph(glyph))), [
          'l0',
          'l1',
          'l2',
        ], reason: 'punctuation $glyph may belong to a label');
      }
    });

    test('keeps a tiny single-letter label', () {
      expect(idsOf(UiOcrCleanup.clean(withGlyph('A'))), ['l0', 'l1', 'l2']);
      expect(idsOf(UiOcrCleanup.clean(withGlyph('x'))), ['l0', 'l1', 'l2']);
    });

    test('keeps a tiny single digit', () {
      expect(idsOf(UiOcrCleanup.clean(withGlyph('7'))), ['l0', 'l1', 'l2']);
    });

    test('keeps a tiny single CJK rune', () {
      for (final glyph in ['设', '설', 'あ']) {
        expect(idsOf(UiOcrCleanup.clean(withGlyph(glyph))), ['l0', 'l1', 'l2']);
      }
    });

    test('keeps an icon glyph that sits next to related text', () {
      final doc = document([
        line('l0', '★', [0.100, 0.100, 0.022, 0.022], 0),
        line('l1', '4.5 rating', [0.130, 0.100, 0.150, 0.026], 1),
      ]);

      expect(idsOf(UiOcrCleanup.clean(doc)), ['l0', 'l1']);
    });

    test('keeps a large isolated symbol detection', () {
      expect(
        idsOf(
          UiOcrCleanup.clean(withGlyph('★', rect: [0.60, 0.60, 0.20, 0.2])),
        ),
        ['l0', 'l1', 'l2'],
      );
    });

    test('keeps multi-rune symbol runs', () {
      expect(idsOf(UiOcrCleanup.clean(withGlyph('★★'))), ['l0', 'l1', 'l2']);
      expect(idsOf(UiOcrCleanup.clean(withGlyph('→□'))), ['l0', 'l1', 'l2']);
    });
  });

  group('UiOcrCleanup preserves canonical text', () {
    test('keeps URLs, paths, code and numbers untouched', () {
      final texts = [
        'https://example.com/a_b?x=1',
        '/usr/local/bin/buddy',
        'C:\\Users\\me\\file.txt',
        'const x = foo(bar);',
        'gpt-4o-mini',
        '1,024.50',
        '12:30 PM',
      ];
      final lines = [
        for (var i = 0; i < texts.length; i++)
          line('l$i', texts[i], [0.10, 0.05 + i * 0.06, 0.60, 0.04], i),
      ];

      final cleaned = UiOcrCleanup.clean(document(lines));

      expect([for (final l in cleaned.lines) l.text], texts);
    });

    test('preserves ids, geometry, reading order and document size', () {
      final doc = document([
        line('l0', 'Alpha', [0.10, 0.10, 0.20, 0.04], 0),
        line('l1', 'Alpha', [0.101, 0.1005, 0.199, 0.0402], 1),
        line('l2', 'Beta', [0.10, 0.30, 0.20, 0.05], 2),
      ]);

      final cleaned = UiOcrCleanup.clean(doc);

      expect(cleaned.width, 1000);
      expect(cleaned.height, 1000);
      expect(idsOf(cleaned), ['l0', 'l2']);
      expect(cleaned.lines.last.readingOrder, 2);
      expect(cleaned.lines.last.rect, [0.10, 0.30, 0.20, 0.05]);
      expect(cleaned.lines.last.regionId, 'r0');
      expect(cleaned.lines.first.estimatedLineHeight, 0.04);
    });

    test('returns an empty document unchanged', () {
      final cleaned = UiOcrCleanup.clean(const OcrDocument.empty());
      expect(cleaned.lines, isEmpty);
      expect(cleaned.regions, isEmpty);
    });
  });

  group('UiOcrCleanup region bookkeeping', () {
    test('omits a region whose only line was dropped', () {
      final doc = OcrDocument(
        width: 1000,
        height: 1000,
        lines: [
          line('l0', 'Downloads', [0.10, 0.10, 0.30, 0.04], 0),
          line('l1', '★', [0.88, 0.86, 0.022, 0.022], 1, regionId: 'r1'),
        ],
        regions: const [
          OcrLayoutRegion(
            id: 'r0',
            kind: OcrRegionKind.text,
            rect: [0.05, 0.05, 0.5, 0.2],
            lineIds: ['l0'],
            readingOrder: 0,
          ),
          OcrLayoutRegion(
            id: 'r1',
            kind: OcrRegionKind.unknown,
            rect: [0.85, 0.84, 0.1, 0.06],
            lineIds: ['l1'],
            readingOrder: 1,
          ),
        ],
      );

      final cleaned = UiOcrCleanup.clean(doc);

      expect(idsOf(cleaned), ['l0']);
      expect([for (final r in cleaned.regions) r.id], ['r0']);
      expect(cleaned.regions.single.rect, [0.05, 0.05, 0.5, 0.2]);
      expect(cleaned.regions.single.readingOrder, 0);
    });

    test('tolerates a region referencing an unknown line id', () {
      final doc = OcrDocument(
        width: 1000,
        height: 1000,
        lines: [
          line('l0', 'Downloads', [0.10, 0.10, 0.30, 0.04], 0),
        ],
        regions: const [
          OcrLayoutRegion(
            id: 'r0',
            kind: OcrRegionKind.text,
            rect: [0.05, 0.05, 0.5, 0.2],
            lineIds: ['l0', 'ghost'],
            readingOrder: 0,
          ),
        ],
      );

      final cleaned = UiOcrCleanup.clean(doc);

      expect(idsOf(cleaned), ['l0']);
      expect(cleaned.regions.single.lineIds, ['l0']);
    });

    test('keeps a line that no region references', () {
      final doc = OcrDocument(
        width: 1000,
        height: 1000,
        lines: [
          line('l0', 'Downloads', [0.10, 0.10, 0.30, 0.04], 0, regionId: null),
        ],
        regions: const [],
      );

      final cleaned = UiOcrCleanup.clean(doc);

      expect(idsOf(cleaned), ['l0']);
      expect(cleaned.lines.single.regionId, isNull);
      expect(cleaned.regions, isEmpty);
    });

    test('drops a duplicate line id from every region that lists it', () {
      final doc = OcrDocument(
        width: 1000,
        height: 1000,
        lines: [
          line('l0', 'Alpha', [0.10, 0.10, 0.20, 0.04], 0),
          line('l1', 'Alpha', [0.101, 0.1005, 0.199, 0.0402], 1),
        ],
        regions: const [
          OcrLayoutRegion(
            id: 'r0',
            kind: OcrRegionKind.text,
            rect: [0.05, 0.05, 0.5, 0.2],
            lineIds: ['l0', 'l1'],
            readingOrder: 0,
          ),
          OcrLayoutRegion(
            id: 'r1',
            kind: OcrRegionKind.unknown,
            rect: [0.05, 0.05, 0.5, 0.2],
            lineIds: ['l1'],
            readingOrder: 1,
          ),
        ],
      );

      final cleaned = UiOcrCleanup.clean(doc);

      expect(idsOf(cleaned), ['l0']);
      expect([for (final r in cleaned.regions) r.id], ['r0']);
      expect(cleaned.regions.single.lineIds, ['l0']);
    });
  });
}
