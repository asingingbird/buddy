import 'dart:convert';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_diff.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_backup.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/mcp/buddy_agents_server.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// Agents' `mcp:<serverId>` tool ids (MCP_PLAN §7, §12 row 9): the checker
/// accepts a configured server and keeps a missing one with a warning;
/// shared documents and the Workshop's helper never see them; device backups
/// and Workshop Apply keep them; the editor lists configured servers.
void main() {
  Map<String, Object?> doc(Object? tools) => {
    'format': AgentSchema.agentFormat,
    'agent': {
      'surface': 'chat',
      'identity': {'name': 'A'},
      'settings': {'tools': tools},
    },
  };

  McpServerConfig server(String id, String title) => McpServerConfig(
    id: id,
    title: title,
    url: 'https://$id.example.com/mcp',
    createdAt: DateTime(2026),
  );

  group('AgentToolIds', () {
    test('mcp ids build and parse; malformed ones are not server ids', () {
      expect(AgentToolIds.mcpPrefix, 'mcp:');
      expect(AgentToolIds.mcp('zapier-1'), 'mcp:zapier-1');
      expect(AgentToolIds.mcpServerId('mcp:zapier-1'), 'zapier-1');
      expect(AgentToolIds.mcpServerId('mcp:'), isNull);
      expect(AgentToolIds.mcpServerId('web'), isNull);
      expect(AgentToolIds.mcpServerId('zapier-1'), isNull);
      expect(AgentToolIds.mcpServerId(3), isNull);
      expect(AgentToolIds.mcpServerId(null), isNull);
      expect(AgentToolIds.all, [AgentToolIds.web]);
    });

    test('settings keep mcp ids through JSON, in both tool forms', () {
      final s = AgentSettings.fromJson({
        'tools': {'web': true, 'mcp:a': true, 'mcp:b': false},
      });
      expect(s.tools, {'web': true, 'mcp:a': true, 'mcp:b': false});
      expect(AgentSettings.decode(s.encode()), s);
      expect(
        AgentSettings.fromJson({
          'tools': ['web_search', 'mcp:a'],
        }).tools,
        {'web': true, 'mcp:a': true},
      );
    });
  });

  group('checker', () {
    const checker = AgentChecker();
    const ctx = CheckContext(
      agents: {},
      skills: {},
      toolServers: {'srv': 'Context7'},
    );

    test('accepts a configured server, map and list forms', () {
      for (final tools in [
        {'mcp:srv': true, 'web': false},
        ['mcp:srv', 'web'],
      ]) {
        for (final mode in [CheckMode.editor, CheckMode.import]) {
          final r = checker.check(doc(tools), ctx, mode);
          expect(r.errors, isEmpty, reason: '$tools $mode');
          expect(r.warnings, isEmpty, reason: '$tools $mode');
        }
      }
    });

    test('warns, without an error, for a server not on this device', () {
      final r = checker.check(doc({'mcp:gone': true}), ctx, CheckMode.editor);
      expect(r.ok, isTrue);
      expect(r.warnings.single.path, 'agent.settings.tools.mcp:gone');
      expect(r.warnings.single.message, AgentChecker.toolServerMissing);
      final list = checker.check(doc(['mcp:gone']), ctx, CheckMode.import);
      expect(list.ok, isTrue);
      expect(list.warnings.single.path, 'agent.settings.tools[0]');
    });

    test('malformed and unknown ids stay errors', () {
      for (final tools in [
        {'mcp:': true},
        {'zapier': true},
        ['mcp:'],
        {'mcp:srv': 'yes'},
      ]) {
        expect(
          checker.check(doc(tools), ctx, CheckMode.editor).ok,
          isFalse,
          reason: '$tools',
        );
      }
    });

    // Owner, 2026-11-16, requests 32/35: the Workshop may turn an added
    // server on or off; one not on this device is refused (buddy.agents
    // drops it before checking).
    test('the Workshop may set only a server on this device', () {
      final r = checker.check(doc({'mcp:srv': true}), ctx, CheckMode.workshop);
      expect(r.ok, isTrue);
      final gone = checker.check(
        doc({'mcp:gone': true}),
        ctx,
        CheckMode.workshop,
      );
      expect(gone.ok, isFalse);
      expect(gone.errors.single.path, 'agent.settings.tools.mcp:gone');
      expect(
        checker.check(doc({'web': true}), ctx, CheckMode.workshop).ok,
        true,
      );
    });
  });

  group('storage', () {
    late AppDatabase db;
    late AgentRepo repo;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = AgentRepo(db);
    });
    tearDown(() => db.close());

    test('the loader saves a missing server, kept for later', () async {
      final mcp = McpServerRepo(db);
      await mcp.upsert(server('srv', 'Context7'));
      final saved = await AgentLoader(repo, mcpServers: mcp).saveAgent(
        const Agent(
          id: 'a',
          name: 'A',
          surface: AgentSurface.chat,
          settings: AgentSettings(tools: {'mcp:srv': true, 'mcp:gone': false}),
        ),
      );
      expect(saved.settings.tools, {'mcp:srv': true, 'mcp:gone': false});
    });

    test('a device backup round trip keeps mcp ids', () async {
      const agent = Agent(
        id: 'a',
        name: 'A',
        surface: AgentSurface.chat,
        settings: AgentSettings(tools: {'web': true, 'mcp:srv': true}),
      );
      final backup = AgentBackup.parse(
        jsonDecode(
          jsonEncode({
            'agents': [agentToBackupJson(agent)],
          }),
        ),
      )!;
      await backup.restoreMapped(repo, replace: true);
      expect((await repo.byId('a'))!.settings.tools, {
        'web': true,
        'mcp:srv': true,
      });
    });

    test('the backup fallback for a refused agent keeps mcp ids', () async {
      final long = 'x' * (AgentChecker.maxNameLength + 5);
      final backup = AgentBackup.parse({
        'agents': [
          {
            'id': 'a',
            'name': long,
            'settings': {
              'tools': {'mcp:srv': true, 'unknown': true},
            },
          },
        ],
      })!;
      await backup.restoreMapped(repo, replace: true);
      expect((await repo.byId('a'))!.settings.tools, {'mcp:srv': true});
    });
  });

  group('.bs', () {
    test('export drops every mcp id', () {
      const agent = Agent(
        id: 'a',
        name: 'A',
        surface: AgentSurface.chat,
        settings: AgentSettings(
          tools: {'web': true, 'mcp:srv': true, 'mcp:off': false},
        ),
      );
      final exported = agentShareDocument(agent, skills: const {});
      expect((exported['agent']! as Map)['settings'], {
        'tools': {'web': true},
      });
      expect(jsonEncode(exported), isNot(contains('mcp:')));
      final onlyServers = agentShareDocument(
        const Agent(
          id: 'b',
          name: 'B',
          surface: AgentSurface.chat,
          settings: AgentSettings(tools: {'mcp:srv': true}),
        ),
        skills: const {},
      );
      expect((onlyServers['agent']! as Map)['settings'], isEmpty);
    });

    // AGT-53 line 2: a skill whose delete can still be undone is out of the
    // library while the agent still links it; Share wrote its library id as
    // a ref, which every import where the skill is gone refused.
    test('export leaves out a skill the library no longer holds, never '
        'writing a ref', () {
      const agent = Agent(
        id: 'a',
        name: 'A',
        surface: AgentSurface.chat,
        skillIds: ['gone', 'kept'],
      );
      const kept = Skill(id: 'kept', name: 'Kept', instructions: 'Be kind.');
      final exported = agentShareDocument(agent, skills: const {'kept': kept});
      final skills = (exported['agent']! as Map)['skills']! as List;
      expect(skills, hasLength(1));
      expect((skills.single as Map)['new'], isA<Map<String, Object?>>());
      expect(((skills.single as Map)['new'] as Map)['name'], 'Kept');
      expect(jsonEncode(exported), isNot(contains('"ref"')));
      expect(jsonEncode(exported), isNot(contains('gone')));
      // It imports where the library holds no skill.
      final result = const AgentChecker().check(
        AgentSchema.decode(AgentSchema.encode(exported)),
        const CheckContext(skills: {}, agents: {}),
        CheckMode.import,
      );
      expect(result.errors, isEmpty);
    });

    test('import drops mcp ids, quietly, in both tool forms', () {
      for (final tools in [
        {'web': true, 'mcp:srv': true, 'mcp:': false},
        ['web', 'mcp:srv'],
      ]) {
        final imported = AgentImportDocument.parse(
          jsonEncode(doc(tools)),
          fileName: 'a.bs',
        );
        expect(jsonEncode(imported.document), isNot(contains('mcp:')));
        final parsed = AgentSchema.parseAgent(imported.document);
        expect(parsed.parsedSettings.tools, {'web': true});
        final r = const AgentChecker().check(
          imported.document,
          const CheckContext(agents: {}, skills: {}),
          CheckMode.import,
        );
        expect(r.ok, isTrue);
        expect(r.warnings, isEmpty);
      }
    });

    // REG-263 line 1: an old-format file whose tools name web_search or
    // web_fetch is upgraded to a map typed loosely; the servers still go.
    test('an old-format file drops mcp ids too, with web_search or web_fetch '
        'in either tool form', () {
      for (final tools in [
        ['web_search', 'mcp:srv'],
        ['web_fetch', 'mcp:srv'],
        {'web_search': true, 'mcp:srv': true},
        ['mcp:srv'],
        ['web', 'mcp:srv'],
      ]) {
        final imported = AgentImportDocument.parse(
          jsonEncode({
            'format': 'buddy.agent/1',
            'agent': {
              'identity': {'name': 'A'},
              'settings': {'tools': tools},
            },
          }),
          fileName: 'a.bs',
        );
        expect(
          jsonEncode(imported.document),
          isNot(contains('mcp:')),
          reason: '$tools',
        );
        final parsed = AgentSchema.parseAgent(imported.document);
        expect(parsed.parsedSettings.tools.keys, isNot(contains('mcp:srv')));
        final r = const AgentChecker().check(
          imported.document,
          const CheckContext(agents: {}, skills: {}),
          CheckMode.import,
        );
        expect(r.ok, isTrue, reason: '$tools');
        expect(r.warnings, isEmpty, reason: '$tools');
      }
    });
  });

  group('Workshop', () {
    const agent = Agent(
      id: 'a',
      name: 'A',
      surface: AgentSurface.chat,
      settings: AgentSettings(
        tools: {'web': false, 'mcp:srv': true, 'mcp:gone': false},
      ),
    );

    test('buddy.agents shows the added servers and drops the others from a '
        'proposal', () async {
      final proposed = <ProposalDraft>[];
      final tools = BuddyAgentsServer(
        library: () => const AgentLibrary(agents: [agent]),
        onPropose: (d) {
          proposed.add(d);
          return d.id;
        },
        servers: () async => [server('srv', 'Context7')],
      );
      Future<McpToolResultLike> call(String name, Map<String, dynamic> args) =>
          tools.tools
              .singleWhere((t) => t.name == name)
              .handler(args)
              .then((r) => (r.isError, r.structured));

      final read = await call('agent_get', {'id': 'a'});
      expect(jsonEncode(read.$2), isNot(contains('mcp:')));
      expect((read.$2! as Map)['mcpServers'], {'srv': true});
      final servers = await call('mcp_servers_list', {});
      expect(jsonEncode(servers.$2), contains('"id":"srv"'));
      expect(jsonEncode(servers.$2), isNot(contains('gone')));
      final version = (read.$2! as Map)['version'];
      final result = await call('document_propose', {
        'document': {
          'format': AgentSchema.agentFormat,
          'agent': {
            'id': 'a',
            'identity': {'name': 'A'},
            'settings': {
              'tools': {'web': true, 'mcp:gone': true, 'mcp:srv': false},
            },
          },
        },
        'baseVersion': version,
        'summary': 'Turn things on',
      });
      expect(result.$1, isFalse);
      expect((result.$2! as Map)['proposed'], isTrue);
      expect(jsonEncode(result.$2), contains('mcp:gone'));
      final doc = proposed.single.document;
      expect(jsonEncode(doc), isNot(contains('mcp:')));
      expect((doc['agent']! as Map)['mcpServers'], {'srv': false});
    });

    late AppDatabase db;
    late ProviderContainer c;
    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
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
      await c.read(providersControllerProvider.future);
      await c.read(mcpServerRepoProvider).upsert(server('srv', 'Context7'));
      await c.read(agentRegistryProvider.future);
      c.listen(workshopControllerProvider, (_, _) {});
    });
    tearDown(() async {
      await pumpEventQueue();
      c.dispose();
      await db.close();
    });

    for (final settings in [
      <String, Object?>{
        'tools': {'web': true},
      },
      <String, Object?>{},
    ]) {
      test(
        'applying a proposal keeps the agent\'s servers ($settings)',
        () async {
          final base = await c.read(agentLoaderProvider).saveAgent(agent);
          await c.read(agentRegistryProvider.notifier).refresh();
          final proposal = ProposalPart(
            id: 'p',
            summary: 'Web on',
            baseVersion: BuddyAgentsServer.versionOf(base.updatedAt),
            // What agent_get hands the helper.
            baseSnapshot: AgentSchema.withoutToolServers(
              AgentSchema.emitAgent(base, includeModel: false),
            ),
            document: {
              'format': AgentSchema.agentFormat,
              'agent': {
                'id': 'a',
                'identity': {'name': 'A'},
                'settings': settings,
              },
            },
          );
          final ctl = c.read(workshopControllerProvider.notifier);
          expect(ctl.sectionsOf(proposal), contains('settings'));
          final merged = AgentSchema.parseAgent(
            ctl.mergedDocument(proposal, {'settings'}),
          );
          expect(merged.parsedSettings.tools['mcp:srv'], isTrue);
          expect(merged.parsedSettings.tools['mcp:gone'], isFalse);
          expect(await ctl.apply(proposal, {'settings'}), isTrue);
          final saved = (await c.read(agentRepoProvider).byId('a'))!;
          expect(saved.settings.tools, {
            if (settings.isNotEmpty) 'web': true,
            'mcp:srv': true,
            'mcp:gone': false,
          });
        },
      );
    }

    // REG-263 line 2: Edit with AI from the editor. The editor's draft turns
    // a server on and isn't saved; the helper, who never sees servers,
    // proposes new instructions on that draft. Apply keeps the draft's
    // server choices, so the editor's reload doesn't lose them.
    test('applying a proposal on an editor draft keeps the draft\'s server '
        'choices', () async {
      const saved = Agent(
        id: 'a',
        name: 'A',
        surface: AgentSurface.chat,
        systemPrompt: 'old',
        settings: AgentSettings(tools: {'web': true, 'mcp:gone': true}),
      );
      final base = await c.read(agentLoaderProvider).saveAgent(saved);
      await c.read(agentRegistryProvider.notifier).refresh();
      final draft = base.copyWith(
        name: 'A renamed',
        settings: const AgentSettings(
          tools: {'web': true, 'mcp:srv': true, 'mcp:gone': false},
        ),
      );
      final ctl = c.read(workshopControllerProvider.notifier)
        ..start(target: const WorkshopTarget('agent', 'a'), draftAgent: draft);
      final helperDoc = AgentSchema.withoutToolServers(
        AgentSchema.emitAgent(draft, includeModel: false),
      );
      final proposal = ProposalPart(
        id: 'p',
        summary: 'Better instructions',
        baseVersion: BuddyAgentsServer.versionOf(base.updatedAt),
        baseSnapshot: AgentSchema.withoutToolServers(
          AgentSchema.emitAgent(base, includeModel: false),
        ),
        document: {
          ...helperDoc,
          'agent': <String, Object?>{
            ...helperDoc['agent']! as Map<String, Object?>,
            'instructions': 'new',
          },
        },
      );
      final sections = ctl.sectionsOf(proposal).toSet();
      expect(sections, isNot(contains(ProposalSection.settings)));
      expect(await ctl.apply(proposal, sections), isTrue);
      final after = (await c.read(agentRepoProvider).byId('a'))!;
      expect(after.name, 'A renamed');
      expect(after.systemPrompt, 'new');
      expect(after.settings.tools, {
        'web': true,
        'mcp:srv': true,
        'mcp:gone': false,
      });
    });

    test('a new agent made from an unsaved editor draft keeps its server '
        'choices', () async {
      const draft = Agent(
        id: 'fresh',
        name: 'Fresh',
        surface: AgentSurface.chat,
        settings: AgentSettings(tools: {'web': true, 'mcp:srv': true}),
      );
      final ctl = c.read(workshopControllerProvider.notifier)
        ..start(draftAgent: draft);
      final helperDoc = AgentSchema.withoutToolServers(
        AgentSchema.emitAgent(draft, includeModel: false, includeId: false),
      );
      final proposal = ProposalPart(
        id: 'p',
        summary: 'Instructions',
        document: {
          ...helperDoc,
          'agent': <String, Object?>{
            ...helperDoc['agent']! as Map<String, Object?>,
            'instructions': 'new',
          },
        },
      );
      final sections = ctl.sectionsOf(proposal).toSet();
      expect(await ctl.apply(proposal, sections), isTrue);
      final created = (await c.read(agentRepoProvider).all()).single;
      expect(created.systemPrompt, 'new');
      expect(created.settings.tools['mcp:srv'], isTrue);
    });
  });

  group('labels', () {
    testWidgets('settings diff names the server, or a generic label', (
      tester,
    ) async {
      await tester.pumpWidget(l10nHost(const SizedBox()));
      final l10n = AppLocalizations.of(tester.element(find.byType(SizedBox)));
      final text = agentSettingsDiffText(
        l10n,
        const AgentSettings(tools: {'mcp:srv': true, 'mcp:gone': false}),
        toolServers: const {'srv': 'Context7'},
      );
      expect(text, contains('Context7'));
      expect(text, contains(l10n.mcpAgentServerUnknown('gone')));
      expect(text, isNot(contains('[mcp:')));
    });
  });

  group('editor', () {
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

    // The agent's servers are its editor's MCP SERVERS section, a row each,
    // with servers on this device added from a picker (owner, 2026-11-16,
    // request 32), not a three-way row per configured server.
    testWidgets('lists the agent\'s servers, adds a configured one and writes '
        'mcp:<id>', (tester) async {
      final agent = await tester.runAsync(() async {
        await c.read(mcpServerRepoProvider).upsert(server('srv', 'Docs'));
        // Unlistened providers are paused; the editor watches this one,
        // and for a missing server the names servers deleted here had.
        c.listen(mcpServersProvider, (_, _) {});
        await c.read(mcpServersProvider.future);
        await c.read(mcpDeletedServerNamesProvider.future);
        await c.read(providersControllerProvider.future);
        await c.read(agentRegistryProvider.future);
        return c
            .read(agentLoaderProvider)
            .saveAgent(
              const Agent(
                id: 'a',
                name: 'A',
                surface: AgentSurface.chat,
                settings: AgentSettings(tools: {'mcp:gone': true}),
              ),
            );
      });
      tester.view.physicalSize = const Size(1000, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(c, AgentEditorScreen(agent: agent)),
      );
      await tester.pumpAndSettle();
      final l10n = AppLocalizations.of(
        tester.element(find.byType(AgentEditorScreen)),
      );
      // The agent names only the missing one: Docs isn't listed yet.
      expect(find.text('Docs'), findsNothing);
      expect(find.text(l10n.mcpAgentServerUnknown('gone')), findsOneWidget);
      expect(find.text(l10n.mcpAgentServerNotAdded), findsOneWidget);
      expect(find.byType(SegmentedButton<int>), findsOneWidget);
      final add = find.text(l10n.agentAddMcpServer).last;
      await tester.ensureVisible(add);
      await tester.pumpAndSettle();
      await tester.tap(add);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('Docs'),
        ),
      );
      await tester.pumpAndSettle();
      // Rows in order: each server on this device, then the agent's servers
      // that aren't here; an added one is on.
      final added = find.widgetWithText(ListTile, 'Docs');
      final missing = find.widgetWithText(
        ListTile,
        l10n.mcpAgentServerUnknown('gone'),
      );
      expect(added, findsOneWidget);
      expect(
        find.descendant(of: added, matching: find.text(l10n.agentMcpServerOn)),
        findsOneWidget,
      );
      expect(
        tester.getTopLeft(added).dy,
        lessThan(tester.getTopLeft(missing).dy),
      );
      await tester.tap(find.text(l10n.actionSave));
      await tester.pumpAndSettle();
      final saved = await tester.runAsync(
        () => c.read(agentRepoProvider).byId('a'),
      );
      expect(saved!.settings.tools, {'mcp:srv': true, 'mcp:gone': true});
    });
  });
}

typedef McpToolResultLike = (bool, Object?);
