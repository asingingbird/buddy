import 'dart:async';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/dictionary/dictionary_cache.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// The first of each word's meanings.
const _firstMeaning = '水；雨水；水域';

/// A word whose lookup never answers: its card stays loading.
const _loading = 'slow';

/// A word Youdao has nothing for: its card says it couldn't load it.
const _missing = 'zzxq';

/// Answers every word at once, as Youdao does an English word: UK and US
/// recordings with their IPA, and three Chinese meanings; [_loading] never,
/// [_missing] not at all.
class _Cache extends DictionaryCache {
  _Cache(super.ref);

  @override
  Future<void> pruneExpired() async {}

  @override
  Future<YoudaoEntry?> get(String word, DictDirection dir) async {
    if (word == _loading) return Completer<YoudaoEntry?>().future;
    if (word == _missing) return null;
    return YoudaoEntry(
      word: word,
      direction: dir,
      ipaUk: 'wɔːtə',
      ipaUs: 'wɑːtər',
      audioUk: 'https://example.com/$word-uk.mp3',
      audioUs: 'https://example.com/$word-us.mp3',
      definitions: const ['n. $_firstMeaning', 'v. 浇水；灌溉', 'adj. 水的；水上的'],
    );
  }
}

/// Youdao with nothing for any word, and no network.
class _NoEntry extends YoudaoDictionaryService {
  _NoEntry() : super(Dio());

  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async =>
      null;
}

/// Android's status bar and gesture bar.
const _bar = 24.0;

