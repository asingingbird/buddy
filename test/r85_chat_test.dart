import 'dart:io';
import 'dart:math';

import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_html.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/markdown_patch.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as m;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

const _labels = ShareLabels(
  subtitle: '19 Nov 2026 · 1 turn',
  disclaimer: 'AI-generated content, for reference only',
  footer: 'Shared from Buddy',
  sources: 'Sources',
  codeTitle: 'Code',
  stopped: 'Stopped',
  pictureLeftOut: 'Picture left out',
);

String _share(String reply) => shareHtml(
  ShareConversation(
    title: 'Notes',
    date: DateTime(2026, 11, 19),
    turns: [
      ShareTurn(messageIds: const {'1'}, reply: reply),
    ],
  ),
  labels: _labels,
  images: const {},
);

/// [nodes] written out whole: every element's tag, attributes and children,
/// and every text, so two parses compare exactly.
String _tree(List<m.Node> nodes) {
  final out = StringBuffer();
  void write(m.Node node) {
    if (node is m.Element) {
      final attributes = node.attributes.entries.toList()
        ..sort((a, b) => a.key.compareTo(b.key));
      out.write('<${node.tag}');
      for (final MapEntry(:key, :value) in attributes) {
        out.write(' $key="$value"');
      }
      out.write('>');
      node.children?.forEach(write);
      out.write('</${node.tag}>');
    } else {
      out.write('[${node.textContent}]');
    }
  }

  nodes.forEach(write);
  return out.toString();
}

/// [text] parsed with [set], as the markdown package parses it by itself, or
/// as Chat parses it; null when the parser throws.
String? _parsed(String text, m.ExtensionSet set, {required bool chat}) {
  final document = m.Document(
    extensionSet: chat ? m.ExtensionSet.none : set,
    blockSyntaxes: chat ? replyBlockSyntaxes(set) : null,
    inlineSyntaxes: chat ? set.inlineSyntaxes : null,
    encodeHtml: set == m.ExtensionSet.gitHubWeb,
  );
  try {
    final tree = _tree(document.parseLines(text.split('\n')));
    final references = document.linkReferences.values.map(
      (r) => '${r.label}|${r.destination}|${r.title}',
    );
    return '$tree ${references.join(' ')} ${document.footnoteLabels}';
    // markdown 7.3.1 throws a RangeError on CHAT-50's texts, a TypeError on
    // a referenced footnote ending in a list and an AssertionError where its
    // block parser stops advancing.
  } on Error {
    return null;
  }
}

/// Short texts of the pieces Markdown blocks are made of, many of them link
/// reference definitions, whole or cut short, with backslashes.
List<String> _randomTexts(int count) {
  const pieces = [
    '[',
    ']',
    '\\',
    '\\',
    '[a]: ',
    '[a]:',
    '<',
    '>',
    'b',
    ' ',
    '"t',
    '"',
    "'",
    '(',
    ')',
    '- ',
    '* ',
    '1. ',
    '> ',
    '# ',
    '    ',
    '```',
    '~~~',
    '---',
    '===',
    '|',
    '| a | b |',
    '|---|---|',
    ':',
    '*',
    '_',
    '`',
    r'$',
    '^',
    '[^1]: ',
    '[^1]',
    '> [!NOTE]',
    '<div>',
    'http://x.y',
    '中文',
    '\t',
    'x',
  ];
  final random = Random(85);
  return [
    for (var i = 0; i < count; i++)
      [
        for (var line = random.nextInt(5) + 1; line > 0; line--)
          [
            for (var piece = random.nextInt(8) + 1; piece > 0; piece--)
              pieces[random.nextInt(pieces.length)],
          ].join(),
      ].join(random.nextInt(4) == 0 ? '\n\n' : '\n'),
  ];
}

