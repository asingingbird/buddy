import 'dart:async';
import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'agents_owner_decisions_test.dart' show DecisionLlm;
import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';

class _TestPaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _TestPaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// The real loader, whose Workshop Apply waits at [gate] before it saves:
/// a slow save (a phone, a large library).
class _GatedLoader extends AgentLoader {
  _GatedLoader(super.repo, {super.mcpServers});
  Completer<void>? gate;

  @override
  Future<Agent> applyAgentDocument(
    Map<String, Object?> doc, {
    required RevisionSource source,
    String? targetId,
    String? modelRef,
    bool keepModelRef = true,
    String note = '',
    CheckMode mode = CheckMode.workshop,
    Map<String, SkillConflictChoice> conflicts = const {},
    AgentOrigin origin = AgentOrigin.user,
    String? promptPrefix,
  }) async {
    await gate?.future;
    return super.applyAgentDocument(
      doc,
      source: source,
      targetId: targetId,
      modelRef: modelRef,
      keepModelRef: keepModelRef,
      note: note,
      mode: mode,
      conflicts: conflicts,
      origin: origin,
      promptPrefix: promptPrefix,
    );
  }

  @override
  Future<Skill> applySkillDocument(
    Map<String, Object?> doc, {
    required RevisionSource source,
    String? targetId,
    String note = '',
    CheckMode mode = CheckMode.workshop,
    AgentOrigin origin = AgentOrigin.user,
  }) async {
    await gate?.future;
    return super.applySkillDocument(
      doc,
      source: source,
      targetId: targetId,
      note: note,
      mode: mode,
      origin: origin,
    );
  }
}

