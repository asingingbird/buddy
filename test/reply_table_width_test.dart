import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// CHAT-59 A (owner, 2026-11-30): a reply's table split words inside its
/// cells on every phone ("JavaScri|pt", "Reco|mmen|ded"), as its columns
/// always shared the reply's width equally. When its words can't all fit
/// the reply's width, its columns now take their content's width, each at
/// least its widest word and at most 60% of the reply, and the table
/// scrolls sideways in its own box, as a code block does; a table that
/// fits keeps its full-width look. Every word stays whole at its full size.
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  String? copied;
  setUp(() => copied = null);

  const four =
      '| Feature | Python | JavaScript | Rust |\n'
      '| --- | --- | --- | --- |\n'
      '| Typing | Dynamic | Dynamic | Static |\n'
      '| Performance | Moderate | Moderate | Excellent |\n'
      '| Concurrency | Threading | Asynchronous | Ownership |\n';
  const five =
      '| Plan | Monthly | Storage | Support | Recommended |\n'
      '| --- | --- | --- | --- | --- |\n'
      '| Starter | Free | 5 GB | Community | Beginners |\n'
      '| Professional | 12 dollars | 100 GB | Priority | Freelancers |\n'
      '| Enterprise | Custom | Unlimited | Dedicated | Organizations |\n';

  /// [data] in a reply drawn in a window [width] wide (16 px each side), as
  /// the app draws it.
  Future<void> show(
    WidgetTester tester,
    String data, {
    double width = 390,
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
    tester.view.physicalSize = Size(width, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nHost(
        locale: Locale(locale),
        theme: AppTheme.light(),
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

  // Each render object once: several elements share one.
  List<RenderTable> tables(WidgetTester tester) =>
      tester.allRenderObjects.whereType<RenderTable>().toSet().toList();

  /// The words of [table]'s cells drawn on more than one line.
  List<String> split(RenderTable table) {
    final out = <String>[];
    void visit(RenderObject node) {
      if (node is RenderParagraph) {
        final text = node.text.toPlainText();
        // Chinese breaks between any two letters: each is a word.
        for (final word in _word.allMatches(text)) {
          final tops = {
            for (final box in node.getBoxesForSelection(
              TextSelection(baseOffset: word.start, extentOffset: word.end),
            ))
              box.top.round(),
          };
          if (tops.length > 1) out.add(word.group(0)!);
        }
      }
      node.visitChildren(visit);
    }

    table.visitChildren(visit);
    return out;
  }

  /// The width of each of [table]'s columns, from its first row's cells.
  List<double> columns(RenderTable table) => [
    for (var x = 0; x < table.columns; x++) table.column(x).first.size.width,
  ];

  /// The sideways scroll a table is drawn in.
  ScrollPosition scrollOf(WidgetTester tester, RenderTable table) {
    final scrollable = tester
        .stateList<ScrollableState>(find.byType(Scrollable))
        .where((s) => s.position.axis == Axis.horizontal)
        .firstWhere(
          (s) =>
              s.context.findRenderObject()!.paintBounds.isFinite &&
              _contains(s.context.findRenderObject()!, table),
        );
    return scrollable.position;
  }

  for (final width in [320.0, 360.0, 390.0]) {
    testWidgets('at ${width.round()} px no word of a 4- or 5-column table '
        'is split', (tester) async {
      await show(tester, '$four\n$five', width: width);
      final drawn = tables(tester);
      expect(drawn, hasLength(2));
      for (final table in drawn) {
        expect(split(table), isEmpty);
      }
    });
  }

  testWidgets('a table whose words can\'t fit scrolls sideways in its own '
      'box; the rest of the reply keeps the reply\'s width', (tester) async {
    await show(tester, 'Here is how they compare.\n\n$five\nPick one.');
    const reply = 390.0 - 32;
    final table = tables(tester).single;
    expect(table.size.width, greaterThan(reply));
    // Each column at its content: Recommended and Organizations whole.
    final widths = columns(table);
    expect(widths.every((w) => w <= reply * 0.6 + 0.01), isTrue);
    final position = scrollOf(tester, table);
    expect(position.maxScrollExtent, closeTo(table.size.width - reply, 0.5));
    // The box is the reply's width; the text after it too.
    // The nearest scroll round the table: its own.
    final box = tester.getRect(
      find
          .ancestor(
            of: find.byWidgetPredicate((w) => w is Table),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(box.width, closeTo(reply, 0.5));
    final after = tester.allRenderObjects
        .whereType<RenderParagraph>()
        .firstWhere((p) => p.text.toPlainText().contains('Pick one.'));
    expect(after.size.width, lessThanOrEqualTo(reply + 0.5));

    // A swipe scrolls it to its end, and nothing else moves.
    final before = tester.getTopLeft(
      find.text('Pick one.', findRichText: true),
    );
    await tester.drag(
      find.text('Plan', findRichText: true),
      const Offset(-400, 0),
    );
    await tester.pumpAndSettle();
    expect(position.pixels, closeTo(position.maxScrollExtent, 0.5));
    expect(
      tester.getTopLeft(find.text('Pick one.', findRichText: true)),
      before,
    );
  });

  testWidgets('a table that fits keeps its full width, its columns shared '
      'equally', (tester) async {
    await show(
      tester,
      '| Name | Size | Colour |\n| --- | --- | --- |\n| apple | 3 | red |\n',
    );
    const reply = 390.0 - 32;
    final table = tables(tester).single;
    expect(table.size.width, closeTo(reply, 0.5));
    for (final w in columns(table)) {
      expect(w, closeTo(reply / 3, 0.5));
    }
    expect(scrollOf(tester, table).maxScrollExtent, 0);
  });

  testWidgets('a table whose words fit together but not in equal shares '
      'keeps its full width, the wide word\'s column widened', (tester) async {
    await show(
      tester,
      '| Internationalization | A | B |\n| --- | --- | --- |\n'
      '| x | y | z |\n',
    );
    const reply = 390.0 - 32;
    final table = tables(tester).single;
    expect(table.size.width, closeTo(reply, 0.5));
    expect(split(table), isEmpty);
    final widths = columns(table);
    expect(widths.first, greaterThan(reply / 3));
    expect(widths[1], closeTo(widths[2], 0.5));
    expect(scrollOf(tester, table).maxScrollExtent, 0);
  });

  testWidgets('a long cell in a table that scrolls wraps between words at '
      'most 60% of the reply wide', (tester) async {
    await show(
      tester,
      '| Plan | Monthly | Storage | Support | Recommended |\n'
      '| --- | --- | --- | --- | --- |\n'
      '| Starter | Free | 5 GB | Community | Beginners who want to try '
      'everything first and decide later on |\n',
    );
    const reply = 390.0 - 32;
    final table = tables(tester).single;
    expect(table.size.width, greaterThan(reply));
    expect(columns(table).last, closeTo(reply * 0.6, 0.5));
    expect(split(table), isEmpty);
    final cell = tester.allRenderObjects
        .whereType<RenderParagraph>()
        .firstWhere((p) => p.text.toPlainText().startsWith('Beginners who'));
    final lines = {
      for (final box in cell.getBoxesForSelection(
        TextSelection(
          baseOffset: 0,
          extentOffset: cell.text.toPlainText().length,
        ),
      ))
        box.top.round(),
    };
    expect(lines.length, greaterThan(1));
  });

  // Chinese breaks between any two letters, which Flutter's least text
  // width doesn't count: a text of them with no space reads there as one
  // piece, and the table looked too wide.
  testWidgets('in Chinese a table fits at 390 px and keeps its full width', (
    tester,
  ) async {
    await show(
      tester,
      '| 功能 | 说明 | 备注 | 状态 |\n| --- | --- | --- | --- |\n'
      '| 搜索 | 在全部对话中查找文字 | 支持中文 | 已完成 |\n'
      '| 分享 | 把对话保存为网页 | 带图片 | 已完成 |\n',
      locale: 'zh',
    );
    const reply = 390.0 - 32;
    final table = tables(tester).single;
    expect(table.size.width, closeTo(reply, 0.5));
    expect(scrollOf(tester, table).maxScrollExtent, 0);
  });

  testWidgets('a window made wider or narrower lays the table out again for '
      'its new width', (tester) async {
    await show(tester, four);
    expect(tables(tester).single.size.width, greaterThan(390 - 32));
    tester.view.physicalSize = const Size(1280, 1600);
    await tester.pumpAndSettle();
    expect(tables(tester).single.size.width, closeTo(1280 - 32, 0.5));
    tester.view.physicalSize = const Size(390, 1600);
    await tester.pumpAndSettle();
    final table = tables(tester).single;
    expect(table.size.width, greaterThan(390 - 32));
    expect(split(table), isEmpty);
  });

  /// Select all in the reply, then Copy.
  Future<void> copyAll(WidgetTester tester) async {
    final gesture = await tester.startGesture(
      tester.getTopLeft(find.byType(AppMarkdown)) + const Offset(4, 4),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.up();
    await gesture.removePointer();
    await tester.pumpAndSettle();
    for (final key in [LogicalKeyboardKey.keyA, LogicalKeyboardKey.keyC]) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }
  }

  // Empty cells take a tab each, counted by where the columns now are, not
  // by equal shares of the table's width (CHAT-51.2 A).
  testWidgets('a table whose columns are not equal still copies its empty '
      'cells as tabs', (tester) async {
    await show(
      tester,
      'Intro.\n\n'
      '| Internationalization | A | B | C | D |\n'
      '| --- | --- | --- | --- | --- |\n'
      '|  |  | 5 |  | 6 |\n\n'
      'End.',
    );
    final widths = columns(tables(tester).single);
    expect(widths.first, greaterThan(widths[1] * 2));
    await copyAll(tester);
    expect(
      copied,
      'Intro.\nInternationalization\tA\tB\tC\tD\n\t\t5\t\t6\nEnd.',
    );
  });

  testWidgets('a Latin word between Chinese letters stays whole', (
    tester,
  ) async {
    await show(
      tester,
      '| 功能 | 说明 | 备注 | 状态 |\n| --- | --- | --- | --- |\n'
      '| 模型 | 支持Internationalization模型 | 支持中文 | 已完成 |\n',
      width: 320,
      locale: 'zh',
    );
    final table = tables(tester).single;
    final cell = tester.allRenderObjects
        .whereType<RenderParagraph>()
        .firstWhere((p) => p.text.toPlainText().contains('Inter'));
    final text = cell.text.toPlainText();
    final at = text.indexOf('Internationalization');
    final tops = {
      for (final box in cell.getBoxesForSelection(
        TextSelection(baseOffset: at, extentOffset: at + 20),
      ))
        box.top.round(),
    };
    expect(tops, hasLength(1));
    expect(split(table), isEmpty);
  });

  testWidgets('a table that scrolls still copies each row on a line, a tab '
      'between its cells', (tester) async {
    await show(tester, 'Intro.\n\n$four\nEnd.');
    final gesture = await tester.startGesture(
      tester.getTopLeft(find.byType(AppMarkdown)) + const Offset(4, 4),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.up();
    await gesture.removePointer();
    await tester.pumpAndSettle();
    for (final key in [LogicalKeyboardKey.keyA, LogicalKeyboardKey.keyC]) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }
    expect(
      copied,
      'Intro.\n'
      'Feature\tPython\tJavaScript\tRust\n'
      'Typing\tDynamic\tDynamic\tStatic\n'
      'Performance\tModerate\tModerate\tExcellent\n'
      'Concurrency\tThreading\tAsynchronous\tOwnership\n'
      'End.',
    );
  });
}

/// A word a line may not break inside: one Chinese or Japanese letter, or
/// a run of other letters up to a space or one of them.
final _word = RegExp(
  r'[\u3000-\u303F\u3040-\u30FF\u3400-\u4DBF\u4E00-\u9FFF\uFF00-\uFFEF]|'
  r'[^\s\u3000-\u303F\u3040-\u30FF\u3400-\u4DBF\u4E00-\u9FFF\uFF00-\uFFEF]+',
);

bool _contains(RenderObject root, RenderObject target) {
  var found = false;
  void visit(RenderObject node) {
    if (found) return;
    if (identical(node, target)) {
      found = true;
      return;
    }
    node.visitChildren(visit);
  }

  visit(root);
  return found;
}
