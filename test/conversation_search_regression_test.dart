import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Widget host(
  FollowingListController controller,
  List<String> items, {
  String session = 'first',
}) => MaterialApp(
  localizationsDelegates: appLocalizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(
    appBar: AppBar(
      actions: [FollowingListSearchButton(controller: controller)],
    ),
    body: FollowingListView<String>(
      controller: controller,
      conversationId: session,
      items: items,
      idOf: (item) => item,
      searchSourceOf: (item) => item,
      searchTextOf: markdownSearchText,
      itemBuilder: (context, item, flash) =>
          AppMarkdown(data: item, fontSize: 15),
    ),
  ),
);

Iterable<TextSpan> spans(InlineSpan span) sync* {
  if (span is TextSpan) {
    yield span;
    for (final child in span.children ?? const <InlineSpan>[]) {
      yield* spans(child);
    }
  }
}

Rect currentRect(WidgetTester tester) {
  for (final element in find.byType(RichText).evaluate()) {
    final paragraph = element.renderObject! as RenderParagraph;
    var offset = 0;
    Rect? found;
    void walk(InlineSpan span) {
      if (found != null) return;
      if (span is TextSpan) {
        if (span.style?.backgroundColor == SearchMarks.current) {
          final length = span.toPlainText(includeSemanticsLabels: false).length;
          final boxes = paragraph.getBoxesForSelection(
            TextSelection(baseOffset: offset, extentOffset: offset + length),
          );
          if (boxes.isNotEmpty) {
            found = boxes
                .map((box) => box.toRect())
                .reduce((a, b) => a.expandToInclude(b));
          }
          return;
        }
        offset += span.text?.length ?? 0;
        for (final child in span.children ?? const <InlineSpan>[]) {
          walk(child);
        }
      } else if (span is PlaceholderSpan) {
        offset++;
      }
    }

    walk(paragraph.text);
    if (found != null) {
      return found!.shift(paragraph.localToGlobal(Offset.zero));
    }
  }
  throw StateError('No laid-out current match');
}

