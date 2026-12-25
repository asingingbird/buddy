import 'package:buddy/app/app.dart';
import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/dictionary/dictionary_cache.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:buddy/ui/widgets/search_box.dart';
import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// The first of each word's meanings.
const _firstMeaning = '水；雨水；水域';

/// Answers every word at once, as Youdao does an English word: UK and US
/// recordings with their IPA, and three Chinese meanings.
class _Cache extends DictionaryCache {
  _Cache(super.ref);

  @override
  Future<void> pruneExpired() async {}

  @override
  Future<YoudaoEntry?> get(String word, DictDirection dir) async => YoudaoEntry(
    word: word,
    direction: dir,
    ipaUk: 'wɔːtə',
    ipaUs: 'wɑːtər',
    audioUk: 'https://example.com/$word-uk.mp3',
    audioUs: 'https://example.com/$word-us.mp3',
    definitions: const ['n. $_firstMeaning', 'v. 浇水；灌溉', 'adj. 水的；水上的'],
  );
}

/// Android's status bar and gesture bar.
const _bar = 24.0;

/// TOOLS-38.15 (owner, 2026-11-12, recommended option): where Saved words'
/// card view would leave its card too little, as on a phone on its side,
/// "1 / 3" folds and the card keeps 8 px above and below; with Search open
/// from the top bar (owner, 2026-12-01) the page scrolls as one: a swipe up
/// on the card moves the search field off first, then scrolls the card.
///
/// The real app and shell, Lookup's Saved words button, three saved words in
/// card view; the fonts a phone draws with (support/real_fonts.dart);
/// Android's bars and keyboard as view insets.
void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  setUpAll(() => loadRealFonts(materialIcons: true));

  /// Every layout error so far (an overflow among them), as text.
  List<String> errors(WidgetTester tester) {
    final out = <String>[];
    for (Object? e = tester.takeException(); e != null;) {
      out.add('$e');
      e = tester.takeException();
    }
    return out;
  }

  /// Saved words in a [size] window with Android's bars, opened from
  /// Lookup's top bar, its three words in card view (or the list).
  Future<AppLocalizations> openSavedWords(
    WidgetTester tester, {
    required Size size,
    Locale locale = const Locale('en'),
    double textScale = 1,
    bool cardView = true,
    bool search = true,
  }) async {
    const padding = FakeViewPadding(top: _bar, bottom: _bar);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = padding;
    tester.view.viewPadding = padding;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    if (textScale != 1) {
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    }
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
    await tester.pumpWidget(
      UncontrolledProviderScope(container: c, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    c.read(routerProvider).go('/tools/dictionary');
    await tester.pumpAndSettle();
    final l10n = lookupAppLocalizations(locale);
    await tester.tap(findTooltip(l10n.dictionarySavedWordsTitle));
    final loaded = cardView
        ? find.textContaining(_firstMeaning)
        : find.text('water');
    for (var i = 0; i < 200 && loaded.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(loaded, findsWidgets);
    // Search open from the top bar (owner, 2026-12-01), where the field
    // these tests move is.
    if (search) {
      await tester.tap(find.byType(HistorySearchToggle));
      await tester.pumpAndSettle();
    }
    return l10n;
  }

  Rect field(WidgetTester tester) =>
      tester.getRect(find.byType(HistorySearchField));

  /// The shown card: the first word's.
  Rect card(WidgetTester tester) => tester.getRect(
    find
        .descendant(
          of: find.byKey(const ValueKey(('water', 'en2zh'))),
          matching: find.byType(Container),
        )
        .first,
  );

  Rect headword(WidgetTester tester) => tester.getRect(
    find
        .descendant(
          of: find.byKey(const ValueKey(('water', 'en2zh'))),
          matching: find.text('water'),
        )
        .first,
  );

  Rect meaning(WidgetTester tester) => tester.getRect(
    find
        .descendant(
          of: find.byKey(const ValueKey(('water', 'en2zh'))),
          matching: find.textContaining(_firstMeaning),
        )
        .first,
  );

  /// A finger's swipe of [dy] starting at [at], held still before it lifts
  /// so it doesn't fling; the touch slop is crossed first.
  Future<void> swipe(WidgetTester tester, Offset at, double dy) async {
    final gesture = await tester.startGesture(at);
    await gesture.moveBy(Offset(0, dy.sign * kTouchSlop));
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(Offset(0, dy / 10));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump(const Duration(milliseconds: 200));
    await gesture.moveBy(Offset.zero);
    await tester.pump(const Duration(milliseconds: 200));
    await gesture.up();
    await tester.pumpAndSettle();
  }

  group('TOOLS-38.15: Saved words\' card view in a short window', () {
    // The page body: below the 24 px status bar and the 56 px toolbar, above
    // the bottom bar (568×320) or reaching the window's foot beside the rail
    // (640×360), where the gesture bar is the page's bottom padding.
    for (final (size, layout, bodyBottom, opening, swiped) in [
      (const Size(568, 320), 'with the bottom bar', 220.0, 72.0, 124.0),
      (const Size(640, 360), 'beside the rail', 360.0 - _bar, 188.0, 240.0),
    ]) {
      final at = '${size.width.toInt()}×${size.height.toInt()}';
      for (final locale in const [Locale('en'), Locale('zh')]) {
        testWidgets('$at $layout (${locale.languageCode}): the card opens '
            '${opening.toInt()} px under the field; a swipe on it moves the '
            'field off first, then the card is ${swiped.toInt()} px', (
          tester,
        ) async {
          await openSavedWords(tester, size: size, locale: locale);
          expect(errors(tester), isEmpty, reason: 'the page overflowed');
          // The field 8 px under the toolbar and the card 16 under the
          // field: the field's 8 and the card's own 8 (the layer rule).
          final top = field(tester);
          expect(top.top, 80 + 8);
          // Before: a 6 px card (568×320) or 138 (640×360) above "1 / 3".
          final opened = card(tester);
          expect(opened.height, opening);
          expect(opened.top, top.bottom + 8 + 8);
          expect(opened.bottom, bodyBottom - 8);
          expect(find.text('1 / 3'), findsNothing);
          // The page's 16 px sides stay.
          expect(opened.left, top.left);
          expect(opened.right, top.right);
          final headwordAt = headword(tester).top - opened.top;
          expect(headword(tester).top, greaterThanOrEqualTo(opened.top));

          // A short swipe moves the field only: the card grows by it and
          // its headword stays where it was in it.
          await swipe(tester, opened.center, -40);
          final moved = top.top - field(tester).top;
          expect(moved, closeTo(40, kTouchSlop));
          expect(card(tester).height, closeTo(opening + moved, 0.01));
          expect(card(tester).bottom, bodyBottom - 8);
          expect(headword(tester).top - card(tester).top, headwordAt);

          // Swiping on: the field is off and the card has the page, 8 px
          // under the toolbar; what is left of the swipe scrolls the card.
          await swipe(tester, card(tester).center, -50);
          expect(
            find.byType(HistorySearchField).hitTestable(),
            findsNothing,
            reason: 'the field is scrolled off',
          );
          final after = card(tester);
          expect(after.top, 80 + 8);
          expect(after.height, swiped);
          expect(after.bottom, bodyBottom - 8);
          expect(
            headwordAt - (headword(tester).top - after.top),
            closeTo(moved + 50 - (SearchBox.height + 16), kTouchSlop),
            reason: 'the rest of the swipe scrolls the card',
          );
          if (size.height == 360) {
            // The first meaning shows in the 240 px card.
            expect(meaning(tester).bottom, lessThanOrEqualTo(after.bottom));
          }

          // A swipe down scrolls the card back first, then brings the field
          // back as it opened.
          await swipe(tester, after.center, 200);
          expect(field(tester), top);
          expect(card(tester), opened);
          expect(headword(tester).top - opened.top, headwordAt);
          expect(errors(tester), isEmpty, reason: 'the page overflowed');
        });
      }

      testWidgets('$at $layout: Previous and Next stay over the card and '
          'turn it', (tester) async {
        final l10n = await openSavedWords(tester, size: size);
        final next = find.bySemanticsLabel(l10n.savedWordNext);
        expect(
          tester.getCenter(next).dy,
          closeTo(card(tester).center.dy, 0.01),
        );
        await tester.tap(next);
        await tester.pumpAndSettle();
        expect(
          tester
              .getRect(
                find
                    .descendant(
                      of: find.byKey(const ValueKey(('stone', 'en2zh'))),
                      matching: find.byType(Container),
                    )
                    .first,
              )
              .left,
          field(tester).left,
        );
      });
    }

    testWidgets('568×320 with the keyboard up: the field stays in view and '
        'nothing overflows', (tester) async {
      await openSavedWords(tester, size: const Size(568, 320));
      await tester.tap(find.byType(HistorySearchField));
      tester.view.viewInsets = const FakeViewPadding(bottom: 180);
      await tester.pumpAndSettle();
      expect(errors(tester), isEmpty, reason: 'the page overflowed');
      expect(find.byType(HistorySearchField).hitTestable(), findsOneWidget);
      await tester.enterText(find.byType(HistorySearchField), 'st');
      await tester.pumpAndSettle();
      expect(errors(tester), isEmpty, reason: 'the page overflowed');
      expect(find.byType(HistorySearchField).hitTestable(), findsOneWidget);
    });

    // The threshold: the card the deck would leave beside the rail is the
    // window less 198 px (status bar and toolbar 80, the 36 px field with
    // its 8 px above and 16 below, 60, the card's 16 px below, "1 / 3" 18,
    // the gesture bar 24).
    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('(${locale.languageCode}) the deck keeps its layout where '
          'its card shows the headword, pronunciation and first meaning '
          'whole, 16 px under it, and folds 1 px shorter', (tester) async {
        await openSavedWords(
          tester,
          size: const Size(640, 421),
          locale: locale,
        );
        expect(find.text('1 / 3'), findsOneWidget);
        final shown = card(tester);
        expect(shown.height, 223);
        expect(shown.top, field(tester).bottom + 16);
        expect(meaning(tester).bottom + 16, lessThanOrEqualTo(shown.bottom));
        tester.view.physicalSize = const Size(640, 420);
        await tester.pumpAndSettle();
        expect(find.text('1 / 3'), findsNothing);
        expect(card(tester).top, field(tester).bottom + 8 + 8);
        expect(errors(tester), isEmpty, reason: 'the page overflowed');
      });
    }
  });

  // Saved words' Search from the top bar (owner, 2026-12-01): closed, the
  // short window's compact deck has the page, its card 8 px under the
  // toolbar, as once the open field is scrolled off; Search opens the field
  // 8 px over the card, and Escape closes it and lists every word again.
  group('TOOLS-38.15 with Search closed', () {
    for (final (size, bodyBottom, height) in [
      (const Size(568, 320), 220.0, 124.0),
      (const Size(640, 360), 360.0 - _bar, 240.0),
    ]) {
      final at = '${size.width.toInt()}×${size.height.toInt()}';
      testWidgets('$at: the card is ${height.toInt()} px, 8 px under the '
          'toolbar; Search opens over it and Escape closes it', (tester) async {
        await openSavedWords(tester, size: size, search: false);
        expect(find.byType(HistorySearchField), findsNothing);
        expect(find.text('1 / 3'), findsNothing);
        final shown = card(tester);
        expect(shown.top, 80 + 8);
        expect(shown.height, height);
        expect(shown.bottom, bodyBottom - 8);
        await tester.tap(find.byType(HistorySearchToggle));
        await tester.pumpAndSettle();
        expect(field(tester).top, 80 + 8);
        expect(card(tester).top, field(tester).bottom + 8 + 8);
        await tester.enterText(find.byType(HistorySearchField), 'st');
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey(('water', 'en2zh'))), findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byType(HistorySearchField), findsNothing);
        expect(card(tester), shown);
        expect(errors(tester), isEmpty, reason: 'the page overflowed');
      });
    }

    testWidgets('390×844: the card 16 px under the toolbar, "1 / 3" under '
        'it', (tester) async {
      await openSavedWords(tester, size: const Size(390, 844), search: false);
      expect(find.byType(HistorySearchField), findsNothing);
      expect(card(tester), const Rect.fromLTRB(16, 96, 374, 694));
      expect(find.text('1 / 3'), findsOneWidget);
    });
  });

  group('TOOLS-38.15 guards: unchanged', () {
    for (final textScale in [1.0, 2.0]) {
      testWidgets('390×844 at text ×$textScale: the deck, "1 / 3" and the '
          'field stay put, a swipe on the card scrolls only the card', (
        tester,
      ) async {
        await openSavedWords(
          tester,
          size: const Size(390, 844),
          textScale: textScale,
        );
        final top = field(tester);
        // The field is as tall as the page reckons it.
        expect(
          top.height,
          HistorySearchField.heightOf(
            tester.element(find.byType(HistorySearchField)),
          ),
        );
        final shown = card(tester);
        final line = tester.getRect(find.text('1 / 3'));
        if (textScale == 1) {
          // As measured on the tree before the change, with the field 8 px
          // under the toolbar and the card 16 under the field (the layer
          // rule; they were 16 and 32).
          expect(top, const Rect.fromLTRB(16, 88, 374, 124));
          expect(shown, const Rect.fromLTRB(16, 140, 374, 694));
          expect(
            line,
            rectMoreOrLessEquals(
              const Rect.fromLTRB(181.6, 710, 208.4, 728),
              epsilon: 0.05,
            ),
          );
        } else {
          expect(shown.top, top.bottom + 16);
          expect(shown.bottom, line.top - 16);
        }
        final headwordAt = headword(tester).top;
        await swipe(tester, shown.center, -90);
        expect(field(tester), top);
        expect(card(tester), shown);
        if (textScale == 2) {
          // The card's own content scrolls (at ×1 it fits the card).
          expect(headword(tester).top, lessThan(headwordAt));
        }
      });
    }

    testWidgets('568×320 list view: the field stays above the list as the '
        'list scrolls', (tester) async {
      await openSavedWords(tester, size: const Size(568, 320), cardView: false);
      final top = field(tester);
      // 8 px under the toolbar, the first word 16 under it (the layer
      // rule; they were 16 and 16), the 36 px box (BD-SEARCH-HEIGHT C).
      expect(top, const Rect.fromLTRB(16, 88, 552, 124));
      final first = tester.getRect(find.byType(ListTile).first);
      expect(first.top, 140);
      await swipe(tester, first.center, -40);
      expect(field(tester), top);
      expect(tester.getRect(find.byType(ListTile).first).top, lessThan(140));
      expect(errors(tester), isEmpty, reason: 'the page overflowed');
    });
  });
}
