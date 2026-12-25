import 'dart:io';

import 'package:buddy/ui/widgets/markdown_patch.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/private_notes.dart';

/// [path]'s text with every run of white space made one space, so a
/// sentence reads the same however its lines wrap.
String _prose(String path) =>
    File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');

// The owner's DOC-AB02 A (2026-11-30): DESIGN.md §8, the list reviewers
// read for what not to file, carries the owner's 2026-11-26 word on deep
// Markdown nesting, transcribed from its record and nothing more.
void main() {
  const owner =
      'do not chase the depth issue any further, apply a simple rule for the '
      'corner cases';
  const bullet =
      '- Deep nesting (owner, 2026-11-26: "$owner"): the depth rules stand as '
      'built (the 6-em point for lists and quotes, each overlapping marker '
      'drawn once, the shared pages\' 8 levels); a reply nested more than 20 '
      'levels deep is shown as typed (`maxReplyNesting`, CHAT-51 line 7). '
      'Nothing further about depth is measured, put to the owner or fixed.';

  test('DOC-AB02 A: §8 Accepted debt ends with the depth record', () {
    final design = _prose('DESIGN.md');
    final debt = design.substring(design.indexOf('## 8. Accepted debt'));
    expect(debt, contains(bullet));
    // The last bullet, with no "still counts" list: the record gives none.
    expect(debt.trimRight(), endsWith(bullet));
  });

  test('DOC-AB02 A: the bullet quotes the record as it stands', () {
    expect(maxReplyNesting, 20);
    const path = 'docs/review/decisions/2026-11-26-remaining-choices.md';
    if (!hasPrivateNote(path)) return;
    final record = _prose(path);
    final part = record.substring(record.indexOf('## No further depth work'));
    expect(part, contains('"$owner"'));
    expect(
      part,
      contains(
        'a reply nested more than 20 levels deep is shown as typed (CHAT-51 '
        'line 7). Nothing further about depth is measured, put to the owner '
        'or fixed.',
      ),
    );
  });
}
