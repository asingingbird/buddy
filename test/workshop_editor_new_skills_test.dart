import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/agents/workshop/changes_pane.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

void main() {
  late AppDatabase db;
  late ProviderContainer c;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });
  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
  });

  Future<void> seed({bool deleted = true}) async {
    await c.read(agentRegistryProvider.future);
    await c.read(agentsProvider.future);
    final loader = c.read(agentLoaderProvider);
    final base = await loader.saveAgent(
      const Agent(
        id: 'a',
        name: 'Coach',
        surface: AgentSurface.chat,
        systemPrompt: 'Be helpful.',
      ),
    );
    final proposal = ProposalPart(
      id: 'p',
      summary: 'Rebuild the coach with a research skill.',
      baseSnapshot: AgentSchema.emitAgent(base, includeModel: false),
      document: const {
        'format': AgentSchema.agentFormat,
        'agent': {
          'id': 'a',
          'identity': {'name': 'Coach'},
          'instructions': 'Be helpful.',
          'skills': [
            {
              'new': {
                'name': 'Research',
                'description': 'Check the facts.',
                'instructions': 'Read sources before answering.',
              },
            },
          ],
        },
      },
    );
    final sessions = c.read(sessionRepoProvider);
    await sessions.upsertSession(
      const SessionRow(
        id: 'w',
        title: 'Coach',
        target: '{"type":"agent","id":"a"}',
        kind: SessionKind.workshop,
        createdAt: 1,
        updatedAt: 1,
      ),
    );
    await sessions.insertMessage(
      StoredMessage(
        id: 'reply',
        sessionId: 'w',
        createdAt: 2,
        message: Message(role: Role.assistant, parts: [proposal]),
      ),
    );
    if (deleted) await loader.deleteAgent(base.id);
    await c.read(agentRegistryProvider.notifier).refresh();
  }

  Future<void> openEditor(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(c, const WorkshopScreen(sessionId: 'w')),
    );
    await tester.pumpAndSettle();
    final l10n = AppLocalizations.of(tester.element(find.byType(ChangesPane)));
    await tester.tap(find.text(l10n.workshopOpenInEditor));
    await tester.pumpAndSettle();
    expect(find.byType(AgentEditorScreen), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Research'),
      400,
      scrollable: find
          .descendant(
            of: find.byType(AgentEditorScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    final tile = tester.widget<ListTile>(
      find.ancestor(of: find.text('Research'), matching: find.byType(ListTile)),
    );
    // This is a staged skill, not a token count for a library skill.
    expect((tile.subtitle! as Text).data, 'New skill · created when you save');
    expect(await c.read(agentRepoProvider).allSkills(), isEmpty);
  }

  Future<void> save(WidgetTester tester) async {
    final l10n = AppLocalizations.of(
      tester.element(find.byType(AgentEditorScreen)),
    );
    await tester.tap(find.text(l10n.actionSave).first);
    await tester.pumpAndSettle();
  }

  testWidgets('AGT-33.4 deleted target opens with a new skill and Save creates '
      'both together', (tester) async {
    await seed();
    await openEditor(tester);
    expect(await c.read(agentRepoProvider).all(), isEmpty);
    await save(tester);
    final agents = await c.read(agentRepoProvider).all();
    final skills = await c.read(agentRepoProvider).allSkills();
    expect(agents.single.name, 'Coach');
    expect(agents.single.systemPrompt, 'Be helpful.');
    expect(skills.single.instructions, 'Read sources before answering.');
    expect(agents.single.skillIds, [skills.single.id]);
    expect(find.byType(AgentEditorScreen), findsNothing);
    // Once saved, the normal library skill editor is available.
    await tester.pumpWidget(
      l10nProviderHost(c, AgentEditorScreen(agent: agents.single)),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Research'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(findTooltip('Edit skill'));
    await tester.pumpAndSettle();
    expect(find.byType(SkillEditorScreen), findsOneWidget);
    final instructions = find.byWidgetPredicate(
      (w) =>
          w is TextField &&
          w.controller?.text == 'Read sources before answering.',
    );
    await tester.enterText(instructions, 'Read two sources before answering.');
    await tester.tap(find.text('Save').first);
    await tester.pumpAndSettle();
    expect(
      (await c.read(agentRepoProvider).allSkills()).single.instructions,
      'Read two sources before answering.',
    );
  });

  testWidgets('AGT-33.4 cancelling the new agent draft creates nothing', (
    tester,
  ) async {
    await seed();
    await openEditor(tester);
    final l10n = AppLocalizations.of(
      tester.element(find.byType(AgentEditorScreen)),
    );
    await tester.tap(findTooltip(l10n.actionBack));
    await tester.pumpAndSettle();
    expect(find.byType(AgentEditorScreen), findsNothing);
    expect(await c.read(agentRepoProvider).all(), isEmpty);
    expect(await c.read(agentRepoProvider).allSkills(), isEmpty);
  });

  testWidgets('AGT-33.4 removing the staged skill leaves it out of Save', (
    tester,
  ) async {
    await seed();
    await openEditor(tester);
    final l10n = AppLocalizations.of(
      tester.element(find.byType(AgentEditorScreen)),
    );
    await tester.tap(findTooltip(l10n.agentRemoveSkill));
    await tester.pumpAndSettle();
    await save(tester);
    expect((await c.read(agentRepoProvider).all()).single.skillIds, isEmpty);
    expect(await c.read(agentRepoProvider).allSkills(), isEmpty);
  });

  testWidgets('AGT-33.4 a failed Save creates neither agent nor new skill', (
    tester,
  ) async {
    await seed();
    await openEditor(tester);
    // A late library collision is rechecked at Save, not at opening.
    await c
        .read(agentLoaderProvider)
        .saveSkill(
          const Skill(
            id: 'conflict',
            name: 'Research',
            instructions: 'Different',
          ),
        );
    await save(tester);
    expect(find.byType(AgentEditorScreen), findsOneWidget);
    expect(await c.read(agentRepoProvider).all(), isEmpty);
    expect((await c.read(agentRepoProvider).allSkills()).single.id, 'conflict');
  });

  testWidgets(
    'AGT-33.4 a live target proposal retains its new skill in editor',
    (tester) async {
      await seed(deleted: false);
      await openEditor(tester);
      await save(tester);
      final agent = (await c.read(agentRepoProvider).all()).single;
      final skill = (await c.read(agentRepoProvider).allSkills()).single;
      expect(agent.id, 'a');
      expect(agent.skillIds, [skill.id]);
    },
  );
}
