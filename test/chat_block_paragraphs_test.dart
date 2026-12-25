import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// Each paragraph inside a quote or a list item is drawn as a block of its
/// own, 16 px below the block before it as top-level paragraphs are, and is
/// copied on a line of its own (owner, 2026-11-26, C). They were drawn and
/// copied run together on one line: "ends here.Its second paragraph.".
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  String? copied;
  setUp(() => copied = null);

  /// [data] in a reply 390 px wide, drawn until no frame is asked for, as
  /// the app draws it.
  Future<void> show(
    WidgetTester tester,
    String data, {
    String locale = 'en',
  }) async {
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
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nHost(
        locale: Locale(locale),
        Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: AppMarkdown(data: data, fontSize: 16),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The innermost text holding [words].
  RenderParagraph text(WidgetTester tester, String words) => tester
      .allRenderObjects
      .whereType<RenderParagraph>()
      .lastWhere((p) => p.text.toPlainText().contains(words));

  /// Where [words] are drawn on screen.
  Rect drawn(WidgetTester tester, String words) {
    final paragraph = text(tester, words);
    final at = paragraph.text.toPlainText().indexOf(words);
    final boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: at, extentOffset: at + words.length),
    );
    return MatrixUtils.transformRect(
      paragraph.getTransformTo(null),
      boxes.map((b) => b.toRect()).reduce((a, b) => a.expandToInclude(b)),
    );
  }

  /// Where the text [at] characters into [words] is drawn.
  Offset place(WidgetTester tester, String words, int at) {
    final paragraph = text(tester, words);
    final offset = paragraph.text.toPlainText().indexOf(words) + at;
    return paragraph.localToGlobal(
      paragraph.getOffsetForCaret(TextPosition(offset: offset), Rect.zero) +
          const Offset(0, 6),
    );
  }

  /// The room between the text holding [above] and the text holding
  /// [below], and how far right of the first the second starts.
  ({double gap, double indent}) between(
    WidgetTester tester,
    String above,
    String below,
  ) {
    final a = text(tester, above);
    final b = text(tester, below);
    final aAt = a.localToGlobal(Offset.zero);
    final bAt = b.localToGlobal(Offset.zero);
    return (gap: bAt.dy - (aAt.dy + a.size.height), indent: bAt.dx - aAt.dx);
  }

  /// Ctrl+[keys], one after the other.
  Future<void> press(WidgetTester tester, List<LogicalKeyboardKey> keys) async {
    for (final key in keys) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }
  }

  /// A click in the reply, then Select all and Copy.
  Future<void> copyAll(WidgetTester tester) async {
    final gesture = await tester.startGesture(
      tester.getTopLeft(find.byType(AppMarkdown)) + const Offset(4, 4),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.up();
    await gesture.removePointer();
    await tester.pumpAndSettle();
    await press(tester, [LogicalKeyboardKey.keyA, LogicalKeyboardKey.keyC]);
  }

  const en =
      'Top one.\n\n'
      'Top two.\n\n'
      '> Quote one ends here.\n'
      '>\n'
      '> Quote two.\n'
      '>\n'
      '> Quote three.\n\n'
      '- Bullet one ends here.\n\n'
      '  Bullet two.\n'
      '- Bullet next\n\n'
      '1. Number one ends here.\n\n'
      '   Number two.\n\n'
      '   - Nested one ends here.\n\n'
      '     Nested two.\n\n'
      '   After the nested list.\n'
      '2. Number next\n\n'
      '> Quote intro:\n'
      '>\n'
      '> - Quoted item\n'
      '>\n'
      '> Quote after the list.\n\n'
      '- Item before its quote.\n\n'
      '  > Item quote one.\n'
      '  >\n'
      '  > Item quote two.\n\n'
      '> Before the heading.\n'
      '>\n'
      '> #### A heading in a quote\n'
      '>\n'
      '> After the heading.\n';

  /// Each pair: a paragraph (or the text that ends with it) and the
  /// paragraph drawn after it.
  const enPairs = [
    ('Top one.', 'Top two.'),
    ('Quote one ends here.', 'Quote two.'),
    ('Quote two.', 'Quote three.'),
    ('Bullet one ends here.', 'Bullet two.'),
    ('Number one ends here.', 'Number two.'),
    ('Nested one ends here.', 'Nested two.'),
    // The text holding "Number two." holds the nested list under it.
    ('Number two.', 'After the nested list.'),
    // ...and "Quote intro:" the quoted list.
    ('Quote intro:', 'Quote after the list.'),
    ('Item quote one.', 'Item quote two.'),
    ('Before the heading.', 'A heading in a quote'),
    ('A heading in a quote', 'After the heading.'),
  ];

  testWidgets('a quote\'s and a list item\'s paragraphs are drawn 16 px '
      'apart, each starting where the one before it does, as top-level '
      'paragraphs are, en', (tester) async {
    await show(tester, en);
    for (final (above, below) in enPairs) {
      final (:gap, :indent) = between(tester, above, below);
      expect(gap, moreOrLessEquals(16), reason: '"$above" to "$below"');
      expect(indent, moreOrLessEquals(0), reason: '"$above" to "$below"');
    }
  });

  testWidgets('a list after a paragraph or a list in a quote starts below '
      'it', (tester) async {
    await show(tester, en);
    final intro = drawn(tester, 'Quote intro:');
    final item = drawn(tester, 'Quoted item');
    expect(item.top, greaterThanOrEqualTo(intro.bottom));
    await show(tester, '> - A bullet in a quote\n>\n> 1. A number after it');
    expect(
      drawn(tester, 'A number').top,
      greaterThanOrEqualTo(drawn(tester, 'A bullet').bottom),
    );
  });

  testWidgets('Select all copies each paragraph of a quote or a list item '
      'on a line of its own, as top-level paragraphs, en', (tester) async {
    await show(tester, en);
    await copyAll(tester);
    expect(
      copied,
      'Top one.\n'
      'Top two.\n'
      'Quote one ends here.\n'
      'Quote two.\n'
      'Quote three.\n'
      '• Bullet one ends here.\n'
      'Bullet two.\n'
      '• Bullet next\n'
      '1. Number one ends here.\n'
      'Number two.\n'
      '  • Nested one ends here.\n'
      'Nested two.\n'
      'After the nested list.\n'
      '2. Number next\n'
      'Quote intro:\n'
      '• Quoted item\n'
      'Quote after the list.\n'
      '• Item before its quote.\n'
      'Item quote one.\n'
      'Item quote two.\n'
      'Before the heading.\n'
      'A heading in a quote\n'
      'After the heading.',
    );
  });

  const zh =
      '顶层第一段。\n\n'
      '顶层第二段。\n\n'
      '> 引用的第一段。\n'
      '>\n'
      '> 引用的第二段。\n\n'
      '- 条目的第一段。\n\n'
      '  条目的第二段。\n'
      '- 下一个条目\n\n'
      '1. 编号条目的第一段。\n\n'
      '   编号条目的第二段。\n';

  testWidgets('a quote\'s and a list item\'s paragraphs are drawn 16 px '
      'apart and copied on lines of their own, zh', (tester) async {
    await show(tester, zh, locale: 'zh');
    for (final (above, below) in [
      ('顶层第一段。', '顶层第二段。'),
      ('引用的第一段。', '引用的第二段。'),
      ('条目的第一段。', '条目的第二段。'),
      ('编号条目的第一段。', '编号条目的第二段。'),
    ]) {
      final (:gap, :indent) = between(tester, above, below);
      expect(gap, moreOrLessEquals(16), reason: '"$above" to "$below"');
      expect(indent, moreOrLessEquals(0), reason: '"$above" to "$below"');
    }
    await copyAll(tester);
    expect(
      copied,
      '顶层第一段。\n'
      '顶层第二段。\n'
      '引用的第一段。\n'
      '引用的第二段。\n'
      '• 条目的第一段。\n'
      '条目的第二段。\n'
      '• 下一个条目\n'
      '1. 编号条目的第一段。\n'
      '编号条目的第二段。',
    );
  });

  testWidgets('a first drag across the paragraphs of an item copies them on '
      'lines of their own', (tester) async {
    await show(tester, '- Bullet one ends here.\n\n  Bullet two.\n- Next');
    final from = place(tester, 'Bullet one', 1);
    final to = place(tester, 'Bullet two', 3);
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
    await press(tester, [LogicalKeyboardKey.keyC]);
    expect(copied, 'ullet one ends here.\nBul');
  });

  // CommonMark: a tight list's paragraphs are not wrapped, so its items'
  // text is inline, and stays one text as before.
  testWidgets('a tight item\'s text after a block stays in the item\'s text, '
      'on the line after it', (tester) async {
    await show(tester, '- Tight start.\n  ```\n  code\n  ```\n  Tight end.');
    expect(text(tester, 'Tight start.'), same(text(tester, 'Tight end.')));
    await copyAll(tester);
    expect(copied, '• Tight start.\ncode\nTight end.');
  });

  testWidgets('a code block in a quote is drawn where it was when a list '
      'follows it', (tester) async {
    await show(tester, '> ```\n> code alone\n> ```');
    final alone = drawn(tester, 'code alone');
    await show(tester, '> ```\n> code alone\n> ```\n> - an item after it');
    expect(drawn(tester, 'code alone'), alone);
    expect(
      drawn(tester, 'an item').top,
      greaterThanOrEqualTo(drawn(tester, 'code alone').bottom),
    );
  });
}
