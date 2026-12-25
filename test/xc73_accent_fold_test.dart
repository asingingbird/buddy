import 'package:buddy/core/fuzzy.dart';
import 'package:buddy/core/list_search.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/latin_letters.dart';

/// XC-73.15 A (owner, 2026-12-01): search reads every accented Latin letter
/// as its base letter, the way Unicode breaks letters apart, and an accent
/// mark written on its own after a Latin letter as nothing, so every list
/// ([ListSearch]) and picker ([fuzzyScore]) finds pinyin with tone marks,
/// Vietnamese and separate marks typed plainly. Before, the fold knew only
/// Latin-1's and Latin Extended-A's letters: "nu" missed "nǚ", "pho" missed
/// "Phở", and "resume" missed a résumé written with separate marks. Chat's
/// and the Workshop's History keep their own index, accents exact (XC-73.6
/// A). The fold's every UTF-16 code unit is pinned in r82_tools_test.dart.
void main() {
  bool listFinds(String typed, String item) =>
      ListSearch(typed).matches([item]);
  bool pickerFinds(String typed, String item) => fuzzyMatches(typed, item);

  test('the card\'s examples are found typed plainly, in lists and '
      'pickers', () {
    for (final (typed, item) in const [
      // Pinyin: the third tone and ü with any tone mark, both ways.
      ('nu', 'nǚ'),
      ('nü', 'nǚ'),
      ('nǚ', 'nü'),
      ('nǚ', 'nu'),
      ('lu', 'lǜ'),
      ('lü', 'lǜ'),
      ('lu', 'lǖ lǘ lǚ'),
      ('ni hao', 'nǐ hǎo'),
      ('wo', 'wǒ'),
      ('shu', 'shǔ'),
      ('ma', 'mǎ'),
      // Vietnamese: ơ, ư, and letters with a dot, a hook or two marks.
      ('pho', 'Phở'),
      ('viet nam', 'Việt Nam'),
      ('nguyen', 'Nguyễn'),
      ('da nang', 'Đà Nẵng'),
      ('ha noi', 'Hà Nội'),
      ('com tam', 'Cơm tấm'),
      ('cam on', 'Cảm ơn'),
      ('tieng viet', 'Tiếng Việt'),
      // Accents written as separate marks, in the item or typed.
      ('resume', 're\u0301sume\u0301'),
      ('résumé', 're\u0301sume\u0301'),
      ('re\u0301sume\u0301', 'Résumé'),
      ('cafe\u0301', 'café'),
      ('viet', 'Vie\u0302\u0323t'),
      ('việt', 'Vie\u0323\u0302t'),
      // Found before too.
      ('ma', 'mā má mà'),
      ('beijing', 'Běijīng'),
      ('banh mi', 'Bánh mì'),
      ('cafe', 'Café'),
      ('creme brulee', 'Crème brûlée'),
      ('istanbul', 'İstanbul'),
    ]) {
      expect(listFinds(typed, item), isTrue, reason: 'list: $typed in $item');
      expect(pickerFinds(typed, item), isTrue, reason: '$typed in $item');
    }
    // Only the letters fold: other words still miss.
    expect(listFinds('nu', 'nǐ'), isFalse);
    expect(listFinds('pho', 'Phát'), isFalse);
    expect(pickerFinds('pho', 'Phát'), isFalse);
  });

  test('every Latin letter Unicode breaks apart reads as its base, whole or '
      'in parts, in either case', () {
    expect(latinLetterParts, hasLength(251));
    final wrong = <String>[];
    for (final (letter, parts) in latinLetterParts) {
      final base = foldForSearch(parts[0]);
      for (final form in {
        letter,
        parts,
        letter.toUpperCase(),
        parts.toUpperCase(),
      }) {
        if (foldForSearch(form) != base) {
          wrong.add('$form reads ${foldForSearch(form)}, not $base');
        }
      }
      if (!listFinds('x${base}x', 'X${parts}x') ||
          !listFinds('x${parts}x', 'x${letter.toUpperCase()}x') ||
          fuzzyScore(letter, base) != 1000) {
        wrong.add('$letter is not found as $base');
      }
    }
    expect(wrong, isEmpty);
    // The bases Unicode gives: the old fold's letters read as before.
    expect(foldForSearch('ǣ ǽ ǿ'), 'ae ae o');
    expect(foldForSearch('ẛ ǯ Ǯ ʒ\u030C'), 's ʒ ʒ ʒ');
  });

  test('a separate mark goes after a Latin letter only', () {
    // Every mark of the three combining blocks, after a letter it follows
    // as typed or as a letter's last part.
    for (final (first, last) in const [
      (0x0300, 0x036F),
      (0x1AB0, 0x1AFF),
      (0x1DC0, 0x1DFF),
    ]) {
      for (var unit = first; unit <= last; unit++) {
        final mark = String.fromCharCode(unit);
        expect(
          foldForSearch('e$mark'),
          'e',
          reason: 'U+${unit.toRadixString(16)}',
        );
        expect(foldForSearch('Ê$mark$mark z'), 'e z');
        expect(foldForSearch('ʒ$mark'), 'ʒ');
        // Greek, Cyrillic and Chinese keep it, as their accented letters
        // keep their accents; so do a digit, a space and the start.
        for (final kept in ['α$mark', 'и$mark', '中$mark', '1$mark', ' $mark']) {
          expect(foldForSearch(kept), kept);
        }
        expect(foldForSearch('$mark${mark}e'), '$mark${mark}e');
      }
    }
    expect(foldForSearch('Ελλάδα'), 'ελλάδα');
    // A long run of marks (pasted "glitch" text) is read in one pass, each
    // mark by the letter before the run, not by looking back over it.
    final run = '\u0301\u0323' * 10000;
    final watch = Stopwatch()..start();
    expect(foldForSearch('E$run α$run'), 'e α$run');
    expect(watch.elapsed, lessThan(const Duration(milliseconds: 500)));
    expect(foldForSearch('Й и\u0306'), 'й и\u0306');
  });

  test('English and Chinese read as before', () {
    for (final text in ['GPT-4o mini', 'Hello, World!', '人民币 你好 · 😀']) {
      expect(foldForSearch(text), text.toLowerCase());
    }
  });
}
