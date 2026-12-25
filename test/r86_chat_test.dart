import 'dart:math';

import 'package:buddy/domain/search/search.dart';
import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_html.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/markdown_patch.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as m;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// The owner's answers of 2026-11-19 on Chat's round-85 page: CHAT-51.1 A
/// (a paragraph whose formatting marks times its length pass 50 million is
/// shown as typed) and CHAT-51.2 A (a copied table has a tab between its
/// cells, a copied list its bullets and numbers).

const _labels = ShareLabels(
  subtitle: '19 Nov 2026 · 1 turn',
  disclaimer: 'AI-generated content, for reference only',
  footer: 'Shared from Buddy',
  sources: 'Sources',
  codeTitle: 'Code',
  stopped: 'Stopped',
  pictureLeftOut: 'Picture left out',
);

String _share(String reply, {Map<int, Citation> citations = const {}}) =>
    shareHtml(
      ShareConversation(
        title: 'Notes',
        date: DateTime(2026, 11, 19),
        turns: [
          ShareTurn(
            messageIds: const {'1'},
            reply: reply,
            citations: citations,
          ),
        ],
      ),
      labels: _labels,
      images: const {},
    );

/// The milliseconds [run] takes.
int _ms(void Function() run) {
  final watch = Stopwatch()..start();
  run();
  return watch.elapsedMilliseconds;
}

/// How long searching or sharing [text] may take: room for a loaded machine
/// (a full suite, CI) over the tens of milliseconds it takes idle, and still
/// under the seconds the slow paths these tests guard took (3.4 s at 110,000
/// characters, 34 s at 330,000: CHAT-51 line 1; ten seconds for a long run
/// of letters: CHAT-51.1 A). PLAT-44 line 12: bounds of 500 ms failed at
/// 503 to 696 ms under a 40 % CPU quota, as PLAT-30 line 3 found for r84.
int _bound(String text) => text.length > 200000 ? 5000 : 2000;

