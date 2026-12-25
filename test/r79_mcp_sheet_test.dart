import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/features/settings/mcp/mcp_tool_details.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('SET-42 allowed values use Chinese list separator', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: McpToolInputRow(
            input: McpToolInput.of('order', {
              'type': 'string',
              'enum': ['asc', 'desc'],
            }),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('可选值：asc、desc'), findsOneWidget);
  });
  testWidgets('XC-61.5 sheet keeps gallery icons and custom server icon', (
    tester,
  ) async {
    final configs = [
      McpServerConfig(
        id: 'docs',
        title: 'Context7',
        url: 'https://mcp.context7.com/mcp',
        galleryId: 'context7',
        createdAt: DateTime(2026),
      ),
      McpServerConfig(
        id: 'custom',
        title: 'Home notes',
        url: 'https://notes.example.org/mcp',
        createdAt: DateTime(2026),
      ),
    ];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mcpChatServersProvider.overrideWith((ref) async => configs),
        ],
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: McpToolsSheet(
              selected: const {},
              incognito: false,
              onChanged: (_, _) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    IconData iconOf(String title) => tester
        .widget<Icon>(
          find
              .descendant(
                of: find
                    .ancestor(
                      of: find.text(title),
                      matching: find.byType(ListTile),
                    )
                    .first,
                matching: find.byType(Icon),
              )
              .first,
        )
        .icon!;
    expect(iconOf('Context7'), AppIcons.mcpDocs);
    expect(iconOf('Home notes'), AppIcons.mcpServers);
  });

  testWidgets(
    'XC-60 pending server disappears from saved and chat lists without deleting storage',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = McpServerRepo(db);
      await tester.runAsync(
        () => repo.upsert(
          McpServerConfig(
            id: 'a',
            title: 'Notes',
            url: 'https://notes.example.org',
            createdAt: DateTime(2026),
          ),
        ),
      );
      final container = ProviderContainer(
        overrides: [mcpServerRepoProvider.overrideWithValue(repo)],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      final subscription = container.listen(mcpServersProvider, (_, _) {});
      addTearDown(subscription.close);
      List<McpServerConfig>? chatRows;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: Consumer(
            builder: (context, ref, _) {
              ref.watch(mcpServersProvider);
              chatRows = watchMcpServers(ref);
              return const SizedBox();
            },
          ),
        ),
      );
      await tester.pump();
      // The built-in servers, then Notes.
      List<String> ids(List<McpServerConfig>? servers) => [
        for (final s in servers!) s.id,
      ];
      expect(
        ids(
          await tester.runAsync(
            () => container.read(mcpServersProvider.future),
          ),
        ),
        ['context7', 'github', 'a'],
      );
      await tester.runAsync(
        () => container.read(mcpChatServersProvider.future),
      );
      await tester.pumpAndSettle();
      expect(ids(chatRows), ['context7', 'github', 'a']);
      container.read(pendingMcpRemovalsProvider.notifier).add('a');
      await tester.pumpAndSettle();
      expect(ids(await container.read(mcpServersProvider.future)), [
        'context7',
        'github',
      ]);
      expect(ids(chatRows), ['context7', 'github']);
      expect(await tester.runAsync(repo.all), hasLength(1));
      container.read(pendingMcpRemovalsProvider.notifier).remove('a');
      await tester.pumpAndSettle();
      expect(ids(await container.read(mcpServersProvider.future)), [
        'context7',
        'github',
        'a',
      ]);
      expect(ids(chatRows), ['context7', 'github', 'a']);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