/// [data] in a reply, selected by a mouse drag from [from] to [to] (and then
/// all of it, when [all]), and copied: what the clipboard got.
Future<String?> _copy(
  WidgetTester tester,
  String data, {
  required String from,
  required String to,
  String locale = 'en',
  bool all = false,
}) async {
  String? copied;
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  tester.view.physicalSize = const Size(600, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    l10nHost(
      locale: Locale(locale),
      Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: AppMarkdown(data: data, fontSize: 16),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final gesture = await tester.startGesture(
    tester.getTopLeft(find.textContaining(from).first) + const Offset(1, 6),
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump();
  await gesture.moveTo(
    tester.getTopRight(find.textContaining(to).last) + const Offset(-1, 6),
  );
  await tester.pump();
  await gesture.up();
  await tester.pumpAndSettle();
  for (final key in [
    if (all) LogicalKeyboardKey.keyA,
    LogicalKeyboardKey.keyC,
  ]) {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }
  return copied;
}

void main() {
  // CHAT-50: markdown 7.3.1's LinkParser reads past the end of a link
  // reference definition whose lines end in a backslash inside its label,
  // destination or title, or in the "<" opening its destination, and threw
  // a RangeError.
  group('a link definition markdown reads past the end of', () {
    // Each reply, and the text the paragraph that ends it shows.
    const replies = {
      '[\\': '[\\',
      '[abc\\': '[abc\\',
      '[\\\n- \$': '[\\',
      '[a\nb\\': 'b\\',
      'Intro.\n\n[\\': '[\\',
      '- [\\': '[\\',
      '> [\\': '[\\',
      '[\\\n# Title': '[\\',
      '[\\\n\nNext.': '[\\',
      '[a]: <b\\': '[a]: &lt;b\\',
      '[a]: b\\': '[a]: b\\',
      '[a]: b "t\\': '[a]: b',
      '[a]: b\n"t\\': 't\\',
      '[路径\\': '[路径\\',
      '[a]:<': '[a]:&lt;',
    };
    for (final MapEntry(key: reply, value: shown) in replies.entries) {
      final name = reply.replaceAll('\n', r'\n');
      test('is searched and shared as text: $name', () {
        final runs = markdownSearchText(reply).runs.join('\n');
        expect(runs, contains(shown.replaceAll('&lt;', '<')));
        expect(_share(reply), contains(shown));
      });
      testWidgets('is drawn as text: $name', (tester) async {
        await tester.pumpWidget(
          l10nHost(Scaffold(body: AppMarkdown(data: reply, fontSize: 16))),
        );
        expect(tester.takeException(), isNull);
        expect(
          find.textContaining(shown.replaceAll('&lt;', '<')),
          findsWidgets,
        );
      });
    }
  });

  group('every other text', () {
    test("parses as markdown's own parser parses it", () {
      final docs = [
        'DESIGN.md',
        'README.md',
        for (final folder in ['docs', 'website'])
          for (final file in Directory(folder).listSync(recursive: true))
            if (file is File &&
                file.path.endsWith('.md') &&
                !file.path.contains('review'))
              file.path,
      ];
      final texts = [
        for (final path in docs) File(path).readAsStringSync(),
        ..._randomTexts(8000),
      ];
      var threw = 0;
      for (final set in [
        m.ExtensionSet.gitHubFlavored,
        m.ExtensionSet.gitHubWeb,
      ]) {
        for (final text in texts) {
          final before = _parsed(text, set, chat: false);
          final now = _parsed(text, set, chat: true);
          expect(now, isNotNull, reason: text);
          if (before == null) {
            threw++;
          } else {
            expect(now, before, reason: text);
          }
        }
      }
      // The random texts hold some that threw, now parsed.
      expect(threw, greaterThan(0));
    });

    test("keeps markdown's own block syntaxes in their order", () {
      // ignore: deprecated_member_use
      final own = m.BlockParser(const [], m.Document()).standardBlockSyntaxes;
      for (final set in [
        m.ExtensionSet.gitHubFlavored,
        m.ExtensionSet.gitHubWeb,
      ]) {
        final expected = [...set.blockSyntaxes, ...own];
        final chat = replyBlockSyntaxes(set);
        expect(chat, hasLength(expected.length));
        for (var i = 0; i < expected.length; i++) {
          // Chat's own table, footnote, link definition, paragraph and
          // heading syntaxes stand in for markdown's, and its quote, list
          // and alert syntaxes, which count how deep a reply nests
          // (CHAT-51 line 7).
          if (expected[i] is m.TableSyntax ||
              expected[i] is m.FootnoteDefSyntax ||
              expected[i] is m.LinkReferenceDefinitionSyntax ||
              expected[i] is m.ParagraphSyntax ||
              expected[i] is m.HeaderSyntax ||
              expected[i] is m.SetextHeaderSyntax ||
              expected[i] is m.BlockquoteSyntax ||
              expected[i] is m.UnorderedListSyntax ||
              expected[i] is m.AlertBlockSyntax) {
            expect(chat[i].runtimeType, isNot(expected[i].runtimeType));
            expect(chat[i].pattern, same(expected[i].pattern));
          } else {
            expect(chat[i], same(expected[i]));
          }
        }
      }
    });

    test('hands the lines of a definition it cannot read to a paragraph', () {
      for (final (text, html) in [
        ('[\\\n- x', '<p>[\\</p>\n<ul>\n<li>x</li>\n</ul>\n'),
        (
          '[a\nb\\\n\n> q',
          '<p>[a\nb\\</p>\n<blockquote>\n<p>q</p>\n</blockquote>\n',
        ),
        (
          '[a]: b\\\n\n[c]: d\n\n[c]',
          '<p>[a]: b\\</p>\n<p><a href="d">c</a></p>\n',
        ),
      ]) {
        final document = m.Document(
          extensionSet: m.ExtensionSet.gitHubFlavored,
          blockSyntaxes: replyBlockSyntaxes(m.ExtensionSet.gitHubFlavored),
        );
        expect(
          '${m.renderToHtml(document.parseLines(text.split('\n')))}\n',
          html,
        );
      }
    });
  });

  // Two more texts markdown 7.3.1 threw on, found by the CHAT-50 corpus: a
  // referenced footnote whose definition ends in a list (a TypeError when
  // the footnote's backlink was appended to the list), and a line both the
  // table and the link definition decline ("BlockParser.parseLines is not
  // advancing").
  group('a footnote ending in a list, and a table head starting with "["', () {
    // Each reply, what it shows, and what its shared page holds: the
    // footnote's backlink at the end of its list, as markdown appends it to
    // a footnote's last block, and the paragraph GitHub's Markdown makes of
    // a table head whose cells don't match its delimiter row.
    const replies = {
      'Text[^1]\n\n[^1]: - item': ('item', 'footnote-backref">↩</a></ul>'),
      '正文[^1]\n\n[^1]: - 第一项': ('第一项', 'footnote-backref">↩</a></ul>'),
      'See[^n]\n\n[^n]: Sources:\n    1. one\n    2. two': (
        'two',
        'footnote-backref">↩</a></ol>',
      ),
      '[a] | b | c\n|---|---|': ('[a] | b | c', '<p>[a] | b | c'),
      '[注] | 名称 | 大小\n|---|---|': ('[注] | 名称 | 大小', '<p>[注] | 名称 | 大小'),
      '[Docs](https://a.b) | Size\n|---|---|---|\n| x | 1 |': (
        'Size',
        '<a href="https://a.b">Docs</a> | Size',
      ),
    };
    for (final MapEntry(key: reply, value: (shown, page)) in replies.entries) {
      final name = reply.replaceAll('\n', r'\n');
      test('is searched and shared: $name', () {
        expect(markdownSearchText(reply).runs.join('\n'), contains(shown));
        expect(_share(reply), contains(page));
      });
      testWidgets('is drawn: $name', (tester) async {
        await tester.pumpWidget(
          l10nHost(Scaffold(body: AppMarkdown(data: reply, fontSize: 16))),
        );
        expect(tester.takeException(), isNull);
        expect(find.textContaining(shown), findsWidgets);
      });
    }
  });

  // CHAT-51 line 2: a table's rows and a list's items are copied on lines of
  // their own, as paragraphs are (CHAT-38 line 4); a tab between a row's
  // cells and each item after its bullet or number (owner, 2026-11-19,
  // CHAT-51.2 A; r86_chat_test.dart).
  group('a selection across a table and lists', () {
    const replies = {
      'en': (
        'First paragraph here.\n\n| Name | Size |\n|---|---|\n| apple | 3 |\n'
            '| pear | 5 |\n\n- bullet one\n- bullet two\n\n1. step one\n'
            '2. step two\n\nLast paragraph.',
        'First paragraph here.\nName\tSize\napple\t3\npear\t5\n• bullet one\n'
            '• bullet two\n1. step one\n2. step two\nLast paragraph.',
        'First',
        'Last',
      ),
      'zh': (
        '第一段在这里。\n\n| 名称 | 大小 |\n|---|---|\n| 苹果 | 3 |\n| 梨 | 5 |\n\n'
            '- 第一项\n- 第二项\n\n1. 第一步\n2. 第二步\n\n最后一段。',
        '第一段在这里。\n名称\t大小\n苹果\t3\n梨\t5\n• 第一项\n• 第二项\n1. 第一步\n'
            '2. 第二步\n最后一段。',
        '第一段',
        '最后',
      ),
    };
    for (final MapEntry(key: locale, value: (data, copied, from, to))
        in replies.entries) {
      for (final all in [false, true]) {
        testWidgets('copies each row and item on a line of its own, $locale, '
            '${all ? 'select all' : 'drag'}', (tester) async {
          expect(
            await _copy(
              tester,
              data,
              from: from,
              to: to,
              locale: locale,
              all: all,
            ),
            copied,
          );
        });
      }
    }

    testWidgets('copies a nested list item by item', (tester) async {
      expect(
        await _copy(
          tester,
          'Intro.\n\n- one\n  - inner a\n  - inner b\n- two\n\nEnd.',
          from: 'Intro',
          to: 'End',
        ),
        'Intro.\n• one\n  • inner a\n  • inner b\n• two\nEnd.',
      );
    });

    testWidgets('keeps a cell that wraps in one piece', (tester) async {
      const long =
          'a cell long enough to wrap over two lines in a column of half the '
          'reply';
      expect(
        await _copy(
          tester,
          'Intro.\n\n| Name | Note |\n|---|---|\n| apple | $long |\n\nEnd.',
          from: 'Intro',
          to: 'End',
        ),
        'Intro.\nName\tNote\napple\t$long\nEnd.',
      );
    });

    testWidgets('adds no selection to a reply that is not selectable', (
      tester,
    ) async {
      await tester.pumpWidget(
        l10nHost(
          const Scaffold(
            body: AppMarkdown(
              data: '| a | b |\n|---|---|\n| 1 | 2 |\n\n- one\n- two',
              fontSize: 16,
              selectable: false,
            ),
          ),
        ),
      );
      expect(find.byType(SelectionContainer), findsNothing);
      expect(find.textContaining('one'), findsOneWidget);
    });
  });
}
