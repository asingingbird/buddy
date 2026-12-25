import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agent_history_screen.dart';
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:drift/native.dart';
import 'package:file_selector/file_selector.dart';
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

/// AGT-59 line 1: a save that fails with anything but the checker's
/// refusal (here a full disk, as SQLite reports it) gives the button back
/// and says so in the existing "Couldn't save" notice, in the skill and
/// agent editors, the import preview, the Workshop's Apply and History's
/// Restore.
void main() {
  const failed = "Couldn't save: Something went wrong.";
  late AppDatabase db;
  late ProviderContainer c;
  late DecisionLlm llm;
  late Directory root;
  late PathProviderPlatform oldPaths;

  setUp(() async {
    oldPaths = PathProviderPlatform.instance;
    root = await Directory.systemTemp.createTemp('agent-save-failure-');
    PathProviderPlatform.instance = _TestPaths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    llm = DecisionLlm();
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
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
  });
  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
    PathProviderPlatform.instance = oldPaths;
    await root.delete(recursive: true);
  });

  /// From here on every write to [table] fails as a full disk does.
  Future<void> diskFull(WidgetTester tester, String table) =>
      tester.runAsync(() async {
        for (final op in ['INSERT', 'UPDATE']) {
          await db.customStatement(
            'CREATE TRIGGER full_${table}_${op.toLowerCase()} BEFORE $op '
            "ON $table BEGIN SELECT RAISE(ABORT, 'database or disk is full'); "
            'END',
          );
        }
      });

  Future<void> pump(WidgetTester tester, Widget widget) async {
    tester.view.physicalSize = const Size(1100, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(c, widget));
    await tester.pumpAndSettle();
  }

  /// Taps [label]'s button, lets the write fail, and returns what escaped.
  Future<List<Object>> tapAndFail(WidgetTester tester, Finder button) async {
    final errors = <Object>[];
    await runZonedGuarded(() async {
      await tester.runAsync(() async {
        await tester.tap(button);
        await pumpEventQueue();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      // What the screen reads again once its button is back.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
    }, (e, _) => errors.add(e));
    return errors;
  }

  Finder buttonWith(String label) => find.ancestor(
    of: find.text(label),
    matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
  );

  bool enabled(WidgetTester tester, Finder button) =>
      tester.widget<ButtonStyleButton>(button.last).onPressed != null;

  /// The failure is said: saved in the notification centre (an error the
  /// editors and the Workshop raise) or on screen in its pop-up (History's
  /// flash).
  void expectSaveFailedNotice() {
    final saved = c.read(notificationServiceProvider).lastOrNull?.message;
    if (saved == failed) return;
    expect(find.text(failed), findsOneWidget);
  }

  testWidgets('the skill editor: Save comes back and says it failed', (
    tester,
  ) async {
    await pump(tester, const SkillEditorScreen());
    await tester.enterText(
      find.byKey(const ValueKey('skill-markdown-source')),
      '---\nname: Notes\n---\n# Take notes',
    );
    await tester.pump();
    await diskFull(tester, 'skills');
    expect(await tapAndFail(tester, buttonWith('Save')), isEmpty);
    expectSaveFailedNotice();
    expect(enabled(tester, buttonWith('Save')), isTrue);
    expect(find.byType(SkillEditorScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the agent editor: Save comes back and says it failed', (
    tester,
  ) async {
    await pump(tester, const AgentEditorScreen());
    await tester.enterText(find.byType(TextField).first, 'Tutor');
    await tester.pump();
    await diskFull(tester, 'agents');
    expect(await tapAndFail(tester, buttonWith('Save')), isEmpty);
    expectSaveFailedNotice();
    expect(enabled(tester, buttonWith('Save')), isTrue);
    expect(find.byType(AgentEditorScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the import preview: Import comes back and says it failed', (
    tester,
  ) async {
    await pump(
      tester,
      Scaffold(
        body: Consumer(
          builder: (context, ref, _) => TextButton(
            onPressed: () => importAgentOrSkill(
              context,
              ref,
              dropped: XFile.fromData(
                utf8.encode(
                  jsonEncode({
                    'format': 'buddy.skill/2',
                    'name': 'Notes',
                    'instructions': 'Take notes.',
                  }),
                ),
                name: 'notes.bs',
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    for (
      var i = 0;
      i < 1200 && find.byType(AlertDialog).evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();
    await diskFull(tester, 'skills');
    expect(await tapAndFail(tester, buttonWith('Import')), isEmpty);
    expectSaveFailedNotice();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(enabled(tester, buttonWith('Import')), isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the Workshop: Apply comes back and says it failed', (
    tester,
  ) async {
    await pump(tester, const AgentEditorScreen());
    await tester.enterText(find.byType(TextField).first, 'Draft');
    await tester.tap(find.text('Edit with AI'));
    await tester.pumpAndSettle();
    llm.proposal = {
      'format': 'buddy.agent/2',
      'agent': {
        'identity': {'name': 'Created'},
        'instructions': 'AI instructions',
      },
    };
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
    final apply = find.ancestor(
      of: find.textContaining('Apply ('),
      matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
    );
    expect(apply, findsOneWidget);
    await diskFull(tester, 'agents');
    expect(await tapAndFail(tester, apply), isEmpty);
    expectSaveFailedNotice();
    expect(enabled(tester, apply), isTrue);
    expect(
      (await tester.runAsync(() => c.read(agentRepoProvider).all()))!,
      isEmpty,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets("History's Restore says it failed", (tester) async {
    final agent = (await tester.runAsync(() async {
      final loader = c.read(agentLoaderProvider);
      await loader.saveAgent(
        const Agent(id: 'a', name: 'Tutor', surface: AgentSurface.chat),
      );
      final saved = await loader.saveAgent(
        const Agent(
          id: 'a',
          name: 'Tutor',
          surface: AgentSurface.chat,
          systemPrompt: 'Teach.',
        ),
      );
      await c.read(agentRegistryProvider.notifier).refresh();
      return saved;
    }))!;
    await pump(tester, AgentHistoryScreen.agent(agent: agent));
    await tester.tap(find.text('Edited by you'));
    await tester.pumpAndSettle();
    await diskFull(tester, 'agents');
    expect(await tapAndFail(tester, buttonWith('Restore')), isEmpty);
    expectSaveFailedNotice();
    final stored = (await tester.runAsync(
      () => c.read(agentRepoProvider).byId('a'),
    ))!;
    expect(stored.systemPrompt, 'Teach.');
    await tester.pumpWidget(const SizedBox());
  });
}
