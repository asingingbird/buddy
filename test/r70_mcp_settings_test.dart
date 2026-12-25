import 'dart:convert';
import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_diff.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agents_search_row.dart';
import 'package:buddy/features/agents/library_page.dart';
import 'package:buddy/features/chat/mcp_chat_tools.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/mcp/mcp_server_detail_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_server_setup_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_servers_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_widgets.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_composer.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/mcp/mcp_gallery.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:buddy/services/mcp/mcp_server_service.dart';
import 'package:buddy/services/mcp/mcp_server_status.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_mcp_server.dart';
import 'support/l10n_host.dart';
import 'support/speed_dial.dart';
import 'support/tooltip_finder.dart';

/// Round 70 (owner, 2026-11-15): UNC-311 A, REG-263-3 B, REG-263-4 A,
/// REG-263-5-6 A, REG-263-12 A, REG-263-15 A and UNC-292 B.
void main() {
  const locales = [Locale('en'), Locale('zh')];
  final en = lookupAppLocalizations(const Locale('en'));
  final zh = lookupAppLocalizations(const Locale('zh'));

  Map<String, Object?> def(String name, [String? title]) => {
    'name': name,
    'title': ?title,
    'description': 'Does $name for the user, with care.',
    'inputSchema': {
      'type': 'object',
      'properties': {
        'query': {'type': 'string', 'description': 'What to $name.'},
      },
    },
  };

  group('notice texts', () {
    test('UNC-311 A: the MCP save and delete notices say what to do, in the '
        "search keys' form", () {
      expect(
        en.mcpSettingsSaveFailed,
        'Could not save the server. Please try again.',
      );
      expect(
        en.mcpSettingsDeleteFailed,
        'Could not delete the server. Please try again.',
      );
      expect(zh.mcpSettingsSaveFailed, '无法保存服务器，请重试。');
      expect(zh.mcpSettingsDeleteFailed, '无法删除服务器，请重试。');
    });

    test('REG-263-12 A: Replace, the address review and its hint name MCP '
        'servers', () {
      expect(
        en.backupReplaceDescription,
        startsWith(
          'Replace selected providers, models, MCP servers, tags, agents, '
          'skills and included tool history.',
        ),
      );
      expect(
        en.backupNeedsOkTitle,
        'Review provider and MCP server addresses before finishing',
      );
      expect(
        en.backupDestinationHint,
        contains(
          'Tick only the changes, new providers or new MCP servers you '
          'trust.',
        ),
      );
      expect(zh.backupReplaceDescription, startsWith('替换所选服务商、模型、MCP 服务器、标签'));
      expect(zh.backupNeedsOkTitle, '完成恢复前请确认服务商和 MCP 服务器地址');
      expect(
        zh.backupDestinationHint,
        contains('请仅勾选你信任的地址变更、新增服务商或新增 MCP 服务器。'),
      );
    });

    // Settings → Network follows since the proxy's password shares the
    // store (owner, 2026-11-28, DATA-64.1 A), and Weather's Air quality
    // card since the WAQI token does (owner, 2026-12-01, WEATHER-TOKEN.1 A).
    test('REG-263-15 A: the Linux key notices name Settings → MCP servers, '
        'the first page named still Providers & models', () {
      expect(
        en.keyStoreReenterKey,
        endsWith(
          'Enter it again in Settings → Providers & models, Settings → Web '
          "access, Settings → MCP servers, Settings → Network or Weather's "
          'Air quality card.',
        ),
      );
      expect(
        en.keyStoreHardwareChanged,
        contains(
          're-enter your API keys in Settings → Providers & models, '
          'Settings → Web access and Settings → MCP servers,',
        ),
      );
      expect(
        zh.keyStoreReenterKey,
        endsWith(
          '请在“设置 → 服务商与模型”“设置 → 联网访问”“设置 → MCP 服务器”“设置 → 网络”'
          '或“天气”的“空气质量”卡片中重新输入。',
        ),
      );
      expect(zh.keyStoreHardwareChanged, contains('“设置 → MCP 服务器”'));
    });
  });

  group('REG-263-3 B: a missing MCP server reads by the end of its id', () {
    testWidgets('in the settings diff, two missing servers read apart', (
      tester,
    ) async {
      for (final l10n in [en, zh]) {
        final text = agentSettingsDiffText(
          l10n,
          const AgentSettings(
            tools: {'mcp:3f0a-1b2c-7d10': true, 'mcp:9e41-a3f2': false},
          ),
          toolServers: const {},
        );
        expect(text, contains(l10n.mcpAgentServerUnknown('7d10')));
        expect(text, contains(l10n.mcpAgentServerUnknown('a3f2')));
      }
      expect(en.mcpAgentServerUnknown('7d10'), 'MCP server · 7d10');
      expect(zh.mcpAgentServerUnknown('7d10'), 'MCP 服务器 · 7d10');
      // An id of 4 characters or fewer is shown whole.
      expect(agentToolLabel(en, 'mcp:ab'), 'MCP server · ab');
    });

    testWidgets('the editor uses the same label for each missing server', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      final agent = await tester.runAsync(() async {
        c.listen(mcpServersProvider, (_, _) {});
        await c.read(mcpServersProvider.future);
        // A missing server's row waits for the names servers deleted here
        // had (REG-276.2).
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
                settings: AgentSettings(
                  tools: {'mcp:3f0a-1b2c-7d10': true, 'mcp:9e41-a3f2': true},
                ),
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
      expect(find.text('MCP server · 7d10'), findsOneWidget);
      expect(find.text('MCP server · a3f2'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        c.dispose();
        await db.close();
      });
    });
  });

  group('REG-263-4 A: the size box counts only the MCP tools a message '
      'offers', () {
    late AppDatabase db;
    late ProviderContainer c;
    late _Keys keys;
    final fakes = <FakeMcpServer>[];
    final previous = HttpOverrides.current;
    setUp(() {
      // The fake servers are real sockets on 127.0.0.1.
      HttpOverrides.global = null;
      db = AppDatabase(NativeDatabase.memory());
      keys = _Keys();
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(keys),
        ],
      );
    });
    tearDown(() async {
      HttpOverrides.global = previous;
      c.dispose();
      for (final f in fakes) {
        await f.close();
      }
      fakes.clear();
      await db.close();
    });

    int tokensOf(Iterable<Map<String, Object?>> defs) => defs.fold(
      0,
      (sum, d) =>
          sum +
          TokenEstimate.of(
            jsonEncode({
              'name': d['name'],
              'description': d['description'],
              'parameters': d['inputSchema'],
            }),
          ),
    );

    String fmt(int n) =>
        n.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+$)'), (_) => ',');

    McpServerConfig server(
      String id,
      String title,
      List<Map<String, Object?>> defs, {
      Set<String> changed = const {},
    }) {
      final policy = {
        for (final d in defs)
          d['name']! as String: McpToolInfo.fromJson(d)!.policy(on: true),
      };
      return McpServerConfig(
        id: id,
        title: title,
        url: 'https://$id.invalid/mcp',
        toolPolicy: policy,
        createdAt: DateTime(2026, 1, 1, 0, id.codeUnitAt(0)),
        status: McpServerStatus(
          checkedAt: DateTime(2026, 2),
          listedHashes: {
            for (final MapEntry(:key, :value) in policy.entries)
              key: changed.contains(key) ? 'new-$key' : value.hash,
          },
        ),
      );
    }

    Future<Agent?> seed(
      WidgetTester tester,
      List<McpServerConfig> servers, {
      required String? modelRef,
    }) => tester.runAsync(() async {
      final providers = c.read(providerRepoProvider);
      await providers.upsertProvider(
        const ent.Provider(
          id: 'p1',
          name: 'Acme AI',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://api.acme.test/v1',
          keyRef: 'p1.key',
        ),
      );
      await providers.upsertModel(
        const ent.Model(
          id: 'chat',
          providerId: 'p1',
          apiName: 'acme-chat',
          displayName: 'Acme Chat',
          caps: ent.ModelCapabilities(contextWindow: 32000),
        ),
      );
      await providers.upsertModel(
        const ent.Model(
          id: 'pro',
          providerId: 'p1',
          apiName: 'acme-pro',
          displayName: 'Acme Pro',
          caps: ent.ModelCapabilities(contextWindow: 128000, tools: true),
        ),
      );
      for (final s in servers) {
        await c.read(mcpServerRepoProvider).upsert(s);
      }
      c.listen(mcpServersProvider, (_, _) {});
      await c.read(mcpServersProvider.future);
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
      return c
          .read(agentLoaderProvider)
          .saveAgent(
            Agent(
              id: 'a',
              name: 'A',
              surface: AgentSurface.chat,
              systemPrompt: 'Take notes.',
              modelRef: modelRef,
              settings: AgentSettings(
                tools: {for (final s in servers) AgentToolIds.mcp(s.id): true},
              ),
            ),
          );
    });

    Future<void> pump(WidgetTester tester, Agent? agent) async {
      tester.view.physicalSize = const Size(1000, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(c, AgentEditorScreen(agent: agent)),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('a pinned model that takes no tools shows no MCP lines', (
      tester,
    ) async {
      final docs = [for (var i = 0; i < 6; i++) def('docs_$i')];
      final agent = await seed(tester, [
        server('d', 'Docs', docs),
      ], modelRef: 'p1/chat');
      await pump(tester, agent);
      final system = TokenEstimate.of(
        AgentComposer.systemText(agent!, const []),
      );
      expect(find.textContaining('Docs tools: ~'), findsNothing);
      expect(find.text(en.agentSizeExplainMcp), findsNothing);
      expect(find.text(en.agentSizeExplain), findsOneWidget);
      expect(find.text(en.agentSizeEveryMessage(fmt(system))), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('offered tools count as Chat picks them: on, unchanged, the '
        "first 40 in the servers' order", (tester) async {
      final github = [for (var i = 0; i < 30; i++) def('gh_$i')];
      final docs = [def('docs_a'), def('docs_b')];
      final linear = [for (var i = 0; i < 12; i++) def('lin_$i')];
      final servers = [
        server('a', 'GitHub', github),
        server('b', 'Docs', docs, changed: {'docs_b'}),
        server('c', 'Linear', linear),
      ];
      final agent = await seed(tester, servers, modelRef: 'p1/pro');
      await pump(tester, agent);
      // The shared helper, as the chat's Tools sheet counts.
      expect(mcpOfferedTools(servers[1]).map((e) => e.key), ['docs_a']);
      final expected = {
        'GitHub': tokensOf(github),
        'Docs': tokensOf(docs.take(1)),
        'Linear': tokensOf(linear.take(9)),
      };
      for (final MapEntry(:key, :value) in expected.entries) {
        expect(
          find.text(en.mcpAgentServerTokens(key, fmt(value))),
          findsOneWidget,
          reason: key,
        );
      }
      final system = TokenEstimate.of(
        AgentComposer.systemText(agent!, const []),
      );
      final total = system + expected.values.fold<int>(0, (a, b) => a + b);
      expect(find.text(en.agentSizeEveryMessage(fmt(total))), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('with no pinned model the tools still count', (tester) async {
      final agent = await seed(tester, [
        server('d', 'Docs', [def('docs_a')]),
      ], modelRef: null);
      await pump(tester, agent);
      expect(
        find.text(
          en.mcpAgentServerTokens('Docs', fmt(tokensOf([def('docs_a')]))),
        ),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    });

    /// What a Chat turn offers per server title, by the real service.
    Future<Map<String, List<String>>> chatOffers(
      WidgetTester tester,
      List<String> ids,
    ) async => (await tester.runAsync(() async {
      final service = McpServerService(repo: McpServerRepo(db), keys: keys);
      final turn = await mcpTurnTools(service, ids);
      service.dispose();
      // The listing's status (its list order) is saved after the turn.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final out = <String, List<String>>{};
      for (final t in turn.tools) {
        (out[t.serverTitle] ??= []).add(t.name.split('__').last);
      }
      return out;
    }))!;

    Future<FakeMcpServer> serve(
      WidgetTester tester,
      List<Map<String, Object?>> tools,
    ) async {
      final fake = (await tester.runAsync(
        () => FakeMcpServer.start(modernHandler(tools: tools)),
      ))!;
      fakes.add(fake);
      return fake;
    }

    /// [defs] on, in [policyOrder], at [url]; nothing listed yet.
    McpServerConfig saved(
      String id,
      String title,
      String url,
      Map<String, Map<String, Object?>> defs, {
      required List<String> policyOrder,
      McpAuthKind auth = McpAuthKind.none,
    }) => McpServerConfig(
      id: id,
      title: title,
      url: url,
      authKind: auth,
      toolPolicy: {
        for (final n in policyOrder)
          n: McpToolInfo.fromJson(defs[n]!)!.policy(on: true),
      },
      createdAt: DateTime(2026, 1, 1, 0, id.codeUnitAt(0)),
    );

    Map<String, Object?> long(String name, int words) => fakeTool(
      name,
      description: List.filled(words, 'Does $name for the user.').join(' '),
    );

    testWidgets("within a server, tools count in the server's list order, so "
        'the 40-cut falls where Chat cuts', (tester) async {
      final a = {for (var i = 0; i < 38; i++) 'a$i': long('a$i', 4)};
      final b = {
        'bx': long('bx', 4),
        'bnew': long('bnew', 40),
        'by': long('by', 4),
      };
      final fa = await serve(tester, a.values.toList());
      final fb = await serve(tester, [b['bx']!, b['bnew']!, b['by']!]);
      final agent = await seed(tester, [
        saved('a', 'Alpha', fa.url, a, policyOrder: a.keys.toList()),
        // bnew turned on after a Refresh: the saved choices end with it.
        saved('b', 'Beta', fb.url, b, policyOrder: ['bx', 'by', 'bnew']),
      ], modelRef: 'p1/pro');
      final chat = await chatOffers(tester, ['a', 'b']);
      expect(chat['Beta'], ['bx', 'bnew']);
      await pump(tester, agent);
      expect(
        find.text(
          en.mcpAgentServerTokens(
            'Beta',
            fmt(tokensOf([b['bx']!, b['bnew']!])),
          ),
        ),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a server whose saved key is missing counts nothing and takes '
        'none of the 40, as Chat offers it none', (tester) async {
      final k = {for (var i = 0; i < 40; i++) 'k$i': long('k$i', 4)};
      final z = {'z1': long('z1', 4)};
      final fk = await serve(tester, k.values.toList());
      final fz = await serve(tester, z.values.toList());
      final agent = await seed(tester, [
        saved(
          'k',
          'Keyed',
          fk.url,
          k,
          policyOrder: k.keys.toList(),
          auth: McpAuthKind.bearer,
        ),
        saved('z', 'Zed', fz.url, z, policyOrder: ['z1']),
      ], modelRef: 'p1/pro');
      final chat = await chatOffers(tester, ['k', 'z']);
      expect(chat, {
        'Zed': ['z1'],
      });
      await pump(tester, agent);
      expect(find.textContaining('Keyed tools'), findsNothing);
      expect(
        find.text(en.mcpAgentServerTokens('Zed', fmt(tokensOf(z.values)))),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('MCP pages', () {
    late AppDatabase db;
    late McpServerRepo repo;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = McpServerRepo(db);
    });
    tearDown(() => db.close());

    Future<void> pumpApp(
      WidgetTester tester, {
      required Locale locale,
      String location = McpServersScreen.route,
      Size size = const Size(390, 844),
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(_Keys()),
        ],
      );
      addTearDown(container.dispose);
      final router = GoRouter(
        initialLocation: location,
        routes: [
          GoRoute(
            path: McpServersScreen.route,
            builder: (_, _) => const McpServersScreen(),
          ),
          GoRoute(
            path: '${McpServersScreen.route}/add',
            builder: (_, _) =>
                const McpServerSetupScreen(entryId: mcpCustomServerId),
          ),
          GoRoute(
            path: '${McpServersScreen.route}/add/:entry',
            builder: (_, s) =>
                McpServerSetupScreen(entryId: s.pathParameters['entry']!),
          ),
          GoRoute(
            path: '${McpServersScreen.route}/server/:id',
            builder: (_, s) =>
                McpServerDetailScreen(serverId: s.pathParameters['id']!),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            routerConfig: router,
            locale: locale,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ),
      );
      await settle(tester);
    }

    Future<void> finish(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 31));
      await settle(tester);
    }

    double left(WidgetTester tester, Finder f) => tester.getTopLeft(f).dx;

    for (final locale in locales) {
      final l = lookupAppLocalizations(locale);

      // Import is of a shared server file since the owner's request 29
      // (2026-11-16).
      testWidgets('UNC-292 B: with nothing added, the library page lists the '
          'built-in servers: the search row, and Add server at the foot, '
          'which holds Import ($locale)', (tester) async {
        await pumpApp(tester, locale: locale);
        expect(find.byType(LibraryPage), findsOneWidget);
        // In the round Add server since the owner's 2026-11-21 request.
        expect(findTooltip(l.agentImport), findsNothing);
        expect(find.byType(AgentsSearchRow), findsOneWidget);
        // Context7 and GitHub are built in (owner, 2026-11-21).
        expect(find.text(l.mcpSettingsEmpty), findsNothing);
        expect(find.text('Context7'), findsOneWidget);
        expect(find.text('GitHub'), findsOneWidget);
        final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
        expect(scaffold.floatingActionButton, isNotNull);
        expect(
          find.descendant(
            of: find.byWidget(scaffold.floatingActionButton!),
            matching: findTooltip(l.mcpSettingsAdd),
          ),
          findsOneWidget,
        );
        await openNewButton(tester, l.mcpSettingsAdd);
        expect(findTooltip(l.agentImport), findsOneWidget);
        await finish(tester);
      });

      testWidgets('UNC-292 B: servers are bare rows under the search and the '
          'intro; the search filters them ($locale)', (tester) async {
        await tester.runAsync(() async {
          for (final (id, title) in [('d', 'Docs'), ('n', 'Notes')]) {
            await repo.upsert(
              McpServerConfig(
                id: id,
                title: title,
                url: 'https://$id.invalid/mcp',
                createdAt: DateTime(2026, 1, 1, 0, id.codeUnitAt(0)),
              ),
            );
          }
        });
        await pumpApp(tester, locale: locale);
        expect(find.byType(LibraryPage), findsOneWidget);
        final search = find.byType(AgentsSearchRow);
        expect(search, findsOneWidget);
        // Agents' 48 px field, inset 16 px.
        final field = find.descendant(
          of: search,
          matching: find.byType(TextField),
        );
        expect(left(tester, field), 16);
        final banner = find.byType(SettingsInfoBanner);
        expect(
          tester.getTopLeft(banner).dy,
          greaterThanOrEqualTo(tester.getBottomLeft(search).dy),
        );
        for (final name in ['Docs', 'Notes']) {
          expect(
            find.ancestor(
              of: find.text(name),
              matching: find.byType(SettingsCard),
            ),
            findsNothing,
            reason: name,
          );
        }
        await tester.enterText(field, 'note');
        await settle(tester);
        expect(find.text('Notes'), findsOneWidget);
        expect(find.text('Docs'), findsNothing);
        await tester.enterText(field, 'zzz');
        await settle(tester);
        expect(find.text(l.historyNoMatches), findsOneWidget);
        expect(find.text(l.mcpChatNoMatches), findsNothing);
        await finish(tester);
      });

      testWidgets("REG-263-5-6 A: Review's label starts on the tool's name "
          '($locale)', (tester) async {
        final tool = def('search', 'Search');
        await tester.runAsync(
          () => repo.upsert(
            McpServerConfig(
              id: 'mcp-1',
              title: 'Docs',
              url: 'https://docs.invalid/mcp',
              toolPolicy: {
                'search': McpToolPolicy(
                  on: true,
                  hash: 'old',
                  definition: tool,
                ),
              },
              createdAt: DateTime(2026),
              status: McpServerStatus(
                checkedAt: DateTime(2026, 2),
                listedHashes: {
                  'search': McpToolInfo.fromJson(tool)!.definitionHash,
                },
              ),
            ),
          ),
        );
        await pumpApp(
          tester,
          locale: locale,
          location: '${McpServersScreen.route}/server/mcp-1',
        );
        final review = find.text(l.mcpSettingsReview);
        await tester.ensureVisible(review);
        await tester.pumpAndSettle();
        expect(left(tester, review), left(tester, find.text('Search')));
        expect(left(tester, review), 40);
        await finish(tester);
      });

      testWidgets('REG-263-5-6 A: "Use API key in the URL" starts on the red '
          'line above ($locale)', (tester) async {
        await pumpApp(
          tester,
          locale: locale,
          location: '${McpServersScreen.route}/add/custom',
        );
        await tester.enterText(
          find.widgetWithText(TextField, l.mcpSettingsName),
          'Query server',
        );
        await tester.enterText(
          find.widgetWithText(TextField, l.mcpSettingsUrl),
          'https://q.invalid/mcp?apiKey=secret',
        );
        await tester.pump();
        await tester.ensureVisible(find.text(l.mcpSettingsConnect));
        await tester.tap(find.text(l.mcpSettingsConnect));
        await settle(tester);
        final error = find.text(l.mcpSettingsErrorUrlQuery);
        expect(error, findsOneWidget);
        final button = find.text(l.mcpSettingsUseUrlKey);
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        expect(left(tester, button), left(tester, error));
        expect(left(tester, button), 24);
        await finish(tester);
      });

      for (final entry in ['context7', 'github']) {
        testWidgets("REG-263-5-6 A: $entry's get-a-key link's icon starts on "
            'the help text ($locale)', (tester) async {
          await pumpApp(
            tester,
            locale: locale,
            location: '${McpServersScreen.route}/add/$entry',
          );
          final help = find.text(
            entry == 'context7'
                ? l.mcpSettingsContext7Help
                : l.mcpSettingsGitHubTokenHelp(mcpGitHub.host),
          );
          expect(help, findsOneWidget);
          final icon = find.byIcon(AppIcons.externalLink);
          expect(icon, findsOneWidget);
          expect(left(tester, icon), left(tester, help));
          expect(left(tester, icon), 40);
          await finish(tester);
        });
      }
    }
  });
}

class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  @override
  Future<void> write(String keyRef, String secret) async =>
      values[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async => values[keyRef];
  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}
