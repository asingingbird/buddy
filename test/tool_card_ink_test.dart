import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// Accent text on the tool cards takes `appAccentText`, the ink XC-32 gave
/// Scribe's Add instructions and the settings cards, since the accent fill
/// reads below 4.5:1 there: Show on a hidden Scribe, Saved words or Lookup
/// result (REG-237.4), and an AI answer's `[n]` badges and "Do you mean"
/// words (XC-45.1).

class _Lookup extends DictionaryController {
  _Lookup(this.fixed);
  final DictState fixed;
  @override
  DictState build() {
    super.build();
    return fixed;
  }
}

class _Scribe extends ScribeController {
  @override
  ScribeState build() => const ScribeState(
    entries: [
      ScribeEntry(
        id: 'n1',
        mode: ScribeMode.format,
        input: 'meeting notes',
        output: 'We ship on Friday.',
        modelRef: 'p1/m1',
        hidden: true,
        title: 'Plan',
        titleEdited: true,
        phase: ScribePhase.done,
      ),
    ],
  );
}

const _answer = 'Meaning: to fiddle with something [1].';

double _contrast(Color a, Color b) {
  final first = a.computeLuminance();
  final second = b.computeLuminance();
  return first > second
      ? (first + .05) / (second + .05)
      : (second + .05) / (first + .05);
}

/// What [of] is drawn on: the fills around it, from the nearest opaque one up
/// to it, composited.
Color _behind(WidgetTester tester, Finder of) {
  final fills = <Color>[];
  tester.element(of).visitAncestorElements((element) {
    final fill = switch (element.widget) {
      Material(type: != MaterialType.transparency, :final color?) => color,
      DecoratedBox(decoration: BoxDecoration(:final color?)) => color,
      ColoredBox(:final color) => color,
      _ => null,
    };
    if (fill != null && fill.a > 0) fills.add(fill);
    return fill == null || fill.a < 1;
  });
  return fills.reversed.reduce(
    (below, above) => Color.alphaBlend(above, below),
  );
}

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> pump(
    WidgetTester tester,
    Widget screen,
    Finder ready, {
    required ThemeData theme,
    List<Override> overrides = const [],
  }) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db), ...overrides],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(l10nProviderHost(c, screen, theme: theme));
    // Saved words reads its list and the card view setting first.
    for (var i = 0; i < 100 && ready.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pumpAndSettle();
    }
    await tester.pumpAndSettle();
  }

  final show = find.widgetWithText(TextButton, 'Show');

  for (final brightness in Brightness.values) {
    final theme = brightness == Brightness.dark
        ? AppTheme.dark()
        : AppTheme.light();
    final ink = AppColors.accentText(brightness);

    final hiddenResults = <String, Future<void> Function(WidgetTester)>{
      'Scribe\'s card': (tester) => pump(
        tester,
        const ScribeScreen(),
        show,
        theme: theme,
        overrides: [scribeControllerProvider.overrideWith(_Scribe.new)],
      ),
      'a saved answer in Saved words': (tester) async {
        await tester.runAsync(() async {
          await SettingsRepo(
            db,
          ).setBool('dictionary.savedWords.cardView', true);
          await SavedWordsRepo(db).upsert(
            SavedWord(
              'frobnicate',
              'en2zh',
              DateTime(2026, 11, 10),
              enrichment: const SavedAiAnswer(
                markdown: _answer,
                hidden: true,
              ).encode(),
            ),
          );
        });
        await pump(tester, const SavedWordsScreen(), show, theme: theme);
      },
      'Lookup\'s AI answer': (tester) => pump(
        tester,
        const DictionaryScreen(),
        show,
        theme: theme,
        overrides: [
          dictionaryControllerProvider.overrideWith(
            () => _Lookup(
              const DictState(
                phase: DictPhase.done,
                word: 'frobnicate',
                direction: DictDirection.en2zh,
                source: DictSource.ai,
                markdown: _answer,
                hidden: true,
              ),
            ),
          ),
        ],
      ),
    };

    for (final MapEntry(key: surface, value: open) in hiddenResults.entries) {
      testWidgets('REG-237.4 Show on a hidden result in $surface uses '
          'appAccentText ($brightness)', (tester) async {
        await open(tester);
        expect(show, findsOneWidget);
        final label = find.descendant(of: show, matching: find.text('Show'));
        final color = DefaultTextStyle.of(tester.element(label)).style.color!;
        expect(color, ink);
        expect(
          _contrast(color, _behind(tester, label)),
          greaterThanOrEqualTo(4.5),
        );
      });
    }

    testWidgets('XC-45.1 Lookup\'s AI answer draws its [n] badges and "Do you '
        'mean" words in appAccentText ($brightness)', (tester) async {
      final word = find.byWidgetPredicate(
        (w) => w is RichText && w.text.toPlainText().contains('frobnicates'),
      );
      await pump(
        tester,
        const DictionaryScreen(),
        word,
        theme: theme,
        overrides: [
          dictionaryControllerProvider.overrideWith(
            () => _Lookup(
              const DictState(
                phase: DictPhase.done,
                word: 'frobnicate',
                direction: DictDirection.en2zh,
                source: DictSource.ai,
                markdown: 'Do you mean: frobnicates\n\n$_answer',
                citations: {
                  1: Citation(title: 'Frob', url: 'https://example.com/frob'),
                },
              ),
            ),
          ),
        ],
      );

      final badge = find.text('1');
      expect(badge, findsOneWidget);
      final badgeInk = tester.widget<Text>(badge).style!.color!;
      expect(badgeInk, ink);
      // On its pill on the card, and on the page, where Chat's replies draw
      // the same badge.
      expect(
        _contrast(badgeInk, _behind(tester, badge)),
        greaterThanOrEqualTo(4.5),
      );
      final pill = AppColors.accent(brightness).withValues(alpha: .14);
      expect(
        _contrast(
          badgeInk,
          Color.alphaBlend(pill, AppColors.canvas(brightness)),
        ),
        greaterThanOrEqualTo(4.5),
      );

      TextSpan? tappable;
      tester.widget<RichText>(word).text.visitChildren((span) {
        if (span is TextSpan &&
            span.text == 'frobnicates' &&
            span.recognizer != null) {
          tappable = span;
        }
        return tappable == null;
      });
      expect(tappable, isNotNull, reason: 'the suggestion is a tappable word');
      expect(tappable!.style!.color, ink);
      expect(_contrast(ink, _behind(tester, word)), greaterThanOrEqualTo(4.5));
    });
  }
}
