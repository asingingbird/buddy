import 'dart:convert';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/agents/agent_history_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// XC-73.12 A (owner, 2026-11-30): a History version's title says what
/// happened to it, never what a tap would do. Chinese titled an import 导入
/// and a restore 恢复, verbs that read as commands, so an opened restored
/// version showed 恢复 above its own 恢复 (Restore) button; they read
/// 已导入 and 已恢复, as 已应用 and 已放弃 do. English is unchanged.
void main() {
  const want = {
    'zh': {'manual': '手动编辑', 'ai': '在工坊中修改', 'import': '已导入', 'restore': '已恢复'},
    'en': {
      'manual': 'Edited by you',
      'ai': 'Changed in the Workshop',
      'import': 'Imported',
      'restore': 'Restored',
    },
  };

  for (final lang in want.keys) {
    testWidgets('a skill History titles each version by what made it '
        '($lang)', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      const skill = Skill(
        id: 'cite',
        name: 'Cite sources',
        description: 'Adds sources.',
        instructions: 'Cite every fact, and list the links.',
      );
      await tester.runAsync(() async {
        final repo = c.read(agentRepoProvider);
        await repo.upsertSkill(skill);
        final base = DateTime.utc(2026, 11, 28, 9);
        // Oldest first, so the restore, the newest, is listed first.
        for (final (i, source) in const [
          (0, 'manual'),
          (1, 'ai'),
          (2, 'import'),
          (3, 'restore'),
        ]) {
          await repo.addRevision(
            AgentRevision(
              id: 'rv$i',
              targetType: 'skill',
              targetId: 'cite',
              snapshot: jsonEncode(
                AgentSchema.emitSkill(
                  skill.copyWith(instructions: 'Version $i.'),
                ),
              ),
              source: source,
              createdAt: base.add(Duration(hours: i)),
            ),
          );
        }
      });
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const AgentHistoryScreen.skill(skill: skill),
          locale: Locale(lang),
          theme: AppTheme.light(),
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(pumpEventQueue);
        await tester.pump(const Duration(milliseconds: 50));
      }

      final titles = want[lang]!;
      String titleOf(ExpansionTile tile) => (tile.title as Text).data!;
      expect(
        tester
            .widgetList<ExpansionTile>(find.byType(ExpansionTile))
            .map(titleOf)
            .toList(),
        [titles['restore'], titles['import'], titles['ai'], titles['manual']],
      );

      // Opened, the restored version's title is not its button's word.
      final l10n = lookupAppLocalizations(Locale(lang));
      await tester.tap(find.text(titles['restore']!));
      await tester.pumpAndSettle();
      final button = find.widgetWithText(FilledButton, l10n.historyRestore);
      expect(button, findsOneWidget);
      expect(find.text(titles['restore']!), findsOneWidget);
      expect(titles['restore'], isNot(l10n.historyRestore));
      if (lang == 'zh') {
        expect(l10n.historyRestore, '恢复');
        for (final title in titles.values) {
          expect(title, isNot(l10n.historyRestore));
        }
      }

      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await pumpEventQueue();
        c.dispose();
        await db.close();
      });
    });
  }
}
