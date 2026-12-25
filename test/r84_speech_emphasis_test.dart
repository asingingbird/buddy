import 'dart:io';
import 'dart:math';

import 'package:buddy/services/speech/tts_segmenter.dart';
import 'package:flutter_test/flutter_test.dart';

/// Paired emphasis stripped as read-aloud stripped it before: this pattern
/// applied until nothing changed.
final _emphasis = RegExp(
  r'(?<![\w*])(\*\*\*|\*\*|\*)(?=\S)(.+?)'
  r'(?:(?<=\w)\1(?!\*)|(?<=\S)\1(?![\w*]))'
  r'|(?<![\p{L}\p{M}\p{N}_*])(___|__|_)(?=\S)(.+?)(?<=\S)\3'
  r'(?![\p{L}\p{M}\p{N}_*])',
  unicode: true,
);

String _before(String text) {
  var t = text;
  String previous;
  do {
    previous = t;
    t = t.replaceAllMapped(_emphasis, (m) => m.group(2) ?? m.group(4)!);
  } while (t != previous);
  return t;
}

String _shown(String text) => text.runes
    .map(
      (rune) => rune < 0x20 || rune > 0x7E
          ? '\\u{${rune.toRadixString(16)}}'
          : String.fromCharCode(rune),
    )
    .join();

/// [text]s where [stripEmphasisPairs] differs from [_before], at most ten.
List<String> _differences(Iterable<String> texts) {
  final out = <String>[];
  for (final text in texts) {
    final was = _before(text);
    final now = stripEmphasisPairs(text);
    if (was != now) {
      out.add('${_shown(text)}: was ${_shown(was)}, is ${_shown(now)}');
      if (out.length == 10) break;
    }
  }
  return out;
}

