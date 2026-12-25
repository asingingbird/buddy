import 'dart:convert';

import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_text_role.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('TranslationEntry JSON (history persistence)', () {
    test('round-trips source + translation', () {
      const e = TranslationEntry(
        id: '42',
        source: 'Hello',
        translation: '你好',
        phase: TranslatePhase.done,
      );
      final restored = TranslationEntry.fromJson(e.toJson());
      expect(restored.id, '42');
      expect(restored.source, 'Hello');
      expect(restored.translation, '你好');
      // Transient phase is dropped — a restored entry is never mid-flight.
      expect(restored.phase, TranslatePhase.idle);
    });

    test('a full history list survives encode → decode', () {
      final list = [
        const TranslationEntry(id: '1', source: 'a', translation: 'A'),
        const TranslationEntry(id: '2', source: 'b', translation: 'B'),
      ];
      final json = jsonEncode([for (final e in list) e.toJson()]);
      final back = (jsonDecode(json) as List)
          .map(
            (e) =>
                TranslationEntry.fromJson((e as Map).cast<String, dynamic>()),
          )
          .toList();
      expect(back.map((e) => e.id).toList(), ['1', '2']);
      expect(back.map((e) => e.translation).toList(), ['A', 'B']);
    });

    test('tolerates missing fields', () {
      final e = TranslationEntry.fromJson(const {'id': 'x'});
      expect(e.id, 'x');
      expect(e.source, '');
      expect(e.translation, '');
    });
  });

  group('OcrBox JSON', () {
    test('round-trips box, child lines, style, src, and tgt', () {
      const b = OcrBox(
        box: [0.1, 0.2, 0.3, 0.4],
        sourceBoxes: [
          [0.1, 0.2, 0.3, 0.1],
          [0.1, 0.35, 0.25, 0.1],
        ],
        lineHeight: 0.1,
        rtl: true,
        src: 'hi',
        tgt: '你好',
      );
      final r = OcrBox.fromJson(b.toJson());
      expect(r.box, [0.1, 0.2, 0.3, 0.4]);
      expect(r.sourceBoxes, hasLength(2));
      expect(r.lineHeight, 0.1);
      expect(r.rtl, isTrue);
      expect(r.src, 'hi');
      expect(r.tgt, '你好');
      expect(r.x, 0.1);
      expect(r.h, 0.4);
    });

    test('malformed optional fields default without losing valid geometry', () {
      final r = OcrBox.fromJson({
        'b': [0.1, 0.2, 0.3, 0.4],
        's': 12,
        't': false,
        'lh': double.infinity,
        'rtl': 'yes',
        'role': 7,
        'sb': [
          [0.1, 0.2, 0.3, 0.1],
          'corrupt',
        ],
      });

      expect(r.box, [0.1, 0.2, 0.3, 0.4]);
      expect(r.src, '');
      expect(r.tgt, '');
      expect(r.lineHeight, 0);
      expect(r.rtl, isFalse);
      expect(r.role, OcrTextRole.paragraph);
      expect(r.sourceBoxes, [
        [0.1, 0.2, 0.3, 0.1],
      ]);
    });
  });

  group('compact image history (review 2026-11-23)', () {
    // Full-precision lines, as OCR gives them.
    const lines = [
      [0.14357142857142857, 0.13, 0.5, 0.0641234567],
      [0.14214285714285715, 0.178, 0.40714285714285714, 0.055],
      [0.6, 0.5, 0.2, 0.04],
    ];
    OcrBox unit(List<List<double>> sources, String tgt, {List<double>? box}) =>
        OcrBox(
          box: box ?? unionOcrRects(sources),
          sourceBoxes: sources,
          lineHeight: 0.023624303488704795,
          src: 'source',
          tgt: tgt,
        );

    test('coordinates to 5 decimals, lines by index, and no box or text a '
        'restart rebuilds', () {
      final e = ImageEntry(
        id: 'p',
        attachmentId: 'a',
        phase: TranslatePhase.done,
        boxes: [
          unit([lines[0], lines[1]], 'Eins'),
          unit([lines[2]], 'Zwei'),
        ],
        obstacles: lines,
        resultText: 'Eins\nZwei',
      );
      final j = e.toJson();
      expect(j.containsKey('txt'), isFalse);
      expect((j['obstacles'] as List).first, [0.14357, 0.13, 0.5, 0.06412]);
      final first = (j['boxes'] as List).first as Map<String, dynamic>;
      expect(first['si'], [0, 1]);
      expect(first.containsKey('sb'), isFalse);
      expect(first.containsKey('b'), isFalse);
      expect(first['lh'], 0.02362);

      final back = ImageEntry.fromJson(
        jsonDecode(jsonEncode(j)) as Map<String, dynamic>,
      );
      expect(back.resultText, 'Eins\nZwei');
      expect(back.boxes.first.sourceBoxes, [
        [0.14357, 0.13, 0.5, 0.06412],
        [0.14214, 0.178, 0.40714, 0.055],
      ]);
      expect(back.boxes.first.box, unionOcrRects(back.boxes.first.sourceBoxes));
      expect(back.boxes.last.sourceBoxes, [
        [0.6, 0.5, 0.2, 0.04],
      ]);
    });

    test('what a restart cannot rebuild is kept: a box not its lines\' '
        'union, lines not among the obstacles, other text', () {
      final e = ImageEntry(
        id: 'p',
        attachmentId: 'a',
        phase: TranslatePhase.done,
        boxes: [
          unit([lines[0]], 'Eins', box: const [0.1, 0.1, 0.6, 0.1]),
          unit(const [
            [0.3, 0.3, 0.1, 0.05],
          ], 'Zwei'),
        ],
        obstacles: lines,
        resultText: 'Something else',
      );
      final j = e.toJson();
      expect(j['txt'], 'Something else');
      final boxes = (j['boxes'] as List).cast<Map<String, dynamic>>();
      expect(boxes.first['b'], [0.1, 0.1, 0.6, 0.1]);
      expect(boxes.last['sb'], [
        [0.3, 0.3, 0.1, 0.05],
      ]);
      final back = ImageEntry.fromJson(
        jsonDecode(jsonEncode(j)) as Map<String, dynamic>,
      );
      expect(back.boxes.first.box, [0.1, 0.1, 0.6, 0.1]);
      expect(back.boxes.last.sourceBoxes, [
        [0.3, 0.3, 0.1, 0.05],
      ]);
      expect(back.resultText, 'Something else');
    });

    test('a picture of 30 paragraphs is kept in less than half the space', () {
      final all = [
        for (var i = 0; i < 90; i++)
          [
            0.1 + i / 997,
            0.01 + i / 101,
            0.7 + i / 3001,
            0.0123456789 + i / 99991,
          ],
      ];
      final boxes = [
        for (var u = 0; u < 30; u++)
          unit(all.sublist(u * 3, u * 3 + 3), 'Übersetzung Nummer $u'),
      ];
      final e = ImageEntry(
        id: 'p',
        attachmentId: 'a',
        phase: TranslatePhase.done,
        boxes: boxes,
        obstacles: all,
        resultText: boxes.map((b) => b.tgt).join('\n'),
      );
      // As history kept it before.
      final before = jsonEncode({
        'id': 'p',
        'v': 2,
        'att': 'a',
        'boxes': [
          for (final b in boxes)
            {
              'b': b.box,
              's': b.src,
              't': b.tgt,
              'sb': b.sourceBoxes,
              'lh': b.lineHeight,
            },
        ],
        'obstacles': all,
        'txt': e.resultText,
        'batchesFailed': 0,
      });
      expect(jsonEncode(e.toJson()).length, lessThan(before.length / 2));
    });
  });

  group('ImageEntry JSON (image history persistence)', () {
    test('round-trips attachment id, boxes, and result text', () {
      const e = ImageEntry(
        id: 'img1',
        attachmentId: 'att-42',
        boxes: [
          OcrBox(box: [0, 0, 0.5, 0.1], src: 'a', tgt: 'A'),
        ],
        obstacles: [
          [0, 0, 0.5, 0.1],
          [0.6, 0, 0.2, 0.1],
        ],
        resultText: 'A',
        phase: TranslatePhase.done,
      );
      final r = ImageEntry.fromJson(e.toJson());
      expect(r.id, 'img1');
      expect(r.attachmentId, 'att-42');
      expect(r.boxes.length, 1);
      expect(r.boxes.first.tgt, 'A');
      expect(r.obstacles, hasLength(2));
      expect(r.resultText, 'A');
      // Transient phase resets on restore.
      expect(r.phase, TranslatePhase.idle);
    });

    test('a full image history list survives encode → decode', () {
      final list = [
        const ImageEntry(
          id: '1',
          attachmentId: 'a1',
          resultText: 'X',
          boxes: [
            OcrBox(box: [0, 0, 0.5, 0.1], src: 'x', tgt: 'X'),
          ],
        ),
        const ImageEntry(
          id: '2',
          attachmentId: 'a2',
          resultText: 'Y',
          boxes: [
            OcrBox(box: [0, 0, 0.5, 0.1], src: 'y', tgt: 'Y'),
          ],
        ),
      ];
      final json = jsonEncode([for (final e in list) e.toJson()]);
      final back = (jsonDecode(json) as List)
          .map((e) => ImageEntry.fromJson((e as Map).cast<String, dynamic>()))
          .toList();
      expect(back.map((e) => e.attachmentId).toList(), ['a1', 'a2']);
      expect(back.map((e) => e.resultText).toList(), ['X', 'Y']);
    });

    test('skips corrupt nested items while retaining valid siblings', () {
      final r = ImageEntry.fromJson({
        'id': 'safe',
        'att': 'att-safe',
        'boxes': [
          {
            'b': [0.1, 0.2, 0.3, 0.1],
            's': 'a',
            't': 'A',
          },
          'corrupt',
          {
            'b': [0.5, 0.2, 0.3, 0.1],
            's': 'b',
            't': 'B',
          },
        ],
        'obstacles': [
          [0.1, 0.2, 0.3, 0.1],
          [0.1, 'bad', 0.3, 0.1],
          false,
        ],
        'txt': 99,
      });

      expect(r.boxes.map((box) => box.tgt), ['A', 'B']);
      expect(r.obstacles, [
        [0.1, 0.2, 0.3, 0.1],
      ]);
      expect(r.resultText, '');
    });

    test('corrupt history entries do not discard valid image siblings', () {
      final restored = parseImageHistoryJson(
        jsonEncode([
          {'id': 'one', 'att': 'a1', 'boxes': const <Object?>[], 'txt': 'One'},
          'corrupt',
          {'id': 'two', 'att': 'a2', 'boxes': const <Object?>[], 'txt': 'Two'},
        ]),
      );

      expect(restored.map((entry) => entry.id), ['one', 'two']);
    });
  });
}
