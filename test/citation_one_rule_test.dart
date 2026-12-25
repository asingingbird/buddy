import 'package:buddy/domain/search/search.dart';
import 'package:buddy/features/chat/chat_copy_text.dart';
import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_html.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:flutter_test/flutter_test.dart';

/// One rule for a citation marker in the reply, in Copy and on the shared
/// page (owner, 2026-11-29, CITE-COPY B and CITE-SHARE-SPACE A):
/// - a marker naming a number with no source stays text in all three, so
///   the shared page no longer links the numbers that have one;
/// - a marker right after a word ("October 2025[4]") is read as the reply
///   reads it: badges in the reply, links on the shared page, left out of
///   the copy, as one after a space is.
const _labels = ShareLabels(
  subtitle: '',
  disclaimer: '',
  footer: '',
  sources: 'Sources',
  codeTitle: 'Code',
  stopped: 'Stopped',
  pictureLeftOut: 'Picture left out',
);

Map<int, Citation> _sources(Iterable<int> numbers) => {
  for (final n in numbers)
    n: Citation(title: 'Source $n', url: 'https://example.com/$n'),
};

/// The reply's text as its search reads it: a marker drawn as badges is no
/// text there, one kept as text is.
String _reply(String text, Map<int, Citation> sources) => markdownSearchText(
  text,
  citationNumbers: sources.keys.toSet(),
).runs.join('\n');

String _copy(String text, Map<int, Citation> sources) =>
    chatClipboardText(text, citationNumbers: sources.keys.toSet());

/// The reply's paragraph on the shared page.
String _page(String text, Map<int, Citation> sources) {
  final page = shareHtml(
    ShareConversation(
      title: 'Rates',
      date: DateTime(2026),
      turns: [
        ShareTurn(messageIds: const {'1'}, reply: text, citations: sources),
      ],
    ),
    labels: _labels,
    images: const {},
  );
  return RegExp(
    r'<div class="md"><p>(.*?)</p>',
    dotAll: true,
  ).firstMatch(page)![1]!;
}

String _link(int n) => '<a class="cite" href="#t1-s$n">$n</a>';

void main() {
  group('a marker right after a word reads as in the reply', () {
    final five = _sources([1, 2, 3, 4, 5]);
    for (final (text, copied, page) in [
      (
        'Prices rose in October 2025[4].',
        'Prices rose in October 2025.',
        'Prices rose in October 2025${_link(4)}.',
      ),
      (
        'Rates rose in all three regions[3-5].',
        'Rates rose in all three regions.',
        'Rates rose in all three regions${_link(3)}${_link(4)}${_link(5)}.',
      ),
      (
        'Rates rose in all three regions [3-5].',
        'Rates rose in all three regions.',
        'Rates rose in all three regions ${_link(3)}${_link(4)}${_link(5)}.',
      ),
      // An index written in prose is a badge in the reply, so it is a link
      // on the page and leaves the copy too (the option's stated cost).
      (
        'Use values[1] here.',
        'Use values here.',
        'Use values${_link(1)} here.',
      ),
      ('价格在 2025[2] 年上涨。', '价格在 2025 年上涨。', '价格在 2025${_link(2)} 年上涨。'),
      ('价格上涨了100%[1][2]。', '价格上涨了100%。', '价格上涨了100%${_link(1)}${_link(2)}。'),
    ]) {
      test(text, () {
        expect(_reply(text, five), isNot(contains('[')), reason: 'badges');
        expect(_copy(text, five), copied);
        expect(_page(text, five), page);
      });
    }

    test("a link's text stays a link, as in the reply", () {
      const text = 'See [1](https://example.com/a) and [2](https://b.c).';
      expect(_copy(text, five), text);
      final page = _page(text, five);
      expect(page, isNot(contains('class="cite"')));
      expect(page, contains('<a href="https://example.com/a">1</a>'));
    });
  });

  group('a marker naming a number with no source stays text', () {
    final noFour = _sources([1, 2, 3, 5]);
    for (final text in [
      'Rates rose in all three regions [3-5].',
      'Rates rose in all three regions[3-5].',
      'See [1, 3-5].',
      'See [1, 4].',
      'Prices rose in October 2025[4].',
      '价格上涨 [1, 4]。',
    ]) {
      test(text, () {
        expect(_reply(text, noFour), contains(text.split(' ').last));
        expect(_copy(text, noFour), text);
        final page = _page(text, noFour);
        expect(page, text);
        expect(page, isNot(contains('class="cite"')));
      });
    }

    test('beside a marker whose numbers all have sources', () {
      const text = 'See [1, 4] and [3, 5].';
      expect(_copy(text, noFour), 'See [1, 4] and.');
      expect(_page(text, noFour), 'See [1, 4] and ${_link(3)}${_link(5)}.');
    });
  });

  // A numbered reference-style link is a link in the reply and on the page,
  // so Copy keeps it as typed, its definition too, as it keeps an inline
  // link "[1](https://…)" (above); the citation beside it still goes.
  group('a numbered reference-style link copies as typed', () {
    final two = _sources([1, 2]);
    const ref = 'https://example.org/ref';
    const link = '<a href="$ref">';
    for (final (text, copied, shown, page) in [
      (
        'Prices rose [1] and [2].\n\n[1]: $ref',
        'Prices rose [1] and.\n\n[1]: $ref',
        'Prices rose 1 and ',
        'Prices rose ${link}1</a> and ${_link(2)}.',
      ),
      (
        'See [the notes][1] and [2].\n\n[1]: $ref',
        'See [the notes][1] and.\n\n[1]: $ref',
        'See the notes and ',
        'See ${link}the notes</a> and ${_link(2)}.',
      ),
      (
        'See [1][notes] and [2].\n\n[notes]: $ref',
        'See [1][notes] and.\n\n[notes]: $ref',
        'See 1 and ',
        'See ${link}1</a> and ${_link(2)}.',
      ),
      (
        'See [1][] and [2].\n\n[1]: $ref',
        'See [1][] and.\n\n[1]: $ref',
        'See 1 and ',
        'See ${link}1</a> and ${_link(2)}.',
      ),
      (
        '价格上涨 [1] 和 [2]。\n\n[1]: $ref',
        '价格上涨 [1] 和。\n\n[1]: $ref',
        '价格上涨 1 和 ',
        '价格上涨 ${link}1</a> 和 ${_link(2)}。',
      ),
      (
        '> Prices rose [1] and [2].\n>\n> [1]: $ref',
        '> Prices rose [1] and.\n>\n> [1]: $ref',
        'Prices rose 1 and ',
        null,
      ),
    ]) {
      test(text, () {
        // The reply draws the link's text, the citation as a badge.
        expect(_reply(text, two), startsWith(shown));
        expect(_copy(text, two), copied);
        // A saved answer keeps no sources: the link stays all the same.
        expect(chatClipboardText(text), copied);
        if (page != null) expect(_page(text, two), page);
      });
    }

    test('with no definition, the number is a citation as before', () {
      const text = 'See [the notes][1].';
      expect(_reply(text, two), 'See [the notes]\n.');
      expect(_copy(text, two), 'See [the notes].');
      expect(_page(text, two), 'See [the notes]${_link(1)}.');
    });
  });
}
