import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/services/dictionary/dictionary_cache.dart';
import 'package:flutter/rendering.dart' show RenderViewportBase;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';

/// Answers every word at once, without the network.
class _Cache extends DictionaryCache {
  _Cache(super.ref);

  @override
  Future<void> pruneExpired() async {}

  @override
  Future<YoudaoEntry?> get(String word, DictDirection dir) async => YoudaoEntry(
    word: word,
    direction: dir,
    definitions: ['meaning of $word'],
  );
}

/// A phone on its side beside the side rail, with Android's gesture bar: the
/// narrow layout's bottom bar takes the bar's inset, so its pages never see
/// it, but beside the rail the page reaches the window's bottom and gets the
/// inset as padding. Fixed controls keep clear of it; a list may scroll under
/// it as long as its end scrolls clear.
///
/// The real app and shell in a 640×360 window (960×600 where Saved words'
/// deck keeps its "1 / 3" line) with 24 px status and gesture bars; the
/// fonts a phone draws with (support/real_fonts.dart).
void main() {
  setUpAll(loadRealFonts);

  const bar = 24.0;

  Future<ProviderContainer> pumpApp(
    WidgetTester tester, {
    Size size = const Size(640, 360),
    double bottom = bar,
  }) async {
    final padding = FakeViewPadding(top: 24, bottom: bottom);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = padding;
    tester.view.viewPadding = padding;
    addTearDown(tester.view.reset);
    FlutterSecureStorage.setMockInitialValues({});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        dictionaryCacheProvider.overrideWith(_Cache.new),
      ],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: c, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    return c;
  }

  /// Saved words, opened from Lookup's page in its branch, three words in
  /// card view (or the list).
  Future<void> openSavedWords(
    WidgetTester tester,
    ProviderContainer c, {
    bool cardView = true,
  }) async {
    await tester.runAsync(() async {
      await c
          .read(settingsRepoProvider)
          .setBool('dictionary.savedWords.cardView', cardView);
      for (final (i, word) in ['water', 'stone', 'cloud'].indexed) {
        await c
            .read(savedWordsRepoProvider)
            .upsert(
              SavedWord(
                word,
                'en2zh',
                DateTime.fromMillisecondsSinceEpoch(3 - i),
              ),
            );
      }
    });
    c.read(routerProvider).go('/dictionary');
    await tester.pumpAndSettle();
    Navigator.of(
      tester.element(find.byType(Scaffold).last),
    ).push(MaterialPageRoute<void>(builder: (_) => const SavedWordsScreen()));
    final loaded = cardView
        ? find.textContaining('meaning of water')
        : find.text('cloud');
    for (var i = 0; i < 100 && loaded.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(loaded, findsOneWidget);
  }

  /// Every text, icon and field drawn on screen beside the rail that reaches
  /// into the bottom [inset] of a window [height] tall: the part of it its
  /// scroll views show.
  List<String> underBar(WidgetTester tester, double height, double inset) {
    final railEnd = tester.getRect(find.byType(VerticalDivider).first).right;
    final under = <String>[];
    void visit(Element element) {
      final widget = element.widget;
      final String? label = switch (widget) {
        RichText(:final text) when text.toPlainText().trim().isNotEmpty =>
          '"${text.toPlainText()}"',
        Icon(:final icon) => 'icon ${icon?.codePoint.toRadixString(16)}',
        TextField() => 'a text field',
        _ => null,
      };
      final box = element.renderObject;
      if (label != null &&
          box is RenderBox &&
          box.attached &&
          box.hasSize &&
          !box.size.isEmpty) {
        var rect = box.localToGlobal(Offset.zero) & box.size;
        for (var up = box.parent; up != null; up = up.parent) {
          if (up is RenderViewportBase) {
            rect = rect.intersect(up.localToGlobal(Offset.zero) & up.size);
          }
        }
        final shown =
            rect.width > 0 &&
            rect.height > 0 &&
            rect.left >= railEnd &&
            rect.top < height;
        if (shown && rect.bottom > height - inset + 0.01) {
          under.add('$label $rect');
        }
      }
      element.visitChildren(visit);
    }

    tester.binding.rootElement!.visitChildren(visit);
    return under;
  }

  // A tablet on its side: at 640×360 the deck's card is too short for
  // "1 / 3", which folds there (owner, 2026-11-12, TOOLS-38.15).
  const tablet = Size(960, 600);

  testWidgets('Saved words\' card view keeps "1 / 3" and the card clear of '
      'the gesture bar beside the rail', (tester) async {
    final c = await pumpApp(tester, size: tablet);
    await openSavedWords(tester, c);
    // Before: "1 / 3" at 326-344 in 640×360, under the bar (336-360).
    final position = tester.getRect(find.text('1 / 3'));
    expect(position.bottom, lessThanOrEqualTo(600 - bar));
    // The bar is the room below the line, as 16 px is without it.
    expect(position.bottom, 600 - bar);
    expect(
      tester.getRect(find.byType(PageView)).bottom,
      lessThanOrEqualTo(position.top),
    );
    expect(underBar(tester, 600, bar), isEmpty);
  });

  testWidgets('a phone on its side: the deck ends at the bar, its card 8 px '
      'above it', (tester) async {
    final c = await pumpApp(tester);
    await openSavedWords(tester, c);
    expect(tester.getRect(find.byType(PageView)).bottom, 360 - bar);
    final card = find
        .descendant(
          of: find.byKey(const ValueKey(('water', 'en2zh'))),
          matching: find.byType(Container),
        )
        .first;
    expect(tester.getRect(card).bottom, 360 - bar - 8);
    expect(underBar(tester, 360, bar), isEmpty);
  });

  testWidgets('without a bottom bar the deck keeps its 16 px under "1 / 3"', (
    tester,
  ) async {
    final c = await pumpApp(tester, size: tablet, bottom: 0);
    await openSavedWords(tester, c);
    expect(tester.getRect(find.text('1 / 3')).bottom, 600 - 16);
  });

  testWidgets('Saved words\' list scrolls its last word clear of the bar', (
    tester,
  ) async {
    final c = await pumpApp(tester);
    await openSavedWords(tester, c, cardView: false);
    await tester.drag(find.text('water'), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(underBar(tester, 360, bar), isEmpty);
  });

  testWidgets('the other pages beside the rail keep clear of the bar, their '
      'lists once scrolled to the end', (tester) async {
    final c = await pumpApp(tester);
    final failures = <String, List<String>>{};
    for (final route in [
      '/',
      '/draw',
      '/call',
      '/translate',
      '/ocr',
      '/weather',
      '/summarize',
      '/dictionary',
      '/convert',
      '/tools',
      '/settings',
    ]) {
      c.read(routerProvider).go(route);
      await tester.pumpAndSettle();
      // A lazy list only estimates its extent until it lays out its last
      // rows, so jump every list again until none has further to go; a list
      // that grows as it scrolls (endless or paged) fails here instead of
      // spinning until the test times out.
      for (var moved = true, rounds = 0; moved; rounds++) {
        if (rounds == 20) {
          fail(
            '$route: a list still had further to go after 20 jumps to its '
            'end; does it grow as it scrolls?',
          );
        }
        moved = false;
        for (final element in find.byType(Scrollable).evaluate()) {
          final scrollable = (element as StatefulElement).state;
          final at = (scrollable as ScrollableState).position;
          if (at.axis == Axis.vertical && at.pixels < at.maxScrollExtent) {
            at.jumpTo(at.maxScrollExtent);
            moved = true;
          }
        }
        await tester.pumpAndSettle();
      }
      final under = underBar(tester, 360, bar);
      if (under.isNotEmpty) failures[route] = under;
    }
    expect(failures, isEmpty);
  });
}
