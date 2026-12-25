import 'dart:convert';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/features/dictionary/widgets/youdao_result_card.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/fold_card.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:buddy/ui/widgets/recently_card.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// The owner's recommended options on the tenth-review page (2026-11-11) for
/// Lookup and Scribe, in the real screens with Roboto and Noto Sans CJK SC
/// (support/real_fonts.dart):
/// TOOLS-38.2 Explore and Saved words on the search field's 16 px edge
/// (Explore's recent words in a card on it since 2026-11-24),
/// TOOLS-38.5 the headword's star and refresh centred on its first line at
/// large text, TOOLS-38.8 Scribe's shorter instruction hint, which keeps the
/// field as tall as its text.
class _Scribe extends ScribeController {
  _Scribe(this.instruction);
  final String instruction;
  @override
  ScribeState build() => ScribeState(
    entries: [
      ScribeEntry(
        id: 'note',
        mode: ScribeMode.rewrite,
        input: 'Meeting notes',
        instruction: instruction,
        title: 'Note',
        titleEdited: true,
      ),
    ],
  );
}

class _Lookup extends DictionaryController {
  _Lookup(this.fixed);
  final DictState fixed;
  @override
  DictState build() {
    super.build();
    return fixed;
  }
}

class _TextSize extends UiTextSizeNotifier {
  _TextSize(this.size);
  final double size;
  @override
  double build() => size;
}

const _answer = '**Meaning:**\nA clear liquid.';

