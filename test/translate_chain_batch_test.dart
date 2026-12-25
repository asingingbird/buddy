import 'dart:convert';

import 'package:buddy/features/translate/image_request_slots.dart';
import 'package:buddy/features/translate/translate_image_batch.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_text_group.dart';
import 'package:flutter_test/flutter_test.dart';

/// The request and reply of an image batch (design §5.11): blocks of lines
/// go out; units of consecutive lines of one block, with their text, come
/// back. A bad unit costs only its own lines.
void main() {
  OcrTextGroup chain(String id, List<String> texts, {int from = 0}) =>
      OcrTextGroup(
        id: id,
        regionId: 'r',
        role: OcrTextRole.paragraph,
        lines: [
          for (final (k, text) in texts.indexed)
            OcrTextLine(
              id: 'l${from + k}',
              text: text,
              rect: [0.1, (from + k) * 0.03, 0.5, 0.02],
              readingOrder: from + k,
              estimatedLineHeight: 0.02,
            ),
        ],
        regionRect: const [0, 0, 1, 1],
      );

  final chains = [
    chain('c0', ['Before use, be sure to', 'read this leaflet.', '1. Item']),
    chain('c1', ['Store below 25 °C'], from: 3),
  ];

  test('the request lists each block\'s lines as [id, text]', () {
    expect(jsonDecode(encodeTranslationChains(chains)), [
      {
        'block': 'c0',
        'lines': [
          ['l0', 'Before use, be sure to'],
          ['l1', 'read this leaflet.'],
          ['l2', '1. Item'],
        ],
      },
      {
        'block': 'c1',
        'lines': [
          ['l3', 'Store below 25 °C'],
        ],
      },
    ]);
  });

  /// The reply's usable units as (ids joined with commas, text).
  List<(String, String)> units(String reply) => [
    for (final u in parseChainTranslations(reply, chains).units)
      ([for (final l in u.lines) l.id].join(','), u.text),
  ];

  test('a unit of consecutive lines of one block is taken whole', () {
    const reply =
        '[{"ids":["l0","l1"],"t":"使用前请务必阅读本说明书。"},'
        '{"ids":["l2"],"t":"1. 项目"},{"ids":["l3"],"t":"25 °C 以下保存"}]';
    final result = parseChainTranslations(reply, chains);
    expect(units(reply), [
      ('l0,l1', '使用前请务必阅读本说明书。'),
      ('l2', '1. 项目'),
      ('l3', '25 °C 以下保存'),
    ]);
    expect(result.translatedLines, 4);
    expect(result.units.first.chain.id, 'c0');
  });

  test('a unit the model marks "h":true is a heading (IMG-12 B); anything '
      'else, a string or a missing flag, is not', () {
    const reply =
        '[{"ids":["l0","l1"],"t":"说明","h":true},'
        '{"ids":["l2"],"t":"1. 项目","h":"true"},{"ids":["l3"],"t":"保存"}]';
    expect(
      [for (final u in parseChainTranslations(reply, chains).units) u.heading],
      [true, false, false],
    );
  });

  test('a unit across blocks from mid-block, out of order, with a gap, a '
      'repeated or unknown id, or no text is skipped alone', () {
    const reply =
        '[{"ids":["l1","l3"],"t":"across from the middle"},'
        '{"ids":["l1","l0"],"t":"backwards"},'
        '{"ids":["l0","l2"],"t":"a gap"},'
        '{"ids":["l9"],"t":"unknown"},'
        '{"ids":["l0"],"t":"  "},'
        '{"ids":[],"t":"empty"},'
        '{"ids":{"id":"l0"},"t":"not a list"},'
        '{"ids":[3],"t":"not a string"},'
        '{"t":"no ids"},'
        '{"ids":["l0"],"t":"good"},'
        '{"ids":["l0","l1"],"t":"l0 again"},'
        '{"ids":["l3"],"t":"good too"}]';
    expect(units(reply), [('l0', 'good'), ('l3', 'good too')]);
    expect(parseChainTranslations(reply, chains).translatedLines, 2);
  });

  test('fences, prose and a reasoning block around the array are '
      'tolerated; anything else gives nothing', () {
    expect(
      units(
        '<think>grouping…</think>\nHere:\n```json\n'
        '[{"ids":["l3"],"t":"ok"}]\n```',
      ),
      [('l3', 'ok')],
    );
    for (final bad in ['', 'no array', '[{"ids":["l3"]', '{"ids":["l3"]}']) {
      final result = parseChainTranslations(bad, chains);
      expect(result.units, isEmpty, reason: bad);
      expect(result.translatedLines, 0, reason: bad);
    }
  });

  test('a reasoning block with brackets or a JSON example is ignored, and '
      'never repairs a broken answer', () {
    for (final reasoning in [
      'Compare [first] and [second].',
      'Example: [{"ids":["l3"],"t":"wrong"}].',
      'Ordinary prose without brackets.',
    ]) {
      expect(units('<think>$reasoning</think>\n[{"ids":["l3"],"t":"right"}]'), [
        ('l3', 'right'),
      ], reason: reasoning);
    }
    expect(
      units('<think>[{"ids":["l3"],"t":"example"}]</think>\n[{"ids":["l3"],'),
      isEmpty,
    );
  });

  // Review 2026-11-23: one slip lost a whole batch of 40 lines.
  test('a reply cut off at the output limit keeps its complete units', () {
    expect(
      units(
        '[{"ids":["l0","l1"],"t":"a"},{"ids":["l2"],"t":"b"},{"ids":["l3"],"t":"c',
      ),
      [('l0,l1', 'a'), ('l2', 'b')],
    );
  });

  test('a broken unit costs only itself; a note after the array is no harm', () {
    expect(
      units(
        '[{"ids":["l0","l1"],"t":"a"},{"ids":["l2"],"t":"say "hi""},{"ids":["l3"],"t":"c"}]',
      ),
      [('l0,l1', 'a'), ('l3', 'c')],
    );
    expect(units('[{"ids":["l3"],"t":"ok"},]'), [
      ('l3', 'ok'),
    ], reason: 'a trailing comma');
    expect(units('[{"ids":["l3"],"t":"ok"}]\nNote: see [1].'), [('l3', 'ok')]);
  });

  test('units nested in a reply shaped like the request are read', () {
    expect(
      units(
        '[{"block":"c0","units":[{"ids":["l0","l1"],"t":"a"}]},'
        '{"block":"c1","units":[{"ids":["l3"],"t":"b"}]}]',
      ),
      [('l0,l1', 'a'), ('l3', 'b')],
    );
  });

  test(
    '"text" or "translation" for "t", a list of lines, one id as a string',
    () {
      expect(
        units(
          '[{"ids":["l0","l1"],"text":"a"},{"ids":"l2","translation":"b"},'
          '{"ids":["l3"],"t":["c1","c2"]}]',
        ),
        [('l0,l1', 'a'), ('l2', 'b'), ('l3', 'c1\nc2')],
      );
    },
  );

  test('tag-like text inside a translation is kept', () {
    expect(units('[{"ids":["l3"],"t":"Use <think>this</think> literally"}]'), [
      ('l3', 'Use <think>this</think> literally'),
    ]);
  });

  test('batches hold at most 40 lines and 4000 characters; a longer chain '
      'is split first, keeping its region', () {
    OcrTextGroup lines(String id, int n, {int from = 0, int width = 10}) =>
        chain(id, [for (var k = 0; k < n; k++) 'x' * width], from: from);
    final long = lines('c9', 95);
    final pieces = splitLongChains([long]);
    expect(pieces.map((c) => c.id), ['c9', 'c9-2', 'c9-3']);
    expect(pieces.map((c) => c.lines.length), [40, 40, 15]);
    expect(pieces.expand((c) => c.lines), long.lines);
    expect(pieces.map((c) => c.regionId).toSet(), {'r'});

    final batches = batchChainsByLimits([
      lines('a', 30),
      lines('b', 15, from: 30),
      lines('c', 5, from: 45),
      // 2,000 characters each.
      lines('d', 2, from: 50, width: 1000),
      lines('e', 2, from: 52, width: 1000),
      lines('f', 1, from: 54, width: 5000),
    ]);
    expect(
      [
        for (final b in batches) [for (final c in b) c.id],
      ],
      [
        ['a'],
        ['b', 'c', 'd'],
        ['e'],
        ['f'],
      ],
    );
    expect(batchChainsByLimits(const []), isEmpty);
  });

  // Review 2026-11-23 (default 1): a line OCR is unsure of goes as a
  // placeholder, so the sentence around it stays one; its text is never
  // sent.
  // Review 2026-11-23: geometry may cut one sentence into two blocks of a
  // region; a unit the model runs across that cut is kept.
  group('a unit across two blocks', () {
    OcrTextGroup block(
      String id,
      List<String> ids, {
      String region = 'r',
      double top = 0,
    }) => OcrTextGroup(
      id: id,
      regionId: region,
      role: OcrTextRole.paragraph,
      lines: [
        for (final (k, lineId) in ids.indexed)
          OcrTextLine(
            id: lineId,
            text: lineId,
            rect: [0.1, top + k * 0.03, 0.5, 0.02],
            readingOrder: k,
            estimatedLineHeight: 0.02,
          ),
      ],
      regionRect: const [0, 0, 1, 1],
    );

    test('from the end of one into the start of the next is kept', () {
      final chains = [
        block('c0', ['a', 'b']),
        block('c1', ['c', 'd'], top: 0.06),
      ];
      final result = parseChainTranslations(
        '[{"ids":["a"],"t":"A"},{"ids":["b","c"],"t":"BC"},'
        '{"ids":["d"],"t":"D"}]',
        chains,
      );
      expect(
        [
          for (final u in result.units) [for (final l in u.lines) l.id],
        ],
        [
          ['a'],
          ['b', 'c'],
          ['d'],
        ],
      );
      expect(result.translatedLines, 4);
    });

    test('not from the middle of one, past a line of the next, into a '
        'block after the next, or of another region', () {
      final chains = [
        block('c0', ['a', 'b']),
        block('c1', ['c', 'd'], top: 0.06),
        block('c2', ['e'], top: 0.12),
        block('c3', ['f'], region: 'other', top: 0.15),
      ];
      for (final ids in [
        '["a","c"]',
        '["b","d"]',
        '["b","e"]',
        '["d","e","f"]',
      ]) {
        expect(
          parseChainTranslations('[{"ids":$ids,"t":"x"}]', chains).units,
          isEmpty,
          reason: ids,
        );
      }
      expect(
        parseChainTranslations('[{"ids":["d","e"],"t":"x"}]', chains).units,
        hasLength(1),
      );
    });

    test('not into a block beside it, a table\'s next column', () {
      final names = block('names', ['coffee']);
      final values = OcrTextGroup(
        id: 'values',
        regionId: 'r',
        role: OcrTextRole.paragraph,
        lines: [
          OcrTextLine(
            id: 'price',
            text: '3.50',
            rect: const [0.7, 0.0, 0.1, 0.02],
            readingOrder: 1,
            estimatedLineHeight: 0.02,
          ),
        ],
        regionRect: const [0, 0, 1, 1],
      );
      expect(
        parseChainTranslations('[{"ids":["coffee","price"],"t":"x"}]', [
          names,
          values,
        ]).units,
        isEmpty,
      );
    });
  });

  group('a line OCR is unsure of', () {
    OcrTextGroup paragraph({double middle = 0.4}) => OcrTextGroup(
      id: 'p',
      regionId: 'r',
      role: OcrTextRole.paragraph,
      lines: [
        for (final (k, text) in [
          'The meeting',
          'w?ll st@rt',
          'at nine.',
        ].indexed)
          OcrTextLine(
            id: 'u$k',
            text: text,
            rect: [0.1, k * 0.03, 0.5, 0.02],
            readingOrder: k,
            estimatedLineHeight: 0.02,
            confidence: k == 1 ? middle : 0.99,
          ),
      ],
      regionRect: const [0, 0, 1, 1],
    );

    test('goes as [id, null]', () {
      expect(jsonDecode(encodeTranslationChains([paragraph()])), [
        {
          'block': 'p',
          'lines': [
            ['u0', 'The meeting'],
            ['u1', null],
            ['u2', 'at nine.'],
          ],
        },
      ]);
    });

    test('a unit may step over or name it: inside the unit it is covered '
        'as part of the sentence, its text never counted', () {
      for (final ids in ['["u0","u2"]', '["u0","u1","u2"]']) {
        final result = parseChainTranslations(
          '[{"ids":$ids,"t":"Das Treffen beginnt um neun."}]',
          [paragraph()],
        );
        expect(
          [for (final l in result.units.single.lines) l.id],
          ['u0', 'u1', 'u2'],
          reason: ids,
        );
        expect(result.translatedLines, 2);
      }
      // Named at a unit's end, it is no part of the unit's place.
      final ending = parseChainTranslations(
        '[{"ids":["u0","u1"],"t":"Das Treffen"},{"ids":["u2"],"t":"um neun."}]',
        [paragraph()],
      );
      expect(
        [
          for (final u in ending.units) [for (final l in u.lines) l.id],
        ],
        [
          ['u0'],
          ['u2'],
        ],
      );
      expect(
        parseChainTranslations('[{"ids":["u1"],"t":"x"}]', [paragraph()]).units,
        isEmpty,
        reason: 'a unit of placeholders alone',
      );
      // Stepping over a line OCR is sure of is still no unit.
      expect(
        parseChainTranslations('[{"ids":["u0","u2"],"t":"x"}]', [
          paragraph(middle: 0.99),
        ]).units,
        isEmpty,
      );
    });

    test('left out, only the lines OCR is sure of are asked for again', () {
      final again = uncoveredChains([paragraph()], const []);
      expect(
        [
          for (final c in again) [for (final l in c.lines) l.id],
        ],
        [
          ['u0', 'u1', 'u2'],
        ],
      );
      final unit = parseChainTranslations('[{"ids":["u0"],"t":"x"}]', [
        paragraph(),
      ]).units;
      expect(
        [
          for (final c in uncoveredChains([paragraph()], unit))
            [for (final l in c.lines) l.id],
        ],
        [
          ['u2'],
        ],
        reason: 'no placeholder heads a run',
      );
      final second = parseChainTranslations('[{"ids":["u2"],"t":"x"}]', [
        paragraph(),
      ]).units;
      expect(
        [
          for (final c in uncoveredChains([paragraph()], second))
            [for (final l in c.lines) l.id],
        ],
        [
          ['u0'],
        ],
        reason: 'no placeholder ends a run',
      );
    });
  });

  test('a request counts the text it sends, Chinese, Japanese and Korean '
      'three to a character', () {
    OcrTextLine text(String s, {double confidence = 0.99}) => OcrTextLine(
      id: s,
      text: s,
      rect: const [0, 0, 1, 0.1],
      readingOrder: 0,
      estimatedLineHeight: 0.1,
      confidence: confidence,
    );
    expect(requestCharsOf(text('abc')), 3);
    expect(requestCharsOf(text('翻译a')), 7);
    expect(requestCharsOf(text('안녕')), 6);
    expect(requestCharsOf(text('unsure', confidence: 0.3)), 0);
    // Batches fill by that count: two chains of 1,000 Han characters are
    // 6,000 against the 4,000 cap, two requests.
    OcrTextGroup chain(String id) => OcrTextGroup(
      id: id,
      regionId: id,
      role: OcrTextRole.paragraph,
      lines: [text('翻' * 1000)],
      regionRect: const [0, 0, 1, 1],
    );
    expect(batchChainsByLimits([chain('a'), chain('b')]), hasLength(2));
  });

  test('a model with a small context window or output limit gets smaller '
      'requests; one with room gets the defaults, never more', () {
    expect(imageBatchLimits(), (lines: 40, chars: 4000));
    expect(imageBatchLimits(contextWindow: 1000000, maxOutputTokens: 65536), (
      lines: 40,
      chars: 4000,
    ));
    // Its reply in half of 4,096 output tokens.
    expect(imageBatchLimits(maxOutputTokens: 4096), (lines: 33, chars: 3303));
    // Prompt, request and reply in three quarters of a 4,096 window.
    expect(imageBatchLimits(contextWindow: 4096), (lines: 26, chars: 2602));
    expect(imageBatchLimits(contextWindow: 1000), (lines: 8, chars: 600));
  });

  test('units kept from a run are reused only for the same lines', () {
    final chains = [
      for (final id in ['a', 'b'])
        OcrTextGroup(
          id: id,
          regionId: id,
          role: OcrTextRole.paragraph,
          lines: [
            OcrTextLine(
              id: id,
              text: id,
              rect: const [0, 0, 1, 0.1],
              readingOrder: 0,
              estimatedLineHeight: 0.1,
            ),
          ],
          regionRect: const [0, 0, 1, 1],
        ),
    ];
    final units = parseChainTranslations(
      '[{"ids":["a"],"t":"A"},{"ids":["b"],"t":"B"}]',
      chains,
    ).units;
    expect(unitsTellBatch(units, chains), isTrue);
    expect(
      unitsTellBatch(units, [chains[0]]),
      isFalse,
      reason: 'a line of another batch',
    );
    expect(
      unitsTellBatch(units.take(1), chains),
      isFalse,
      reason: 'a line untold',
    );
  });

  // Review 2026-11-23: a provider's image requests across every picture.
  group('ImageRequestSlots', () {
    test('lets as many through as the provider takes, the rest in turn, '
        'each slot given back once', () async {
      final slots = ImageRequestSlots(2);
      final cancel = LlmCancelToken();
      final a = (await slots.take(cancel))!;
      final b = (await slots.take(cancel))!;
      final order = <String>[];
      final c = slots.take(cancel).then((give) {
        order.add('c');
        return give;
      });
      final d = slots.take(cancel).then((give) {
        order.add('d');
        return give;
      });
      await pumpEventQueue();
      expect(order, isEmpty);
      a();
      a();
      await pumpEventQueue();
      expect(order, ['c'], reason: 'one slot, given back twice');
      b();
      await pumpEventQueue();
      expect(order, ['c', 'd']);
      (await c)!();
      (await d)!();
    });

    test('after the provider says it is busy, one at a time until it has '
        'nothing in flight', () async {
      final slots = ImageRequestSlots(3);
      final cancel = LlmCancelToken();
      final held = [for (var i = 0; i < 3; i++) (await slots.take(cancel))!];
      slots.capacity = 1;
      var next = false;
      final waiting = slots.take(cancel).then((give) {
        next = true;
        return give;
      });
      held[0]();
      held[1]();
      await pumpEventQueue();
      expect(next, isFalse, reason: 'one still in flight');
      held[2]();
      await pumpEventQueue();
      expect(next, isTrue);
      expect(slots.capacity, 1);
      (await waiting)!();
      expect(slots.capacity, 3, reason: 'nothing in flight');
    });

    test('a request stopped while it waits takes no slot', () async {
      final slots = ImageRequestSlots(1);
      final held = (await slots.take(LlmCancelToken()))!;
      final stop = LlmCancelToken();
      final stopped = slots.take(stop);
      final other = slots.take(LlmCancelToken());
      stop.cancel();
      expect(await stopped, isNull);
      held();
      expect(await other, isNotNull);
    });
  });

  test('a long chain is cut at a sentence end near the cap', () {
    final long = OcrTextGroup(
      id: 'c',
      regionId: 'r',
      role: OcrTextRole.paragraph,
      lines: [
        for (var k = 0; k < 50; k++)
          OcrTextLine(
            id: 'x$k',
            text: k == 35 ? 'end of a sentence.' : 'words',
            rect: [0, k * 0.01, 1, 0.01],
            readingOrder: k,
            estimatedLineHeight: 0.01,
          ),
      ],
      regionRect: const [0, 0, 1, 1],
    );
    final pieces = splitLongChains([long]);
    expect([for (final p in pieces) p.lines.length], [36, 14]);
    expect([for (final p in pieces) p.id], ['c', 'c-2']);
    // With no sentence end near the cap, at the cap.
    final plain = OcrTextGroup(
      id: 'd',
      regionId: 'r',
      role: OcrTextRole.paragraph,
      lines: [
        for (var k = 0; k < 50; k++)
          OcrTextLine(
            id: 'y$k',
            text: 'words',
            rect: [0, k * 0.01, 1, 0.01],
            readingOrder: k,
            estimatedLineHeight: 0.01,
          ),
      ],
      regionRect: const [0, 0, 1, 1],
    );
    expect(
      [
        for (final p in splitLongChains([plain])) p.lines.length,
      ],
      [40, 10],
    );
  });
}