/// How long drawing a reply of such a text may take: idle about half a
/// second, two seconds under a 40 % CPU quota.
const _drawBound = 5000;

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
  group('CHAT-51.1 A: a paragraph past the limit is shown as typed', () {
    // The card's pictures: 1,800 code spans in about 25,000 characters
    // (22,000 in Chinese), over the limit.
    const typed = {
      'en': (
        'Here are the steps from the build log:',
        'Run `npm ci` in `app/`, then `npm test`; ',
      ),
      'zh': ('以下是构建日志里的步骤：', '在 `app/` 里运行 `npm ci`，再运行 `npm test`；'),
    };
    for (final MapEntry(key: locale, value: (intro, step)) in typed.entries) {
      final data = '$intro\n\n${List.filled(600, step).join().trimRight()}';
      testWidgets('draws its marks, and the paragraph before as now, $locale', (
        tester,
      ) async {
        await tester.pumpWidget(
          l10nHost(
            locale: Locale(locale),
            Scaffold(
              body: SingleChildScrollView(
                child: AppMarkdown(data: data, fontSize: 16),
              ),
            ),
          ),
        );
        expect(find.textContaining(step.trimRight()), findsOneWidget);
        expect(find.text(intro), findsOneWidget);
      });
      test('searches and shares its marks, $locale', () {
        final runs = markdownSearchText(data).runs;
        expect(runs, [intro, List.filled(600, step).join().trimRight()]);
        final page = _share(data);
        expect(page, contains('<p>${step.trimRight()}'));
        expect(page, isNot(contains('<code>')));
      });
    }

    test('shares it with its HTML as text and no citation badges', () {
      final data = List.filled(
        600,
        'See [1] and <b>`npm ci`</b> in `app/`, then `npm test`; ',
      ).join();
      final page = _share(
        data,
        citations: const {1: Citation(title: 'npm', url: 'https://npmjs.com')},
      );
      expect(page, contains('See [1] and &lt;b&gt;`npm ci`&lt;/b&gt;'));
      expect(page, isNot(contains('class="cite"')));
      expect(page, isNot(contains('<b>')));
    });

    test('formats a paragraph at the limit, and types one past it', () {
      // 1,000 code spans: 2,000 marks; 25,000 characters make 50 million.
      String paragraph(int filler) =>
          '${List.filled(1000, '`c` ').join()}${'y' * filler}';
      final at = paragraph(21000);
      final past = paragraph(21001);
      expect(at.length * 2000, 50000000);
      expect(
        markdownSearchText(at).runs.where((run) => run == 'c'),
        hasLength(1000),
      );
      expect(markdownSearchText(past).runs, [past]);
    });

    // The ten-thousand-span texts of CHAT-51 line 1, and the 330,000
    // characters its test asks for: each took seconds.
    final slow = {
      '10,000 code spans':
          '`a` xb ${List.filled(10000, r'xx `c` xxx ').join()}',
      '10,000 code spans and escapes':
          '`a` xb ${List.filled(10000, r'\\ `c` \\\ ').join()}',
      '10,000 bold words': 'xb ${List.filled(10000, 'xx **b** xxx ').join()}',
      '10,000 links': 'xb ${List.filled(10000, 'xx [l](u) xxx ').join()}',
      '30,000 code spans (330,000 characters)':
          '`a` xb ${List.filled(30000, r'xx `c` xxx ').join()}',
    };
    for (final MapEntry(key: name, value: data) in slow.entries) {
      test('searches and shares $name in under ${_bound(data) ~/ 1000} s', () {
        expect(_ms(() => markdownSearchText(data)), lessThan(_bound(data)));
        expect(_ms(() => _share(data)), lessThan(_bound(data)));
      });
    }
    testWidgets('draws 10,000 code spans in under 5 s', (tester) async {
      final data = slow['10,000 code spans']!;
      final watch = Stopwatch()..start();
      await tester.pumpWidget(
        l10nHost(
          Scaffold(
            body: SingleChildScrollView(
              child: AppMarkdown(data: data, fontSize: 16),
            ),
          ),
        ),
      );
      expect(watch.elapsedMilliseconds, lessThan(_drawBound));
      expect(find.textContaining('xx `c` xxx'), findsOneWidget);
    });
  });

  group('CHAT-51.2 A: a copied table and list', () {
    // The card's examples, word for word.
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
        testWidgets('copies the card\'s example, $locale, '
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

    for (final all in [false, true]) {
      testWidgets('indents a nested item two spaces a level, '
          '${all ? 'select all' : 'drag'}', (tester) async {
        expect(
          await _copy(
            tester,
            'Intro.\n\n- one\n  - inner a\n    - deep\n  - inner b\n- two\n\n'
            '1. first\n   1. sub\n2. second\n\nEnd.',
            from: 'Intro',
            to: 'End',
            all: all,
          ),
          'Intro.\n• one\n  • inner a\n    • deep\n  • inner b\n• two\n'
          '1. first\n  1. sub\n2. second\nEnd.',
        );
      });
    }

    // An item drawn on the line of the item its list opens (`- - text`)
    // follows that item's marker, which already stands for its indent: the
    // two spaces a level copied "•   • text" (CHAT-51 line 11).
    for (final (locale, data, copied, from, to) in [
      (
        'en',
        'Intro.\n\n- - text\n- 1. first\n  2. second\n- - - deep\n'
            '  - next\n\n${'- ' * 12}far\n\nEnd.',
        'Intro.\n• • text\n• 1. first\n  2. second\n• • • deep\n  • next\n'
            '${'• ' * 12}far\nEnd.',
        'Intro',
        'End',
      ),
      (
        'zh',
        '开始。\n\n1. 1. 文本\n- > - 引用里的项\n- [ ] - 任务里的项\n\n结束。',
        '开始。\n1. 1. 文本\n• • 引用里的项\n• 任务里的项\n结束。',
        '开始',
        '结束',
      ),
    ]) {
      for (final all in [false, true]) {
        testWidgets('copies an item a list opens on its line, $locale, '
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

    testWidgets('numbers a list that starts at 3 as drawn, zh', (tester) async {
      expect(
        await _copy(
          tester,
          '开始。\n\n3. 第三步\n4. 第四步\n\n结束。',
          from: '开始',
          to: '结束',
          locale: 'zh',
        ),
        '开始。\n3. 第三步\n4. 第四步\n结束。',
      );
    });

    testWidgets('keeps an empty cell\'s place with its tab', (tester) async {
      expect(
        await _copy(
          tester,
          'Intro.\n\n| a | b | c |\n|---|---|---|\n| 1 |  | 3 |\n|  | 5 | 6 |'
          '\n\nEnd.',
          from: 'Intro',
          to: 'End',
        ),
        'Intro.\na\tb\tc\n1\t\t3\n\t5\t6\nEnd.',
      );
    });

    testWidgets('copies a task list without bullets, as it draws boxes', (
      tester,
    ) async {
      expect(
        await _copy(
          tester,
          'Intro.\n\n- [ ] todo\n- [x] done\n\nEnd.',
          from: 'Intro',
          to: 'End',
        ),
        'Intro.\ntodo\ndone\nEnd.',
      );
    });
  });

  // ChkChat85 on CHAT-51 line 2's fix: the containers that copy a table's
  // rows and a list's items on lines of their own joined the reply's
  // selection only on a later frame, so a first long-press on Android picked
  // a word from another block ("apple" copied "."). Code blocks did so before.
  group('a first long-press on a freshly drawn reply', () {
    /// Where [word]'s character [at] is drawn, in the smallest text holding
    /// it.
    Offset inWord(WidgetTester tester, String word, int at) {
      RenderParagraph? paragraph;
      for (final element
          in find.textContaining(word, findRichText: true).evaluate()) {
        final box = element.renderObject;
        if (box is RenderParagraph &&
            (paragraph == null ||
                box.text.toPlainText().length <
                    paragraph.text.toPlainText().length)) {
          paragraph = box;
        }
      }
      final offset = paragraph!.text.toPlainText().indexOf(word) + at;
      return paragraph.localToGlobal(
        paragraph.getOffsetForCaret(TextPosition(offset: offset), Rect.zero) +
            const Offset(0, 6),
      );
    }

    final cases = [
      (
        'a table cell',
        'en',
        'Intro.\n\n| Name | Size |\n|---|---|\n| apple | 3 |',
        'apple',
        'apple',
      ),
      ('a list item', 'en', 'Intro.\n\n- one\n- two\n\nEnd.', 'two', 'two'),
      (
        'a code line',
        'en',
        'Intro.\n\n```dart\nfinal a = 1;\n```\n\n- item',
        'final a',
        'final',
      ),
      (
        'a table cell',
        'zh',
        '第一段。\n\n| 名称 | 大小 |\n|---|---|\n| 苹果 | 3 |',
        '苹果',
        '果',
      ),
      ('a list item', 'zh', '第一段。\n\n- 第一项\n- 第二项\n\n最后。', '第二项', '二'),
    ];
    for (final (what, locale, data, word, copied) in cases) {
      testWidgets('selects the word pressed in $what, $locale', (tester) async {
        String? clip;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              clip = (call.arguments as Map)['text'] as String?;
            }
            if (call.method == 'Clipboard.hasStrings') return {'value': false};
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );
        tester.view.physicalSize = const Size(390, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nHost(
            locale: Locale(locale),
            Scaffold(
              body: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: AppMarkdown(data: data, fontSize: 16),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.longPressAt(inWord(tester, word, 1));
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(clip, copied);
      }, variant: TargetPlatformVariant.only(TargetPlatform.android));
    }
  });

  // ChkChat85 on 796bc6e9: GitHub's inline syntaxes are now listed by hand at
  // each of the three places a reply is parsed; dropping them passed every
  // test.
  group("GitHub's inline syntaxes", () {
    const reply = 'Keep ~~old~~ at www.example.com and <b>x</b> :smile:';
    test('strike through in search', () {
      final runs = markdownSearchText(reply).runs.join();
      expect(runs, contains('old'));
      expect(runs, isNot(contains('~~')));
      expect(
        markdownSearchText('保留 ~~旧的~~ 内容').runs.join(),
        isNot(contains('~~')),
      );
    });
    test('strike through, link, escape and draw emoji in a shared page', () {
      final page = _share(reply);
      expect(page, contains('<del>old</del>'));
      expect(page, contains('href="http://www.example.com"'));
      expect(page, contains('&lt;b&gt;x&lt;/b&gt;'));
      expect(page, contains('😄'));
    });
    testWidgets('strike through and link in the chat', (tester) async {
      await tester.pumpWidget(
        l10nHost(Scaffold(body: AppMarkdown(data: reply, fontSize: 16))),
      );
      final spans = <TextSpan>[];
      for (final text in tester.widgetList<RichText>(find.byType(RichText))) {
        text.text.visitChildren((span) {
          if (span is TextSpan) spans.add(span);
          return true;
        });
      }
      bool struck(TextSpan span) =>
          span.style?.decoration?.contains(TextDecoration.lineThrough) ?? false;
      expect(
        spans.where((span) => span.text == 'old' && struck(span)),
        isNotEmpty,
      );
      expect(
        spans.where(
          (span) => span.text == 'www.example.com' && span.recognizer != null,
        ),
        isNotEmpty,
      );
    });
  });

  // ChkChat86 on 313c8299.
  group('CHAT-51.2 A: a table whose first cells are empty', () {
    final cases = [
      (
        'after a paragraph',
        'Intro.\n\n| | b | c |\n|---|---|---|\n| x y | | z |\n\nEnd.',
        'Intro',
        'End',
        'Intro.\n\tb\tc\nx y\t\tz\nEnd.',
      ),
      (
        'opening the reply, zh',
        '| | 名称 | 大小 |\n|---|---|---|\n| 甲 | | 3 |\n\n结束。',
        '名称',
        '结束',
        '\t名称\t大小\n甲\t\t3\n结束。',
      ),
      (
        'from a cell with text before it',
        'Intro.\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nEnd.',
        'b',
        'End',
        'b\n1\t2\nEnd.',
      ),
    ];
    for (final (what, data, from, to, copied) in cases) {
      testWidgets('keeps the empty cells before the first, $what', (
        tester,
      ) async {
        expect(
          await _copy(
            tester,
            data,
            from: from,
            to: to,
            locale: what.endsWith('zh') ? 'zh' : 'en',
          ),
          copied,
        );
      });
    }
  });

  group('CHAT-51.2 A: a block inside a quote or a list item', () {
    final cases = [
      (
        'a quote\'s list',
        'en',
        '> Quote line\n> - quoted item a\n> - quoted item b\n\nEnd.',
        'Quote',
        'End',
        'Quote line\n• quoted item a\n• quoted item b\nEnd.',
      ),
      (
        'a quote\'s numbered list',
        'zh',
        '> 注意\n> 1. 第一步\n> 2. 第二步\n\n结束。',
        '注意',
        '结束',
        '注意\n1. 第一步\n2. 第二步\n结束。',
      ),
      (
        'an item\'s code block',
        'en',
        'Intro.\n\n- item:\n\n  ```\n  line one\n  line two\n  ```\n- next\n\nEnd.',
        'Intro',
        'End',
        'Intro.\n• item:\nline one\nline two\n• next\nEnd.',
      ),
      (
        'an item\'s table',
        'en',
        'Intro.\n\n- item:\n\n  | k | v |\n  |---|---|\n  | x | 1 |\n- next\n\nEnd.',
        'Intro',
        'End',
        'Intro.\n• item:\nk\tv\nx\t1\n• next\nEnd.',
      ),
    ];
    for (final (what, locale, data, from, to, copied) in cases) {
      testWidgets('starts $what on a line of its own, $locale', (tester) async {
        expect(
          await _copy(
            tester,
            data,
            from: from,
            to: to,
            locale: locale,
            all: true,
          ),
          copied,
        );
      });
    }
  });

  // ChkChat86: headings and table cells took the same seconds as
  // paragraphs, and a long run of letters with no space after it took ten
  // seconds in markdown's own inline parser, marks or none.
  group('CHAT-51.1 A: every block\'s text, and long unbroken runs', () {
    final spans = List.filled(10000, r'xx `c` xxx ').join();
    final slow = {
      'a heading with 10,000 code spans': '# $spans',
      'a setext heading with 10,000 code spans': '$spans\n---',
      'a table cell with 10,000 code spans': '| h |\n|---|\n| $spans |',
      'a run of 20,000 letters': 'Data: ${'a' * 20000}',
      'base64 ending in "=="': 'Key ${'QUJD' * 5000}==',
      'a hash before a full stop, zh': '哈希值 ${'0f' * 10000}。',
      'a run of 20,000 letters before a bare "@"': 'Mail ${'a' * 20000}@ now',
      'a run of 20,000 letters before ".x@"': 'Mail ${'a' * 20000}.x@ now',
      'a run of 100,000 letters in a paragraph':
          'Start ${'x' * 100000}. And more words after it.',
    };
    for (final MapEntry(key: name, value: data) in slow.entries) {
      test('searches and shares $name in under ${_bound(data) ~/ 1000} s', () {
        expect(_ms(() => markdownSearchText(data)), lessThan(_bound(data)));
        expect(_ms(() => _share(data)), lessThan(_bound(data)));
      });
    }
    test('shows a heading and a cell past the limit as typed', () {
      expect(markdownSearchText('# $spans').runs, [spans.trimRight()]);
      expect(
        markdownSearchText('| h |\n|---|\n| $spans |').runs.last,
        spans.trimRight(),
      );
    });
    testWidgets('draws a run of 20,000 letters in under 5 s', (tester) async {
      final watch = Stopwatch()..start();
      await tester.pumpWidget(
        l10nHost(
          Scaffold(
            body: SingleChildScrollView(
              child: AppMarkdown(
                data: slow['a run of 20,000 letters']!,
                fontSize: 16,
              ),
            ),
          ),
        ),
      );
      expect(watch.elapsedMilliseconds, lessThan(_drawBound));
    });

    // Passing a run in one step parses every text as before: markdown's
    // trees with and without it, for texts of runs next to every mark.
    test('parses every text with long runs as markdown parses it', () {
      final pieces = [
        'abc',
        'X9',
        'a' * 50,
        ' ',
        '\n',
        '.',
        '-',
        '_',
        '*',
        '~',
        '`',
        '[',
        ']',
        '(',
        ')',
        '<',
        '>',
        '&',
        r'\',
        ':',
        r'$',
        '@',
        '/',
        '=',
        '!',
        'www.',
        'http://',
        'user@ex.com',
        'example.com',
        '#',
        '|',
        '中文',
        ' ',
        '\t',
        ':smile:',
        '[[w]]',
        '[1]',
      ];
      final random = Random(86);
      String tree(String text, m.ExtensionSet set, bool skip) {
        // As a reply is parsed: the run after GitHub's own syntaxes.
        final document = m.Document(
          extensionSet: m.ExtensionSet.none,
          blockSyntaxes: replyBlockSyntaxes(set),
          inlineSyntaxes: [
            ...set.inlineSyntaxes,
            if (skip) UnbrokenRunSyntax(),
          ],
          encodeHtml: set == m.ExtensionSet.gitHubWeb,
        );
        return m.renderToHtml(document.parseLines(text.split('\n')));
      }

      final long = 'a' * 80;
      final texts = [
        // GitHub's e-mail autolink may start inside a run when a web
        // address's start was refused at the run's start.
        '* www.www.${long}user@ex.com',
        'x ww.$long@ex.com and more',
        '$long.b@ex.com',
        '($long+x@ex.co) and $long-y@ex.org.',
        '$long@ ${long}x@',
        for (var i = 0; i < 20000; i++)
          [
            for (var n = random.nextInt(12) + 1; n > 0; n--)
              pieces[random.nextInt(pieces.length)],
          ].join(),
      ];
      for (final text in texts) {
        for (final set in [
          m.ExtensionSet.gitHubFlavored,
          m.ExtensionSet.gitHubWeb,
        ]) {
          expect(tree(text, set, true), tree(text, set, false), reason: text);
        }
      }
    });
  });

  // ChkChat87 on 8269edc4 and 3b0b7611.
  group('a word or a line copied from a table, a quote or a list', () {
    String? clip;
    Future<void> host(WidgetTester tester, String data, String locale) async {
      clip = null;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            clip = (call.arguments as Map)['text'] as String?;
          }
          if (call.method == 'Clipboard.hasStrings') return {'value': false};
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      tester.view.physicalSize = const Size(600, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nHost(
          locale: Locale(locale),
          Scaffold(
            body: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: AppMarkdown(data: data, fontSize: 16),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    /// Where [word]'s character [at] is drawn, in the smallest text holding
    /// it.
    Offset inWord(WidgetTester tester, String word, int at) {
      RenderParagraph? paragraph;
      for (final element
          in find.textContaining(word, findRichText: true).evaluate()) {
        final box = element.renderObject;
        if (box is RenderParagraph &&
            (paragraph == null ||
                box.text.toPlainText().length <
                    paragraph.text.toPlainText().length)) {
          paragraph = box;
        }
      }
      final offset = paragraph!.text.toPlainText().indexOf(word) + at;
      return paragraph.localToGlobal(
        paragraph.getOffsetForCaret(TextPosition(offset: offset), Rect.zero) +
            const Offset(0, 6),
      );
    }

    Future<String?> copy(WidgetTester tester) async {
      clip = null;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      return clip;
    }

    Future<String?> clicks(WidgetTester tester, Offset at, int n) async {
      for (var k = 0; k < n; k++) {
        final gesture = await tester.startGesture(
          at,
          kind: PointerDeviceKind.mouse,
        );
        await gesture.up();
        await gesture.removePointer();
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
      return copy(tester);
    }

    Future<void> select(WidgetTester tester, Offset from, Offset to) async {
      final gesture = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await gesture.moveTo(Offset.lerp(from, to, 0.5)!);
      await tester.pump();
      await gesture.moveTo(to);
      await tester.pump();
      await gesture.up();
      await gesture.removePointer();
      await tester.pumpAndSettle();
    }

    Future<String?> drag(WidgetTester tester, Offset from, Offset to) async {
      await select(tester, from, to);
      return copy(tester);
    }

    /// The selection extended with Shift and [keys], then copied.
    Future<String?> extend(
      WidgetTester tester,
      List<LogicalKeyboardKey> keys,
    ) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      for (final key in keys) {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      return copy(tester);
    }

    // Each table, its words, and what a double-click on the first and a
    // long-press on the second select: a word, or one Chinese character.
    const tables = {
      'en': (
        'Start.\n\n| | bee | cat |\n|---|---|---|\n| x why | | zed |\n'
            '| | five | six |\n\nEnd.',
        'bee',
        'five',
        'six',
        'bee',
        'five',
      ),
      'zh': (
        '开始。\n\n| | 蜜蜂 | 猫 |\n|---|---|---|\n| | 五个 | 六个 |\n\n结束。',
        '蜜蜂',
        '五个',
        '六个',
        '蜂',
        '个',
      ),
    };
    for (final MapEntry(
          key: locale,
          value: (data, first, word, next, clicked, pressed),
        )
        in tables.entries) {
      testWidgets('double-clicks a word after empty cells, $locale', (
        tester,
      ) async {
        await host(tester, data, locale);
        expect(await clicks(tester, inWord(tester, first, 1), 2), clicked);
      }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
      testWidgets('triple-clicks a cell after empty cells, $locale', (
        tester,
      ) async {
        await host(tester, data, locale);
        expect(await clicks(tester, inWord(tester, word, 1), 3), word);
      }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
      testWidgets('long-presses a word after empty cells, $locale', (
        tester,
      ) async {
        await host(tester, data, locale);
        await tester.longPressAt(inWord(tester, word, 1));
        await tester.pumpAndSettle();
        expect(await copy(tester), pressed);
      }, variant: TargetPlatformVariant.only(TargetPlatform.android));
      testWidgets('drags across one row after empty cells, $locale', (
        tester,
      ) async {
        await host(tester, data, locale);
        expect(
          await drag(
            tester,
            inWord(tester, word, 0),
            inWord(tester, next, next.length),
          ),
          '$word\t$next',
        );
      });
    }

    // A quote in a quote is drawn on the line below its paragraph, with no
    // line break of the text's own before it. (A quote's list was drawn
    // beside its paragraph, where a drag to the end of its first item only
    // touched it; since the owner's C of 2026-11-26 the list starts on the
    // line below.)
    testWidgets('ends a copy that only touches a quote\'s quote at its text', (
      tester,
    ) async {
      await host(
        tester,
        'Start.\n\n> Quote line\n>\n> > inner quote\n\nEnd.',
        'en',
      );
      expect(
        await drag(
          tester,
          inWord(tester, 'Quote line', 0),
          inWord(tester, 'inner quote', 0),
        ),
        'Quote line',
      );
    });

    testWidgets('copies the item of a quote\'s list a drag passes over', (
      tester,
    ) async {
      await host(
        tester,
        'Start.\n\n> Quote line\n> - quoted a\n> - quoted b\n\nEnd.',
        'en',
      );
      expect(
        await drag(
          tester,
          inWord(tester, 'Quote line', 0),
          inWord(tester, 'quoted a', 8),
        ),
        'Quote line\n• quoted a',
      );
    });

    // A first drag from the start of a list item's or a quote's paragraph
    // to the margin left of a quote under it: Flutter left an empty
    // selection at the end of the block before them, which put a line break
    // before the copy ("\n• Item line").
    for (final (what, locale, data, from, to) in [
      (
        'a list item\'s',
        'en',
        'Start.\n\n- Item line\n\n  > quoted a\n\nEnd.',
        'Item line',
        'quoted a',
      ),
      (
        'a numbered item\'s',
        'en',
        'Start.\n\n1. Item line\n\n   > quoted a\n\nEnd.',
        'Item line',
        'quoted a',
      ),
      (
        'a quote\'s',
        'en',
        'Start.\n\n> Quote line\n>\n> > quoted a\n\nEnd.',
        'Quote line',
        'quoted a',
      ),
      (
        'a list item\'s',
        'zh',
        '开始。\n\n- 项目这一行\n\n  > 引用的话\n\n结束。',
        '项目这一行',
        '引用的话',
      ),
    ]) {
      testWidgets('starts a first drag from $what paragraph to the left of '
          'a quote under it with the paragraph, $locale', (tester) async {
        await host(tester, data, locale);
        expect(
          await drag(
            tester,
            inWord(tester, from, 0),
            inWord(tester, to, 0) - const Offset(12, 0),
          ),
          from,
        );
      });
    }

    // A click leaves an empty selection, which Copy copies as an empty text,
    // as Flutter's own selection does, though a copy leaves out the pieces a
    // selection only touches.
    testWidgets('copies an empty text after a click', (tester) async {
      await host(tester, 'Start.\n\n- Item line\n\n  > quoted a\n\nEnd.', 'en');
      expect(await clicks(tester, inWord(tester, 'Item line', 2), 1), '');
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    // Shift+Down and Shift+Home after a line end a selection at the start of
    // the block under it. Drawn in the line's text with no line break of the
    // text's own before it, the block is only touched, and adds no line
    // break to the copy (34d405c3; a bullet and a line break before).
    for (final (what, data, from) in [
      (
        'a list item\'s quote',
        'Start.\n\n- Item line\n\n  > quoted a\n\nEnd.',
        'Item line',
      ),
      (
        'a quote\'s quote',
        'Start.\n\n> Quote line\n>\n> > quoted a\n\nEnd.',
        'Quote line',
      ),
      (
        'a list item\'s code block',
        'Start.\n\n- Item line\n\n  ```\n  quoted a\n  ```\n\nEnd.',
        'Item line',
      ),
      (
        'a quote\'s table',
        'Start.\n\n> Quote line\n>\n> | quoted a | b |\n> |---|---|\n'
            '> | c | d |\n\nEnd.',
        'Quote line',
      ),
    ]) {
      testWidgets('ends a copy at the start of $what it only touches', (
        tester,
      ) async {
        await host(tester, data, 'en');
        await select(
          tester,
          inWord(tester, from, 0),
          inWord(tester, from, from.length) - const Offset(1, 0),
        );
        expect(
          await extend(tester, [
            LogicalKeyboardKey.arrowDown,
            LogicalKeyboardKey.home,
          ]),
          from,
        );
      }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
    }

    // The same keys from a paragraph or an item to the start of the next
    // item: the item is only touched, and its bullet or number was copied
    // alone on the copy's last line ("Start.\nPara line\n• ").
    for (final (what, data, from, copied) in [
      (
        'a bullet item',
        'Start.\n\nPara line\n\n- quoted a\n\nEnd.',
        'Para line',
        'Start.\nPara line',
      ),
      (
        'a numbered item',
        'Start.\n\nPara line\n\n1. quoted a\n\nEnd.',
        'Para line',
        'Start.\nPara line',
      ),
      (
        'the item after an item',
        'Start.\n\n- Item line\n- quoted a\n\nEnd.',
        'Item line',
        'Start.\n• Item line',
      ),
    ]) {
      testWidgets('ends a copy that only touches $what without its marker', (
        tester,
      ) async {
        await host(tester, data, 'en');
        await select(
          tester,
          inWord(tester, 'Start.', 0),
          inWord(tester, from, from.length) - const Offset(1, 0),
        );
        expect(
          await extend(tester, [
            LogicalKeyboardKey.arrowDown,
            LogicalKeyboardKey.home,
          ]),
          copied,
        );
      }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
    }

    testWidgets('copies a reply\'s own NUL as itself', (tester) async {
      await host(tester, 'Start a\u0000b here.\n\n- one\n- two\n\nEnd.', 'en');
      await tester.longPressAt(inWord(tester, 'Start', 1));
      await tester.pumpAndSettle();
      for (final key in [LogicalKeyboardKey.keyA]) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
      }
      expect(await copy(tester), 'Start a\u0000b here.\n• one\n• two\nEnd.');
    });

    // The line-start mark is a private-use character the copy's own text
    // does not hold (ChkChat88): with U+E000 and U+E001 in the reply, it is
    // neither of them.
    testWidgets('copies a reply\'s own private-use characters as themselves', (
      tester,
    ) async {
      await host(
        tester,
        'Start \uE000x\uE001.\n\n> Quote \uE000\n> - one \uE001\n> - two\n\nEnd.',
        'en',
      );
      await tester.longPressAt(inWord(tester, 'Start', 1));
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(
        await copy(tester),
        'Start \uE000x\uE001.\nQuote \uE000\n• one \uE001\n• two\nEnd.',
      );
    });

    for (final (locale, data, copied) in [
      (
        'en',
        'Start.\n\n- item:\n  > inner quote\n- next\n\nEnd.',
        'Start.\n• item:\ninner quote\n• next\nEnd.',
      ),
      (
        'zh',
        '开始。\n\n- 项目：\n  > 引用的话\n- 下一项\n\n结束。',
        '开始。\n• 项目：\n引用的话\n• 下一项\n结束。',
      ),
    ]) {
      testWidgets('starts a list item\'s quote on a line of its own, $locale', (
        tester,
      ) async {
        expect(
          await _copy(
            tester,
            data,
            from: locale == 'en' ? 'Start' : '开始',
            to: locale == 'en' ? 'End' : '结束',
            locale: locale,
            all: true,
          ),
          copied,
        );
      });
    }
  });
}