void main() {
  test(
    'caches parsed text across query edits and replaces streamed content',
    () {
      final cache = SearchTextCache();
      var parses = 0;
      SearchText parse(String source) {
        parses++;
        return markdownSearchText(source);
      }

      final first = cache.text('message', 'hello **world**', parse);

      final editedQuery = cache.text('message', 'hello **world**', parse);

      expect(editedQuery.count('hello world'), 1);
      expect(editedQuery.count('world'), 1);
      expect(identical(first, editedQuery), isTrue);
      expect(parses, 1);
      final streamed = cache.text('message', 'hello **world** world', parse);
      expect(streamed.count('world'), 2);
      expect(parses, 2);
    },
  );

  testWidgets(
    'reuses unchanged message text when queries and streamed replies change',
    (tester) async {
      final controller = FollowingListController();
      final parses = <String, int>{};
      Widget cachedHost(List<(String, String)> items) => MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: FollowingListView<(String, String)>(
            controller: controller,
            items: items,
            idOf: (item) => item.$1,
            searchSourceOf: (item) => item.$2,
            searchTextOf: (item) {
              parses.update(item.$1, (count) => count + 1, ifAbsent: () => 1);
              return markdownSearchText(item.$2);
            },
            itemBuilder: (context, item, flash) =>
                AppMarkdown(data: item.$2, fontSize: 15),
          ),
        ),
      );
      await tester.pumpWidget(
        cachedHost([('a', 'hello **world**'), ('b', 'world')]),
      );
      await tester.pumpAndSettle();
      controller.toggleSearch();
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'hello');
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'world');
      await tester.pumpAndSettle();
      await tester.pumpWidget(
        cachedHost([('a', 'hello **world**'), ('b', 'world world')]),
      );
      await tester.pumpAndSettle();

      expect(find.text('2/3'), findsOneWidget);
      expect(parses, {'a': 1, 'b': 2});
    },
  );
  test('counts a phrase when inline formatting splits it', () {
    const text =
        'hello **world**, nee**dle**, nee*dle* and nee[dle](https://x.test)';
    expect(markdownSearchCount(text, 'hello world'), 1);
    expect(markdownSearchCount(text, 'needle'), 3);
    expect(markdownSearchCount('nee\n\ndle', 'needle'), 0);
  });

  testWidgets('highlights all fragments when formatting splits a match', (
    tester,
  ) async {
    final controller = FollowingListController();
    await tester.pumpWidget(host(controller, ['hello **world**']));
    await tester.pumpAndSettle();
    controller.toggleSearch();
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'hello world');
    await tester.pumpAndSettle();

    expect(find.text('1/1'), findsOneWidget);
    final marked = [
      for (final rich in tester.widgetList<RichText>(find.byType(RichText)))
        for (final span in spans(rich.text))
          if (span.style?.backgroundColor == SearchMarks.current)
            span.toPlainText(),
    ];
    expect(marked.join(), 'hello world');
  });

  testWidgets(
    'reveals the match rectangle when link text is far below the reply start',
    (tester) async {
      final controller = FollowingListController();
      final reply = [
        for (var i = 0; i < 70; i++) 'Paragraph $i: only hay.',
        '[${List.filled(160, 'hay').join(' ')} needle](https://x.test)',
        for (var i = 0; i < 20; i++) 'Tail $i: only hay.',
      ].join('\n\n');
      await tester.pumpWidget(host(controller, [reply]));
      await tester.pumpAndSettle();
      controller.toggleSearch();
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'needle');
      await tester.pumpAndSettle();

      final viewport = tester.getRect(find.byType(ListView));
      final match = currentRect(tester);
      expect(match.top, greaterThanOrEqualTo(viewport.top));
      expect(match.bottom, lessThanOrEqualTo(viewport.bottom));
    },
  );

  testWidgets('resets search and follows the bottom when the session changes', (
    tester,
  ) async {
    final controller = FollowingListController();
    await tester.pumpWidget(host(controller, ['needle', 'hay\n\n' * 100]));
    await tester.pumpAndSettle();
    controller.toggleSearch();
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'needle');
    await tester.pumpAndSettle();

    await tester.pumpWidget(
      host(controller, ['needle two', 'hay\n\n' * 200], session: 'second'),
    );
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsNothing);
    expect(controller.searchOpen.value, isFalse);
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    expect(position.pixels, closeTo(position.maxScrollExtent, 1));
  });

  for (final cancel in ['clear', 'close', 'delete', 'session']) {
    testWidgets('drops a queued distant reveal when search is $cancel', (
      tester,
    ) async {
      final controller = FollowingListController();
      final items = [
        for (var i = 0; i < 240; i++)
          '${i == 0 ? 'needle' : 'Row $i'}\n\n${'hay\n\n' * (i % 3 + 12)}',
      ];
      await tester.pumpWidget(host(controller, items));
      await tester.pumpAndSettle();
      controller.toggleSearch();
      await tester.pumpAndSettle();
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable).last)
          .position;
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      final before = position.pixels;
      expect(before, greaterThan(32000));
      final bar = tester.widget<FindBar>(find.byType(FindBar));
      bar.controller.text = 'needle';
      bar.onChanged('needle');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));
      final cancelledAt = position.pixels;

      switch (cancel) {
        case 'clear':
          bar.controller.clear();
          bar.onChanged('');
        case 'close':
          controller.toggleSearch();
        case 'delete':
          await tester.pumpWidget(host(controller, items.skip(1).toList()));
        case 'session':
          await tester.pumpWidget(host(controller, items, session: 'second'));
      }
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      if (cancel == 'session') {
        expect(position.pixels, closeTo(position.maxScrollExtent, 2));
      } else {
        expect(position.pixels, closeTo(cancelledAt, 2));
      }
    });
  }

  testWidgets(
    'reveals a distant match in a variable-height list beyond its cache extent',
    (tester) async {
      final controller = FollowingListController();
      final items = [
        for (var i = 0; i < 240; i++)
          '${'hay\n\n' * (i % 3 + 12)}${i == 0 || i == 120 || i == 239 ? 'needle $i' : 'Row $i'}',
      ];
      await tester.pumpWidget(host(controller, items));
      await tester.pumpAndSettle();
      controller.toggleSearch();
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'needle');
      await tester.pumpAndSettle();

      tester.widget<FindBar>(find.byType(FindBar)).onStep(1);
      await tester.pumpAndSettle();

      final viewport = tester.getRect(find.byType(ListView));
      final match = currentRect(tester);
      expect(match.top, greaterThanOrEqualTo(viewport.top));
      expect(match.bottom, lessThanOrEqualTo(viewport.bottom));
      expect(find.text('1/3'), findsOneWidget);
    },
  );

  testWidgets('rapid navigation reveals only the latest distant match', (
    tester,
  ) async {
    final controller = FollowingListController();
    final items = [
      for (var i = 0; i < 240; i++)
        '${'hay\n\n' * (i % 3 + 12)}${i == 0 || i == 120 || i == 239 ? 'needle $i' : 'Row $i'}',
    ];
    await tester.pumpWidget(host(controller, items));
    await tester.pumpAndSettle();
    controller.toggleSearch();
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'needle');
    await tester.pumpAndSettle();
    final bar = tester.widget<FindBar>(find.byType(FindBar));

    bar.onStep(1);
    await tester.pump();
    bar.onStep(1);
    bar.onStep(1);
    await tester.pumpAndSettle();

    expect(find.text('3/3'), findsOneWidget);
    final viewport = tester.getRect(find.byType(ListView));
    final match = currentRect(tester);
    expect(match.top, greaterThanOrEqualTo(viewport.top));
    expect(match.bottom, lessThanOrEqualTo(viewport.bottom));
  });
}