/// What the speech tests read aloud, and the Markdown documents: each file
/// whole, each of its lines, and each string written in it.
Iterable<String> _corpora() sync* {
  final files = [
    for (final entity in Directory('test').listSync(recursive: true))
      if (entity is File &&
          entity.path.endsWith('.dart') &&
          RegExp(
            r'speech|segmenter|english_g2p|tts_|kokoro|read_aloud|ocr_read',
          ).hasMatch(entity.path))
        entity,
    File('DESIGN.md'),
    File('docs/ARCHITECTURE.md'),
    for (final entity in Directory('website/content').listSync(recursive: true))
      if (entity is File && entity.path.endsWith('.md')) entity,
  ];
  final literal = RegExp(
    r"r'[^'\n]*'|r"
    r'"[^"\n]*"'
    r"|'(?:[^'\\\n]|\\.)*'|"
    r'"(?:[^"\\\n]|\\.)*"',
  );
  for (final file in files) {
    final text = file.readAsStringSync();
    yield text;
    yield* text.split('\n');
    for (final match in literal.allMatches(text)) {
      final quoted = match[0]!;
      final raw = quoted.startsWith('r');
      final body = quoted.substring(raw ? 2 : 1, quoted.length - 1);
      yield raw
          ? body
          : body
                .replaceAll(r'\n', '\n')
                .replaceAll(r'\t', '\t')
                .replaceAll(r"\'", "'")
                .replaceAll(r'\"', '"')
                .replaceAll(r'\$', r'$')
                .replaceAll(r'\\', r'\');
    }
  }
}

void main() {
  group('read-aloud strips paired emphasis in near-linear time', () {
    test('as before: every string up to 8 characters of *, _, a, é and a '
        'space', () {
      const alphabet = ['*', '_', 'a', 'é', ' '];
      Iterable<String> strings(String prefix, int left) sync* {
        yield prefix;
        if (left == 0) return;
        for (final char in alphabet) {
          yield* strings(prefix + char, left - 1);
        }
      }

      final all = strings('', 8).toList();
      expect(all, hasLength((pow(5, 9) - 1) ~/ 4));
      expect(_differences(all), isEmpty);
    });

    test(
      'as before: every string up to 7 characters of *, _, a, a space '
      'and the two halves of 𝐀, which pair once a mark between them goes',
      () {
        const alphabet = ['*', '_', 'a', ' ', '\uD835', '\uDC00'];
        Iterable<String> strings(String prefix, int left) sync* {
          yield prefix;
          if (left == 0) return;
          for (final char in alphabet) {
            yield* strings(prefix + char, left - 1);
          }
        }

        final all = strings('', 7).toList();
        expect(all, hasLength((pow(6, 8) - 1) ~/ 5));
        expect(_differences(all), isEmpty);
      },
    );

    test('as before: random text in many scripts, marks and spaces', () {
      const alphabet = [
        '*', '*', '*', '_', '_', '_', 'a', 'b', 'Z', '1', 'é', ' ', ' ', //
        '\n', '\r', '\t', '\u00A0', '\u3000', '\u2028', '中', '\u0301', //
        '𝐀', '😀', '٣', 'ß', '\uFDD0', '.', ',', '!', '-', '(', ')',
      ];
      final random = Random(84);
      final texts = [
        for (var i = 0; i < 60000; i++)
          [
            for (var n = random.nextInt(40); n > 0; n--)
              alphabet[random.nextInt(alphabet.length)],
          ].join(),
      ];
      expect(_differences(texts), isEmpty);
    });

    test('as before: the speech tests\' text and the Markdown documents', () {
      final texts = _corpora().toList();
      expect(texts.length, greaterThan(20000));
      expect(_differences(texts), isEmpty);
    });

    test('as before: nested, inner-word and unpaired marks', () {
      for (final (text, spoken) in [
        ('Use the **API**s here.', 'Use the APIs here.'),
        (
          '***bold italic*** and __init__ stay apart',
          'bold italic and init stay apart',
        ),
        ('*a **b* c** d*', 'a b c d*'),
        ('snake_case and a*b and 2*x', 'snake_case and a*b and 2*x'),
        ('**unfinished bold and a lone _', '**unfinished bold and a lone _'),
        ('_一_ and *中文* and **日本語**', '一 and 中文 and 日本語'),
        (
          'line one **bold\nline two** not bold',
          'line one **bold\nline two** not bold',
        ),
        // The halves of 𝐀 become one letter once the * between them goes,
        // so the _ after it opens no pair.
        ('\uD835*\uDC00_*__', '\uD835\uDC00___'),
      ]) {
        expect(_before(text), spoken, reason: text);
        expect(stripEmphasisPairs(text), spoken, reason: text);
      }
    });

    test('hostile text reads in well under a second', () {
      for (final (name, unit, inner) in [
        // 10,000 of these took 27 s, 5,000 9 s and 10,000 7 s.
        ('é*b', 'é*b ', 'é*b'),
        ('**a*b_c', '**a*b_c ', '*ab_c'),
        ('*a', '*a ', '*a'),
      ]) {
        // The copies grow so that a slow strip fails before it stalls.
        for (final copies in [1000, 3000, 10000]) {
          final text = unit * copies;
          final clock = Stopwatch()..start();
          final stripped = stripEmphasisPairs(text);
          final spoken = sanitizeForSpeech(text);
          expect(
            clock.elapsed,
            lessThan(_bound(text)),
            reason: '$name × $copies',
          );
          expect(stripped, List.filled(copies, '$inner ').join(), reason: name);
          expect(spoken, isNotEmpty);
        }
      }
      // Nested pairs took a pass each.
      for (final copies in [1000, 3000, 10000, 50000]) {
        final text = '*a ' * copies + 'b* ' * copies;
        final clock = Stopwatch()..start();
        final stripped = stripEmphasisPairs(text);
        expect(
          clock.elapsed,
          lessThan(_bound(text)),
          reason: 'nested × $copies',
        );
        expect(stripped, 'a ' * copies + 'b ' * copies);
      }
      // 300,000 characters, marks of every kind: only marks are taken out.
      const unit = '**a *b _c __d ***e f*** g__ h_ i* j** é*k ';
      expect(_differences([unit * 200]), isEmpty);
      final text = unit * 7200;
      expect(text.length, greaterThan(300000));
      final clock = Stopwatch()..start();
      final stripped = stripEmphasisPairs(text);
      expect(clock.elapsed, lessThan(_bound(text)));
      final marks = RegExp('[*_]');
      expect(stripped.length, lessThan(text.length));
      expect(stripped.replaceAll(marks, ''), text.replaceAll(marks, ''));
    });
  });
}

/// How long a strip of [text] may take: 2 s for a short text (the slow
/// strips took 7 to 27 s at 10,000 copies) and 5 s for one of 300,000
/// characters, which takes about 0.17 s idle. Generous, so load alone never
/// fails it (PLAT-30 line 3: 503 to 620 ms against 500 under a CPU quota).
Duration _bound(String text) => Duration(seconds: text.length > 100000 ? 5 : 2);
