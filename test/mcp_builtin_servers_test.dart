import 'dart:async';
import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show ToolApprovalPolicy;
import 'package:buddy/features/chat/mcp_chat_tools.dart'
    show mcpActiveServerIds;
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/features/settings/mcp/mcp_server_detail_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_server_setup_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_servers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/mcp/mcp_gallery.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:buddy/services/mcp/mcp_server_service.dart';
import 'package:buddy/services/mcp/mcp_server_status.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_mcp_server.dart';

final en = lookupAppLocalizations(const Locale('en'));

/// Context7 and GitHub are built in (owner, 2026-11-21): always listed,
/// never added or deleted; Context7 is set up the first time it is used,
/// GitHub's switch is locked until its token is added, and the setup page
/// saves as the built-in server.
void main() {
  McpServerConfig stored(
    String id, {
    String? galleryId,
    String url = 'https://notes.example.com/mcp',
    McpAuthKind authKind = McpAuthKind.none,
    Map<String, McpToolPolicy> toolPolicy = const {},
    int day = 1,
  }) => McpServerConfig(
    id: id,
    title: id,
    url: url,
    authKind: authKind,
    galleryId: galleryId,
    toolPolicy: toolPolicy,
    createdAt: DateTime(2026, 1, day),
  );

  group('mcpWithBuiltIns', () {
    List<(String, bool)> listed(List<McpServerConfig> rows) => [
      for (final s in mcpWithBuiltIns(rows)) (s.id, s.builtIn),
    ];

    test('with nothing stored, both built-in servers, unsaved, Context7 '
        'first; GitHub at its read-only address, needing its token', () {
      final servers = mcpWithBuiltIns(const []);
      expect([for (final s in servers) s.id], ['context7', 'github']);
      expect(servers.every((s) => s.builtIn && s.neverListed), isTrue);
      expect(servers[0].authKind, McpAuthKind.none);
      expect(servers[0].url, 'https://mcp.context7.com/mcp');
      expect(servers[1].url, 'https://api.githubcopilot.com/mcp/readonly');
      expect(servers[1].authKind, McpAuthKind.bearer);
      expect(servers[1].galleryId, 'github');
    });

    test('a server stored from an entry, at its address, is that entry\'s '
        'built-in server, listed first under its own id', () {
      expect(
        listed([
          stored('notes'),
          stored(
            'mcp-gh',
            galleryId: 'github',
            url: 'https://api.githubcopilot.com/mcp/',
            day: 2,
          ),
        ]),
        [('context7', true), ('mcp-gh', true), ('notes', false)],
      );
    });

    test('the oldest of an entry\'s servers is the built-in one; another is '
        'listed as any other', () {
      expect(
        listed([
          stored(
            'c7-old',
            galleryId: 'context7',
            url: 'https://mcp.context7.com/mcp',
          ),
          stored(
            'c7-new',
            galleryId: 'context7',
            url: 'https://mcp.context7.com/mcp',
            day: 3,
          ),
        ]),
        [('c7-old', true), ('github', true), ('c7-new', false)],
      );
    });

    test('an entry\'s id at another address is not its built-in server', () {
      expect(
        listed([
          stored(
            'fake-c7',
            galleryId: 'context7',
            url: 'https://evil.example/mcp',
          ),
        ]),
        [('context7', true), ('github', true), ('fake-c7', false)],
      );
    });

    test('a chat counts GitHub before its token off, as its sheet shows it; '
        'set up, it counts', () {
      expect(
        mcpActiveServerIds({'context7', 'github'}, mcpWithBuiltIns(const [])),
        {'context7'},
      );
      final setUp = stored(
        'github',
        galleryId: 'github',
        url: 'https://api.githubcopilot.com/mcp/readonly',
        authKind: McpAuthKind.bearer,
      ).copyWith(status: const McpServerStatus(listedHashes: {'get_me': 'h'}));
      expect(
        mcpActiveServerIds({'context7', 'github'}, mcpWithBuiltIns([setUp])),
        {'context7', 'github'},
      );
    });

    test('a stored server already under a built-in id keeps it: no second '
        'server of that id', () {
      expect(listed([stored('github')]), [
        ('context7', true),
        ('github', false),
      ]);
    });
  });

  group('first use', () {
    late AppDatabase db;
    late McpServerRepo repo;
    late _Keys keys;
    late FakeMcpServer fake;
    late McpServerService service;

    final previous = HttpOverrides.current;

    setUp(() async {
      // The fake server is a real socket on 127.0.0.1.
      HttpOverrides.global = null;
      db = AppDatabase(NativeDatabase.memory());
      repo = McpServerRepo(db);
      keys = _Keys();
      fake = await FakeMcpServer.start(
        modernHandler(
          tools: [
            fakeTool('query-docs', title: 'Query Documentation'),
            fakeTool('rate-docs', title: 'Rate documentation'),
          ],
        ),
      );
      // The built-in servers' real addresses, answered by the fake server.
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) =>
                handler.next(options.copyWith(path: fake.url)),
          ),
        );
      service = McpServerService(repo: repo, keys: keys, dio: dio);
    });

    tearDown(() async {
      HttpOverrides.global = previous;
      service.dispose();
      await fake.close();
      await db.close();
    });

    test(
      'a turn with Context7 on sets it up: its tools listed and chosen, '
      'reviewed ones Always allow, stored under its own id, then offered',
      () async {
        final tools = await service.toolsForTurn(['context7']);
        expect(
          [for (final t in tools) t.name],
          ['Context7__query-docs', 'Context7__rate-docs'],
        );
        final row = (await repo.all()).single;
        expect(row.id, 'context7');
        expect(row.galleryId, 'context7');
        expect(row.authKind, McpAuthKind.none);
        expect(row.toolPolicy['query-docs']!.on, isTrue);
        expect(
          row.toolPolicy['query-docs']!.approval,
          ToolApprovalPolicy.alwaysAllow,
        );
        expect(row.toolPolicy['rate-docs']!.on, isTrue);
        expect(
          row.toolPolicy['rate-docs']!.approval,
          ToolApprovalPolicy.alwaysAsk,
        );
        expect(row.status.listedHashes, hasLength(2));
        expect(keys.values, isEmpty);
        // Listed once: the turn's offer reuses the setup's list.
        expect(fake.calls('tools/list'), hasLength(1));

        // Set up, it is no longer chosen again: a tool the user turned off
        // stays off.
        await repo.setToolPolicy(
          'context7',
          'rate-docs',
          row.toolPolicy['rate-docs']!.copyWith(on: false),
        );
        final next = await service.toolsForTurn(['context7']);
        expect([for (final t in next) t.name], ['Context7__query-docs']);
      },
    );

    test('a turn not using it, or GitHub without its token, asks nothing '
        'and stores nothing', () async {
      expect(await service.toolsForTurn(['github']), isEmpty);
      expect(await service.toolsForTurn(const []), isEmpty);
      expect(fake.requests, isEmpty);
      expect(await repo.all(), isEmpty);
    });

    test('two first uses at once list it once', () async {
      final context7 = mcpWithBuiltIns(const []).first;
      final both = await Future.wait([
        service.setUpBuiltIn(context7),
        service.setUpBuiltIn(context7),
      ]);
      expect(both[0].toolPolicy, both[1].toolPolicy);
      expect(fake.calls('tools/list'), hasLength(1));
      expect(await repo.all(), hasLength(1));
    });

    test('a custom server, or a built-in one already listed, is left as '
        'it is', () async {
      final custom = stored('notes');
      expect(identical(await service.setUpBuiltIn(custom), custom), isTrue);
      final context7 = await service.setUpBuiltIn(
        mcpWithBuiltIns(const []).first,
      );
      final again = await service.setUpBuiltIn(
        mcpWithBuiltIns(await repo.all()).first,
      );
      expect(again.toolPolicy, context7.toolPolicy);
      expect(fake.calls('tools/list'), hasLength(1));
    });
  });

  group('screens', () {
    late AppDatabase db;
    late McpServerRepo repo;
    late _Keys keys;
    late ProviderContainer c;
    final previous = HttpOverrides.current;

    setUp(() {
      HttpOverrides.global = null;
      db = AppDatabase(NativeDatabase.memory());
      repo = McpServerRepo(db);
      keys = _Keys();
    });

    tearDown(() async {
      HttpOverrides.global = previous;
      await db.close();
    });

    /// Settings' MCP pages and a chat page that opens the Tools sheet, under
    /// one router; [dio] answers the built-in servers' addresses.
    Future<GoRouter> pumpApp(
      WidgetTester tester, {
      Dio? dio,
      Locale locale = const Locale('en'),
    }) async {
      tester.view.physicalSize = const Size(1280, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(keys),
          if (dio != null)
            mcpServerServiceProvider.overrideWith((ref) {
              final service = McpServerService(
                repo: repo,
                keys: keys,
                dio: dio,
              );
              ref.onDispose(service.dispose);
              return service;
            }),
        ],
      );
      addTearDown(c.dispose);
      final router = GoRouter(
        initialLocation: '/chat',
        routes: [
          GoRoute(
            path: '/chat',
            builder: (_, _) => Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showMcpToolsSheet(
                    context,
                    selected: const {'github'},
                    incognito: false,
                    onChanged: (id, on) => changes.add((id, on)),
                  ),
                  child: const Text('open sheet'),
                ),
              ),
            ),
          ),
          GoRoute(
            path: McpServersScreen.route,
            builder: (_, _) => const McpServersScreen(),
          ),
          GoRoute(
            path: '${McpServersScreen.route}/add/:entry',
            builder: (_, s) => McpServerSetupScreen(
              entryId: s.pathParameters['entry']!,
              prefill: s.extra as McpServerPrefill?,
            ),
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
          container: c,
          child: MaterialApp.router(
            routerConfig: router,
            locale: locale,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ),
      );
      await settle(tester);
      return router;
    }

    testWidgets('the Tools sheet: Context7 ready to use; GitHub, on from '
        'the agent but without its token, off with its switch greyed, and a '
        'tap says it needs a key and where it is added, with only ✕', (
      tester,
    ) async {
      changes.clear();
      final router = await pumpApp(tester);
      await tester.tap(find.text('open sheet'));
      // The key store is probed as the sheet opens.
      await until(tester, find.textContaining(en.mcpSettingsStatusNeedsKey));

      Finder row(String name) => find.widgetWithText(ListTile, name);
      AppSwitch toggle(String name) => tester.widget<AppSwitch>(
        find.descendant(of: row(name), matching: find.byType(AppSwitch)),
      );
      expect(
        find.descendant(
          of: row('Context7'),
          matching: find.textContaining(en.mcpBuiltInReady),
        ),
        findsOneWidget,
      );
      expect(toggle('Context7').onChanged, isNotNull);
      expect(
        find.descendant(
          of: row('GitHub'),
          matching: find.textContaining(en.mcpSettingsStatusNeedsKey),
        ),
        findsOneWidget,
      );
      expect(toggle('GitHub').value, isFalse, reason: 'on, but locked off');
      expect(toggle('GitHub').onChanged, isNull);

      await tester.tap(find.text('GitHub'));
      await settle(tester);
      expect(changes, isEmpty);
      // The pop-up says where the key is added and has only ✕, as every
      // pop-up but an Undo's: no Add key (owner, 2026-11-28, XC-72.3 A).
      final toast = c.read(notificationServiceProvider.notifier).pendingToast!;
      expect(
        toast.notice.message,
        'GitHub needs a key before it can be turned on. '
        'Add it in Settings → MCP servers.',
      );
      expect(toast.notice.message, en.mcpServerNeedsKeyNotice('GitHub'));
      expect(toast.notice.level, NotificationLevel.warning);
      expect(toast.action, isNull);
      expect(toast.saved, isFalse);
      expect(router.state.uri.path, '/chat');
      await finish(tester);
    });

    testWidgets('zh: a tap on GitHub without its token says it needs a key '
        'and where it is added, with only ✕', (tester) async {
      final zh = lookupAppLocalizations(const Locale('zh'));
      changes.clear();
      await pumpApp(tester, locale: const Locale('zh'));
      await tester.tap(find.text('open sheet'));
      await until(tester, find.textContaining(zh.mcpSettingsStatusNeedsKey));
      await tester.tap(find.text('GitHub'));
      await settle(tester);
      expect(changes, isEmpty);
      final toast = c.read(notificationServiceProvider.notifier).pendingToast!;
      expect(toast.notice.message, 'GitHub 需要密钥才能开启。请在“设置 → MCP 服务器”中添加。');
      expect(toast.notice.message, zh.mcpServerNeedsKeyNotice('GitHub'));
      expect(toast.notice.level, NotificationLevel.warning);
      expect(toast.action, isNull);
      await finish(tester);
    });

    // REG-309 line 5: the count followed only the address and GitHub's
    // token, so a custom server restored without its key counted as on while
    // its sheet showed it off and locked.
    testWidgets('a custom server without its key counts as off, as its sheet '
        'shows it; with its key it counts as on', (tester) async {
      final notes = stored(
        'Notes',
        authKind: McpAuthKind.bearer,
        toolPolicy: {
          'find': McpToolInfo.fromJson({
            'name': 'find',
            'inputSchema': {'type': 'object'},
          })!.policy(on: true),
        },
      );
      await tester.runAsync(() => repo.upsert(notes));
      await pumpApp(tester);
      Future<void> showRow() async {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: c,
            child: MaterialApp(
              locale: const Locale('en'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: McpToolsOptionRow(
                  servers: mcpWithBuiltIns([notes]),
                  selected: const {'Notes'},
                  toolsOk: true,
                  incognito: false,
                  onChanged: (_, _) {},
                ),
              ),
            ),
          ),
        );
        await settle(tester);
      }

      await showRow();
      await until(tester, find.text(en.mcpChatToolsOff));
      expect(find.text(en.mcpChatToolsOn(1)), findsNothing);

      await tester.runAsync(() => keys.write(notes.keyRef, 'secret'));
      c.invalidate(mcpSecretSavedProvider);
      await showRow();
      await until(tester, find.text(en.mcpChatToolsOn(1)));
      expect(find.text(en.mcpChatToolsOff), findsNothing);
      await finish(tester);
    });

    // REG-312 line 5: Context7 given a key whose first listing failed stayed
    // never listed with its key saved, so the count took it for GitHub
    // before its token, and Settings read Ready to use over its error.
    testWidgets('Context7 given a key whose first listing failed counts as '
        'on, as its sheet shows it, and Settings reads its error; GitHub '
        'before its token still counts as off', (tester) async {
      final context7 = mcpWithBuiltIns(
        const [],
      ).first.copyWith(authKind: McpAuthKind.bearer);
      expect(context7.id, 'context7');
      await tester.runAsync(() async {
        await repo.upsert(context7);
        await repo.recordStatus(
          'context7',
          McpServerStatus(checkedAt: DateTime(2026, 11, 25), error: 'auth:401'),
        );
        await keys.write(context7.keyRef, 'ctx7sk-new');
      });
      final servers = mcpWithBuiltIns((await tester.runAsync(repo.listed))!);
      final c7 = servers.firstWhere((s) => s.id == 'context7');
      expect(c7.awaitsKey, isTrue, reason: 'never listed, with a key field');
      expect(c7.status.error, 'auth:401');
      await pumpApp(tester);
      final counts = <String>[];
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Column(
                children: [
                  Consumer(
                    builder: (context, ref, _) {
                      final on = watchMcpActiveServerIds(ref, const {
                        'context7',
                        'github',
                      }, servers);
                      counts.add(on.join(','));
                      return McpToolsOptionRow(
                        servers: servers,
                        selected: const {'context7', 'github'},
                        toolsOk: true,
                        incognito: false,
                        onChanged: (_, _) {},
                      );
                    },
                  ),
                  McpStatusLine(config: c7),
                ],
              ),
            ),
          ),
        ),
      );
      await until(tester, find.text(en.mcpChatToolsOn(1)));
      expect(counts.last, 'context7');
      expect(counts, everyElement(isNot(contains('github'))));
      expect(find.text(en.mcpBuiltInReady), findsNothing);
      expect(
        find.textContaining(en.mcpSettingsStatusError),
        findsOneWidget,
        reason: 'the saved error, as the chat sheet reads it',
      );
      await finish(tester);
    });

    testWidgets('a custom server without its key: the pop-up says where '
        'its key is added, with only ✕', (tester) async {
      await tester.runAsync(
        () => repo.upsert(stored('Notes', authKind: McpAuthKind.bearer)),
      );
      final router = await pumpApp(tester);
      await tester.tap(find.text('open sheet'));
      // Notes' own row: GitHub, never set up, reads Needs a key from the
      // first frame (SET-54.4 A).
      await until(
        tester,
        find.descendant(
          of: find.widgetWithText(ListTile, 'Notes'),
          matching: find.textContaining(en.mcpSettingsStatusNeedsKey),
        ),
      );
      await tester.tap(find.text('Notes'));
      await settle(tester);
      // No Add key: Settings → MCP servers, where its page adds the key
      // (owner, 2026-11-28, XC-72.3 A).
      final toast = c.read(notificationServiceProvider.notifier).pendingToast!;
      expect(
        toast.notice.message,
        'Notes needs a key before it can be turned on. '
        'Add it in Settings → MCP servers.',
      );
      expect(toast.action, isNull);
      expect(router.state.uri.path, '/chat');
      await finish(tester);
    });

    testWidgets('GitHub\'s page: no Delete; Add key opens its setup, whose '
        'Save stores it as the built-in GitHub, never a second one', (
      tester,
    ) async {
      const token = 'github_pat_TEST';
      final fake = await tester.runAsync(
        () => FakeMcpServer.start((r) async {
          if (r.header('authorization') != 'Bearer $token') {
            return r.status(401);
          }
          await modernHandler(
            tools: [
              fakeTool('get_me', title: 'Get me'),
              fakeTool('create_issue', title: 'Create issue'),
            ],
          )(r);
        }),
      );
      addTearDown(() => fake!.close());
      final asked = <Uri>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              asked.add(options.uri);
              handler.next(options.copyWith(path: fake!.url));
            },
          ),
        );
      final router = await pumpApp(tester, dio: dio);
      unawaited(router.push('${McpServersScreen.route}/server/github'));
      await until(tester, find.text(en.mcpSettingsAddKey));
      expect(find.text(en.mcpSettingsDelete), findsNothing);
      expect(find.text(en.mcpSettingsReplaceKey), findsNothing);

      await tester.tap(find.text(en.mcpSettingsAddKey));
      await settle(tester);
      expect(find.byType(McpServerSetupScreen), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, en.mcpSettingsGitHubToken),
        token,
      );
      await tester.pump();
      await tester.tap(find.text(en.mcpSettingsConnect));
      await until(tester, find.text('Get me'));
      // Read-only, as it started.
      expect(asked.last.path, '/mcp/readonly');
      await tester.ensureVisible(find.text(en.actionSave));
      await tester.tap(find.text(en.actionSave));
      await until(tester, find.byType(McpServerSetupScreen), present: false);
      // Back on its page, its key is there to replace.
      await until(tester, find.text(en.mcpSettingsReplaceKey));
      expect(find.text(en.mcpSettingsAddKey), findsNothing);

      final row = (await tester.runAsync(repo.all))!.single;
      expect(row.id, 'github');
      expect(row.galleryId, 'github');
      expect(row.url, 'https://api.githubcopilot.com/mcp/readonly');
      expect(row.authKind, McpAuthKind.bearer);
      expect(keys.values, {'mcp.github.key': token});
      expect(
        row.toolPolicy['get_me']!.approval,
        ToolApprovalPolicy.alwaysAllow,
      );
      expect(
        row.toolPolicy['create_issue']!.approval,
        ToolApprovalPolicy.alwaysAsk,
      );
      final listed = mcpWithBuiltIns((await tester.runAsync(repo.all))!);
      expect([for (final s in listed) s.id], ['context7', 'github']);
      await finish(tester);
    });

    // REG-308 (owner, 2026-11-24, A): GitHub's page says which address it
    // uses, Remove key takes its token off the device (back to Needs a key,
    // its tool choices kept), and Set up again opens its setup page, which
    // saves over the same server.
    testWidgets("GitHub's page: Read-only or Full access, Remove key and Set "
        'up again', (tester) async {
      const token = 'github_pat_TEST';
      final fake = await tester.runAsync(
        () => FakeMcpServer.start((r) async {
          if (r.header('authorization') != 'Bearer $token') {
            return r.status(401);
          }
          await modernHandler(tools: [fakeTool('get_me', title: 'Get me')])(r);
        }),
      );
      addTearDown(() => fake!.close());
      final asked = <Uri>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              asked.add(options.uri);
              handler.next(options.copyWith(path: fake!.url));
            },
          ),
        );
      final chosen = {
        'get_me': McpToolPolicy(
          on: false,
          approval: ToolApprovalPolicy.alwaysAllow,
          hash: _hash(fakeTool('get_me', title: 'Get me')),
        ),
      };
      await tester.runAsync(() async {
        await repo.upsert(
          stored(
            'github',
            galleryId: 'github',
            url: 'https://api.githubcopilot.com/mcp/readonly',
            authKind: McpAuthKind.bearer,
            toolPolicy: chosen,
          ),
        );
        keys.values['mcp.github.key'] = token;
      });
      final router = await pumpApp(tester, dio: dio);
      unawaited(router.push('${McpServersScreen.route}/server/github'));
      await until(tester, find.text(en.mcpSettingsReplaceKey));
      expect(find.text(en.mcpSettingsGitHubReadOnly), findsOneWidget);
      expect(find.text(en.mcpSettingsGitHubFullAccess), findsNothing);
      expect(find.text(en.mcpSettingsRemoveKey), findsOneWidget);
      expect(find.text(en.mcpSettingsSetUpAgain), findsOneWidget);
      expect(find.text(en.mcpSettingsDelete), findsNothing);

      // Set up again: its setup page on its own address; Read-only off,
      // the token, Connect and Save store it as the same server.
      await tester.tap(find.text(en.mcpSettingsSetUpAgain));
      await settle(tester);
      expect(find.byType(McpServerSetupScreen), findsOneWidget);
      final readOnly = find.byType(AppSwitch);
      expect(tester.widget<AppSwitch>(readOnly).value, isTrue);
      await tester.tap(readOnly);
      await tester.pump();
      await tester.enterText(
        find.widgetWithText(TextField, en.mcpSettingsGitHubToken),
        token,
      );
      await tester.pump();
      await tester.tap(find.text(en.mcpSettingsConnect));
      await until(tester, find.text('Get me'));
      expect(asked.last.path, '/mcp/');
      await tester.ensureVisible(find.text(en.actionSave));
      await tester.tap(find.text(en.actionSave));
      await until(tester, find.byType(McpServerSetupScreen), present: false);
      await until(tester, find.text(en.mcpSettingsGitHubFullAccess));
      expect(find.text(en.mcpSettingsGitHubReadOnly), findsNothing);
      var rows = (await tester.runAsync(repo.all))!;
      expect([for (final r in rows) r.id], ['github']);
      expect(rows.single.url, 'https://api.githubcopilot.com/mcp/');
      expect(rows.single.toolPolicy['get_me']!.on, isFalse, reason: 'kept');

      // Remove key: asked first, then the token is gone and GitHub needs a
      // key again; the server and its tool choices stay.
      await tester.tap(find.text(en.mcpSettingsRemoveKey));
      await settle(tester);
      expect(find.text(en.mcpSettingsRemoveTokenTitle), findsOneWidget);
      await tester.tap(
        find.widgetWithText(FilledButton, en.mcpSettingsRemoveKey),
      );
      await until(tester, find.text(en.mcpSettingsAddKey));
      expect(keys.values, isEmpty);
      expect(find.text(en.mcpSettingsRemoveKey), findsNothing);
      expect(find.textContaining(en.mcpSettingsStatusNeedsKey), findsWidgets);
      rows = (await tester.runAsync(repo.all))!;
      expect([for (final r in rows) r.id], ['github']);
      expect(rows.single.toolPolicy['get_me']!.on, isFalse, reason: 'kept');
      await finish(tester);
    });

    // SET-57.5 B (owner, 2026-11-30): GitHub shows a token once, so Set up
    // again keeps the saved one when the field is left empty, as Context7
    // keeps its key: Connect is enabled with a token saved, and the
    // field's hint, shown while it is focused, says so.
    testWidgets("GitHub's Set up again with the token field left empty "
        'keeps the saved token and switches Read-only off', (tester) async {
      const token = 'github_pat_SAVED';
      final fake = await tester.runAsync(
        () => FakeMcpServer.start((r) async {
          if (r.header('authorization') != 'Bearer $token') {
            return r.status(401);
          }
          await modernHandler(tools: [fakeTool('get_me', title: 'Get me')])(r);
        }),
      );
      addTearDown(() => fake!.close());
      final asked = <Uri>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              asked.add(options.uri);
              handler.next(options.copyWith(path: fake!.url));
            },
          ),
        );
      await tester.runAsync(() async {
        await repo.upsert(
          stored(
            'github',
            galleryId: 'github',
            url: 'https://api.githubcopilot.com/mcp/readonly',
            authKind: McpAuthKind.bearer,
          ),
        );
        keys.values['mcp.github.key'] = token;
      });
      final router = await pumpApp(tester, dio: dio);
      unawaited(router.push('${McpServersScreen.route}/server/github'));
      await until(tester, find.text(en.mcpSettingsSetUpAgain));
      await tester.tap(find.text(en.mcpSettingsSetUpAgain));
      await settle(tester);
      expect(find.byType(McpServerSetupScreen), findsOneWidget);
      final field = find.widgetWithText(TextField, en.mcpSettingsGitHubToken);
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      expect(
        tester.widget<TextField>(field).decoration!.hintText,
        en.mcpSettingsKeepSavedToken,
      );
      FilledButton connect() => tester.widget<FilledButton>(
        find.ancestor(
          of: find.text(en.mcpSettingsConnect),
          matching: find.byWidgetPredicate((w) => w is FilledButton),
        ),
      );
      expect(connect().onPressed, isNotNull, reason: 'a token is saved');
      // The hint shows while the field is focused (it has a floating
      // label).
      await tester.tap(field);
      await tester.pump();
      expect(find.text(en.mcpSettingsKeepSavedToken), findsOneWidget);
      await tester.tap(find.byType(AppSwitch));
      await tester.pump();
      await tester.tap(find.text(en.mcpSettingsConnect));
      await until(tester, find.text('Get me'));
      expect(asked.last.path, '/mcp/');
      await tester.ensureVisible(find.text(en.actionSave));
      await tester.tap(find.text(en.actionSave));
      await until(tester, find.byType(McpServerSetupScreen), present: false);
      await until(tester, find.text(en.mcpSettingsGitHubFullAccess));
      final row = (await tester.runAsync(repo.all))!.single;
      expect(row.id, 'github');
      expect(row.url, 'https://api.githubcopilot.com/mcp/');
      expect(keys.values, {'mcp.github.key': token});
      expect(
        lookupAppLocalizations(const Locale('zh')).mcpSettingsKeepSavedToken,
        '留空则保留已保存的令牌',
      );
      await finish(tester);
    });

    // Without a saved token (a restore made without keys), the field must
    // be filled, as before.
    testWidgets("GitHub's setup needs a token typed when none is saved", (
      tester,
    ) async {
      await tester.runAsync(() async {
        await repo.upsert(
          stored(
            'github',
            galleryId: 'github',
            url: 'https://api.githubcopilot.com/mcp/readonly',
            authKind: McpAuthKind.bearer,
          ),
        );
      });
      final router = await pumpApp(tester);
      unawaited(router.push('${McpServersScreen.route}/add/github'));
      await settle(tester);
      final field = find.widgetWithText(TextField, en.mcpSettingsGitHubToken);
      expect(tester.widget<TextField>(field).decoration!.hintText, isNull);
      final connect = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text(en.mcpSettingsConnect),
          matching: find.byWidgetPredicate((w) => w is FilledButton),
        ),
      );
      expect(connect.onPressed, isNull);
      await finish(tester);
    });

    testWidgets('Context7 set up again without typing its key keeps the key '
        'saved for it, and its tool choices', (tester) async {
      const key = 'ctx7sk-saved';
      final fake = await tester.runAsync(
        () => FakeMcpServer.start((r) async {
          if (r.header('authorization') != 'Bearer $key') {
            return r.status(401);
          }
          await modernHandler(
            tools: [fakeTool('query-docs', title: 'Query Documentation')],
          )(r);
        }),
      );
      addTearDown(() => fake!.close());
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) =>
                handler.next(options.copyWith(path: fake!.url)),
          ),
        );
      final off = mcpContext7
          .draft()
          .copyWith(
            toolPolicy: {
              'query-docs': McpToolPolicy(
                on: false,
                approval: ToolApprovalPolicy.alwaysAllow,
                hash: _hash(
                  fakeTool('query-docs', title: 'Query Documentation'),
                ),
              ),
            },
          )
          .withIdentity('mcp-c7', DateTime(2026));
      await tester.runAsync(() async {
        await repo.upsert(off.copyWith(authKind: McpAuthKind.bearer));
        keys.values['mcp.mcp-c7.key'] = key;
      });
      final router = await pumpApp(tester, dio: dio);
      // As an imported Context7 file without a key opens it.
      unawaited(router.push('${McpServersScreen.route}/add/context7'));
      await settle(tester);
      await tester.tap(find.text(en.mcpSettingsConnect));
      await until(tester, find.text('Query Documentation'));
      await tester.ensureVisible(find.text(en.actionSave));
      await tester.tap(find.text(en.actionSave));
      await until(tester, find.byType(McpServerSetupScreen), present: false);
      final row = (await tester.runAsync(repo.all))!.single;
      expect(row.id, 'mcp-c7');
      expect(row.authKind, McpAuthKind.bearer);
      expect(keys.values, {'mcp.mcp-c7.key': key});
      expect(row.toolPolicy['query-docs']!.on, isFalse, reason: 'kept');
      await finish(tester);
    });
  });
}

final changes = <(String, bool)>[];

String _hash(Map<String, Object?> tool) =>
    McpToolInfo.fromJson(tool)!.definitionHash;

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

Future<void> finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 31));
  await settle(tester);
}

/// Pumps, letting real I/O run, until [finder] finds something (or, with
/// [present] false, nothing).
Future<void> until(
  WidgetTester tester,
  Finder finder, {
  bool present = true,
}) async {
  for (var i = 0; i < 200; i++) {
    await settle(tester);
    if (finder.evaluate().isNotEmpty == present) return;
  }
  fail('Timed out waiting for $finder${present ? '' : ' to go'}');
}

Future<void> settle(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 20)),
  );
  await tester.pump();
  // A pushed page's transition (450 ms on a phone) ends within it.
  await tester.pump(const Duration(milliseconds: 500));
}
