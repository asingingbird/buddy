import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// REG-263 line 35: a reply's tool-call row is one button a screen reader
/// says as its label and status, joined as the app's language joins a spoken
/// list: "Context7 · 查询文档，完成" in Chinese, with the full-width comma of
/// the catalog's other spoken lists (navLabelWithAlerts), "…, Done" in
/// English. Before (`74d87b71`) both were joined with ", " in code.
void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  late AppDatabase db;
  late ProviderContainer c;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });
  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
  });

  for (final (locale, ok, declined) in const [
    (Locale('en'), 'Context7 · 查询文档, Done', 'Context7 · 查询文档, Declined'),
    (Locale('zh'), 'Context7 · 查询文档，完成', 'Context7 · 查询文档，已拒绝'),
  ]) {
    testWidgets('REG-263.35: a tool-call row is spoken as its label and '
        'status in ${locale.languageCode}', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const Scaffold(
            body: McpToolStepsBlock(
              fontSize: 14,
              replyFontSize: 16,
              initiallyExpanded: true,
              steps: [
                ToolStep(
                  serverId: 'c7',
                  server: 'Context7',
                  tool: '查询文档',
                  ok: true,
                ),
                ToolStep(
                  serverId: 'c7',
                  server: 'Context7',
                  tool: '查询文档',
                  ok: false,
                  declined: true,
                ),
              ],
            ),
          ),
          locale: locale,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel(ok), findsOneWidget);
      expect(find.bySemanticsLabel(declined), findsOneWidget);
      semantics.dispose();
    });
  }
}
