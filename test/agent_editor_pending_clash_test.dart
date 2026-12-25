import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/workshop/changes_pane.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// AGT-33 line 6: a pending new skill (AGT-33.4) can be removed before
/// Save but not renamed, so a late name clash names the remedies that work.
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

  /// A deleted target's proposal with the new skill Research.
  Future<void> seed() async {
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
    await loader.deleteAgent(base.id);
    await c.read(agentRegistryProvider.notifier).refresh();
  }

  Finder editorScrollable() => find
      .descendant(
        of: find.byType(AgentEditorScreen),
        matching: find.byType(Scrollable),
      )
      .first;

  Future<AppLocalizations> openEditor(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(c, const WorkshopScreen(sessionId: 'w'), locale: locale),
    );
    await tester.pumpAndSettle();
    final l10n = AppLocalizations.of(tester.element(find.byType(ChangesPane)));
    await tester.tap(find.text(l10n.workshopOpenInEditor));
    await tester.pumpAndSettle();
    expect(find.byType(AgentEditorScreen), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text(l10n.agentAddFromLibrary).first,
      400,
      scrollable: editorScrollable(),
    );
    await tester.pumpAndSettle();
    return l10n;
  }

  /// A library skill named like the pending one, saved after the editor
  /// opened (the editor's own Add from library → New skill does the same).
  Future<void> saveLibraryResearch() async {
    await c
        .read(agentLoaderProvider)
        .saveSkill(
          const Skill(id: 'lib', name: 'Research', instructions: 'Different'),
        );
    await c.read(agentRegistryProvider.notifier).refresh();
  }

  Future<void> addLibraryResearch(
    WidgetTester tester,
    AppLocalizations l10n,
  ) async {
    await tester.tap(find.text(l10n.agentAddFromLibrary).first);
    await tester.pumpAndSettle();
    // The picker's row is drawn over the editor's pending "Research".
    await tester.tap(find.text('Research').last);
    await tester.pumpAndSettle();
  }

  Future<void> save(WidgetTester tester, AppLocalizations l10n) async {
    await tester.tap(find.text(l10n.actionSave).first);
    await tester.pumpAndSettle();
  }

  Future<void> removePending(WidgetTester tester, AppLocalizations l10n) async {
    final pendingRow = find.ancestor(
      of: find.text(l10n.agentNewSkillDraft),
      matching: find.byType(ListTile),
    );
    await tester.tap(
      find.descendant(
        of: pendingRow,
        matching: findTooltip(l10n.agentRemoveSkill),
      ),
    );
    await tester.pumpAndSettle();
  }

  String lastNotice() => c.read(notificationServiceProvider).last.message;

  const libraryOnAgent = {
    'en':
        "Couldn't save: A skill named “Research” is already in your library. "
        'Remove the new skill to use the library one.',
    'zh': '无法保存：你的技能库中已有名为“Research”的技能。移除这个新技能即可使用库中的技能。',
  };
  const libraryOffAgent = {
    'en':
        "Couldn't save: A skill named “Research” is already in your library. "
        'Remove the new skill, then add the library one with Add from library.',
    'zh': '无法保存：你的技能库中已有名为“Research”的技能。移除这个新技能，再用“从技能库添加”加入库中的技能。',
  };

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final lang = locale.languageCode;
    testWidgets('the library skill already on the agent: Save says to remove '
        'the new skill, and doing so saves with the library one ($lang)', (
      tester,
    ) async {
      await seed();
      final l10n = await openEditor(tester, locale: locale);
      await saveLibraryResearch();
      await addLibraryResearch(tester, l10n);
      expect(find.text('Research'), findsNWidgets(2));

      await save(tester, l10n);
      expect(find.byType(AgentEditorScreen), findsOneWidget);
      expect(lastNotice(), libraryOnAgent[lang]);
      expect(await c.read(agentRepoProvider).all(), isEmpty);

      await removePending(tester, l10n);
      await save(tester, l10n);
      expect(find.byType(AgentEditorScreen), findsNothing);
      expect((await c.read(agentRepoProvider).all()).single.skillIds, ['lib']);
      expect((await c.read(agentRepoProvider).allSkills()).single.id, 'lib');
    });

    testWidgets('the library skill not on the agent: Save says to remove the '
        'new skill and add the library one, and doing so saves ($lang)', (
      tester,
    ) async {
      await seed();
      final l10n = await openEditor(tester, locale: locale);
      await saveLibraryResearch();

      await save(tester, l10n);
      expect(find.byType(AgentEditorScreen), findsOneWidget);
      expect(lastNotice(), libraryOffAgent[lang]);
      expect(await c.read(agentRepoProvider).all(), isEmpty);

      await removePending(tester, l10n);
      await addLibraryResearch(tester, l10n);
      await save(tester, l10n);
      expect(find.byType(AgentEditorScreen), findsNothing);
      expect((await c.read(agentRepoProvider).all()).single.skillIds, ['lib']);
    });
  }
}
