import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/agents/check_issue_text.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// The twenty-second review's Chinese wording lines the owner answered on
/// 2026-11-27: XC-71 line 9 (no 、 between quoted items) and line 10 (an
/// agent's or skill's description is 描述).
void main() {
  Map<String, String> zhCatalog() {
    final raw =
        jsonDecode(File('lib/l10n/app_zh.arb').readAsStringSync())
            as Map<String, dynamic>;
    return {
      for (final e in raw.entries)
        if (!e.key.startsWith('@') && e.value is String)
          e.key: e.value as String,
    };
  }

  group('XC-71.9 A: quoted items side by side take no 、', () {
    test('no zh message puts 、 between two quotes', () {
      final offenders = [
        for (final e in zhCatalog().entries)
          if (e.value.contains('”、“')) e.key,
      ];
      expect(offenders, isEmpty);
    });

    test('no zh guide puts 、 between two quotes', () {
      final offenders = [
        for (final f in Directory(
          'website/content/zh',
        ).listSync(recursive: true))
          if (f is File &&
              f.path.endsWith('.md') &&
              f.readAsStringSync().contains('”、“'))
            f.path,
      ];
      expect(offenders, isEmpty);
    });

    test('the MCP server page and the troubleshooting heading read as the '
        'owner chose', () {
      expect(
        lookupAppLocalizations(const Locale('zh')).mcpSettingsContactNote,
        '打开此页面不会联系服务器。需要它的工具的对话，以及“刷新工具”“审核”和更换密钥，'
        '才会联系它。',
      );
      expect(
        File('website/content/zh/troubleshooting.md').readAsStringSync(),
        contains('提示“尚未安装语音输入模型”“朗读需要一个语音模型”或“朗读需要语音模型”。'),
      );
    });
  });

  group('XC-71.10 A: a description is 描述 in Chinese', () {
    test('the catalog names it 描述 and never 简介', () {
      final zh = lookupAppLocalizations(const Locale('zh'));
      expect(zh.agentDescription, '描述');
      expect(zh.skillReplaceDescription, contains('描述'));
      expect(
        checkIssueText(
          zh,
          const CheckIssue('description', 'At most 160 characters.'),
        ),
        '描述：最多 160 个字符。',
      );
      expect([
        for (final e in zhCatalog().entries)
          if (e.value.contains('简介')) e.key,
      ], isEmpty);
      // English is unchanged.
      expect(
        lookupAppLocalizations(const Locale('en')).agentDescription,
        'Description',
      );
    });

    testWidgets('the skill editor labels its field 描述', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      await tester.runAsync(() => container.read(agentRegistryProvider.future));
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const SkillEditorScreen(),
          locale: const Locale('zh'),
        ),
      );
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(find.byType(TextField).at(1));
      expect(field.decoration?.labelText, '描述');
      expect(find.textContaining('简介'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      await tester.runAsync(db.close);
    });
  });
}
