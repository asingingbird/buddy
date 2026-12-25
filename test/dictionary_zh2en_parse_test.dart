import 'dart:convert';
import 'dart:io';

import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// The zh2en parser, against REAL captured `jsonapi` payloads.
///
/// This side used to parse inline inside the network call, so it had NO test
/// coverage — which is how a regression that emptied every Chinese lookup went
/// unnoticed. `parseZhEn` is now pure so the shapes can be pinned here.
void main() {
  Map<String, dynamic> fixture(String name) =>
      jsonDecode(File('test/fixtures/$name.json').readAsStringSync())
          as Map<String, dynamic>;

  group('parseZhEn', () {
    test('plain-string senses (ce_new): meanings, pinyin and examples', () {
      final e = YoudaoDictionaryService.parseZhEn(
        fixture('youdao_zh2en_jiashe'),
        '假设',
      );

      expect(e.direction, DictDirection.zh2en);
      expect(e.pinyin, 'jiǎ shè');
      expect(e.definitions, hasLength(1));
      expect(e.definitions.single, contains('suppose'));
      expect(e.examples, isNotEmpty);
      expect(e.isEmpty, isFalse);
    });

    test('LINK-shaped senses still yield meanings', () {
      // Regression: `l.i` is often a mixed array of empty strings and dictionary
      // LINK objects — {"#text": "enlarge", "@action": "link", …} — with the
      // Chinese gloss on the sibling `#tran`. The parser kept only
      // `whereType<String>()`, so every link was dropped and a word whose senses
      // are ALL links parsed to zero definitions: the meaning simply vanished
      // from the card, leaving just the numbered bullet.
      final e = YoudaoDictionaryService.parseZhEn(
        fixture('youdao_zh2en_bianda'),
        '变大',
      );

      expect(
        e.definitions,
        isNotEmpty,
        reason: 'link-shaped senses must not be dropped',
      );
      // The English word from `#text` …
      expect(e.definitions.first, contains('largen'));
      // … and the Chinese gloss from the sibling `#tran`.
      expect(e.definitions.first, contains('扩大'));
      expect(e.isEmpty, isFalse);
    });

    test('a second link-shaped word parses too', () {
      final e = YoudaoDictionaryService.parseZhEn(
        fixture('youdao_zh2en_wode'),
        '我的',
      );
      expect(e.definitions, isNotEmpty);
      expect(e.isEmpty, isFalse);
    });

    test('phrases from the suggest payload are attached', () {
      final e = YoudaoDictionaryService.parseZhEn(
        fixture('youdao_zh2en_jiashe'),
        '假设',
        suggest: const {
          'data': {
            'entries': [
              {'entry': '假设条件', 'explain': 'assumed condition'},
              {'entry': '', 'explain': 'dropped — no head'},
            ],
          },
        },
      );
      expect(e.phrases, hasLength(1));
      expect(e.phrases.single.head, '假设条件');
      expect(e.phrases.single.gloss, 'assumed condition');
    });

    test('an empty payload yields an empty entry rather than throwing', () {
      final e = YoudaoDictionaryService.parseZhEn(const {}, '不存在');
      expect(e.definitions, isEmpty);
      expect(e.pinyin, isNull);
      expect(
        e.isEmpty,
        isTrue,
        reason: 'so the caller falls through to the AI tier',
      );
    });
  });
}
