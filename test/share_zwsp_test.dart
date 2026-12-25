import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_html.dart';
import 'package:flutter_test/flutter_test.dart';

const _labels = ShareLabels(
  subtitle: '25 Oct 2026 · 1 turn',
  disclaimer: 'AI-generated content, for reference only',
  footer: 'Shared from Buddy',
  sources: 'Sources',
  codeTitle: 'Code',
  stopped: 'Stopped',
  pictureLeftOut: 'Picture left out',
);

const _zwsp = '\u200B';

/// CHAT-51 line 8: a shared page, and the PDF printed from it, holds no
/// zero-width spaces, which the CJK emphasis repair writes beside a bold or
/// italic span only so the Markdown parser can open and close it; the
/// emphasis stays, as markup.
void main() {
  String page(String reply) => shareHtml(
    ShareConversation(
      title: 'Phones',
      date: DateTime(2026, 11, 26),
      turns: [
        ShareTurn(messageIds: const {'1'}, reply: reply),
      ],
    ),
    labels: _labels,
    images: const {},
  );

  test('a zh reply with bold holds no zero-width space, and its bold '
      'stays', () {
    final html = page('我们比较了**三款**手机。\n\n它们的**重量**很轻。');
    expect(html, isNot(contains(_zwsp)));
    expect(html, contains('我们比较了<strong>三款</strong>手机。'));
    expect(html, contains('它们的<strong>重量</strong>很轻。'));
  });

  test('bold and italic that need the repair to open and close still do, '
      'with no zero-width space: zh and en', () {
    final html = page(
      '他说**「三款」**都好，*（星期四）*到货。\n\n'
      'She said “**hello**” and *“goodbye”*, then left.',
    );
    expect(html, isNot(contains(_zwsp)));
    expect(html, contains('他说<strong>「三款」</strong>都好，'));
    expect(html, contains('<em>（星期四）</em>到货。'));
    expect(html, contains('She said “<strong>hello</strong>” and '));
    expect(html, contains('<em>“goodbye”</em>, then left.'));
  });

  test('none in a heading, list item, quote, table cell, link, image '
      'link or a paragraph shown as typed', () {
    final typed = '这是**三款**手机 ${'`c` x ' * 3000}';
    final html = page(
      '## 我们的**三款**手机\n\n'
      '- 第一**三款**项\n\n'
      '> 引用**三款**内容\n\n'
      '| 名称 | 说明 |\n| --- | --- |\n| 甲 | 很**轻**的 |\n\n'
      '看[这**三款**手机](https://example.com/a)和'
      '![图**三款**片](https://example.com/b.png)。\n\n'
      '$typed',
    );
    expect(html, isNot(contains(_zwsp)));
    expect(html, contains('我们的<strong>三款</strong>手机'));
    expect(html, contains('第一<strong>三款</strong>项'));
    expect(html, contains('引用<strong>三款</strong>内容'));
    expect(html, contains('很<strong>轻</strong>的'));
    expect(html, contains('这<strong>三款</strong>手机</a>'));
    expect(html, contains('图三款片</a>'));
    // Shown as typed: its marks visible.
    expect(html, contains('这是**三款**手机 `c` x'));
  });

  test('code keeps a zero-width space typed in it, as it keeps all it '
      'holds', () {
    final html = page('用`a${_zwsp}b`和**三款**。\n\n```\nx${_zwsp}y\n```');
    expect(_zwsp.allMatches(html), hasLength(2));
    expect(html, contains('a${_zwsp}b'));
    expect(html, contains('x${_zwsp}y'));
    expect(html, contains('和<strong>三款</strong>。'));
  });
}
