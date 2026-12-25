import 'package:buddy/ui/widgets/markdown_patch.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;

/// Emphasis that CommonMark refuses to parse because of what surrounds it.
///
/// The parser decides whether `**` may open or close a span by classifying the
/// characters on either side, and it only recognises ASCII whitespace and ASCII
/// punctuation. Every other character — CJK, curly quotes, guillemets, emoji —
/// counts as an ordinary letter, so a delimiter wedged between two of them looks
/// intraword and renders as literal asterisks.
///
/// These assert the RENDERED output rather than the patched source, so they
/// describe what the user sees and survive a change of technique.
void main() {
  /// Whether [src] renders with real emphasis rather than literal asterisks.
  bool bolds(String src) {
    final html = md.markdownToHtml(patchMarkdown(src));
    return html.contains('<strong>') && !html.contains('**');
  }

  bool italics(String src) {
    final html = md.markdownToHtml(patchMarkdown(src));
    return html.contains('<em>');
  }

  group('the reported failures', () {
    test('a bold span ending the line after a full-width quote', () {
      // The case that prompted this: the closing ** ends the line, so nothing
      // follows it, and the character before it is ” (U+201D) — General
      // Punctuation, in no CJK block. Rules keyed on "CJK follows the closing
      // delimiter" could never fire here.
      expect(bolds('理解为：**“一场虽然充满挑战，但极其精彩的史诗级征途。”**'), isTrue);
    });

    test('bold between CJK on both sides', () {
      expect(bolds('以下是**2026年（星期四）**主导'), isTrue);
    });

    test('bold opened after CJK, closed before CJK punctuation', () {
      expect(bolds('英雄**奥德修斯（Odysseus）**的名字'), isTrue);
      expect(bolds('史诗**荷马（Homer）**的作品'), isTrue);
    });
  });

  group('boundaries that are not CJK but still break the parser', () {
    test('curly quotes', () => expect(bolds('“**强调**”'), isTrue));
    test('guillemets', () => expect(bolds('《**奥德赛**》'), isTrue));
    test('fullwidth brackets', () => expect(bolds('【**重点**】'), isTrue));
    test('emoji', () => expect(bolds('🎯**目标**🎯'), isTrue));
    test('an accented letter', () => expect(bolds('café**gras**café'), isTrue));
    test('Korean', () => expect(bolds('한국어**강조**입니다'), isTrue));
    test('Japanese', () => expect(bolds('これは**強調**です'), isTrue));
  });

  group('positions within the text', () {
    test('at the very start', () => expect(bolds('**开头**的文字'), isTrue));
    test('at the very end', () => expect(bolds('文字的**结尾**'), isTrue));
    test('alone on a line', () => expect(bolds('**整行都是粗体**'), isTrue));
    test('several spans on one line', () {
      final html = md.markdownToHtml(patchMarkdown('第**一**和第**二**个'));
      expect(RegExp('<strong>').allMatches(html).length, 2);
    });
  });

  group('other delimiters', () {
    test('single asterisk italics', () => expect(italics('这是*斜体*字'), isTrue));
    test('underscore bold', () => expect(bolds('这是__粗体__字'), isTrue));
  });

  group('what must be left alone', () {
    test('plain ASCII emphasis already works', () {
      expect(bolds('a **bold** word'), isTrue);
      // …and is not rewritten, since it already flanks correctly.
      expect(patchMarkdown('a **bold** word'), 'a **bold** word');
    });

    test('a lone asterisk is not emphasis', () {
      expect(patchMarkdown('2 * 3 = 6'), '2 * 3 = 6');
    });

    test('empty and plain text pass through unchanged', () {
      expect(patchMarkdown(''), '');
      expect(patchMarkdown('没有强调的普通文字'), '没有强调的普通文字');
    });

    test('a bullet list is not mistaken for emphasis', () {
      final html = md.markdownToHtml(patchMarkdown('* 第一项\n* 第二项'));
      expect(html, contains('<li>'));
      expect(html, isNot(contains('<em>')));
    });

    test('code spans keep their asterisks literal', () {
      final html = md.markdownToHtml(patchMarkdown('用 `**not bold**` 表示'));
      expect(html, contains('<code>'));
      expect(html, isNot(contains('<strong>')));
    });

    test('code is passed through byte for byte, even when underscores in '
        'prose code and in a code block would pair up', () {
      // An LLM reply as it arrives: the `_` in the heading's code span used to
      // pair with the first `_` in the block, turning both into `*` - in the
      // code shown, copied and saved.
      const src =
          '### 2. 保存为 `snake_game.py`\n'
          '\n'
          '```python\n'
          'CELL_SIZE = 24             # 每个格子的大小\n'
          'WINDOW_WIDTH = GRID_WIDTH * CELL_SIZE\n'
          '```\n'
          '\n'
          '- 运行：\n'
          '   ~~~\n'
          '   __init__ **kw**\n'
          '   ~~~\n'
          '用 `a_b` 和 `c_d` 表示';
      expect(patchMarkdown(src), src);
    });

    test('a code block left open runs to the end, still untouched', () {
      const src = '前文\n```\nx_1 = y_1\n';
      expect(patchMarkdown(src), src);
    });
  });

  group('code inside emphasis', () {
    test('a bold span that wraps a code span is still repaired', () {
      final html = md.markdownToHtml(patchMarkdown('看**用 `x_y` 表示**吧'));
      expect(html, contains('<strong>'));
      expect(html, contains('<code>x_y</code>'));
    });

    test('prose after a code block is still repaired', () {
      final html = md.markdownToHtml(
        patchMarkdown('```\na_b\n```\n这是**重点**内容'),
      );
      expect(html, contains('<code>a_b\n</code>'));
      expect(html, contains('<strong>'));
    });
  });
}
