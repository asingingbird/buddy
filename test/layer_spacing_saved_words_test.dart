// The layer rule (DESIGN.md §4) on Saved words, in list and card view: drawn
// in the whole app shell with real fonts at 1920×1080, 1280×800 and on a
// 390×844 phone, its gaps measured on the visible boxes: the top bar, the
// search field's outline, and the first word's row or the first card. Search
// opens from the top bar (owner, 2026-12-01); closed, the first word or card
// stands 16 px under the top bar.
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/layer_rule_app.dart';
import 'support/tooltip_finder.dart';

void main() {
  setUpAll(setUpLayerFonts);

  for (final win in layerWindows) {
    group('${win.name}:', () {
      for (final cards in [false, true]) {
        testWidgets('Saved words (${cards ? 'card' : 'list'} view): Search '
            '8 under the bar, the first ${cards ? 'card' : 'word'} 16 under '
            'it, and 16 under the bar while Search is closed, 16 px sides, '
            'newest on top', (tester) async {
          final app = await pumpLayerApp(
            tester,
            win,
            seed: (container) async {
              final repo = container.read(savedWordsRepoProvider);
              final now = DateTime(2026, 11, 24, 10);
              await repo.upsert(SavedWord('apple', 'en2zh', now));
              await repo.upsert(
                SavedWord(
                  'ripple',
                  'en2zh',
                  now.subtract(const Duration(hours: 1)),
                ),
              );
            },
          );
          await app.go(tester, '/tools/dictionary');
          await tester.tap(findTooltip('Saved words').first);
          await settleLayerApp(tester);
          if (cards) {
            await tester.tap(findTooltip('Card view').first);
            await settleLayerApp(tester);
          }
          final screen = find.byType(SavedWordsScreen);
          final bar = rectOf(
            tester,
            find.descendant(of: screen, matching: find.byType(AppBar)),
          );
          // The first card, or the first word's row in the list's card:
          // their outline and highlight start on the page's 16 px edge.
          Rect firstItem() => cards
              ? rectOf(tester, byTypeName('_WordCard'))
              : tester.getRect(
                  find
                      .descendant(of: screen, matching: find.byType(ListTile))
                      .first,
                );
          // Search closed, as Saved words opens (owner, 2026-12-01).
          expect(find.byType(HistorySearchField), findsNothing);
          final closed = firstItem();
          await tester.tap(
            find.descendant(
              of: screen,
              matching: find.byType(HistorySearchToggle),
            ),
          );
          await settleLayerApp(tester);
          final search = rectOf(tester, find.byType(HistorySearchField));
          final first = firstItem();
          expectLayerGaps(
            'Saved words ${cards ? 'cards' : 'list'} '
            '${win.name}',
            {
              'closed bar->first': closed.top - bar.bottom,
              'closed start': closed.left - bar.left,
              'bar->search': search.top - bar.bottom,
              'search->first': first.top - search.bottom,
              'search start': search.left - bar.left,
              'search end': bar.right - search.right,
              'search height': search.height,
              'content start': first.left - bar.left,
            },
            {
              'closed bar->first': 16,
              'closed start': 16,
              'bar->search': 8,
              'search->first': 16,
              'search start': 16,
              'search end': 16,
              // The app's one search box (owner, 2026-12-01).
              'search height': HistorySearchField.minHeight,
              'content start': 16,
            },
          );
          if (!cards) {
            // Newest saved first.
            expect(
              tester.getRect(find.text('apple')).top,
              lessThan(tester.getRect(find.text('ripple')).top),
            );
          } else {
            // Newest saved first: the deck opens on its card (whose word
            // shows once it loads, so the card's own word is read).
            final front =
                tester.widget(byTypeName('_WordCard').first) as dynamic;
            expect((front.word as SavedWord).word, 'apple');
          }
          await app.dispose(tester);
        });
      }
    });

    // A word opened from the list: its card 16 px under the top bar and
    // from the sides and the bottom, as card view draws it (owner,
    // 2026-11-25, TOOLS-48 line 5 A).
    testWidgets('Saved words: a word opened from the list, its card 16 '
        'under the bar, 16 px sides (${win.name})', (tester) async {
      final app = await pumpLayerApp(
        tester,
        win,
        seed: (container) => container
            .read(savedWordsRepoProvider)
            .upsert(SavedWord('apple', 'en2zh', DateTime(2026, 11, 24, 10))),
      );
      await app.go(tester, '/tools/dictionary');
      await tester.tap(findTooltip('Saved words').first);
      await settleLayerApp(tester);
      await tester.tap(find.text('apple'));
      await settleLayerApp(tester);
      final card = byTypeName('_WordCard');
      final page = find.ancestor(of: card, matching: find.byType(Scaffold));
      final bar = rectOf(
        tester,
        find.descendant(of: page.first, matching: find.byType(AppBar)),
      );
      // The page's body: what the safe area leaves.
      final body = rectOf(
        tester,
        find.ancestor(of: card, matching: find.byType(Padding)).first,
      );
      final drawn = rectOf(tester, card);
      expectLayerGaps(
        'Saved words word page ${win.name}',
        {
          'bar->card': drawn.top - bar.bottom,
          'card start': drawn.left - bar.left,
          'card end': bar.right - drawn.right,
          'card bottom': body.bottom - drawn.bottom,
        },
        {'bar->card': 16, 'card start': 16, 'card end': 16, 'card bottom': 16},
      );
      await app.dispose(tester);
    });
  }
}
