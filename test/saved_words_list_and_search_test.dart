// Saved words' list view and Search (owner, 2026-12-01): "the list view of
// saved words should use similiar UI as the chat config bar skill/mcp
// servers list", and "in lookup->saved words, let's also add a search button
// in the top bar, next to the view switch, only show the search box when
// user clicked the search button, like what's in chat". Drawn in the whole
// app with real fonts.
import 'dart:async';

import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/data/repos/skill_choice.dart';
import 'package:buddy/features/chat/chat_skills.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:buddy/ui/widgets/search_box.dart';
import 'package:buddy/ui/widgets/top_bar.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/layer_rule_app.dart';
import 'support/tooltip_finder.dart';

const _phone = LayerWindow(
  '390x844',
  Size(390, 844),
  TargetPlatform.android,
  24,
  16,
);

void main() {
  setUpAll(setUpLayerFonts);

  Future<LayerApp> open(WidgetTester tester, {bool cards = false}) async {
    final app = await pumpLayerApp(
      tester,
      _phone,
      seed: (c) async {
        await c
            .read(settingsRepoProvider)
            .setBool('dictionary.savedWords.cardView', cards);
        final repo = c.read(savedWordsRepoProvider);
        for (final (i, word) in ['apple', 'ripple', 'stone'].indexed) {
          await repo.upsert(
            SavedWord(word, 'en2zh', DateTime(2026, 11, 24, 10 - i)),
          );
        }
        await c
            .read(agentRepoProvider)
            .upsertSkill(
              const Skill(
                id: 'notes',
                name: 'Notes',
                description: 'Keeps notes short.',
                instructions: 'Keep.',
              ),
            );
      },
    );
    return app;
  }

  AppLocalizations l10nOf(WidgetTester t) =>
      AppLocalizations.of(t.element(find.byType(Scaffold).first));

  Future<void> openSavedWords(WidgetTester tester) async {
    await tester.tap(
      findTooltip(l10nOf(tester).dictionarySavedWordsTitle).first,
    );
    await settleLayerApp(tester);
  }

  final screen = find.byType(SavedWordsScreen);
  Finder inScreen(Finder f) => find.descendant(of: screen, matching: f);

  testWidgets('the list is the Skills and MCP sheets\' card: one '
      'SliverStackedRowsCard on the page\'s 16 px edges, their rows, the '
      'text 16 px in', (tester) async {
    // The chat's Skills sheet's first row, to compare with.
    final app = await open(tester);
    await app.go(tester, '/settings');
    unawaited(
      showSkillsSheet(
        tester.element(find.byType(Scaffold).first),
        SkillsSheetConfig(
          choice: SkillChoice.none,
          hint: 'Turned-on skills are sent with every message.',
          onChanged: (_, _) {},
          onReset: () {},
        ),
      ),
    );
    await settleLayerApp(tester);
    final sheetTile = find
        .descendant(
          of: find.byType(AppPickerSheet),
          matching: find.byType(ListTile),
        )
        .first;
    final sheetRow = tester.widget<ListTile>(sheetTile);
    final sheetHeight = tester.getSize(sheetTile).height;
    final sheetTitle = (sheetRow.title! as Text).style;
    Navigator.of(tester.element(find.byType(AppPickerSheet))).pop();
    await settleLayerApp(tester);

    await app.go(tester, '/tools/dictionary');
    await openSavedWords(tester);
    expect(inScreen(find.byType(SliverStackedRowsCard)), findsOneWidget);
    final tiles = inScreen(find.byType(ListTile));
    expect(tiles, findsNWidgets(3));
    final bar = tester.getRect(inScreen(find.byType(AppBar)));
    final row = tester.widget<ListTile>(tiles.first);
    final first = tester.getRect(tiles.first);
    expect(first.left - bar.left, 16, reason: "the card's 16 px edge");
    expect(bar.right - first.right, 16);
    expect(first.top - bar.bottom, 16, reason: '16 px under the top bar');
    // A word and its grey line start 16 px into the card, the theme's row
    // inset, and the star's target ends 16 px before the card's end: a row
    // with no picture (owner, 2026-12-01, BD-SAVED-ROW-INSET B; the sheets'
    // 8 px stands beside their pictures).
    expect(sheetRow.contentPadding, isNot(row.contentPadding));
    final word = tester.getRect(
      find.descendant(of: tiles.first, matching: find.text('apple')),
    );
    final when = tester.getRect(
      find.descendant(of: tiles.first, matching: find.byType(Text)).at(1),
    );
    final star = tester.getRect(
      find.descendant(of: tiles.first, matching: find.byType(IconButton)),
    );
    expect(word.left - first.left, 16, reason: 'the word 16 px in');
    expect(when.left - first.left, 16, reason: 'its grey line too');
    expect(first.right - star.right, 16, reason: "the star's target");
    expect((row.title! as Text).style, sheetTitle);
    expect(
      (row.subtitle! as Text).style?.fontSize,
      Theme.of(tester.element(tiles.first)).textTheme.bodySmall?.fontSize,
    );
    expect(first.height, sheetHeight, reason: 'the sheets\' row height');
    // A full-width divider between the rows, none around them.
    final dividers = inScreen(find.byType(Divider));
    expect(dividers, findsNWidgets(2));
    expect(tester.getRect(dividers.first).width, first.width);
    expect(tester.getRect(dividers.first).top, first.bottom);
    await app.dispose(tester);
  });

  for (final cards in [false, true]) {
    testWidgets('${cards ? 'card' : 'list'} view: Search beside the view '
        'switch shows the field, focused, 8 px under the bar and 16 over the '
        'first; Escape or Search again hides it and lists every word', (
      tester,
    ) async {
      final app = await open(tester, cards: cards);
      await app.go(tester, '/tools/dictionary');
      await openSavedWords(tester);
      final l10n = l10nOf(tester);
      final toggle = inScreen(find.byType(HistorySearchToggle));
      final field = inScreen(find.byType(HistorySearchField));
      // In the top bar's cluster, before the view switch.
      final cluster = find.descendant(
        of: inScreen(find.byType(AppBar)),
        matching: find.byType(TopBarCluster),
      );
      expect(find.descendant(of: cluster, matching: toggle), findsOneWidget);
      final switchView = findTooltip(
        cards ? l10n.dictionaryListView : l10n.dictionaryCardView,
      );
      expect(
        tester.getCenter(toggle).dx,
        lessThan(tester.getCenter(switchView.first).dx),
      );
      expect(field, findsNothing, reason: 'hidden until Search is pressed');

      await tester.tap(toggle);
      await settleLayerApp(tester);
      expect(field, findsOneWidget);
      final text = find.descendant(of: field, matching: find.byType(TextField));
      expect(tester.widget<TextField>(text).autofocus, isTrue);
      final bar = tester.getRect(inScreen(find.byType(AppBar)));
      final box = tester.getRect(
        find.descendant(of: field, matching: find.byType(InputDecorator)),
      );
      expect(box.top - bar.bottom, 8);
      expect(box.height, SearchBox.height);
      final first = cards
          ? tester.getRect(byTypeName('_WordCard').first)
          : tester.getRect(inScreen(find.byType(ListTile)).first);
      expect(first.top - box.bottom, 16);

      // Search finds; Escape closes it and clears it.
      await tester.enterText(text, 'ston');
      await settleLayerApp(tester);
      if (!cards) {
        expect(inScreen(find.byType(ListTile)), findsOneWidget);
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settleLayerApp(tester);
      expect(field, findsNothing);
      if (!cards) {
        expect(inScreen(find.byType(ListTile)), findsNWidgets(3));
      } else {
        final front = tester.widget(byTypeName('_WordCard').first) as dynamic;
        expect((front.word as SavedWord).word, 'apple');
      }
      // Opened again it starts empty; Search again closes it.
      await tester.tap(toggle);
      await settleLayerApp(tester);
      expect(
        tester
            .widget<TextField>(
              find.descendant(of: field, matching: find.byType(TextField)),
            )
            .controller!
            .text,
        isEmpty,
      );
      await tester.tap(toggle);
      await settleLayerApp(tester);
      expect(field, findsNothing);
      final closed = cards
          ? tester.getRect(byTypeName('_WordCard').first)
          : tester.getRect(inScreen(find.byType(ListTile)).first);
      expect(closed.top - bar.bottom, 16, reason: '16 px under the top bar');
      await app.dispose(tester);
    });
  }
}
