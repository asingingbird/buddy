import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/content_palette.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'support/tooltip_finder.dart';

class _FakeCall extends CallController {
  _FakeCall(this._state);
  final CallState _state;

  @override
  CallState build() => _state;
}

/// A conversation of markdown replies, searched as Chat searches its own.
Widget _host(
  FollowingListController controller,
  List<String> items, {
  bool foldCode = false,
}) => MaterialApp(
  localizationsDelegates: appLocalizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(
    body: FollowingListView<String>(
      controller: controller,
      items: items,
      idOf: (m) => m,
      searchCountOf: (m, query) =>
          markdownSearchCount(m, query, collapsibleCodeBlocks: foldCode),
      itemBuilder: (context, m, flash) => Padding(
        padding: const EdgeInsets.only(bottom: 60),
        child: AppMarkdown(
          data: m,
          fontSize: 15,
          collapsibleCodeBlocks: foldCode,
        ),
      ),
    ),
  ),
);

void main() {
  /// Thirty messages; "needle" is twice in message 4, in bold in 13, and in
  /// the text (and the address) of a link in 28.
  final messages = [
    for (var i = 1; i <= 30; i++)
      switch (i) {
        4 => 'Message $i has a needle in it, and a second needle.',
        13 => 'Message $i: **a NEEDLE in bold** among other words.',
        28 => 'Message $i links [to a needle](https://needle.example.com).',
        _ => 'Message $i is only hay, line after line of it.',
      },
  ];

  late FollowingListController controller;

  Future<void> pump(
    WidgetTester tester,
    List<String> items, {
    bool foldCode = false,
  }) async {
    controller = FollowingListController();
    tester.view.physicalSize = const Size(600, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_host(controller, items, foldCode: foldCode));
    await tester.pumpAndSettle();
  }

  final field = find.byType(TextField);

  Future<void> search(WidgetTester tester, String text) async {
    controller.toggleSearch();
    await tester.pumpAndSettle();
    await tester.enterText(field, text);
    await tester.pumpAndSettle();
  }

  Future<void> next(WidgetTester tester) async {
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
  }

  Future<void> previous(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
  }

  /// Every mark in the conversation, on screen or scrolled away, in reading
  /// order: the first two words of the paragraph it is in, and its color.
  List<(String, Color)> marks(WidgetTester tester) => [
    for (final text in tester.widgetList<RichText>(
      find.byType(RichText, skipOffstage: false),
    ))
      for (final span in _spans(text.text))
        if (span is TextSpan &&
            (span.style?.backgroundColor == SearchMarks.match ||
                span.style?.backgroundColor == SearchMarks.current))
          (
            text.text.toPlainText().split(' ').take(2).join(' '),
            span.style!.backgroundColor!,
          ),
  ];

  /// Whether the paragraph starting [start] is in the list's viewport.
  bool inView(WidgetTester tester, String start) {
    final viewport = tester.getRect(find.byType(ListView));
    final row = find.byWidgetPredicate(
      (w) => w is RichText && w.text.toPlainText().startsWith(start),
    );
    if (row.evaluate().isEmpty) return false;
    final rect = tester.getRect(row);
    return rect.top >= viewport.top && rect.bottom <= viewport.bottom;
  }

  testWidgets('counts every occurrence through the conversation, marks the '
      'current one, and steps through them in reading order', (tester) async {
    await pump(tester, messages);
    await search(tester, 'needle');

    // Case-insensitive; in bold and in link text, but not in an address.
    expect(find.text('4/4'), findsOneWidget, reason: 'the last is current');
    expect(marks(tester), [
      ('Message 4', SearchMarks.match),
      ('Message 4', SearchMarks.match),
      ('Message 13:', SearchMarks.match),
      ('Message 28', SearchMarks.current),
    ]);
    expect(inView(tester, 'Message 28'), isTrue);

    await next(tester);
    expect(find.text('1/4'), findsOneWidget, reason: 'wraps to the first');
    expect(marks(tester).take(2), [
      ('Message 4', SearchMarks.current),
      ('Message 4', SearchMarks.match),
    ]);
    expect(inView(tester, 'Message 4'), isTrue);

    await next(tester);
    expect(find.text('2/4'), findsOneWidget, reason: 'then the same message');
    expect(marks(tester).take(3), [
      ('Message 4', SearchMarks.match),
      ('Message 4', SearchMarks.current),
      ('Message 13:', SearchMarks.match),
    ]);

    await previous(tester);
    expect(find.text('1/4'), findsOneWidget);
  });

  testWidgets('steps to the occurrence itself, not to the top of the reply '
      'it is in', (tester) async {
    final long = [
      'Top: a needle.',
      for (var i = 0; i < 40; i++) 'Paragraph $i is only hay.',
      'End: a needle too.',
    ].join('\n\n');
    await pump(tester, [long, 'Then only hay.']);
    await search(tester, 'needle');

    expect(find.text('2/2'), findsOneWidget);
    expect(inView(tester, 'End:'), isTrue);

    await next(tester);
    expect(inView(tester, 'Top:'), isTrue);
    expect(inView(tester, 'End:'), isFalse);

    // The end of the reply is screens below its top: it is reached only by
    // scrolling to the match.
    await next(tester);
    expect(inView(tester, 'End:'), isTrue);
    expect(inView(tester, 'Top:'), isFalse);
  });

  testWidgets('a folded code block marks the matches in the lines it shows '
      'one by one, and those it hides as one, on the whole block', (
    tester,
  ) async {
    final code = [
      for (var i = 1; i <= 30; i++)
        i == 2 || i == 15 || i == 20 ? 'needle($i)' : 'hay($i)',
    ].join('\n');
    await pump(tester, [
      'Message 1 has a needle.',
      '```python\n$code\n```',
    ], foldCode: true);
    await search(tester, 'needle');

    Container block() => tester.widget<Container>(
      find
          .ancestor(
            of: find.byKey(const ValueKey('code-block-collapsed-preview')),
            matching: find.byType(Container),
          )
          .first,
    );
    final tinted = Color.alphaBlend(
      SearchMarks.match,
      CodeHighlightPalette.surface(dark: false),
    );

    // Message 1's, line 2's, then lines 15 and 20 together.
    expect(find.text('3/3'), findsOneWidget);
    expect((block().decoration! as BoxDecoration).color, tinted);
    expect(block().foregroundDecoration, isNotNull, reason: 'outlined');
    expect(find.byType(CurrentMatchBox), findsOneWidget);
    expect(marks(tester), [
      ('Message 1', SearchMarks.match),
      ('needle(2)', SearchMarks.match),
    ]);

    await previous(tester);
    expect(find.text('2/3'), findsOneWidget);
    expect((block().decoration! as BoxDecoration).color, tinted);
    expect(block().foregroundDecoration, isNull);
    expect(find.byType(CurrentMatchBox), findsNothing);
    expect(marks(tester).last, ('needle(2)', SearchMarks.current));
  });

  testWidgets('the current match holds its place as the conversation grows', (
    tester,
  ) async {
    await pump(tester, messages);
    await search(tester, 'needle');
    await next(tester);
    await next(tester);
    expect(find.text('2/4'), findsOneWidget);

    await tester.pumpWidget(
      _host(controller, [...messages, 'Message 31 brings one more needle.']),
    );
    await tester.pumpAndSettle();
    expect(find.text('2/5'), findsOneWidget);
    expect(marks(tester)[1], ('Message 4', SearchMarks.current));
  });

  testWidgets('text nothing holds says so', (tester) async {
    await pump(tester, messages);
    await search(tester, 'haystack');

    // "No matches", or 0/0 where the words don't fit beside what was typed,
    // as the wide test font's may not here (XC-50.2, REG-249.9).
    expect(
      find.text('No matches').evaluate().length +
          find.text('0/0').evaluate().length,
      1,
    );
    expect(marks(tester), isEmpty);
  });

  testWidgets('Escape closes the search and clears its marks', (tester) async {
    await pump(tester, messages);
    await search(tester, 'needle');
    expect(marks(tester), isNotEmpty);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(field, findsNothing);
    expect(controller.searchOpen.value, isFalse);
    expect(marks(tester), isEmpty);
  });

  testWidgets('opening the search leaves the conversation where it was', (
    tester,
  ) async {
    await pump(tester, messages);
    final list = tester.state<ScrollableState>(find.byType(Scrollable).first);
    list.position.jumpTo(600);
    await tester.pumpAndSettle();
    final before = list.position.pixels;

    controller.toggleSearch();
    await tester.pumpAndSettle();
    expect(
      tester
          .state<ScrollableState>(find.byType(Scrollable).last)
          .position
          .pixels,
      before,
    );
  });

  test('a reply counts what it shows as text, and nothing else', () {
    expect(
      markdownSearchCount('[a link](https://needle.example.com)', 'needle'),
      0,
      reason: 'an address is not shown',
    );
    // A citation badge is not text, but only a number with a source behind it
    // is a badge; without one, "[3]" is ordinary text (REG-01).
    expect(
      markdownSearchCount(
        'As reported [3], it rained.',
        '3',
        citationNumbers: const {3},
      ),
      0,
    );
    expect(markdownSearchCount('As reported [3], it rained.', '3'), 1);
    expect(markdownSearchCount(r'Some math: $x_{needle}$.', 'needle'), 0);
    expect(markdownSearchCount('Needle, NEEDLE and needle.', 'needle'), 3);

    final code = [
      for (var i = 1; i <= 30; i++) i.isOdd ? 'needle' : 'hay',
    ].join('\n');
    expect(
      markdownSearchCount('```\n$code\n```', 'needle'),
      15,
      reason: 'an unfolded block shows every line',
    );
    expect(
      markdownSearchCount(
        '```\n$code\n```',
        'needle',
        collapsibleCodeBlocks: true,
      ),
      5 + 1,
      reason: 'a folded block shows ten lines and hides the rest',
    );
  });

  testWidgets('a reply marks exactly the matches it counts', (tester) async {
    const reply = '''
# A needle heading

Prose with a needle, a **needle** in bold and a [needle link](https://needle.example.com).
Cited [1], math \$needle\$, `needle()` inline and [[needle]] to tap.

> A quoted needle.

- a needle in a list
- and another needle

| needle | b |
|---|---|
| needle | needle |

```python
needle = 1
print(needle)
```
''';
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(
          body: SingleChildScrollView(
            child: SearchHighlight(
              query: 'needle',
              child: AppMarkdown(data: reply, fontSize: 15),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final count = markdownSearchCount(reply, 'needle');
    expect(count, 14);
    expect(marks(tester), hasLength(count));
  });

  testWidgets('Call: the Outline lists what the learner said, and Search sits '
      'just left of it', (tester) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          callProvider.overrideWith(
            () => _FakeCall(
              const CallState(
                turns: [
                  CallTurn(
                    id: 'a1',
                    role: Role.assistant,
                    text: 'Where did you go?',
                  ),
                  CallTurn(id: 'u1', role: Role.user, text: 'To the coast.'),
                  CallTurn(id: 'a2', role: Role.assistant, text: 'Nice!'),
                  CallTurn(id: 'u2', role: Role.user, text: 'It rained.'),
                ],
              ),
            ),
          ),
        ],
        child: const MaterialApp(
          locale: Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: CallScreen(),
        ),
      ),
    );
    await tester.pump();

    final search = tester.getCenter(find.byIcon(AppIcons.search));
    final outline = tester.getCenter(find.byIcon(AppIcons.outline));
    expect(search.dx, lessThan(outline.dx));
    expect(outline.dx - search.dx, lessThan(56), reason: 'side by side');

    await tester.tap(findTooltip('Outline'));
    await tester.pumpAndSettle();
    final sheet = find.byType(ListTile);
    expect(
      [
        for (final t in tester.widgetList<ListTile>(sheet))
          (t.title as Text).data,
      ],
      ['To the coast.', 'It rained.'],
    );
  });
}

Iterable<InlineSpan> _spans(InlineSpan root) sync* {
  yield root;
  if (root is TextSpan) {
    for (final child in root.children ?? const <InlineSpan>[]) {
      yield* _spans(child);
    }
  }
}
