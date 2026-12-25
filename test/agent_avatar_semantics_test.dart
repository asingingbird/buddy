import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/features/agents/agent_avatar.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/agents/skills_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:drift/native.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// AGT-39 line 2: an Agents or Skills row reads its name first, not the
/// avatar's letter or emoji drawn beside it ("Agent 1, Any model", not "A,
/// Agent 1, Any model"): the avatar is decorative where the name is beside
/// it. The editors' Avatar button, which has no name beside it in its own
/// label, still reads the chosen emoji.
void main() {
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

  /// The label a screen reader reads for the row showing [name]: that of
  /// the nearest node with one, at or above the name's text.
  String rowLabel(WidgetTester tester, String name) {
    SemanticsNode? node = tester.getSemantics(find.text(name).first);
    while (node != null && node.getSemanticsData().label.isEmpty) {
      node = node.parent;
    }
    return node?.getSemanticsData().label ?? '';
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('AGT-39.2 Agents and Skills rows read the name first, not '
        'the avatar (${locale.languageCode})', (tester) async {
      final semantics = tester.ensureSemantics();
      tester.view.physicalSize = const Size(411, 914);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        final loader = c.read(agentLoaderProvider);
        await loader.saveAgent(
          const Agent(id: 'a1', name: 'Agent 1', surface: AgentSurface.chat),
        );
        await loader.saveAgent(
          const Agent(
            id: 'a2',
            name: 'Robo',
            avatar: '🤖',
            surface: AgentSurface.chat,
          ),
        );
        await loader.saveSkill(
          const Skill(id: 's1', name: 'Kind tone', instructions: 'Be kind.'),
        );
        await loader.saveSkill(
          const Skill(
            id: 's2',
            name: 'Owl eyes',
            avatar: '🦉',
            instructions: 'Look closely.',
          ),
        );
        await c.read(agentRegistryProvider.notifier).refresh();
        await c.read(providersControllerProvider.future);
      });
      await tester.pumpWidget(
        l10nProviderHost(c, const AgentsScreen(), locale: locale),
      );
      await tester.pumpAndSettle();

      for (final name in const ['Agent 1', 'Robo']) {
        final label = rowLabel(tester, name);
        expect(label, startsWith(name), reason: label);
        expect(label, isNot(contains('🤖')));
      }

      // Settings › Skills, a page of its own (owner, 2026-11-14).
      await tester.pumpWidget(
        l10nProviderHost(c, const SkillsScreen(), locale: locale),
      );
      await tester.pumpAndSettle();
      for (final name in const ['Kind tone', 'Owl eyes']) {
        final label = rowLabel(tester, name);
        expect(label, startsWith(name), reason: label);
        expect(label, isNot(contains('🦉')));
      }
      semantics.dispose();
    });
  }

  testWidgets('AGT-39.2 the editors\' Avatar button still reads its emoji', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final l10n = lookupAppLocalizations(const Locale('en'));
    tester.view.physicalSize = const Size(411, 914);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() => c.read(providersControllerProvider.future));

    /// The Avatar button's label and tooltip, as a screen reader reads them.
    String avatarButton() {
      final data = tester
          .getSemantics(find.byType(AgentAvatar).first)
          .getSemanticsData();
      expect(data.tooltip, l10n.agentAvatar);
      return data.label;
    }

    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const AgentEditorScreen(
          agent: Agent(
            id: 'a2',
            name: 'Robo',
            avatar: '🤖',
            surface: AgentSurface.chat,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(avatarButton(), contains('🤖'));

    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const SkillEditorScreen(
          skill: Skill(
            id: 's2',
            name: 'Owl eyes',
            avatar: '🦉',
            instructions: 'Look closely.',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(avatarButton(), contains('🦉'));
    semantics.dispose();
  });
}
