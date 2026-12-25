import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/markdown_patch.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// A copy from a reply holding a deeply nested list takes time in step with
/// the reply, not growing eightfold with each level: Select all and Copy took
/// 2 seconds on a list nested 8 deep, over 2 minutes 10 deep and over 4
/// minutes 12 deep, the app frozen meanwhile. What is copied is unchanged.
void main() {
  /// Well under a second; the copies take milliseconds.
  const bound = Duration(milliseconds: 500);

  /// 9 levels took 16 seconds; 20 is as deep as a reply's blocks may nest.
  const depths = [9, 12, maxReplyNesting];

  String numbered(int depth) =>
      [for (var i = 0; i < depth; i++) '${' ' * (3 * i)}1. item $i'].join('\n');

  /// [numbered] as copied whole: each level two spaces in.
  String numberedCopy(int depth) =>
      [for (var i = 0; i < depth; i++) '${'  ' * i}1. item $i'].join('\n');

  String? copied;
  setUp(() => copied = null);

  /// [data] drawn in a reply 800 px wide.
  Future<void> show(WidgetTester tester, String data, {String? search}) async {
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
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final reply = AppMarkdown(data: data, fontSize: 16);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      l10nHost(
        Scaffold(
          body: SingleChildScrollView(
            child: search == null
                ? reply
                : SearchHighlight(query: search, current: 3, child: reply),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  /// Where the text [at] characters into the first [word] is drawn.
  Offset place(WidgetTester tester, String word, int at) {
    final paragraph = tester.allRenderObjects
        .whereType<RenderParagraph>()
        .firstWhere((p) => p.text.toPlainText().contains(word));
    final offset = paragraph.text.toPlainText().indexOf(word) + at;
    return paragraph.localToGlobal(
      paragraph.getOffsetForCaret(TextPosition(offset: offset), Rect.zero) +
          const Offset(0, 6),
    );
  }

  Future<void> drag(WidgetTester tester, Offset from, Offset to) async {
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

  /// Ctrl+[keys], one after the other; how long they took.
  Future<Duration> press(
    WidgetTester tester,
    List<LogicalKeyboardKey> keys,
  ) async {
    final watch = Stopwatch()..start();
    for (final key in keys) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }
    return watch.elapsed;
  }

  /// A click on [word], then Select all and Copy: how long they took.
  Future<Duration> copyAll(WidgetTester tester, String word) async {
    final at = place(tester, word, 1);
    await drag(tester, at, at);
    return press(tester, [LogicalKeyboardKey.keyA, LogicalKeyboardKey.keyC]);
  }

  testWidgets('Select all and Copy of a list nested 12 and 20 deep takes '
      'well under a second, each level copied two spaces in', (tester) async {
    for (final depth in depths) {
      await show(tester, numbered(depth));
      expect(
        await copyAll(tester, 'item 0'),
        lessThan(bound),
        reason: '$depth',
      );
      expect(copied, numberedCopy(depth));
    }
  });

  testWidgets('a drag through a list nested 12 and 20 deep, either way, '
      'copies as far as it reaches in well under a second', (tester) async {
    for (final depth in depths) {
      final deepest = 'item ${depth - 1}';
      // From "it|em 1" to "ite|m" in the deepest item: the first item's text
      // from there, then each level from its start, after its number.
      final expected = [
        'em 1',
        for (var i = 2; i < depth - 1; i++) '${'  ' * i}1. item $i',
        '${'  ' * (depth - 1)}1. ite',
      ].join('\n');
      for (final backward in [false, true]) {
        await show(tester, 'Start.\n\n${numbered(depth)}');
        final from = place(tester, 'item 1', 2);
        final to = place(tester, deepest, 3);
        await drag(tester, backward ? to : from, backward ? from : to);
        expect(
          await press(tester, [LogicalKeyboardKey.keyC]),
          lessThan(bound),
          reason: '$depth${backward ? ' backward' : ''}',
        );
        expect(copied, expected);
      }
    }
  });

  testWidgets('a list nested 20 deep under a conversation search, its '
      'matches marked, copies the same in well under a second', (tester) async {
    for (final depth in depths) {
      await show(tester, numbered(depth), search: 'item');
      expect(
        await copyAll(tester, 'item 0'),
        lessThan(bound),
        reason: '$depth',
      );
      expect(copied, numberedCopy(depth));
    }
  });

  testWidgets('a list of three items a level nested 20 deep, and lists and '
      'quotes nested in turn 20 deep, copy in well under a second', (
    tester,
  ) async {
    for (final depth in depths) {
      // The second item of each level holds the next.
      final wide = <String>[];
      final wideCopy = <String>[];
      void level(int i) {
        if (i == depth) return;
        for (final (n, word) in [(0, 'one'), (1, 'two')]) {
          wide.add('${'  ' * i}- item $i $word');
          wideCopy.add('${'  ' * i}• item $i $word');
          if (n == 1) level(i + 1);
        }
        wide.add('${'  ' * i}- item $i three');
        wideCopy.add('${'  ' * i}• item $i three');
      }

      level(0);
      await show(tester, wide.join('\n'));
      expect(
        await copyAll(tester, 'item 0'),
        lessThan(bound),
        reason: '$depth',
      );
      expect(copied, wideCopy.join('\n'));

      // A list item holds a quote, which holds a list, and so on: an item
      // copied after its bullet, a level in for each list around it; a
      // quote's text as it reads.
      final turns = <String>[];
      var prefix = '';
      for (var i = 0; i < depth; i++) {
        if (i > 0) turns.add(prefix.trimRight());
        turns.add('$prefix${i.isEven ? '-' : '>'} item $i');
        prefix += i.isEven ? '  ' : '> ';
      }
      await show(tester, turns.join('\n'));
      expect(
        await copyAll(tester, 'item 0'),
        lessThan(bound),
        reason: '$depth',
      );
      expect(
        copied,
        [
          for (var i = 0; i < depth; i++)
            i.isEven ? '${'  ' * (i ~/ 2)}• item $i' : 'item $i',
        ].join('\n'),
      );
    }
  });

  testWidgets('a copy takes what is selected then, not what the copy '
      'before it took', (tester) async {
    // An item that opens with a quote: copied from the quote's start, after
    // its bullet; from inside it, without.
    await show(tester, '- > alpha beta\n\nEnd.');
    await copyAll(tester, 'alpha');
    expect(copied, '• alpha beta\nEnd.');
    await drag(tester, place(tester, 'alpha', 2), place(tester, 'End', 2));
    await press(tester, [LogicalKeyboardKey.keyC]);
    expect(copied, 'pha beta\nEn');
  });
}
