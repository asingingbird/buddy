import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/skills_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/speed_dial.dart';
import 'support/tooltip_finder.dart';

/// The owner's answer of 2026-11-20 ("both yes"): Import on Settings ›
/// Agents, Skills and MCP servers has no ellipsis, as the skill editor's
/// Import does; in the round New button since the owner's 2026-11-21
/// request, where its tooltip reads "Import from file" | "从文件导入"
/// since the owner asked for short, plain tooltips (2026-11-22; "from file",
/// not "from a file", 2026-11-24). The words are written out, so a test
/// can't pass through the keys.
void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  test('the words', () {
    expect(
      lookupAppLocalizations(const Locale('en')).agentImport,
      'Import from file',
    );
    expect(lookupAppLocalizations(const Locale('zh')).agentImport, '从文件导入');
  });

  for (final (lang, name) in [('en', 'Import from file'), ('zh', '从文件导入')]) {
    for (final (page, screen, newLabel) in [
      ('Agents', const AgentsScreen() as Widget, 'agent'),
      ('Skills', const SkillsScreen(), 'skill'),
    ]) {
      testWidgets("$lang: $page's New button names it $name", (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nProviderHost(c, screen, locale: Locale(lang)),
        );
        for (var i = 0; i < 6; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        final l10n = lookupAppLocalizations(Locale(lang));
        await openNewButton(
          tester,
          newLabel == 'agent' ? l10n.agentNew : l10n.skillNew,
        );
        expect(findTooltip(name), findsOneWidget);
        expect(findTooltip('$name…'), findsNothing);
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() async {
          await pumpEventQueue();
          c.dispose();
          await db.close();
        });
      });
    }
  }
}
