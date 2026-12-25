import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/share/html_pdf.dart';
import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_page.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/message_bubble.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

// CHAT-37.2 follow-up (owner, 2026-11-15, "Show the first 8, then '+N
// more', as pictures stop at 8"): the share list's prompt shows its first 8
// file chips, then a "+N more" chip; Chat's own bubble shows them all.
void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> pump(
    WidgetTester tester,
    int files, {
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final turns = [
      ShareTurn(
        messageIds: const {'u1', 'a1'},
        prompt: 'Compare these',
        promptFiles: [for (var i = 1; i <= files; i++) 'file$i.pdf'],
        reply: 'A summary.',
      ),
    ];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          htmlPdfProvider.overrideWithValue(null),
        ],
        child: l10nHost(SharePage(turns: turns, initial: 0), locale: locale),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder chipWith(String text) =>
      find.ancestor(of: find.text(text), matching: find.byType(Chip));

  for (final (files, more) in [(9, 1), (20, 12)]) {
    testWidgets('$files files: the first 8, then "+$more more"', (
      tester,
    ) async {
      await pump(tester, files);
      for (var i = 1; i <= 8; i++) {
        expect(find.text('file$i.pdf'), findsOneWidget, reason: 'file$i');
      }
      for (var i = 9; i <= files; i++) {
        expect(find.text('file$i.pdf'), findsNothing, reason: 'file$i');
      }
      final moreChip = chipWith('+$more more');
      expect(moreChip, findsOneWidget);
      // A chip as the files' are, without their paper clip, last, in the
      // prompt's bubble.
      expect(
        find.descendant(
          of: moreChip,
          matching: find.byIcon(AppIcons.attachFile),
        ),
        findsNothing,
      );
      expect(
        find.ancestor(of: moreChip, matching: find.byType(MessageBubble)),
        findsOneWidget,
      );
      final last = tester.getRect(chipWith('file8.pdf'));
      final rect = tester.getRect(moreChip);
      expect(
        rect.top > last.top || (rect.top == last.top && rect.left > last.left),
        isTrue,
      );
    });
  }

  testWidgets('8 files: all of them, no "+N more"', (tester) async {
    await pump(tester, 8);
    for (var i = 1; i <= 8; i++) {
      expect(find.text('file$i.pdf'), findsOneWidget);
    }
    expect(find.textContaining('more'), findsNothing);
  });

  testWidgets('in Chinese', (tester) async {
    await pump(tester, 20, locale: const Locale('zh'));
    expect(chipWith('还有 12 个'), findsOneWidget);
  });
}
