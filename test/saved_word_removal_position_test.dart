import 'dart:convert';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/features/dictionary/saved_word_removals.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

Future<void> waitFor(WidgetTester tester, bool Function() outcome) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!outcome() && DateTime.now().isBefore(deadline)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(outcome(), isTrue);
}

void main() {
  for (final cards in [true, false]) {
    for (final undo in [true, false]) {
      testWidgets(
        'REG135 ${cards ? 'deck' : 'list'} preserves position, undo=$undo',
        (tester) async {
          final db = AppDatabase(NativeDatabase.memory());
          final c = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              appLocalizationsProvider.overrideWithValue(AppLocalizationsEn()),
            ],
          );
          addTearDown(() async {
            c.dispose();
            await db.close();
          });
          await tester.runAsync(() async {
            await c
                .read(settingsRepoProvider)
                .setBool('dictionary.savedWords.cardView', cards);
            for (var i = 0; i < 30; i++) {
              await c
                  .read(savedWordsRepoProvider)
                  .upsert(
                    SavedWord(
                      'word$i',
                      'en2zh',
                      DateTime.fromMillisecondsSinceEpoch(30 - i),
                      enrichment: jsonEncode({'aiMarkdown': 'Definition $i'}),
                    ),
                  );
            }
            c.read(notificationServiceProvider);
            await pumpEventQueue();
          });
          await tester.pumpWidget(
            l10nProviderHost(c, const SavedWordsScreen()),
          );
          await waitFor(
            tester,
            () => find
                .byType(cards ? PageView : CustomScrollView)
                .evaluate()
                .isNotEmpty,
          );
          await tester.pumpAndSettle();
          late ScrollPosition position;
          if (cards) {
            final page = tester.widget<PageView>(find.byType(PageView));
            page.controller!.jumpToPage(2);
            await tester.pumpAndSettle();
            expect(find.text('3 / 30'), findsOneWidget);
          } else {
            position = tester
                .state<ScrollableState>(
                  find
                      .descendant(
                        of: find.byType(CustomScrollView),
                        matching: find.byType(Scrollable),
                      )
                      .first,
                )
                .position;
            position.jumpTo(1000);
            await tester.pump();
          }
          c
              .read(savedWordRemovalsProvider.notifier)
              .remove(cards ? 'word2' : 'word15', 'en2zh');
          final toast = c
              .read(notificationServiceProvider.notifier)
              .pendingToast!;
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          if (cards) {
            expect(find.text('3 / 29'), findsOneWidget);
            final page = tester.widget<PageView>(find.byType(PageView));
            page.controller!.jumpToPage(3);
            await tester.pumpAndSettle();
            expect(find.text('4 / 29'), findsOneWidget);
          } else {
            expect(position.pixels, 1000);
            position.jumpTo(1200);
            await tester.pump();
          }
          if (undo) toast.action!.onPressed();
          toast.complete(
            undo ? ToastDismissReason.action : ToastDismissReason.dismissed,
          );
          await waitFor(
            tester,
            () => c.read(savedWordRemovalsProvider).isEmpty,
          );
          await tester.runAsync(() => pumpEventQueue());
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          if (cards) {
            expect(find.text(undo ? '5 / 30' : '4 / 29'), findsOneWidget);
            expect(find.text('Definition 4'), findsWidgets);
          } else {
            expect(position.pixels, 1200);
          }
        },
      );
    }
  }
}
