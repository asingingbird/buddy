import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/features/agents/workshop/mcp_proposal_card.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';

/// Round 83, the owner's answers of 2026-11-18 on the Workshop's MCP server
/// card:
///
/// * IMP-28 A: a confirmed official server reads "Official · run by
///   {domain}", the domain Buddy checked, never the publisher the helper
///   wrote; when it says Official is unchanged.
/// * REG-276.25 A: one the helper calls official that Buddy can't confirm
///   reads "Said to be official · not confirmed", and its warning starts
///   "Buddy hasn't reviewed this server and couldn't confirm that
///   {publisher} runs it."; one not called official keeps "Third-party
///   server" and today's warning.
/// * REG-272.psl A, in the card: its verdict waits for the Public Suffix
///   List, so a server on a platform only the list names isn't shown as
///   Official first; the Workshop reads the list as it opens, so its cards
///   draw on their first frame.
///
/// The words are the owner's, written out, so the file runs on the code
/// before this round too.
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  late AppDatabase db;
  late ProviderContainer c;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });
  tearDown(() async {
    c.dispose();
    await db.close();
  });

  final theme = AppTheme.light(font: const AppFont(family: 'Roboto'));

  /// [p]'s card in a 390×844 window; [settle] false stops after one frame.
  Future<void> card(
    WidgetTester tester,
    McpServerProposal p,
    Locale locale, {
    bool settle = true,
  }) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: McpProposalCard(proposal: p, fontSize: 16),
        ),
        locale: locale,
        theme: theme,
        scaffold: true,
      ),
    );
    if (settle) await tester.pumpAndSettle();
  }

  /// Every text the card shows.
  List<String> texts(WidgetTester tester) => [
    for (final t in tester.widgetList<Text>(find.byType(Text)))
      t.data ?? t.textSpan?.toPlainText() ?? '',
  ];

  Color? colorOf(WidgetTester tester, String text) =>
      tester.widget<Text>(find.text(text)).style?.color;

  const notion = McpServerProposal(
    id: 'n',
    title: 'Notion',
    url: 'https://mcp.notion.com/mcp',
    authKind: 'bearer',
    publisher: 'Notion Labs',
    official: true,
    publisherDomain: 'notion.com',
    sourceUrl: 'https://developers.notion.com/docs/mcp',
    summary: 'Your notes.',
  );
  // IMP-28's card: a look-alike domain someone owns.
  const lookAlike = McpServerProposal(
    id: 'l',
    title: 'Notion',
    url: 'https://mcp.notion-mcp.com/mcp',
    publisher: 'Notion',
    official: true,
    publisherDomain: 'notion-mcp.com',
    sourceUrl: 'https://notion-mcp.com/docs',
    summary: 'Read and update your Notion pages.',
  );
  // REG-276.25's card: a vendor's server on its second domain.
  const sentry = McpServerProposal(
    id: 's',
    title: 'Sentry',
    url: 'https://mcp.sentry.dev/mcp',
    authKind: 'bearer',
    publisher: 'Sentry',
    official: true,
    publisherDomain: 'sentry.io',
    sourceUrl: 'https://docs.sentry.io/product/sentry-mcp/',
    summary: 'Your Sentry issues and errors.',
  );
  const community = McpServerProposal(
    id: 'c',
    title: 'Linear tracker',
    url: 'https://linear-mcp.example.dev/mcp',
    authKind: 'bearer',
    publisher: 'someone',
    sourceUrl: 'https://github.com/someone/linear-mcp',
    summary: 'Your issues.',
  );

  group('IMP-28 A: Official names the domain Buddy checked', () {
    for (final (locale, line, other) in [
      (
        const Locale('en'),
        'mcp.notion.com · Official · run by notion.com',
        'mcp.notion-mcp.com · Official · run by notion-mcp.com',
      ),
      (
        const Locale('zh'),
        'mcp.notion.com · 官方 · 由 notion.com 运营',
        'mcp.notion-mcp.com · 官方 · 由 notion-mcp.com 运营',
      ),
    ]) {
      testWidgets('$locale', (tester) async {
        await card(tester, notion, locale);
        expect(find.text(line), findsOneWidget);
        // The helper's publisher is never repeated.
        expect(texts(tester).where((t) => t.contains('Notion Labs')), isEmpty);
        expect(texts(tester).where((t) => t.contains('Buddy')), isEmpty);
        // When it says Official is unchanged: a domain someone owns.
        await card(tester, lookAlike, locale);
        expect(find.text(other), findsOneWidget);
      });
    }
  });

  group('REG-276.25 A: said to be official, not confirmed', () {
    for (final (locale, line, warning) in [
      (
        const Locale('en'),
        'mcp.sentry.dev · Said to be official · not confirmed',
        "Buddy hasn't reviewed this server and couldn't confirm that Sentry "
            'runs it. What the AI sends it, which can include parts of your '
            'chat, goes to mcp.sentry.dev and whoever runs it, and its tools '
            'could try to steer the AI. Add it only if you trust them, give '
            'it a key with as little access as possible, and keep its tools '
            'on Always ask.',
      ),
      (
        const Locale('zh'),
        'mcp.sentry.dev · 据称是官方的 · 未确认',
        'Buddy 未审核此服务器，也无法确认它由 Sentry 运营。AI 发给它的内容（可能'
            '包括部分对话内容）会发送到 mcp.sentry.dev 及其运营者，它的工具也可能'
            '试图操纵 AI。请仅在信任其运营者时添加，只给它权限尽量小的密钥，并让'
            '它的工具保持“始终询问”。',
      ),
    ]) {
      testWidgets('a vendor on its second domain, $locale', (tester) async {
        await card(tester, sentry, locale);
        expect(find.text(line), findsOneWidget);
        expect(colorOf(tester, line), theme.colorScheme.error);
        expect(find.text(warning), findsOneWidget);
      });
    }

    testWidgets('a server on a platform only the list names', (tester) async {
      const webflow = McpServerProposal(
        id: 'w',
        title: 'Acme',
        url: 'https://acme.webflow.io/mcp',
        publisher: 'Acme',
        official: true,
        publisherDomain: 'acme.webflow.io',
        sourceUrl: 'https://acme.webflow.io/docs',
        summary: 'Notes.',
      );
      await card(tester, webflow, const Locale('en'));
      expect(
        find.text('acme.webflow.io · Said to be official · not confirmed'),
        findsOneWidget,
      );
      expect(
        find.textContaining("couldn't confirm that Acme runs it."),
        findsOneWidget,
      );
    });

    for (final (locale, line, warning) in [
      (
        const Locale('en'),
        'linear-mcp.example.dev · Third-party server',
        "Buddy hasn't reviewed this server, and it isn't run by the service "
            'it connects to. What the AI sends it, which can include parts of '
            'your chat, goes to linear-mcp.example.dev and whoever runs it, '
            'and its tools could try to steer the AI. Add it only if you trust '
            'them, give it a key with as little access as possible, and keep '
            'its tools on Always ask.',
      ),
      (
        const Locale('zh'),
        'linear-mcp.example.dev · 第三方服务器',
        'Buddy 未审核此服务器，它也不是由所连接的服务官方运营。AI 发给它的内容'
            '（可能包括部分对话内容）会发送到 linear-mcp.example.dev 及其运营者，'
            '它的工具也可能试图操纵 AI。请仅在信任其运营者时添加，只给它权限尽量'
            '小的密钥，并让它的工具保持“始终询问”。',
      ),
    ]) {
      testWidgets('one not called official is as before, $locale', (
        tester,
      ) async {
        await card(tester, community, locale);
        expect(find.text(line), findsOneWidget);
        expect(colorOf(tester, line), theme.colorScheme.error);
        expect(find.text(warning), findsOneWidget);
      });
    }
  });

  testWidgets('REG-272.psl A: the card waits for the list, then decides', (
    tester,
  ) async {
    await card(tester, notion, const Locale('en'), settle: false);
    expect(find.text('Notion'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('Notion'), findsOneWidget);
    expect(
      find.text('mcp.notion.com · Official · run by notion.com'),
      findsOneWidget,
    );
  });

  testWidgets('REG-272.psl A: once the Workshop has opened, a card draws on '
      'its first frame', (tester) async {
    await tester.runAsync(() => markWorkshopIntroSeen(db));
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(c, const WorkshopScreen(), theme: theme),
    );
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(pumpEventQueue);
      await tester.pump();
    }
    // A reply then brings a card: its first frame has the verdict.
    await card(tester, notion, const Locale('en'), settle: false);
    expect(find.text('Notion'), findsOneWidget);
    expect(
      find.text('mcp.notion.com · Official · run by notion.com'),
      findsOneWidget,
    );
  });
}
