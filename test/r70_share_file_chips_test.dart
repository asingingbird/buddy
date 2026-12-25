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

// CHAT-37.2 A (owner, 2026-11-15): the share list shows a prompt's files as
// Chat's file chips at the top of its bubble, and a prompt of files only gets
// a bubble with just the chips.
void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> pump(WidgetTester tester, List<ShareTurn> turns) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          htmlPdfProvider.overrideWithValue(null),
        ],
        child: l10nHost(SharePage(turns: turns, initial: turns.length - 1)),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder inBubble(Finder f) =>
      find.ancestor(of: f, matching: find.byType(MessageBubble));

  testWidgets('a files-only prompt gets a bubble with just its chips', (
    tester,
  ) async {
    await pump(tester, const [
      ShareTurn(
        messageIds: {'u1', 'a1'},
        promptFiles: ['report.pdf'],
        reply: 'A summary.',
      ),
    ]);
    expect(find.text('report.pdf'), findsOneWidget);
    expect(inBubble(find.text('report.pdf')), findsOneWidget);
    final chip = find.ancestor(
      of: find.text('report.pdf'),
      matching: find.byType(Chip),
    );
    expect(chip, findsOneWidget);
    expect(
      find.descendant(of: chip, matching: find.byIcon(AppIcons.attachFile)),
      findsOneWidget,
    );
    expect(
      tester.widget<Text>(find.text('report.pdf')).overflow,
      TextOverflow.ellipsis,
    );
  });

  testWidgets('the chips sit above the prompt in the same bubble', (
    tester,
  ) async {
    await pump(tester, const [
      ShareTurn(
        messageIds: {'u1', 'a1'},
        prompt: 'Summarize this report',
        promptFiles: ['Q3 report.pdf'],
        reply: 'A summary.',
      ),
    ]);
    final bubble = inBubble(find.text('Summarize this report'));
    expect(bubble, findsOneWidget);
    expect(
      inBubble(find.text('Q3 report.pdf')).evaluate().single,
      bubble.evaluate().single,
    );
    final chipBottom = tester
        .getBottomLeft(
          find.ancestor(
            of: find.text('Q3 report.pdf'),
            matching: find.byType(Chip),
          ),
        )
        .dy;
    expect(
      tester.getTopLeft(find.text('Summarize this report')).dy - chipBottom,
      greaterThanOrEqualTo(4),
    );
  });
}
