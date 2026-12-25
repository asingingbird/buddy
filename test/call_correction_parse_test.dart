import 'package:buddy/features/call/call_correction_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  CorrectionResult parse(String raw, {String original = 'i has a apple'}) =>
      CallCorrectionService.parseCorrection(raw, original: original);

  group('OK / no-correction paths', () {
    test('GRAMMAR + OK -> ok with score', () {
      final r = parse('GRAMMAR: 100\nOK');
      expect(r.ok, isTrue);
      expect(r.correction, isNull);
      expect(r.grammarScore, 100);
    });

    test('bare OK (no grammar line) -> ok, null score', () {
      final r = parse('OK');
      expect(r.ok, isTrue);
      expect(r.grammarScore, isNull);
    });

    test('lowercase ok, with whitespace -> ok', () {
      expect(parse('  ok \n').ok, isTrue);
    });

    test('empty output is a failed review', () {
      expect(parse('').failed, isTrue);
      expect(parse('   \n  ').failed, isTrue);
    });

    test('an OK line among noise -> ok', () {
      expect(parse('Sure!\nOK').ok, isTrue);
    });
  });

  group('grammar score parsing', () {
    test('parses GRAMMAR with FIX/WHY', () {
      final r = parse('GRAMMAR: 65\nFIX: I have an apple\nWHY: articles');
      expect(r.ok, isFalse);
      expect(r.grammarScore, 65);
      expect(r.correction, 'I have an apple');
    });

    test('clamps out-of-range score', () {
      expect(parse('GRAMMAR: 250\nOK').grammarScore, 100);
    });

    test('ignores garbage after GRAMMAR: with no number', () {
      final r = parse('GRAMMAR: n/a\nOK');
      expect(r.ok, isTrue);
      expect(r.grammarScore, isNull);
    });

    test('grammar score kept even when FIX equals original (trivial)', () {
      final r = parse(
        'GRAMMAR: 90\nFIX: i has a apple\nWHY: x',
        original: 'i has a apple',
      );
      expect(r.ok, isTrue);
      expect(r.grammarScore, 90);
    });
  });

  group('FIX / WHY parsing', () {
    test('parses FIX + WHY', () {
      final r = parse(
        'GRAMMAR: 60\nFIX: I have an apple\nWHY: use "have" and "an".',
      );
      expect(r.ok, isFalse);
      expect(r.correction, 'I have an apple');
      expect(r.explanation, 'use "have" and "an".');
    });

    test('case-insensitive labels + stray spaces', () {
      final r = parse('fix:   I have an apple  \nwhy:  articles');
      expect(r.correction, 'I have an apple');
      expect(r.explanation, 'articles');
    });

    test('FIX without WHY keeps the correction without invented English', () {
      final r = parse('FIX: I have an apple');
      expect(r.ok, isFalse);
      expect(r.correction, 'I have an apple');
      expect(r.explanation, isEmpty);
    });
  });

  group('trivial-change suppression', () {
    test('FIX identical to original -> ok (no noise)', () {
      final r = parse('FIX: i has a apple', original: 'i has a apple');
      expect(r.ok, isTrue);
    });

    test('FIX differing only by case/punct/quotes -> ok', () {
      final r = parse('FIX: "I has a apple."', original: 'i has a apple');
      expect(r.ok, isTrue);
    });

    test('empty FIX value is a failed review', () {
      expect(parse('FIX:   \nWHY: nothing').failed, isTrue);
    });
  });

  group('malformed / unexpected shapes are safe', () {
    test('garbage with no FIX/OK is a failed review', () {
      expect(parse('I think that sounds great, well done!').failed, isTrue);
    });

    test('markdown-ish FIX still parses', () {
      final r = parse('FIX: I have an apple\nWHY: grammar');
      expect(r.correction, 'I have an apple');
    });

    test('real correction with Chinese explanation', () {
      final r = parse('FIX: 我有一个苹果\nWHY: 量词用“个”', original: '我有一苹果');
      expect(r.ok, isFalse);
      expect(r.correction, '我有一个苹果');
      expect(r.explanation, '量词用“个”');
    });
  });

  group('alternative phrasings', () {
    test('a perfect turn still carries other ways to say it', () {
      // The whole point: 100 + OK used to be a dead end, and a learner who is
      // only ever told "correct" has nothing left to learn from the turn.
      final r = parse(
        'GRAMMAR: 100\n'
        'OK\n'
        "ALT: I'd love a coffee. | Warmer, and usual among friends.\n"
        'ALT: I would like a coffee, please. | More formal, for a stranger.',
        original: 'I want a coffee',
      );

      expect(r.ok, isTrue);
      expect(r.grammarScore, 100);
      expect(r.alternatives.map((a) => a.text), [
        "I'd love a coffee.",
        'I would like a coffee, please.',
      ]);
      expect(r.alternatives.first.note, 'Warmer, and usual among friends.');
    });

    test('alternatives survive alongside a correction', () {
      final r = parse(
        'GRAMMAR: 70\n'
        'FIX: I have an apple\n'
        'WHY: "a" before a consonant.\n'
        "ALT: I've got an apple. | More casual, common in speech.",
      );

      expect(r.ok, isFalse);
      expect(r.correction, 'I have an apple');
      expect(r.alternatives.single.text, "I've got an apple.");
    });

    test('an alternative without a note is kept, not dropped', () {
      // Losing the sentence over a missing separator would throw away the more
      // valuable half of the line for a formatting slip.
      final r = parse('GRAMMAR: 90\nOK\nALT: Could I get a coffee?');

      expect(r.alternatives.single.text, 'Could I get a coffee?');
      expect(r.alternatives.single.note, isEmpty);
    });

    test(
      "the learner's own sentence is never offered back as an improvement",
      () {
        // Presenting someone's own words as the better way to say them is the
        // kind of wrongness that discredits the whole panel.
        final r = parse(
          'GRAMMAR: 100\nOK\nALT: I want a coffee. | Same thing.',
          original: 'I want a coffee',
        );

        expect(r.alternatives, isEmpty);
      },
    );

    test('quotes around an alternative are stripped', () {
      final r = parse(
        'GRAMMAR: 100\nOK\nALT: "Fancy a coffee?" | Very casual.',
      );

      expect(r.alternatives.single.text, 'Fancy a coffee?');
    });

    test('a note containing a pipe keeps its full text', () {
      final r = parse('GRAMMAR: 100\nOK\nALT: Tea? | casual | clipped');

      expect(r.alternatives.single.note, 'casual | clipped');
    });

    test('no ALT lines is normal, not an error', () {
      expect(parse('GRAMMAR: 100\nOK').alternatives, isEmpty);
    });
  });
}
