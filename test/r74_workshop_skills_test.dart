import 'dart:convert';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/repos/skill_choice.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/skills_screen.dart';
import 'package:buddy/features/agents/workshop/helper_skills.dart';
import 'package:buddy/features/agents/workshop/mcp_proposal_card.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_helper.dart';
import 'package:buddy/features/chat/chat_skills.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/mcp/mcp_server_setup_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/mcp/buddy_agents_server.dart';
import 'package:buddy/services/mcp/mcp_server_proposal.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// Owner, 2026-11-16, request 35: the Workshop helps write skills and find
/// MCP servers, with two built-in skills the user never sees, and proposes
/// MCP servers the user adds through Settings, a third-party one with a
/// security warning.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  final helper = WorkshopHelper.instructions();

  const builtInNames = [
    WorkshopHelperSkills.createSkillsName,
    WorkshopHelperSkills.addMcpServersName,
  ];

  group('built-in skills', () {
    // Owner's choice C (2026-11-16): the instructions only name the two
    // skills; their text comes through skill_get when the request needs it.
    test('the helper\'s instructions name both and carry none of their '
        'text', () {
      expect(helper, contains('# Built-in skills'));
      expect(helper, contains('"${WorkshopHelperSkills.createSkillsId}"'));
      expect(helper, contains('"${WorkshopHelperSkills.addMcpServersId}"'));
      expect(helper, contains('Read the matching one with skill_get'));
      for (final text in [
        '### What a skill is in this app',
        '### What the app can connect to',
        'registry.modelcontextprotocol.io',
        'https://mcp.context7.com/mcp',
        'For a third-party server, also warn',
      ]) {
        expect(helper, isNot(contains(text)), reason: text);
      }
      // The app's limits stay in the standing instructions too, naming no
      // app (owner, 2026-11-26).
      expect(helper, contains('The app runs nothing on the user\'s device'));
    });

    test('skill_get serves each built-in skill, fitted to Buddy, with its '
        'limits', () async {
      final server = BuddyAgentsServer(
        library: () => const AgentLibrary(),
        onPropose: (d) => d.id,
        builtInSkill: WorkshopHelperSkills.byId,
      );
      Future<String> read(String id) async {
        final r = await server.callTool('skill_get', {'id': id});
        expect(r.isError, isFalse, reason: id);
        final m = r.structured! as Map;
        expect(m['builtIn'], isTrue);
        return m['instructions'] as String;
      }

      final create = await read(WorkshopHelperSkills.createSkillsId);
      // The format as the helper writes it, without the app's name.
      expect(create, contains('A skill/2 document'));
      expect(create, contains('in full with every message'));
      // The owner's note: skills run nothing.
      expect(create, contains('Nothing runs.'));
      for (final word in ['local files', 'Python', 'bun', 'apt', 'brew']) {
        expect(create, contains(word), reason: word);
      }
      final mcp = await read(WorkshopHelperSkills.addMcpServersId);
      expect(mcp, contains('Streamable HTTP'));
      expect(mcp, contains('No "Sign in with…" (OAuth) yet'));
      expect(mcp, contains('https://mcp.context7.com/mcp'));
      expect(mcp, contains('https://api.githubcopilot.com/mcp/readonly'));
      expect(mcp, contains('registry.modelcontextprotocol.io'));
      expect(mcp, contains('Prefer a built-in server, then an official'));
      expect(mcp, contains('For a third-party server, also warn'));
      // The owner's note: remote over HTTPS only, with workarounds.
      expect(mcp, contains('The app never starts a local server'));
      expect(mcp, contains('help with a workaround'));
      expect(mcp, contains('expose'));
      expect(mcp, contains('tunnel or reverse proxy'));
      // Never a library skill.
      final listed = await server.callTool('skills_list', {});
      expect(jsonEncode(listed.structured), isNot(contains('builtin:')));
      expect(
        (await server.callTool('skill_get', {'id': 'builtin:other'})).isError,
        isTrue,
      );
    });

    test(
      'they are not skills of the library, its limits or its backup',
      () async {
        expect(helper, contains(WorkshopHelperSkills.createSkillsId));
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final agents = AgentRepo(db);
        await AgentLoader(agents).saveSkill(
          const Skill(id: 's1', name: 'Cite sources', instructions: 'Cite.'),
        );
        final skills = await agents.allSkills();
        expect(skills.map((s) => s.name), ['Cite sources']);

        // The helper's tools list only the user's skills.
        final server = BuddyAgentsServer(
          library: () => AgentLibrary(agents: const [], skills: skills),
          onPropose: (d) => d.id,
        );
        final listed = await server.callTool('skills_list', {});
        expect(jsonEncode(listed.structured), isNot(contains('Create skills')));
        expect(jsonEncode(listed.structured), isNot(contains('Add MCP')));

        // Their names are free for the user's own skills.
        for (final name in builtInNames) {
          final check = const AgentChecker().check(
            {'format': AgentSchema.skillFormat, 'name': name},
            CheckContext(
              agents: const {},
              skills: {for (final s in skills) s.id: s},
            ),
            CheckMode.workshop,
          );
          expect(check.ok, isTrue, reason: name);
        }

        // A backup carries the library only.
        final config = ConfigService(
          ProviderRepo(db),
          SessionRepo(db),
          DrawingsRepo(db),
          AttachmentStore(db),
          null,
          SettingsRepo(db),
          null,
          null,
          null,
          agents,
        );
        final backup = await config.exportConfig();
        final section =
            ((jsonDecode(backup) as Map)['payload'] as Map)['agents'] as Map;
        expect(
          [for (final s in section['skills'] as List) (s as Map)['name']],
          ['Cite sources'],
        );
        for (final name in builtInNames) {
          expect(backup, isNot(contains(name)));
        }
      },
    );

    testWidgets('Settings › Skills and the Workshop\'s Skills sheet list only '
        'the user\'s skills', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      await tester.runAsync(() async {
        await c
            .read(agentLoaderProvider)
            .saveSkill(
              const Skill(
                id: 's1',
                name: 'Cite sources',
                instructions: 'Cite.',
              ),
            );
        await c.read(agentRegistryProvider.notifier).refresh();
      });
      await tester.pumpWidget(l10nProviderHost(c, const SkillsScreen()));
      await tester.pumpAndSettle();
      expect(find.text('Cite sources'), findsOneWidget);
      for (final name in builtInNames) {
        expect(find.text(name), findsNothing);
      }

      // The Workshop's sheet counts the helper's instructions, built-in
      // skills included, but lists none of them.
      expect(helper, contains(WorkshopHelperSkills.addMcpServersId));
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          SkillsSheet(
            config: SkillsSheetConfig(
              choice: const SkillChoice(),
              instructions: helper,
              hint: en.chatSkillsWorkshopHint,
              onChanged: (_, _) {},
              onReset: () {},
            ),
          ),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Cite sources'), findsOneWidget);
      for (final name in builtInNames) {
        expect(find.text(name), findsNothing);
      }
    });
  });

  group('mcp_server_propose', () {
    late List<McpServerProposal> proposed;
    late BuddyAgentsServer server;
    setUp(() {
      proposed = [];
      server = BuddyAgentsServer(
        library: () => const AgentLibrary(agents: [], skills: []),
        onPropose: (d) => d.id,
        onProposeServer: (p) {
          proposed.add(p);
          return p.id;
        },
      );
    });

    Map<String, Object?> args([Map<String, Object?> more = const {}]) => {
      'name': 'Notion',
      'url': 'https://mcp.notion.com/mcp',
      'auth': 'bearer',
      'publisher': 'Notion',
      'official': true,
      'publisherDomain': 'notion.com',
      'sourceUrl': 'https://developers.notion.com/docs/mcp',
      'keyHelp': 'An internal integration token.',
      'summary': 'Your notes and databases.',
      ...more,
    };

    test(
      'refuses what Buddy cannot connect to, and proposes the rest',
      () async {
        for (final (bad, why) in [
          ({'url': 'npx -y @notionhq/notion-mcp-server'}, 'stdio'),
          ({'url': 'http://192.168.1.5:8123/api/mcp'}, 'https://'),
          ({'url': 'https://mcp.example.com/mcp?apiKey=abc'}, 'query'),
          ({'auth': 'oauth'}, 'OAuth'),
          ({'auth': 'header'}, 'headerName'),
          ({'sourceUrl': ''}, 'sourceUrl'),
          // The old HTTP+SSE transport (ChkWsSkills74 F2).
          ({'url': 'https://mcp.example.com/sse'}, '/mcp'),
          ({'url': 'https://mcp.example.com/sse/'}, '/mcp'),
        ]) {
          final r = await server.callTool('mcp_server_propose', args(bad));
          expect(r.isError, isTrue, reason: '$bad');
          expect(jsonEncode(r.structured), contains(why), reason: '$bad');
        }
        expect(proposed, isEmpty);

        final ok = await server.callTool('mcp_server_propose', args());
        expect(ok.isError, isFalse);
        expect((ok.structured! as Map)['shownAs'], 'official');
        expect(proposed.single.url, 'https://mcp.notion.com/mcp');
        expect(proposed.single.authKind, 'bearer');
      },
    );

    test('official only when Buddy can check it; gallery entries are '
        'reviewed', () {
      McpServerProposal p([Map<String, Object?> more = const {}]) =>
          mcpProposalOf('x', {...args(), ...more});
      expect(mcpProposalTrust(p()), McpProposalTrust.official);
      expect(
        mcpProposalTrust(p({'url': 'https://mcp.context7.com/mcp'})),
        McpProposalTrust.gallery,
      );
      for (final more in [
        {'official': false},
        {'publisherDomain': null},
        // A community server claiming to be the vendor's.
        {'url': 'https://notion-mcp.example.dev/mcp'},
        {'sourceUrl': 'https://github.com/someone/notion-mcp'},
        // Shared hosting proves nothing about who publishes.
        {
          'url': 'https://notion.vercel.app/mcp',
          'sourceUrl': 'https://notion.vercel.app/',
          'publisherDomain': 'vercel.app',
        },
        {
          'url': 'https://mcp.api-inference.modelscope.net/abc/mcp',
          'sourceUrl': 'https://modelscope.net/x',
          'publisherDomain': 'modelscope.net',
        },
        // ChkWsSkills74 F1: public suffixes, IP literals, more shared hosts,
        // punycode look-alikes.
        for (final (server, source, domain) in [
          ('https://mcp.evil.co.uk/mcp', 'https://docs.other.co.uk/', 'co.uk'),
          ('https://a.com.cn/mcp', 'https://b.com.cn/', 'com.cn'),
          ('https://1.2.3.4/mcp', 'https://1.2.3.4/', '1.2.3.4'),
          (
            'https://user-space.hf.space/mcp',
            'https://user-space.hf.space/',
            'user-space.hf.space',
          ),
          ('https://x.web.app/mcp', 'https://x.web.app/', 'x.web.app'),
          (
            'https://x.firebaseapp.com/mcp',
            'https://x.firebaseapp.com/',
            'x.firebaseapp.com',
          ),
          (
            'https://abc.supabase.co/mcp',
            'https://abc.supabase.co/',
            'abc.supabase.co',
          ),
          (
            'https://mcp.xn--ntion-zua.com/mcp',
            'https://xn--ntion-zua.com/',
            'xn--ntion-zua.com',
          ),
        ])
          {'url': server, 'sourceUrl': source, 'publisherDomain': domain},
      ]) {
        expect(
          mcpProposalTrust(p(more)),
          McpProposalTrust.thirdParty,
          reason: '$more',
        );
      }
    });

    test('a proposal round-trips with its reply version', () {
      final p = mcpProposalOf('m1', {
        ...args(),
        'auth': 'header',
        'headerName': 'X-API-Key',
      });
      final v = StoredMessageVersion.fromJson(
        jsonDecode(
              jsonEncode(StoredMessageVersion(text: 'Hi', mcpProposals: [p])),
            )
            as Map<String, dynamic>,
      );
      final back = v.mcpProposals.single;
      expect(back.toJson(), p.toJson());
      expect(back.headerName, 'X-API-Key');
    });
  });

  group('Workshop turn', () {
    late AppDatabase db;
    late ProviderContainer c;
    late _ScriptedLlm llm;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      llm = _ScriptedLlm();
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
        ],
      );
      final repo = c.read(providerRepoProvider);
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p1',
          name: 'P',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.com',
          keyRef: 'k',
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'm1',
          displayName: 'M1',
          caps: ent.ModelCapabilities(tools: true),
        ),
      );
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
    });

    tearDown(() async {
      await pumpEventQueue();
      c.dispose();
      await db.close();
    });

    WorkshopController ctl() => c.read(workshopControllerProvider.notifier);
    WorkshopState st() => c.read(workshopControllerProvider);

    test('reads the matching built-in skill, then files a server proposal on '
        'the reply, adding no server', () async {
      c.listen(workshopControllerProvider, (_, _) {});
      ctl().start();
      llm.script = (_) => [
        _Call('workshop__skill_get', {
          'id': WorkshopHelperSkills.addMcpServersId,
        }),
        _Call('workshop__mcp_server_propose', {
          'name': 'Linear tracker',
          'url': 'https://linear-mcp.example.dev/mcp',
          'auth': 'bearer',
          'publisher': 'someone',
          'sourceUrl': 'https://github.com/someone/linear-mcp',
          'summary': 'Your issues.',
        }),
      ];
      await ctl().send('Connect my issue tracker');
      final request = llm.requests.firstWhere((r) => r.extraTools.isNotEmpty);
      final system = request.messages.first.text;
      // Named in the instructions, read through the tool, not carried.
      expect(system, contains(WorkshopHelperSkills.addMcpServersId));
      expect(system, isNot(contains('### What the app can connect to')));
      final read = llm.ran.firstWhere((r) => r.$1.endsWith('__skill_get'));
      expect(read.$2, contains('### What the app can connect to'));
      // The read leaves no tool line (ChkWorkshop75): the user sees only the
      // server proposal's, in any language.
      expect(st().messages.last.tools.map((t) => t.tool), [
        'mcp_server_propose',
      ]);
      expect(
        request.extraTools.map((t) => t.name),
        contains('workshop__mcp_server_propose'),
      );

      final reply = st().messages.last;
      expect(reply.mcpProposals.single.title, 'Linear tracker');
      expect(
        mcpProposalTrust(reply.mcpProposals.single),
        McpProposalTrust.thirdParty,
      );
      // Nothing is added: only the user's own Save in Settings adds it.
      expect(await c.read(mcpServerRepoProvider).all(), isEmpty);

      // Saved with the reply: a reopened session shows it again.
      final id = st().sessionId!;
      await pumpEventQueue();
      ctl().start();
      await ctl().open(id);
      expect(
        st().messages.last.mcpProposals.single.url,
        'https://linear-mcp.example.dev/mcp',
      );
    });

    test('a skill request reads Create skills first, which leaves no line, '
        'then proposes the skill', () async {
      c.listen(workshopControllerProvider, (_, _) {});
      ctl().start();
      llm.script = (_) => [
        _Call('workshop__skill_get', {
          'id': WorkshopHelperSkills.createSkillsId,
        }),
        _Call('workshop__document_propose', {
          'document': {
            'format': AgentSchema.skillFormat,
            'name': 'Plain-language answers',
            'instructions': 'When the user asks a question, answer simply.',
          },
          'summary': 'New skill',
        }),
      ];
      await ctl().send('Write me a skill for plain answers');
      final read = llm.ran.firstWhere((r) => r.$1.endsWith('__skill_get'));
      expect(read.$2, contains('### What a skill is in this app'));
      expect(read.$2, contains('Nothing runs.'));
      final reply = st().messages.last;
      expect(reply.proposals.single.summary, 'New skill');
      // Only the proposal's line: the read is never shown, in en or zh.
      expect(reply.tools.map((t) => t.tool), ['document_propose']);
      expect(
        jsonEncode([for (final t in reply.tools) t.detail]),
        isNot(contains(WorkshopHelperSkills.createSkillsName)),
      );
    });

    // Coordinator's ruling on requests 32/35: an agent proposal may turn on
    // or off the user's added servers, shown in Changes, stored only by Apply.
    Future<Agent> agentAndServer() async {
      await c
          .read(mcpServerRepoProvider)
          .upsert(
            McpServerConfig(
              id: 'srv',
              title: 'Context7',
              url: 'https://mcp.context7.com/mcp',
              createdAt: DateTime(2026, 11, 16),
            ),
          );
      final a = await c
          .read(agentLoaderProvider)
          .saveAgent(
            const Agent(id: 'a', name: 'Coder', surface: AgentSurface.chat),
          );
      await c.read(agentRegistryProvider.notifier).refresh();
      return a;
    }

    test('a proposal naming an added server shows in Changes and only Apply '
        'stores it; an unknown one is dropped', () async {
      c.listen(workshopControllerProvider, (_, _) {});
      await agentAndServer();
      ctl().start(target: WorkshopTarget('agent', 'a'));
      llm.script = (req) => [
        _Call('workshop__document_propose', {
          'document': {
            'format': AgentSchema.agentFormat,
            'agent': {
              'id': 'a',
              'identity': {'name': 'Coder'},
              'settings': {
                'tools': {'mcp:srv': true, 'mcp:gone': true},
              },
            },
          },
          'summary': 'Use Context7',
        }),
      ];
      await ctl().send('Give it library docs');
      final p = st().messages.last.proposals.single;
      expect(proposedServers(p.document), {'srv': true});
      expect(ctl().sectionsOf(p), [ProposalSection.server('srv')]);
      final repo = c.read(agentRepoProvider);
      expect((await repo.byId('a'))!.settings.tools, isEmpty);
      expect(await ctl().apply(p, ctl().checkedSections(p)), isTrue);
      expect((await repo.byId('a'))!.settings.tools, {'mcp:srv': true});
    });

    test('a server saved from a card while working on an agent joins its '
        'proposal, turned on, stored only by Apply', () async {
      c.listen(workshopControllerProvider, (_, _) {});
      await agentAndServer();
      ctl().start(target: WorkshopTarget('agent', 'a'));
      llm.script = (_) => [const TextDelta('Here is a server.')];
      await ctl().send('Find me a docs server');
      final reply = st().messages.last;
      ctl().addServerToProposal(reply.id, 'srv', 'Context7');
      final p = st().messages.last.proposals.single;
      expect(p.summary, en.workshopMcpProposalTurnOn('Context7'));
      expect(ctl().sectionsOf(p), [ProposalSection.server('srv')]);
      final repo = c.read(agentRepoProvider);
      expect((await repo.byId('a'))!.settings.tools, isEmpty);
      expect(await ctl().apply(p, ctl().checkedSections(p)), isTrue);
      expect((await repo.byId('a'))!.settings.tools, {'mcp:srv': true});

      // With an open proposal for the agent, the server joins it.
      llm.script = (req) => [
        _Call('workshop__document_propose', {
          'document': {
            'format': AgentSchema.agentFormat,
            'agent': {
              'id': 'a',
              'identity': {'name': 'Coder 2'},
            },
          },
          'summary': 'Rename',
        }),
      ];
      await ctl().send('Rename it');
      await c
          .read(mcpServerRepoProvider)
          .upsert(
            McpServerConfig(
              id: 'srv2',
              title: 'Docs',
              url: 'https://docs.example.com/mcp',
              createdAt: DateTime(2026, 11, 16),
            ),
          );
      ctl().addServerToProposal(st().messages.last.id, 'srv2', 'Docs');
      final joined = st().messages.last.proposals.single;
      expect(joined.summary, 'Rename');
      expect(
        ctl().sectionsOf(joined),
        containsAll([ProposalSection.identity, ProposalSection.server('srv2')]),
      );
    });
  });

  group('MCP server card', () {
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

    const thirdParty = McpServerProposal(
      id: 'm1',
      title: 'Linear tracker',
      url: 'https://linear-mcp.example.dev/mcp',
      authKind: 'header',
      headerName: 'X-Linear-Key',
      publisher: 'someone',
      sourceUrl: 'https://github.com/someone/linear-mcp',
      keyHelp: 'A Linear personal API key.',
      summary: 'Your issues and projects.',
    );
    const official = McpServerProposal(
      id: 'm2',
      title: 'Notion',
      url: 'https://mcp.notion.com/mcp',
      authKind: 'bearer',
      publisher: 'Notion',
      official: true,
      publisherDomain: 'notion.com',
      sourceUrl: 'https://developers.notion.com/docs/mcp',
      summary: 'Your notes.',
    );

    Future<void> pump(WidgetTester tester, McpServerProposal p) async {
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => Scaffold(
              body: SingleChildScrollView(
                child: McpProposalCard(proposal: p, fontSize: 16),
              ),
            ),
          ),
          GoRoute(
            path: '/settings/mcp/add/:entry',
            builder: (_, state) => McpServerSetupScreen(
              entryId: state.pathParameters['entry']!,
              prefill: state.extra as McpServerPrefill?,
            ),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(container: c, child: l10nRouterHost(router)),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('a third-party server shows the warning; Set up only fills '
        'the add page', (tester) async {
      await pump(tester, thirdParty);
      expect(
        find.text(en.workshopMcpProposalWarning('linear-mcp.example.dev')),
        findsOneWidget,
      );
      expect(
        find.textContaining(en.workshopMcpProposalThirdParty),
        findsOneWidget,
      );
      await tester.tap(find.text(en.workshopMcpProposalSetUp));
      await tester.pumpAndSettle();
      // The Custom server page, filled in; nothing saved until the user
      // enters the key, connects and saves.
      expect(find.byType(McpServerSetupScreen), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Linear tracker'), findsOneWidget);
      expect(
        find.widgetWithText(TextField, 'https://linear-mcp.example.dev/mcp'),
        findsOneWidget,
      );
      expect(find.widgetWithText(TextField, 'X-Linear-Key'), findsOneWidget);
      await tester.runAsync(() async {
        expect(await c.read(mcpServerRepoProvider).all(), isEmpty);
      });
    });

    testWidgets('an official server shows no warning, and Added once saved', (
      tester,
    ) async {
      await pump(tester, official);
      expect(
        // The domain Buddy checked, not the helper's publisher name (owner,
        // 2026-11-18, IMP-28 A).
        find.textContaining(en.workshopMcpProposalOfficial('notion.com')),
        findsOneWidget,
      );
      expect(
        find.textContaining(en.workshopMcpProposalThirdParty),
        findsNothing,
      );
      expect(
        find.text(en.workshopMcpProposalWarning('mcp.notion.com')),
        findsNothing,
      );
      expect(find.text(en.workshopMcpProposalAdded), findsNothing);
      await tester.runAsync(() async {
        await c
            .read(mcpServerRepoProvider)
            .upsert(
              McpServerConfig(
                id: 'srv',
                title: 'Notion',
                url: 'https://mcp.notion.com/mcp',
                authKind: McpAuthKind.bearer,
                createdAt: DateTime(2026, 11, 16),
              ),
            );
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(find.text(en.workshopMcpProposalAdded), findsOneWidget);
      expect(find.text(en.workshopMcpProposalSetUp), findsNothing);
    });
  });
}

class _Call extends ToolCallStart {
  _Call(String name, this.args) : super('c1', name);
  final Map<String, Object?> args;
}

/// The tool loop's contract: the scripted model calls a tool, it runs, then
/// the model answers.
class _ScriptedLlm implements LlmService {
  List<LlmStreamEvent> Function(ChatTurnRequest req) script = (_) => const [];
  final requests = <ChatTurnRequest>[];

  /// Each tool the script ran, by name, with what it returned.
  final ran = <(String, String)>[];

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(req);
    if (req.messages.last.text == 'Title:') {
      yield const TextDelta('Issue tracker');
      yield const StreamDone(FinishReason.stop);
      return;
    }
    final tools = {for (final t in req.extraTools) t.name: t};
    for (final ev in script(req)) {
      if (ev is _Call) {
        final args = jsonDecode(jsonEncode(ev.args)) as Map<String, dynamic>;
        // An edit reads the agent first, for its baseVersion, as the helper
        // must.
        final edited = ((args['document'] as Map?)?['agent'] as Map?)?['id'];
        if (ev.name.endsWith('__document_propose') && edited is String) {
          final read = await tools['workshop__agent_get']!.run({
            'id': edited,
          }, const ToolContext());
          args['baseVersion'] = (jsonDecode(read.text) as Map)['version'];
        }
        final out = await tools[ev.name]!.run(args, const ToolContext());
        ran.add((ev.name, out.text));
        yield ToolRan(
          ev.name,
          query: out.summary,
          ok: out.ok,
          engineId: '',
          detail: out.text,
          input: args,
        );
      } else {
        yield ev;
      }
    }
    yield const TextDelta('Done.');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
