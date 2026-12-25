import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_text_group.dart';
import 'package:buddy/services/ocr/ocr_text_role.dart';
import 'package:flutter_test/flutter_test.dart';

/// How each unit the translation model returns is classified for drawing
/// (design §5.11): the model decides which lines are one unit, then
/// [ocrUnitGroup] classifies it on its own text and lines.
void main() {
  OcrTextLine line(
    String id,
    String text,
    List<double> rect,
    int order, {
    String regionId = 'r0',
  }) => OcrTextLine(
    id: id,
    text: text,
    rect: rect,
    readingOrder: order,
    estimatedLineHeight: rect[3],
    regionId: regionId,
  );

  OcrLayoutRegion region(
    String id,
    List<double> rect,
    List<String> lineIds,
    int order, {
    OcrRegionKind kind = OcrRegionKind.text,
  }) => OcrLayoutRegion(
    id: id,
    kind: kind,
    rect: rect,
    lineIds: lineIds,
    readingOrder: order,
  );

  OcrDocument multiRegion(
    List<OcrTextLine> lines,
    List<OcrLayoutRegion> regions,
  ) => OcrDocument(width: 1000, height: 1000, lines: lines, regions: regions);

  OcrDocument document(
    List<OcrTextLine> lines, {
    OcrRegionKind kind = OcrRegionKind.text,
  }) => multiRegion(lines, [
    region(
      'r0',
      const [0.08, 0.05, 0.84, 0.8],
      [for (final l in lines) l.id],
      0,
      kind: kind,
    ),
  ]);

  /// The units of [doc] as the model would return them, by line ids.
  List<OcrTextGroup> unitsOf(OcrDocument doc, List<List<String>> units) {
    final lines = {for (final l in doc.lines) l.id: l};
    final regions = {for (final r in doc.regions) r.id: r};
    return [
      for (final (k, ids) in units.indexed)
        ocrUnitGroup('u$k', [
          for (final id in ids) lines[id]!,
        ], regions[lines[ids.first]!.regionId]!),
    ];
  }

  group('roles', () {
    test('classifies stacked short menu items as labels', () {
      final lines = [
        line('l0', 'Settings', [0.06, 0.20, 0.14, 0.05], 0),
        line('l1', 'Account', [0.06, 0.28, 0.14, 0.05], 1),
        line('l2', 'Devices', [0.06, 0.36, 0.14, 0.05], 2),
      ];
      final doc = multiRegion(lines, [
        region(
          'r0',
          const [0.05, 0.18, 0.20, 0.25],
          const ['l0', 'l1', 'l2'],
          0,
        ),
      ]);
      final groups = unitsOf(doc, [
        ['l0'],
        ['l1'],
        ['l2'],
      ]);
      expect(groups.map((g) => g.role), everyElement(OcrTextRole.label));
    });

    test('classifies an isolated short control as a button', () {
      final lines = [
        line(
          'p0',
          'The service is available',
          [0.1, 0.1, 0.75, 0.06],
          0,
          regionId: 'rp',
        ),
        line(
          'p1',
          'in selected countries only.',
          [0.1, 0.18, 0.70, 0.06],
          1,
          regionId: 'rp',
        ),
        line('b0', 'Save', [0.70, 0.86, 0.12, 0.05], 2, regionId: 'rb'),
      ];
      final doc = multiRegion(lines, [
        region('rp', const [0.08, 0.05, 0.84, 0.30], const ['p0', 'p1'], 0),
        region('rb', const [0.68, 0.85, 0.16, 0.07], const ['b0'], 1),
      ]);

      final groups = unitsOf(doc, [
        ['p0', 'p1'],
        ['b0'],
      ]);
      expect(groups.first.role, OcrTextRole.paragraph);
      expect(groups.last.sourceText, 'Save');
      expect(groups.last.role, OcrTextRole.button);
    });

    test('keeps a wrapped caption in a tight control region as a button', () {
      final lines = [
        line('b0', 'Save all', [0.41, 0.80, 0.18, 0.04], 0, regionId: 'rb'),
        line('b1', 'changes', [0.45, 0.845, 0.10, 0.04], 1, regionId: 'rb'),
      ];
      final doc = multiRegion(lines, [
        region(
          'rb',
          const [0.39, 0.78, 0.22, 0.12],
          const ['b0', 'b1'],
          0,
          kind: OcrRegionKind.title,
        ),
      ]);

      final groups = unitsOf(doc, [
        ['b0', 'b1'],
      ]);

      expect(groups.single.sourceText, 'Save all changes');
      expect(groups.single.role, OcrTextRole.button);
    });

    test(
      'classifies timestamps, sizes, ratios and percentages as metadata',
      () {
        final lines = [
          line('m0', '12:34', [0.72, 0.12, 0.08, 0.04], 0, regionId: 'rm'),
          line('m1', '3.2 MB', [0.72, 0.20, 0.10, 0.04], 1, regionId: 'rm'),
          line('m2', '99%', [0.72, 0.28, 0.07, 0.04], 2, regionId: 'rm'),
          line('m3', '2026-08-04', [0.72, 0.36, 0.14, 0.04], 3, regionId: 'rm'),
          line('m4', '3 / 10', [0.72, 0.44, 0.09, 0.04], 4, regionId: 'rm'),
        ];
        final doc = multiRegion(lines, [
          region(
            'rm',
            const [0.70, 0.10, 0.25, 0.40],
            const ['m0', 'm1', 'm2', 'm3', 'm4'],
            0,
          ),
        ]);

        final groups = unitsOf(doc, [
          for (var i = 0; i < 5; i++) ['m$i'],
        ]);
        expect(groups.map((g) => g.role), everyElement(OcrTextRole.metadata));
      },
    );

    test('classifies URLs, paths and code as code', () {
      final lines = [
        line(
          'c0',
          'https://example.com/a/b',
          [0.1, 0.52, 0.60, 0.04],
          0,
          regionId: 'rc',
        ),
        line(
          'c1',
          '/usr/local/bin/buddy',
          [0.1, 0.60, 0.58, 0.04],
          1,
          regionId: 'rc',
        ),
        line(
          'c2',
          'const x = foo(bar);',
          [0.1, 0.68, 0.58, 0.04],
          2,
          regionId: 'rc',
        ),
        line(
          'c3',
          'lib/services/ocr_engine.dart',
          [0.1, 0.76, 0.58, 0.04],
          3,
          regionId: 'rc',
        ),
      ];
      final doc = multiRegion(lines, [
        region(
          'rc',
          const [0.08, 0.50, 0.84, 0.32],
          const ['c0', 'c1', 'c2', 'c3'],
          0,
        ),
      ]);

      final groups = unitsOf(doc, [
        for (var i = 0; i < 4; i++) ['c$i'],
      ]);
      expect(groups.map((g) => g.role), everyElement(OcrTextRole.code));
    });

    test('recognizes grouped currency and suffix amounts as metadata', () {
      expect(isOcrMetadataText(r'$1,234.56'), isTrue);
      expect(isOcrMetadataText('1,234.56 USD'), isTrue);
      expect(isOcrMetadataText('1 234 EUR'), isTrue);
    });

    test('uses structural code cues without classifying ordinary UI text', () {
      expect(isOcrCodeText(r'Price $12.99'), isFalse);
      expect(isOcrCodeText('Total = 10'), isFalse);
      expect(isOcrCodeText('Copy => Paste'), isFalse);
      expect(isOcrCodeText('https://example.com/a'), isTrue);
      expect(isOcrCodeText('/usr/local/bin/buddy'), isTrue);
      expect(isOcrCodeText('foo.bar(baz)'), isTrue);
    });

    // Review 2026-11-23: a date read as a path, a sum as code.
    test('dates, fractions and sums are no code', () {
      for (final text in ['2026/11/23', '11/23/2026', '3/4', '1.5/2']) {
        expect(isOcrCodeText(text), isFalse, reason: text);
      }
      expect(isOcrMetadataText('2026/11/23'), isTrue);
      expect(isOcrCodeText(r'$3.50 + $2.80 = $6.30'), isFalse);
      expect(isOcrCodeText(r'echo ${HOME} $PATH'), isTrue);
      expect(isOcrCodeText(r'x = $value;'), isTrue);
    });

    test(
      'classifies wrapped CJK prose as a paragraph, joined without spaces',
      () {
        final lines = [
          line('z0', '图像翻译功能现已可用，支持多种语言的', [0.1, 0.10, 0.80, 0.06], 0),
          line('z1', '实时识别与翻译处理。', [0.1, 0.17, 0.50, 0.06], 1),
        ];
        final groups = unitsOf(document(lines), [
          ['z0', 'z1'],
        ]);
        expect(groups.single.role, OcrTextRole.paragraph);
        expect(groups.single.sourceText, '图像翻译功能现已可用，支持多种语言的实时识别与翻译处理。');
      },
    );

    test('keeps short CJK labels separate and labeled', () {
      final lines = [
        line('z0', '设置', [0.06, 0.20, 0.12, 0.05], 0),
        line('z1', '账户', [0.06, 0.28, 0.12, 0.05], 1),
        line('z2', '通知', [0.06, 0.36, 0.12, 0.05], 2),
      ];
      final groups = unitsOf(document(lines), [
        ['z0'],
        ['z1'],
        ['z2'],
      ]);
      expect(groups.map((g) => g.role), everyElement(OcrTextRole.label));
    });
  });

  group('joinOcrLines', () {
    test('does not inject spaces at CJK line breaks', () {
      expect(joinOcrLines(['图像翻译', '功能']), '图像翻译功能');
    });

    test('removes a soft line-break hyphen', () {
      expect(joinOcrLines(['inter-', 'national']), 'international');
      expect(joinOcrLines(['Straßen-', 'übergang']), 'Straßenübergang');
      expect(joinOcrLines(['Grö-', 'ße']), 'Größe');
    });

    // Review 2026-11-23.
    test('joins Korean with a space, as it is written between words', () {
      expect(joinOcrLines(['날씨가', '좋습니다']), '날씨가 좋습니다');
    });

    test('sets CJK punctuation and full-width forms without a space', () {
      expect(joinOcrLines(['会议结束。', '2024年再见']), '会议结束。2024年再见');
      expect(joinOcrLines(['价格：', '１２元']), '价格：１２元');
    });
  });
}
