import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/features/dictionary/widgets/youdao_result_card.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/fold_card.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// TOOLS-34.3: a word card's headword never breaks inside a word. As
/// History's title does (CHAT-31.5), it sits beside the card's buttons while
/// its longest word fits there, else takes the row with the buttons under it
/// at the row's end; a word wider than the whole row is drawn smaller to fit.
class _Lookup extends DictionaryController {
  _Lookup(this.fixed);
  final DictState fixed;
  @override
  DictState build() {
    super.build();
    return fixed;
  }
}

const _answer = '**Meaning:**\nTo fiddle with something.';

DictState _aiAnswer(String word) => DictState(
  phase: DictPhase.done,
  word: word,
  source: DictSource.ai,
  markdown: _answer,
);

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  /// The card's headword: the one text that is [word] (the search field's is
  /// an editable text, not a [RichText]).
  Finder headword(String word) => find.byWidgetPredicate(
    (w) => w is RichText && w.text.toPlainText() == word,
  );

  Future<void> pump(
    WidgetTester tester,
    Widget screen,
    String word, {
    required Locale locale,
    required double scale,
    Size size = const Size(320, 640),
    List<Override> overrides = const [],
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db), ...overrides],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(l10nProviderHost(c, screen, locale: locale));
    // Saved words reads its list and the card view setting first.
    for (var i = 0; i < 100 && headword(word).evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pumpAndSettle();
    }
    await tester.pumpAndSettle();
  }

  /// The tops of the lines [p] draws its text on.
  Set<double> lines(RenderParagraph p) => p
      .getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: p.text.toPlainText().length),
      )
      .map((box) => box.top)
      .toSet();

  final lookupAnswer = dictionaryControllerProvider.overrideWith(
    () => _Lookup(_aiAnswer('frobnicate')),
  );
  final lookupEntry = dictionaryControllerProvider.overrideWith(
    () => _Lookup(
      const DictState(
        phase: DictPhase.done,
        word: 'frobnicate',
        source: DictSource.youdao,
        entry: YoudaoEntry(
          word: 'frobnicate',
          direction: DictDirection.en2zh,
          definitions: ['v. 胡乱摆弄'],
          ipaUs: '/ˈfrɑːbnɪkeɪt/',
        ),
      ),
    ),
  );
  final star = find.byType(SaveWordStar);
  final refresh = find.byType(RefreshStopSlot);
  // Each surface, and its header's buttons.
  final surfaces =
      <String, (Future<void> Function(WidgetTester, Locale), List<Finder>)>{
        'Lookup\'s AI answer': (
          (tester, locale) => pump(
            tester,
            const DictionaryScreen(),
            'frobnicate',
            locale: locale,
            scale: 2,
            overrides: [lookupAnswer],
          ),
          [star, refresh],
        ),
        'Lookup\'s dictionary card': (
          (tester, locale) => pump(
            tester,
            const DictionaryScreen(),
            'frobnicate',
            locale: locale,
            scale: 2,
            overrides: [lookupEntry],
          ),
          [star],
        ),
        'a saved answer in Saved words': (
          (tester, locale) async {
            await tester.runAsync(() async {
              await SettingsRepo(
                db,
              ).setBool('dictionary.savedWords.cardView', true);
              await SavedWordsRepo(db).upsert(
                SavedWord(
                  'frobnicate',
                  'en2zh',
                  DateTime(2026, 11, 9),
                  enrichment: const SavedAiAnswer(markdown: _answer).encode(),
                ),
              );
            });
            await pump(
              tester,
              const SavedWordsScreen(),
              'frobnicate',
              locale: locale,
              scale: 2,
            );
          },
          [star],
        ),
      };

  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final MapEntry(key: surface, value: (open, buttons))
        in surfaces.entries) {
      testWidgets('TOOLS-34.3 "frobnicate" in $surface keeps one line on a '
          '320 px phone at OS text x2.0 (${locale.languageCode})', (
        tester,
      ) async {
        await open(tester, locale);
        final word = headword('frobnicate');
        expect(lines(tester.renderObject<RenderParagraph>(word)), hasLength(1));
        // Too wide beside its buttons: it takes the row, and they go under
        // it, the last at the row's end.
        final text = tester.getRect(word);
        final rects = [for (final button in buttons) tester.getRect(button)];
        for (final button in rects) {
          expect(button.top, greaterThanOrEqualTo(text.bottom));
        }
        expect(rects.last.right, moreOrLessEquals(text.right, epsilon: 0.01));
        expect(tester.takeException(), isNull);
      });
    }
  }

  // The test font draws every glyph a full em wide: "account" alone is wider
  // than the 320 px row at x2.0.
  testWidgets('TOOLS-34.3 a phrase breaks only between its words', (
    tester,
  ) async {
    const phrase = 'take into account';
    await pump(
      tester,
      const DictionaryScreen(),
      phrase,
      locale: const Locale('en'),
      scale: 2,
      overrides: [
        dictionaryControllerProvider.overrideWith(
          () => _Lookup(_aiAnswer(phrase)),
        ),
      ],
    );
    final word = tester.renderObject<RenderParagraph>(headword(phrase));
    expect(lines(word), hasLength(3));
    // Its longest word fits the line, so no word is cut.
    expect(
      word.getMinIntrinsicWidth(double.infinity),
      lessThanOrEqualTo(word.size.width),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('TOOLS-34.3 a word that fits beside its buttons stays there at '
      'its size', (tester) async {
    await pump(
      tester,
      const DictionaryScreen(),
      'cat',
      locale: const Locale('en'),
      scale: 1,
      overrides: [
        dictionaryControllerProvider.overrideWith(
          () => _Lookup(_aiAnswer('cat')),
        ),
      ],
    );
    final word = headword('cat');
    final style = (tester.widget<RichText>(word).text as TextSpan).style!;
    final theme = Theme.of(tester.element(word));
    expect(style.fontSize, theme.textTheme.bodyMedium!.fontSize! * 2.5);
    final text = tester.getRect(word);
    for (final button in [star, refresh]) {
      final rect = tester.getRect(button);
      expect(rect.top, text.top, reason: '$button');
      expect(rect.left, greaterThanOrEqualTo(text.right), reason: '$button');
    }
  });

  // REG-237.3: each UK/US button keeps its IPA and speaker in its own room
  // under the word, beside the star, so a tap on the speaker plays it and
  // never saves the word.
  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final width in const [320.0, 360.0]) {
      testWidgets('REG-237.3 the UK and US buttons stay clear of the star on a '
          '${width.toInt()} px phone at OS text x2.0 '
          '(${locale.languageCode})', (tester) async {
        await pump(
          tester,
          const DictionaryScreen(),
          'frobnicate',
          locale: locale,
          scale: 2,
          size: Size(width, 640),
          overrides: [
            dictionaryControllerProvider.overrideWith(
              () => _Lookup(
                const DictState(
                  phase: DictPhase.done,
                  word: 'frobnicate',
                  source: DictSource.youdao,
                  entry: YoudaoEntry(
                    word: 'frobnicate',
                    direction: DictDirection.en2zh,
                    definitions: ['v. 胡乱摆弄'],
                    ipaUk: '/ˈfrɒbnɪkeɪt/',
                    ipaUs: '/ˈfrɑːbnɪkeɪt/',
                    audioUk: 'https://dict.example/uk.mp3',
                    audioUs: 'https://dict.example/us.mp3',
                  ),
                ),
              ),
            ),
          ],
        );
        expect(tester.takeException(), isNull);
        final header = tester.getRect(find.byType(HeadwordHeader));
        final starBox = tester.renderObject<RenderBox>(star);
        final starRect = tester.getRect(star);
        final speakers = find.descendant(
          of: find.byType(HeadwordHeader),
          matching: find.byIcon(AppIcons.readAloud),
        );
        expect(speakers, findsNWidgets(2));
        for (final speaker in speakers.evaluate()) {
          final button = find.ancestor(
            of: find.byElementPredicate((e) => e == speaker),
            matching: find.byType(InkWell),
          );
          final rect = tester.getRect(button.first);
          expect(rect.overlaps(starRect), isFalse);
          expect(rect.left, greaterThanOrEqualTo(header.left));
          expect(rect.right, lessThanOrEqualTo(header.right));
          final hits = tester
              .hitTestOnBinding(
                tester.getCenter(find.byElementPredicate((e) => e == speaker)),
              )
              .path
              .map((entry) => entry.target)
              .toList();
          expect(hits, isNot(contains(starBox)));
          expect(hits, contains(tester.renderObject(button.first)));
        }
      });
    }
  }
}