/// AGT-59 line 6: Back from the Workshop (opened by an editor's Edit with
/// AI) while its Apply is still saving. The editor reads the agent or skill
/// again only once that save has landed, so a new one is adopted, not made
/// twice, and an edited one shows what was applied; nothing is thrown at the
/// closed Workshop.
void main() {
  late AppDatabase db;
  late ProviderContainer c;
  late DecisionLlm llm;
  late Directory root;
  late PathProviderPlatform oldPaths;
  late _GatedLoader loader;

  setUp(() async {
    oldPaths = PathProviderPlatform.instance;
    root = await Directory.systemTemp.createTemp('workshop-apply-back-');
    PathProviderPlatform.instance = _TestPaths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    llm = DecisionLlm();
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        agentLoaderProvider.overrideWith(
          (ref) => loader = _GatedLoader(
            ref.watch(agentRepoProvider),
            mcpServers: ref.watch(mcpServerRepoProvider),
          ),
        ),
      ],
    );
    await c
        .read(providerRepoProvider)
        .upsertProvider(
          const ent.Provider(
            id: 'p',
            name: 'P',
            kind: ProviderKind.openAiCompatible,
            baseUrl: 'https://example.com',
            keyRef: 'k',
          ),
        );
    await c
        .read(providerRepoProvider)
        .upsertModel(
          const ent.Model(
            id: 'm',
            providerId: 'p',
            apiName: 'deepseek-reasoner',
            displayName: 'M',
            caps: ent.ModelCapabilities(tools: true),
          ),
        );
    await c.read(providersControllerProvider.future);
    await c.read(agentsProvider.future);
    await c.read(agentRegistryProvider.future);
    c.read(agentLoaderProvider);
  });
  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
    PathProviderPlatform.instance = oldPaths;
    await root.delete(recursive: true);
  });

  Future<void> pump(WidgetTester tester, Widget widget) async {
    tester.view.physicalSize = const Size(1100, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(c, widget));
    await tester.pumpAndSettle();
  }

  Future<void> propose(WidgetTester tester, Map<String, Object?> doc) async {
    llm.proposal = doc;
    await tester.enterText(
      find
          .descendant(
            of: find.byType(WorkshopScreen),
            matching: find.byType(TextField),
          )
          .last,
      'create',
    );
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(find.widgetWithIcon(IconButton, AppIcons.send).last);
      await pumpEventQueue();
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('Apply ('), findsOneWidget);
  }

  /// Taps Apply, goes Back while the save waits, then lets it land.
  /// Returns what was thrown meanwhile.
  Future<List<Object>> applyThenBack(WidgetTester tester) async {
    final errors = <Object>[];
    loader.gate = Completer<void>();
    await runZonedGuarded(() async {
      await tester.runAsync(() async {
        await tester.tap(find.textContaining('Apply (').last);
        await pumpEventQueue();
      });
      await tester.pageBack();
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      expect(find.byType(WorkshopScreen), findsNothing);
      loader.gate!.complete();
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(pumpEventQueue);
        await tester.pumpAndSettle();
      }
    }, (e, _) => errors.add(e));
    return errors;
  }

  Future<void> save(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.tap(find.text('Save'));
      await pumpEventQueue();
    });
    await tester.pumpAndSettle();
  }

  List<String?> fieldTexts(WidgetTester tester) => [
    for (final f in tester.widgetList<TextField>(find.byType(TextField)))
      f.controller?.text,
  ];

  testWidgets('a new agent: the editor adopts the agent Apply made, so '
      'Save makes no second one', (tester) async {
    await pump(tester, const AgentEditorScreen());
    await tester.enterText(find.byType(TextField).first, 'Draft');
    await tester.tap(find.text('Edit with AI'));
    await tester.pumpAndSettle();
    await propose(tester, {
      'format': 'buddy.agent/2',
      'agent': {
        'identity': {'name': 'Created'},
        'instructions': 'AI instructions',
      },
    });
    expect(await applyThenBack(tester), isEmpty);
    await tester.tap(find.text('Reload saved version'));
    await tester.pumpAndSettle();
    expect(fieldTexts(tester).first, 'Created');
    await save(tester);
    final agents = (await tester.runAsync(c.read(agentRepoProvider).all))!;
    expect(agents.map((a) => (a.name, a.systemPrompt)), [
      ('Created', 'AI instructions'),
    ]);
  });

  testWidgets('an existing agent: the editor shows what Apply saved, and a '
      'later Save keeps it', (tester) async {
    final coach = (await tester.runAsync(() async {
      final saved = await c
          .read(agentLoaderProvider)
          .saveAgent(
            const Agent(
              id: 'coach',
              name: 'Coach',
              surface: AgentSurface.chat,
              systemPrompt: 'original instructions',
            ),
          );
      await c.read(agentRegistryProvider.notifier).refresh();
      return saved;
    }))!;
    await pump(tester, AgentEditorScreen(agent: coach));
    await tester.tap(find.text('Edit with AI'));
    await tester.pumpAndSettle();
    llm.readBeforePropose = true;
    await propose(tester, {
      'format': 'buddy.agent/2',
      'agent': {
        'id': 'coach',
        'identity': {'name': 'Coach'},
        'instructions': 'AI instructions',
      },
    });
    expect(await applyThenBack(tester), isEmpty);
    expect(fieldTexts(tester), contains('AI instructions'));
    await tester.enterText(find.byType(TextField).first, 'Coach 2');
    await tester.pump();
    await save(tester);
    final after = (await tester.runAsync(
      () => c.read(agentRepoProvider).byId('coach'),
    ))!;
    expect((after.name, after.systemPrompt), ('Coach 2', 'AI instructions'));
  });

  testWidgets('an existing skill: the editor shows what Apply saved', (
    tester,
  ) async {
    final notes = (await tester.runAsync(() async {
      final saved = await c
          .read(agentLoaderProvider)
          .saveSkill(
            const Skill(
              id: 'notes',
              name: 'Notes',
              instructions: 'original instructions',
            ),
          );
      await c.read(agentRegistryProvider.notifier).refresh();
      return saved;
    }))!;
    await pump(tester, SkillEditorScreen(skill: notes));
    await tester.tap(find.text('Edit with AI'));
    await tester.pumpAndSettle();
    llm.readBeforePropose = true;
    await propose(tester, {
      'format': 'buddy.skill/2',
      'id': 'notes',
      'name': 'Notes',
      'instructions': 'AI instructions',
    });
    expect(await applyThenBack(tester), isEmpty);
    expect(
      fieldTexts(tester).any((t) => t != null && t.contains('AI instructions')),
      isTrue,
    );
    final after = (await tester.runAsync(
      () => c.read(agentRepoProvider).skillById('notes'),
    ))!;
    expect(after.instructions, 'AI instructions');
  });
}