/// REG-248: in a short window Saved words' search field scrolls away with
/// the card (TOOLS-38.15), and comes back "with the finger or the wheel"
/// whatever the shown card can do: a mouse wheel at the card's top, a card
/// that fits once the field is off (a hidden saved AI answer, one still
/// loading, one that couldn't load), and a deck left with no cards.
///
/// The real app and shell, Lookup's Saved words button, saved words in card
/// view; the fonts a phone draws with; Android's bars as view insets.
void main() {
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

  /// Pumps until [shown] is on the page, letting the database answer.
  Future<void> settle(WidgetTester tester, Finder shown) async {
    for (var i = 0; i < 200 && shown.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(shown, findsWidgets);
  }

  /// Saved words in a [size] window with Android's bars, opened from
  /// Lookup's top bar, [words] (newest first) in card view; a word in
  /// [hidden] is a saved AI answer its user hid.
  Future<AppLocalizations> openSavedWords(
    WidgetTester tester, {
    required Size size,
    List<String> words = const ['water', 'stone', 'cloud'],
    Set<String> hidden = const {},
  }) async {
    const padding = FakeViewPadding(top: _bar, bottom: _bar);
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
        youdaoDictionaryServiceProvider.overrideWithValue(_NoEntry()),
      ],
    );
    addTearDown(c.dispose);
    await tester.runAsync(() async {
      await c
          .read(settingsRepoProvider)
          .setBool('dictionary.savedWords.cardView', true);
      for (final (i, word) in words.indexed) {
        await c
            .read(savedWordsRepoProvider)
            .upsert(
              SavedWord(
                word,
                'en2zh',
                DateTime.fromMillisecondsSinceEpoch(words.length - i),
                enrichment: hidden.contains(word)
                    ? const SavedAiAnswer(
                        markdown: 'A happy accident.',
                        hidden: true,
                      ).encode()
                    : null,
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
    final l10n = lookupAppLocalizations(const Locale('en'));
    await tester.tap(findTooltip(l10n.dictionarySavedWordsTitle));
    await settle(tester, find.textContaining(_firstMeaning));
    // Search open from the top bar (owner, 2026-12-01), the field these
    // tests move.
    await tester.tap(find.byType(HistorySearchToggle));
    await tester.pumpAndSettle();
    return l10n;
  }

  Rect field(WidgetTester tester) =>
      tester.getRect(find.byType(HistorySearchField));

  Finder fieldShown() => find.byType(HistorySearchField).hitTestable();

  /// The card of [word].
  Rect card(WidgetTester tester, [String word = 'water']) => tester.getRect(
    find
        .descendant(
          of: find.byKey(ValueKey((word, 'en2zh'))),
          matching: find.byType(Container),
        )
        .first,
  );

  /// A finger's swipe of [dy] starting at [at], held still before it lifts
  /// so it doesn't fling; the touch slop is crossed first. [settled] false
  /// where a spinner keeps drawing.
  Future<void> swipe(
    WidgetTester tester,
    Offset at,
    double dy, {
    bool settled = true,
  }) async {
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
    if (settled) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump(const Duration(seconds: 1));
    }
  }

  /// A mouse wheel turned by [dy] over [at].
  Future<void> wheel(WidgetTester tester, Offset at, double dy) async {
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(at));
    await tester.sendEventToBinding(pointer.scroll(Offset(0, dy)));
    await tester.pumpAndSettle();
  }

  /// Turns the deck to [word]'s card with Next.
  Future<void> next(WidgetTester tester, AppLocalizations l10n) async {
    await tester.tap(find.bySemanticsLabel(l10n.savedWordNext));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  group('REG-248: the field comes back', () {
    for (final (size, platform) in [
      (const Size(640, 360), TargetPlatform.android),
      (const Size(1000, 400), TargetPlatform.linux),
    ]) {
      final at = '${size.width.toInt()}×${size.height.toInt()}';
      testWidgets('$at ${platform.name}: a wheel up at the card\'s top '
          'brings back what a wheel down took', (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        try {
          await openSavedWords(tester, size: size);
          final top = field(tester);
          final center = card(tester).center;
          // One notch down moves the field part off; one up brings it back.
          await wheel(tester, center, 40);
          expect(field(tester).top, top.top - 40);
          await wheel(tester, center, -40);
          expect(field(tester), top);
          // Down past the field scrolls the card; up scrolls the card back,
          // then the field.
          await wheel(tester, center, 200);
          expect(fieldShown(), findsNothing);
          await wheel(tester, center, -400);
          expect(field(tester), top);
          // The field off and the card at its top: a wheel up alone.
          await wheel(tester, center, 100);
          expect(fieldShown(), findsNothing);
          await wheel(tester, center, -150);
          expect(field(tester), top);
          expect(errors(tester), isEmpty);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }

    for (final size in const [Size(640, 360), Size(844, 390)]) {
      final at = '${size.width.toInt()}×${size.height.toInt()}';
      testWidgets('$at: a swipe down on a hidden saved answer, which fits '
          'its card', (tester) async {
        final l10n = await openSavedWords(
          tester,
          size: size,
          words: const ['water', 'serendipity', 'cloud'],
          hidden: const {'serendipity'},
        );
        final top = field(tester);
        await swipe(tester, card(tester).center, -100);
        expect(fieldShown(), findsNothing);
        await next(tester, l10n);
        await settle(tester, find.text(l10n.reportHiddenResult));
        await swipe(tester, card(tester, 'serendipity').center, 200);
        expect(field(tester), top);
        expect(errors(tester), isEmpty);
      });
    }

    testWidgets('640×360: a swipe down on a card that couldn\'t load, and '
        'on one still loading', (tester) async {
      final l10n = await openSavedWords(
        tester,
        size: const Size(640, 360),
        words: const ['water', _missing, _loading],
      );
      final top = field(tester);
      await swipe(tester, card(tester).center, -100);
      expect(fieldShown(), findsNothing);
      await next(tester, l10n);
      await settle(tester, find.text(l10n.dictionaryErrorLoadWord(_missing)));
      await swipe(tester, card(tester, _missing).center, 200);
      expect(field(tester), top);

      // Off again, then Next to the card still loading (its spinner keeps
      // drawing, so nothing settles).
      await swipe(tester, card(tester, _missing).center, -100);
      expect(fieldShown(), findsNothing);
      await next(tester, l10n);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey((_loading, 'en2zh'))),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );
      await swipe(tester, card(tester, _loading).center, 200, settled: false);
      expect(field(tester), top);
      expect(errors(tester), isEmpty);
    });

    testWidgets('640×360: removing the last match shows "No matches" under '
        'the field and its query', (tester) async {
      final l10n = await openSavedWords(tester, size: const Size(640, 360));
      final top = field(tester);
      await tester.enterText(find.byType(HistorySearchField), 'wat');
      await tester.pumpAndSettle();
      tester.testTextInput.hide();
      await tester.pumpAndSettle();
      await swipe(tester, card(tester).center, -100);
      expect(fieldShown(), findsNothing);
      await tester.tap(findTooltip(l10n.actionRemove).first);
      await settle(tester, find.text(l10n.historyNoMatches));
      expect(field(tester), top);
      // Once the Undo toast over the top of the page has gone, the field
      // takes a tap.
      await tester.pump(const Duration(seconds: 9));
      await settle(tester, find.text(l10n.historyNoMatches));
      expect(field(tester), top);
      expect(fieldShown(), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(HistorySearchField),
          matching: find.text('wat'),
        ),
        findsOneWidget,
      );
      expect(errors(tester), isEmpty);
    });
  });
}
