import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// `[[word]]` markers (the dictionary's "Do you mean" suggestions and the
/// forms/synonyms card) must read as part of the sentence around them, in
/// Lookup's results, which alone read the marker (CHAT-57.9 A).
void main() {
  /// Every span carrying [text] inside the rendered markdown.
  List<TextSpan> spansFor(WidgetTester tester, String text) {
    final out = <TextSpan>[];
    for (final r in tester.widgetList<RichText>(find.byType(RichText))) {
      if (!r.text.toPlainText().contains(text)) continue;
      r.text.visitChildren((span) {
        if (span is TextSpan && span.text == text) out.add(span);
        return true;
      });
    }
    return out;
  }

  Future<void> pump(
    WidgetTester tester, {
    ValueChanged<String>? onWordTap,
    double fontSize = 15,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppMarkdown(
            data: 'prose before [[empty]] and after',
            fontSize: fontSize,
            // As Lookup's views draw their results (CHAT-57.9 A).
            wordMarkers: true,
            onWordTap: onWordTap,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a tappable word matches the paragraph font size', (
    tester,
  ) async {
    // Regression: the node built its own TextStyle with NO fontSize, so a
    // suggestion rendered visibly smaller than the reply around it.
    await pump(tester, onWordTap: (_) {}, fontSize: 15);

    final word = spansFor(tester, 'empty');
    expect(word, hasLength(1));
    expect(word.single.style?.fontSize, 15.0);

    final prose = spansFor(tester, 'prose before ');
    expect(
      prose.single.style?.fontSize,
      word.single.style?.fontSize,
      reason: 'the word must not be smaller than the prose',
    );
  });

  testWidgets('it follows a different paragraph size too', (tester) async {
    await pump(tester, onWordTap: (_) {}, fontSize: 20);
    expect(spansFor(tester, 'empty').single.style?.fontSize, 20.0);
  });

  testWidgets('the marker never leaks into the rendered text', (tester) async {
    await pump(tester, onWordTap: (_) {});
    expect(find.textContaining('[['), findsNothing);
  });

  testWidgets('without a handler it degrades to plain text', (tester) async {
    await pump(tester);
    expect(find.textContaining('[['), findsNothing);
    // Still the right size, just not accented/tappable.
    expect(spansFor(tester, 'empty').single.style?.fontSize, 15.0);
  });

  testWidgets("Lookup's handler alone reads the marker", (tester) async {
    final tapped = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppMarkdown(
            data: 'Do you mean [[fiddle]]?',
            fontSize: 15,
            onWordTap: tapped.add,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('[['), findsNothing);
    await tester.tapOnText(find.textRange.ofSubstring('fiddle'));
    expect(tapped, ['fiddle']);
  });

  // Only Lookup's own results read the marker; every other reply (Chat, the
  // Workshop, Scribe, MCP output, the reasoning panel) shows [[…]] as typed,
  // and [[1]](url) as a link whose text is [1] (owner, 2026-11-28,
  // CHAT-57.9 A).
  group('a reply outside Lookup', () {
    String shown(WidgetTester tester) => tester
        .widgetList<RichText>(find.byType(RichText))
        .map((r) => r.text.toPlainText())
        .join();

    Future<void> reply(WidgetTester tester, String data) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: AppMarkdown(data: data, fontSize: 15)),
        ),
      );
      await tester.pumpAndSettle();
    }

    for (final data in [
      'In Obsidian, type [[My Note]] to link a note.',
      'The call returns [[1, 2, 3]] for one row.',
    ]) {
      testWidgets('keeps the brackets: $data', (tester) async {
        await reply(tester, data);
        expect(shown(tester), contains(data));
      });
    }

    testWidgets('draws [[1]](url) as a link whose text is [1]', (tester) async {
      await reply(tester, 'See the report [[1]](https://example.com/a).');
      expect(shown(tester), contains('See the report [1].'));
      expect(shown(tester), isNot(contains('https://')));
      final links = <TextSpan>[];
      for (final r in tester.widgetList<RichText>(find.byType(RichText))) {
        r.text.visitChildren((span) {
          if (span is TextSpan && span.recognizer != null) links.add(span);
          return true;
        });
      }
      expect(links.map((span) => span.toPlainText()).toSet(), {'[1]'});
    });

    test('a search counts the brackets as text', () {
      expect(markdownSearchCount('Type [[My Note]] here.', '[['), 1);
      expect(markdownSearchCount('Type [[My Note]] here.', 'My Note'), 1);
    });
  });
}
