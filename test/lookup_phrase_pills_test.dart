import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/widgets/youdao_result_card.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/recently_card.dart';
import 'package:buddy/ui/widgets/whole_words_text.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// Lookup's Phrases are drawn as Recently looked up's pills: a phrase too
/// long for one line wraps between words and its pill grows taller, and a
/// short one takes the same pill (owner, 2026-11-30, TOOLS-54.1 A). They were
/// Flutter's chips, one line each, so on a 320 px phone a phrase past about
/// 36 characters faded out at the chip's edge ("…unexpectedly at t").
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  const long = 'run into somebody unexpectedly at the station';
  const kana = 'ありがとう';
  const entry = YoudaoEntry(
    word: 'run',
    direction: DictDirection.en2zh,
    phrases: [
      PhraseRef(head: 'run out of'),
      PhraseRef(head: 'in the long run'),
      PhraseRef(head: long),
      PhraseRef(head: kana),
    ],
  );

  Future<List<String>> pump(
    WidgetTester tester, {
    required Locale locale,
    double width = 320,
  }) async {
    tester.view.physicalSize = Size(width, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final tapped = <String>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: l10nHost(
          SingleChildScrollView(
            // The page's 16 px edge, as Lookup's results.
            padding: const EdgeInsets.all(AppSpacing.md),
            child: YoudaoResultCard(
              entry: entry,
              onPlayUrl: (_) async => true,
              onPhrase: tapped.add,
            ),
          ),
          locale: locale,
          theme: AppTheme.light(),
          scaffold: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return tapped;
  }

  Finder pill(String phrase) =>
      find.ancestor(of: find.text(phrase), matching: find.byType(RecentlyPill));

  for (final locale in const [Locale('en'), Locale('zh')]) {
    group(locale.languageCode, () {
      testWidgets('each phrase is a Recently looked up pill, none a chip', (
        tester,
      ) async {
        await pump(tester, locale: locale);
        expect(tester.takeException(), isNull);
        expect(find.byType(RecentlyPill), findsNWidgets(4));
        for (final p in entry.phrases) {
          expect(pill(p.head), findsOneWidget, reason: p.head);
        }
        expect(find.byType(ActionChip), findsNothing);
      });

      testWidgets('a phrase too long for one line wraps whole on two lines '
          'at 320 px, its pill taller', (tester) async {
        await pump(tester, locale: locale);
        final text = tester.renderObject<RenderParagraph>(find.text(long));
        final box = tester.getRect(pill(long));
        final drawn = tester.getRect(find.text(long));
        // No fade, no cut: the text is laid out on its own lines, inside its
        // pill, and every line fits.
        expect(text.debugHasOverflowShader, isFalse);
        expect(text.maxLines, isNull);
        expect(text.softWrap, isTrue);
        expect(
          text.getMaxIntrinsicWidth(double.infinity),
          greaterThan(text.size.width),
          reason: 'too long for one line',
        );
        expect(box.contains(drawn.topLeft), isTrue, reason: '$drawn in $box');
        expect(
          box.contains(drawn.bottomRight - const Offset(0.01, 0.01)),
          isTrue,
          reason: '$drawn in $box',
        );
        final ctx = tester.element(find.text(long));
        final lines = WholeWordsText.lineCount(
          ctx,
          long,
          style: RecentlyPill.labelStyle(ctx),
          width: text.size.width,
        );
        expect(lines, 2);
        // The pill grows to its two lines, past a one-line pill's height.
        final oneLine = tester.getRect(pill('run out of'));
        expect(
          box.height,
          greaterThan(oneLine.height),
          reason: 'its pill grows taller',
        );
      });

      testWidgets('a short phrase takes the same pill: grey, the slightly '
          'bolder label, Recently looked up\'s corner', (tester) async {
        await pump(tester, locale: locale);
        final ctx = tester.element(find.text('run out of'));
        final label = tester.widget<WholeWordsText>(
          find.ancestor(
            of: find.text('run out of'),
            matching: find.byType(WholeWordsText),
          ),
        );
        expect(label.style?.fontWeight, FontWeight.w500);
        final material = tester.widget<Material>(
          find
              .descendant(
                of: pill('run out of'),
                matching: find.byType(Material),
              )
              .first,
        );
        expect(material.color, ctx.appSurface);
        final shape = material.shape! as RoundedRectangleBorder;
        expect(shape.borderRadius, BorderRadius.circular(AppRadius.sm));
        // One line, the Recently card's one-line height.
        expect(
          tester
              .getRect(
                find
                    .descendant(
                      of: pill('run out of'),
                      matching: find.byType(Material),
                    )
                    .first,
              )
              .height,
          RecentlyPill.paintHeight(ctx),
        );
      });

      testWidgets('a phrase with kana keeps the Japanese fonts', (
        tester,
      ) async {
        await pump(tester, locale: locale);
        final label = tester.widget<WholeWordsText>(
          find.ancestor(
            of: find.text(kana),
            matching: find.byType(WholeWordsText),
          ),
        );
        expect(label.style?.locale, const Locale('ja', 'JP'));
        expect(label.style?.fontFamily, AppTypography.japaneseFallback.first);
        expect(label.style?.fontWeight, FontWeight.w500);
        // A phrase without kana keeps the theme's font.
        final plain = tester.widget<WholeWordsText>(
          find.ancestor(
            of: find.text('in the long run'),
            matching: find.byType(WholeWordsText),
          ),
        );
        expect(plain.style?.locale, isNull);
      });

      testWidgets('a tap on a pill looks its phrase up', (tester) async {
        final tapped = await pump(tester, locale: locale);
        await tester.tap(find.text(long));
        await tester.tap(find.text('run out of'));
        await tester.pumpAndSettle();
        expect(tapped, [long, 'run out of']);
      });
    });
  }

  testWidgets('with room for it the long phrase keeps one line', (
    tester,
  ) async {
    await pump(tester, locale: const Locale('en'), width: 420);
    final text = tester.renderObject<RenderParagraph>(find.text(long));
    expect(text.debugHasOverflowShader, isFalse);
    expect(
      text.getMaxIntrinsicWidth(double.infinity),
      lessThanOrEqualTo(text.size.width + 0.01),
    );
    expect(tester.takeException(), isNull);
  });

  test('both Lookup guides say a long phrase wraps', () {
    final en = File(
      'website/content/en/tools/lookup.md',
    ).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    final zh = File('website/content/zh/tools/lookup.md').readAsStringSync();
    expect(
      en,
      contains(
        'Select a phrase under **Phrases** to look it up; one too long for '
        'a line wraps between words instead of being cut.',
      ),
    );
    expect(zh, contains('选择**短语**下的一个短语即可查询它；一行放不下的短语会在词与词之间换行，不会被截断。'));
  });
}