void main() {
  setUpAll(loadRealFonts);

  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<ProviderContainer> pump(
    WidgetTester tester,
    Widget screen, {
    required Size size,
    double os = 1,
    double textSize = 14,
    Locale locale = const Locale('en'),
    List<Override> overrides = const [],
    Future<void> Function(ProviderContainer c)? seed,
    Finder? until,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = os;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        uiTextSizeProvider.overrideWith(() => _TextSize(textSize)),
        ...overrides,
      ],
    );
    addTearDown(c.dispose);
    if (seed != null) await tester.runAsync(() => seed(c));
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        screen,
        locale: locale,
        theme: AppTheme.light(themeSize: textSize),
      ),
    );
    for (var i = 0; i < 100 && (until?.evaluate().isEmpty ?? false); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pumpAndSettle();
    }
    await tester.pumpAndSettle();
    return c;
  }

  Finder richText(String text) => find.byWidgetPredicate(
    (w) => w is RichText && w.text.toPlainText() == text,
  );

  /// The tops of the lines [p] draws its text on.
  Set<double> lines(RenderParagraph p) => p
      .getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: p.text.toPlainText().length),
      )
      .map((box) => box.top)
      .toSet();

  /// The global top and bottom of the first character [finder]'s paragraph
  /// draws: its first line's text box, where the card measured the line.
  (double, double) firstLine(WidgetTester tester, Finder finder) {
    final p = tester.renderObject<RenderParagraph>(finder);
    final box = p
        .getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: 1),
        )
        .first;
    final origin = p.localToGlobal(Offset.zero);
    return (origin.dy + box.top, origin.dy + box.bottom);
  }

  group('TOOLS-38.5', () {
    final star = find.byType(SaveWordStar);
    final refresh = find.byType(RefreshStopSlot);
    final lookupAnswer = dictionaryControllerProvider.overrideWith(
      () => _Lookup(
        const DictState(
          phase: DictPhase.done,
          word: 'water',
          source: DictSource.ai,
          markdown: _answer,
        ),
      ),
    );
    final lookupEntry = dictionaryControllerProvider.overrideWith(
      () => _Lookup(
        const DictState(
          phase: DictPhase.done,
          word: 'water',
          source: DictSource.youdao,
          entry: YoudaoEntry(
            word: 'water',
            direction: DictDirection.en2zh,
            definitions: ['n. 水'],
            ipaUs: '/ˈwɔːtər/',
          ),
        ),
      ),
    );
    Future<void> savedAnswer(ProviderContainer c) async {
      await SettingsRepo(db).setBool('dictionary.savedWords.cardView', true);
      await SavedWordsRepo(db).upsert(
        SavedWord(
          'water',
          'en2zh',
          DateTime(2026, 11, 9),
          enrichment: const SavedAiAnswer(markdown: _answer).encode(),
        ),
      );
    }

    // A small phone at OS text x2, and OS x1.3 with Text size 20: the
    // headword's line is taller than the 48 px buttons.
    final large = [
      (const Size(320, 640), 2.0, 14.0),
      (const Size(360, 780), 1.3, 20.0),
    ];
    final surfaces = [
      (
        'Lookup\'s AI answer',
        const DictionaryScreen(),
        [lookupAnswer],
        null,
        [star, refresh],
      ),
      (
        'Lookup\'s dictionary card',
        const DictionaryScreen(),
        [lookupEntry],
        null,
        [star],
      ),
      (
        'a saved answer in Saved words',
        const SavedWordsScreen(),
        <Override>[],
        savedAnswer,
        [star],
      ),
    ];
    for (final (surface, screen, overrides, seed, buttons) in surfaces) {
      for (final (size, os, textSize) in large) {
        testWidgets(
          'TOOLS-38.5 $surface: the buttons are centred on "water"\'s line at '
          '${size.width.toInt()} px, OS x$os, Text size ${textSize.toInt()}',
          (tester) async {
            await pump(
              tester,
              screen,
              size: size,
              os: os,
              textSize: textSize,
              overrides: overrides,
              seed: seed,
              until: richText('water'),
            );
            expect(tester.takeException(), isNull);
            final word = richText('water');
            final (top, bottom) = firstLine(tester, word);
            final text = tester.getRect(word);
            final beside = [
              for (final button in buttons)
                if (tester.getRect(button).left >= text.right - 0.01) button,
            ];
            // The AI card's star and refresh don't fit beside the word on a
            // 320 px phone: they go under it (TOOLS-34.3), off its line.
            if (beside.length < buttons.length) {
              expect(size.width, 320);
              expect(surface, 'Lookup\'s AI answer');
              for (final button in buttons) {
                expect(
                  tester.getRect(button).top,
                  greaterThanOrEqualTo(text.bottom),
                );
              }
              return;
            }
            for (final button in beside) {
              expect(
                tester.getCenter(button).dy,
                moreOrLessEquals((top + bottom) / 2, epsilon: 0.5),
                reason: '$button',
              );
            }
          },
        );
      }
      // At the default size the buttons keep the row's top, 1 px from the
      // word's centre line, as before.
      testWidgets('TOOLS-38.5 $surface: nothing moves at the default size', (
        tester,
      ) async {
        await pump(
          tester,
          screen,
          size: const Size(390, 844),
          overrides: overrides,
          seed: seed,
          until: richText('water'),
        );
        final text = tester.getRect(richText('water'));
        for (final button in buttons) {
          expect(tester.getRect(button).top, text.top, reason: '$button');
        }
      });
    }
  });

  group('TOOLS-38.2', () {
    String today() {
      final d = DateTime.now();
      return '${d.year}-${d.month.toString().padLeft(2, '0')}-'
          '${d.day.toString().padLeft(2, '0')}';
    }

    const size = Size(390, 844);
    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('TOOLS-38.2 Explore\'s Recently looked up card and Sentence '
          'of the day stand on the search field\'s edge '
          '(${locale.languageCode})', (tester) async {
        await pump(
          tester,
          const DictionaryScreen(),
          size: size,
          locale: locale,
          seed: (c) async {
            final settings = SettingsRepo(db);
            await settings.setString(
              'dictionary.recentLookups',
              jsonEncode(['water', 'ripple', 'compose']),
            );
            await settings.setString('dictionary.model', 'p/m');
            await settings.setString(
              'dictionary.dailySentence',
              jsonEncode({
                'day': today(),
                'sentence': {
                  'en': 'A sentence worth reading.',
                  'zh': '值得一读的句子。',
                },
              }),
            );
          },
          until: find.byType(RecentlyPill),
        );
        expect(tester.takeException(), isNull);
        final field = tester.getRect(find.byType(TextField).first);
        expect(field.left, 16);
        // Since the owner's 2026-11-24 request the recent words sit in a
        // card, as Weather's Recently used: the card's outline on the
        // field's edge, its sign and its chips one inset inside it.
        final recent = tester.getRect(find.byType(RecentlyCard));
        expect(
          find.text(
            locale.languageCode == 'en' ? 'Recently looked up' : '最近查询',
          ),
          findsOneWidget,
        );
        final sign = tester.getRect(find.byIcon(AppIcons.pastItems));
        final chip = tester.getRect(find.byType(RecentlyPill).first);
        final card = tester.getRect(find.byType(FoldCard));
        expect(recent.left, field.left);
        expect(recent.right, size.width - field.left);
        // 16 px inside the card's 1 px hairline.
        expect(sign.left, recent.left + 1 + AppSpacing.md);
        expect(chip.left, recent.left + 1 + AppSpacing.md);
        expect(card.left, field.left);
        expect(card.right, size.width - field.left);
      });
    }

    Future<void> savedWords(ProviderContainer c, {required bool cards}) async {
      await SettingsRepo(db).setBool('dictionary.savedWords.cardView', cards);
      for (final (i, word) in ['water', 'ripple', 'compose'].indexed) {
        await SavedWordsRepo(db).upsert(
          SavedWord(
            word,
            'en2zh',
            DateTime(2026, 11, 9, 12, i),
            enrichment: const SavedAiAnswer(markdown: _answer).encode(),
          ),
        );
      }
    }

    // The list is one card of rows, as the chat's Skills and MCP tools
    // sheets' (owner, 2026-12-01): the card on the search field's edges,
    // each word and star the rows' 8 px inside it.
    testWidgets('TOOLS-38.2 Saved words\' list card stands on the search '
        'field\'s edges', (tester) async {
      await pump(
        tester,
        const SavedWordsScreen(),
        size: size,
        seed: (c) => savedWords(c, cards: false),
        until: find.byType(ListTile),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.byType(HistorySearchToggle));
      await tester.pumpAndSettle();
      final field = tester.getRect(find.byType(HistorySearchField));
      expect(field.left, 16);
      for (final word in ['water', 'ripple', 'compose']) {
        final row = find.ancestor(
          of: find.text(word),
          matching: find.byType(ListTile),
        );
        expect(tester.getRect(row).left, field.left, reason: word);
        expect(tester.getRect(row).right, field.right, reason: word);
        // 16 px into the card, the theme's row inset: a word has no
        // picture (owner, 2026-12-01, BD-SAVED-ROW-INSET B; it was 8).
        expect(
          tester.getRect(find.text(word)).left,
          field.left + AppSpacing.md,
          reason: word,
        );
      }
      // The star's target the rows' 16 px from the card's end.
      final star = tester.getRect(
        find.descendant(
          of: find.byType(ListTile).first,
          matching: find.byType(IconButton),
        ),
      );
      expect(star.right, field.right - AppSpacing.md);
    });

    testWidgets('TOOLS-38.2 Saved words\' card deck is as wide as the search '
        'field', (tester) async {
      await pump(
        tester,
        const SavedWordsScreen(),
        size: size,
        seed: (c) => savedWords(c, cards: true),
        until: find.byType(HeadwordHeader),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.byType(HistorySearchToggle));
      await tester.pumpAndSettle();
      final field = tester.getRect(find.byType(HistorySearchField));
      final card = tester.getRect(
        find
            .byWidgetPredicate((w) => w.runtimeType.toString() == '_WordCard')
            .first,
      );
      expect(card.left, field.left);
      expect(card.right, field.right);
    });
  });

  group('TOOLS-38.8', () {
    final bulb = find.byIcon(Icons.tips_and_updates_outlined);
    final clear = find.byIcon(Icons.close);
    Override scribe(String instruction) =>
        scribeControllerProvider.overrideWith(() => _Scribe(instruction));

    // The card's windows: a 390 px phone, and 360 px at OS x1.3 with Text
    // size 20.
    const windows = [(Size(390, 844), 1.0, 14.0), (Size(360, 780), 1.3, 20.0)];
    for (final locale in const [Locale('en'), Locale('zh')]) {
      final en = locale.languageCode == 'en';
      for (final (size, os, textSize) in windows) {
        final window =
            '${size.width.toInt()} px, OS x$os, Text size ${textSize.toInt()} '
            '(${locale.languageCode})';
        testWidgets('TOOLS-38.8 the instruction hint is the short text, whole '
            '(one line at 390 px): $window', (tester) async {
          await pump(
            tester,
            const ScribeScreen(),
            size: size,
            os: os,
            textSize: textSize,
            locale: locale,
            overrides: [scribe('')],
          );
          await tester.tap(find.text(en ? 'Add instructions' : '添加指示'));
          await tester.pumpAndSettle();
          final hint = find.text(
            en ? 'Extra instructions (optional)' : '额外指示（可选）',
          );
          expect(hint, findsOneWidget);
          final paragraph = tester.renderObject<RenderParagraph>(
            find.descendant(of: hint, matching: find.byType(RichText)),
          );
          expect(paragraph.didExceedMaxLines, isFalse);
          if (size.width == 390) expect(lines(paragraph), hasLength(1));
          expect(tester.takeException(), isNull);
        });

        // The card's two-line instruction at large text, and a one-line one.
        for (final typed in const ['Keep it under 20 words', 'Keep it short']) {
          testWidgets('TOOLS-38.8 the bulb and clear button of "$typed" are '
              'centred on its text: $window', (tester) async {
            await pump(
              tester,
              const ScribeScreen(),
              size: size,
              os: os,
              textSize: textSize,
              locale: locale,
              overrides: [scribe(typed)],
            );
            expect(tester.takeException(), isNull);
            final text = tester.getRect(
              find.byWidgetPredicate(
                (w) => w is EditableText && w.controller.text == typed,
              ),
            );
            final field = find.ancestor(
              of: find.text(typed),
              matching: find.byType(TextField),
            );
            // Within 2 px: the box keeps its 48 px minimum, and an English
            // line among Chinese copy sits 1.3 px low in it.
            for (final icon in [bulb, clear]) {
              expect(
                tester.getCenter(find.descendant(of: field, matching: icon)).dy,
                moreOrLessEquals(text.center.dy, epsilon: 2),
                reason: '$icon',
              );
            }
          });
        }
      }
    }
  });
}
