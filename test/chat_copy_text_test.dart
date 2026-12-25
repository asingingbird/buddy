import 'package:buddy/features/chat/chat_copy_text.dart';
import 'package:flutter_test/flutter_test.dart';

/// Citation markers are UI affordances, not part of the answer a person asked
/// to copy. They remain visible and tappable in Chat, while the clipboard gets
/// prose that can stand on its own.
void main() {
  test('removes single and adjacent citation markers', () {
    expect(
      chatClipboardText(
        'Dart 3.13 was released in 2026 [1][2][3]. It added features [5].',
      ),
      'Dart 3.13 was released in 2026. It added features.',
    );
  });

  test('does not remove ordinary bracketed text', () {
    expect(
      chatClipboardText('Use [draft] mode and index values like [0].'),
      'Use [draft] mode and index values like [0].',
    );
  });

  test('removes only markers that exist in the citation map', () {
    expect(
      chatClipboardText(
        'Keep [9], remove [1] and [2].',
        citationNumbers: {1, 2},
      ),
      'Keep [9], remove and.',
    );
  });

  test(
    'cleans whitespace left before punctuation and blank citation lines',
    () {
      expect(
        chatClipboardText('One fact [1].\n\n[2]\n\nNext fact [3]!'),
        'One fact.\n\nNext fact!',
      );
    },
  );

  test('leaves no space where a citation stood before Chinese punctuation', () {
    expect(
      chatClipboardText(
        '源自古诺尔斯语 [1]。意为“跳过” [2]，见词典 [3]、辞书 [4]；'
        '用法 [5]：少见 [6]！对吗 [7]？',
      ),
      '源自古诺尔斯语。意为“跳过”，见词典、辞书；用法：少见！对吗？',
    );
  });

  test('removes grouped citation markers supported by the renderer', () {
    expect(
      chatClipboardText(
        'First claim [3, 5]. Second claim [3-5].',
        citationNumbers: {3, 4, 5},
      ),
      'First claim. Second claim.',
    );
  });

  // A range names every number in it, as the reply badges it: one holding
  // a number the message doesn't own is text in the reply, and stays in
  // the copy (owner, 2026-11-28, CHAT-57.10 A).
  test('keeps a range holding a number with no source', () {
    expect(
      chatClipboardText(
        'Rates rose [3-5]. Both agree [3, 5].',
        citationNumbers: {3, 5},
      ),
      'Rates rose [3-5]. Both agree.',
    );
    expect(
      chatClipboardText('Rates rose [3-5].', citationNumbers: {3, 4, 5}),
      'Rates rose.',
    );
  });

  // A number right after a word is a badge in the reply, so it leaves the
  // copy too, an index written in prose included (owner, 2026-11-29,
  // CITE-SHARE-SPACE A); code is copied as written.
  test('reads a number right after a word as the reply does, and keeps '
      'code-block whitespace', () {
    const code = '```dart\n  final x = [1, 2];\n```';
    expect(
      chatClipboardText('Use values[1] here.\n$code', citationNumbers: {1, 2}),
      'Use values here.\n$code',
    );
    expect(
      chatClipboardText('Use values[3] here.', citationNumbers: {1, 2}),
      'Use values[3] here.',
    );
  });

  test('preserves inline code, indented code, and Markdown hard breaks', () {
    const text = 'Use `[1]`.\n\n    values[1]\nline  \nbreak';
    expect(chatClipboardText(text, citationNumbers: {1}), text);
  });

  test('CHAT-32.2 leaves no gap where a citation stood before a closing '
      'bracket, quote or ellipsis, or at a line\'s end', () {
    expect(chatClipboardText('(from Old Norse [1]).'), '(from Old Norse).');
    expect(chatClipboardText('（源自古诺尔斯语 [1]）。'), '（源自古诺尔斯语）。');
    expect(chatClipboardText('“古诺尔斯语 [1]”'), '“古诺尔斯语”');
    expect(chatClipboardText('意为“跳过” [1]……'), '意为“跳过”……');
    expect(
      chatClipboardText('(see [1][2]) and [3]\nNext fact [4] [5]'),
      '(see) and\nNext fact',
    );
    // A Markdown hard break after the number stays.
    expect(chatClipboardText('line [1]  \nbreak'), 'line  \nbreak');
  });

  test('CHAT-32.2 keeps the gap before an opening quote and spacing no '
      'citation left', () {
    expect(
      chatClipboardText('See [1] "Title" and ( x ) or “这个” 词'),
      'See "Title" and ( x ) or “这个” 词',
    );
  });

  group('CHAT-56 line 2: only the gap a removed number leaves closes', () {
    test('spaces before punctuation and double spaces no number touched '
        'stay', () {
      expect(
        chatClipboardText(
          'Le prix est de 5 € [1]. Vraiment ? Oui !',
          citationNumbers: {1},
        ),
        'Le prix est de 5 €. Vraiment ? Oui !',
      );
      expect(
        chatClipboardText(
          'Ratio 3 : 2 and a note : see [1].',
          citationNumbers: {1},
        ),
        'Ratio 3 : 2 and a note : see.',
      );
      expect(
        chatClipboardText('One.  Two [1].', citationNumbers: {1}),
        'One.  Two.',
      );
      // A number the message doesn't own is no citation.
      expect(
        chatClipboardText('Vraiment ? [7]', citationNumbers: {1}),
        'Vraiment ? [7]',
      );
      // Saved words: every number goes, nothing else changes.
      expect(
        chatClipboardText('Vraiment ? Oui !  Deux [2].'),
        'Vraiment ? Oui !  Deux.',
      );
      expect(chatClipboardText('A\n\n\nB [1].'), 'A\n\n\nB.');
    });

    test('a number between words leaves one space; at a line\'s start the '
        'line keeps its indent', () {
      expect(chatClipboardText('A [1] B [2][3] C'), 'A B C');
      expect(chatClipboardText('- one\n  [1] two'), '- one\n  two');
      expect(chatClipboardText('text [1]`x`'), 'text `x`');
      expect(chatClipboardText('`x` [1] more'), '`x` more');
    });

    test('code fenced with tildes or a longer fence, indented code and '
        'inline code are copied as written', () {
      const tilde =
          'Code [1]:\n\n~~~python\nx = [1]\ny = 1  # two spaces\n'
          'print(a , b)\n~~~\n';
      expect(
        chatClipboardText(tilde, citationNumbers: {1}),
        'Code:\n\n~~~python\nx = [1]\ny = 1  # two spaces\n'
        'print(a , b)\n~~~\n',
      );
      const indented = 'Code [1]:\n\n    x = [1]\n    y = 1  # two spaces\n';
      expect(
        chatClipboardText(indented, citationNumbers: {1}),
        'Code:\n\n    x = [1]\n    y = 1  # two spaces\n',
      );
      const longer = '````md\n```\n[1] a , b\n```\n````\nAfter [1].';
      expect(
        chatClipboardText(longer, citationNumbers: {1}),
        '````md\n```\n[1] a , b\n```\n````\nAfter.',
      );
      expect(
        chatClipboardText('Use ``a [1] , b`` here [1].', citationNumbers: {1}),
        'Use ``a [1] , b`` here.',
      );
      // A list item's indented line is prose, as the reply draws it.
      expect(
        chatClipboardText('1. item\n\n   more [1] .', citationNumbers: {1}),
        '1. item\n\n   more.',
      );
    });
  });
}
