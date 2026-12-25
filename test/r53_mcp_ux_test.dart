import 'dart:async';
import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/db/pre_migration_backup.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show SearchEntry, ToolStep;
import 'package:buddy/features/agents/agents_search_row.dart';
import 'package:buddy/features/agents/editor_back.dart';
import 'package:buddy/features/chat/mcp_chat_tools.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/features/settings/mcp/mcp_server_detail_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_server_setup_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_servers_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_widgets.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:buddy/services/mcp/mcp_server_service.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/searches_block.dart';
import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoPageTransition;
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'support/fake_mcp_server.dart';
import 'support/l10n_host.dart';
import 'support/speed_dial.dart';

final en = lookupAppLocalizations(const Locale('en'));

/// Owner, 2026-11-14 (r53): opening Settings › MCP servers, a server's page
/// or a chat's MCP servers sheet asks no server anything; Refresh tools, a
/// chat turn that needs the tools, and an expired list do. The last status
/// is saved with the server. Leaving Add server after Connect without Save
/// asks first.
void main() {
  late AppDatabase db;
  late _Keys keys;
  late McpServerRepo repo;
  late List<FakeMcpServer> servers;
  final previous = HttpOverrides.current;

  setUp(() {
    // The fake servers are real sockets on 127.0.0.1.
    HttpOverrides.global = null;
    db = AppDatabase(NativeDatabase.memory());
    keys = _Keys();
    repo = McpServerRepo(db);
    servers = [];
  });

  tearDown(() async {
    HttpOverrides.global = previous;
    for (final s in servers) {
      await s.close();
    }
    await db.close();
  });

  Future<FakeMcpServer> start(
    FutureOr<void> Function(FakeMcpRequest) handle,
  ) async {
    final server = await FakeMcpServer.start(handle);
    servers.add(server);
    return server;
  }

  ProviderContainer container({Dio? dio}) {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(keys),
        if (dio != null)
          mcpServerServiceProvider.overrideWith((ref) {
            final service = McpServerService(repo: repo, keys: keys, dio: dio);
            ref.onDispose(service.dispose);
            return service;
          }),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  /// Settings' MCP pages under their own router, starting at the list.
  Future<void> pumpPages(
    WidgetTester tester, {
    ProviderContainer? scope,
    Dio? dio,
  }) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // Material pages, as the app's router pushes Settings pages on phones:
    // the theme's transitions, the iOS back swipe included.
    MaterialPage<void> page(GoRouterState s, Widget child) =>
        MaterialPage<void>(key: s.pageKey, child: child);
    final router = GoRouter(
      initialLocation: McpServersScreen.route,
      routes: [
        GoRoute(
          path: McpServersScreen.route,
          pageBuilder: (_, s) => page(s, const McpServersScreen()),
        ),
        GoRoute(
          path: '${McpServersScreen.route}/add',
          pageBuilder: (_, s) =>
              page(s, const McpServerSetupScreen(entryId: mcpCustomServerId)),
        ),
        GoRoute(
          path: '${McpServersScreen.route}/add/:entry',
          pageBuilder: (_, s) => page(
            s,
            McpServerSetupScreen(entryId: s.pathParameters['entry']!),
          ),
        ),
        GoRoute(
          path: '${McpServersScreen.route}/server/:id',
          pageBuilder: (_, s) =>
              page(s, McpServerDetailScreen(serverId: s.pathParameters['id']!)),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: scope ?? container(dio: dio),
        child: MaterialApp.router(
          routerConfig: router,
          // The app's own page transitions (Cupertino's swipe on iOS).
          theme: AppTheme.light(),
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> tapText(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text(text).last);
    await settle(tester);
  }

  Future<void> back(WidgetTester tester) async {
    await tester.tap(find.byType(BackButtonIcon).last);
    await settle(tester);
  }

  final tool = fakeTool('search', title: 'Search');
  final hash = McpToolInfo.fromJson(tool)!.definitionHash;

  int lists(FakeMcpServer fake) =>
      fake.requests.where((r) => r.method == 'tools/list').length;

  /// A server saved after a Connect a day ago, as Add server saves one.
  McpServerConfig saved(String url, {String id = 'n', String? error}) =>
      McpServerConfig(
        id: id,
        title: 'Notes',
        url: url,
        toolPolicy: {'search': McpToolInfo.fromJson(tool)!.policy(on: true)},
        createdAt: DateTime(2026),
        status: McpServerStatus(
          checkedAt: DateTime.now().subtract(const Duration(days: 1)),
          error: error,
          listedHashes: {'search': hash},
        ),
      );

  group('opening asks no server', () {
    testWidgets('the list and the server page show the saved status and '
        'tools; Refresh tools lists once and saves what it found', (
      tester,
    ) async {
      final fake = await tester.runAsync(
        () => start(modernHandler(tools: [tool, fakeTool('more')])),
      );
      await tester.runAsync(() => repo.upsert(saved(fake!.url)));
      await pumpPages(tester);
      for (var i = 0; i < 5; i++) {
        await settle(tester);
      }
      expect(
        find.text(
          en.mcpSettingsStatusLine(
            en.mcpSettingsStatusConnected,
            en.mcpSettingsToolCount(1),
          ),
        ),
        findsOneWidget,
      );
      expect(find.textContaining(en.mcpSettingsStatusConnecting), findsNothing);

      await tapText(tester, 'Notes');
      for (var i = 0; i < 5; i++) {
        await settle(tester);
      }
      expect(find.text('Search'), findsOneWidget, reason: 'its saved row');
      expect(
        find.text(
          '${en.mcpSettingsLastChecked(en.relTimeDays(1))}\n'
          '${en.mcpSettingsContactNote}',
        ),
        findsOneWidget,
      );
      expect(fake!.requests, isEmpty, reason: 'opening asks nothing');

      await back(tester);
      await tapText(tester, 'Notes');
      expect(fake.requests, isEmpty, reason: 'nor does opening it again');

      await tapText(tester, en.mcpSettingsRefresh);
      await until(tester, find.text(en.mcpSettingsNew));
      expect(lists(fake), 1);
      await until(tester, find.textContaining(en.relTimeJustNow));
      final row = (await tester.runAsync(() => repo.byId('n')))!;
      expect(row.status.error, isNull);
      expect(row.status.listedHashes!.keys, {'search', 'more'});
      expect(
        DateTime.now().difference(row.status.checkedAt!),
        lessThan(const Duration(minutes: 1)),
      );

      // Back to the list and in again: still that one list.
      await back(tester);
      await tapText(tester, 'Notes');
      expect(find.text(en.mcpSettingsNew), findsOneWidget);
      expect(lists(fake), 1);
      await finish(tester);
    });

    testWidgets('the chat sheet counts the tools a turn would offer from what '
        'is saved, asking nothing', (tester) async {
      final fake = await tester.runAsync(
        () => start(modernHandler(tools: [tool])),
      );
      final config = saved(fake!.url);
      await tester.runAsync(() => repo.upsert(config));
      await tester.pumpWidget(
        l10nProviderHost(
          container(),
          Scaffold(
            body: McpToolsSheet(
              selected: const {'n'},
              incognito: false,
              onChanged: (_, _) {},
            ),
          ),
        ),
      );
      await until(tester, find.textContaining(en.mcpChatServerTools(1)));
      for (var i = 0; i < 5; i++) {
        await settle(tester);
      }
      expect(fake.requests, isEmpty);
      await finish(tester);
    });

    testWidgets('a failed Refresh is saved with the server: the next open '
        'shows Error and why, asking nothing', (tester) async {
      final fake = await tester.runAsync(() => start((r) => r.status(503)));
      await tester.runAsync(() => repo.upsert(saved(fake!.url)));
      await pumpPages(tester);
      await tapText(tester, 'Notes');
      await tapText(tester, en.mcpSettingsRefresh);
      await until(tester, find.text(en.mcpSettingsErrorHttp(503)));
      final asked = fake!.requests.length;
      await until(tester, find.textContaining(en.relTimeJustNow));
      final row = (await tester.runAsync(() => repo.byId('n')))!;
      expect(row.status.error, 'http:503');
      expect(row.status.listedHashes, {'search': hash}, reason: 'kept');

      // A new run: the list says Error and why, from the row alone.
      await tester.pumpWidget(const SizedBox());
      await pumpPages(tester, scope: container());
      for (var i = 0; i < 5; i++) {
        await settle(tester);
      }
      expect(find.textContaining(en.mcpSettingsStatusError), findsOneWidget);
      expect(find.textContaining(en.mcpSettingsErrorHttp(503)), findsOneWidget);
      expect(fake.requests.length, asked);
      await finish(tester);
    });
  });

  group('leaving Add server without Save', () {
    Future<void> connectCustom(WidgetTester tester, String url) async {
      await tester.enterText(
        find.widgetWithText(TextField, en.mcpSettingsName),
        'Notes',
      );
      await tester.enterText(
        find.widgetWithText(TextField, en.mcpSettingsUrl),
        url,
      );
      await tester.pump();
      await tapText(tester, en.mcpSettingsConnect);
      await until(tester, find.text('Search'));
    }

    testWidgets('asks after Connect, by the back button or system Back, a '
        'field changed since or not; not before Connect', (tester) async {
      final fake = await tester.runAsync(
        () => start(modernHandler(tools: [tool])),
      );
      await pumpPages(tester);
      await chooseNew(tester, en.mcpSettingsAdd, en.agentNewFromScratch);
      await settle(tester);
      // Nothing connected: Back just leaves.
      await back(tester);
      expect(find.text(en.mcpSettingsDiscardTitle), findsNothing);
      expect(find.byType(McpServerSetupScreen), findsNothing);

      await chooseNew(tester, en.mcpSettingsAdd, en.agentNewFromScratch);

      await settle(tester);
      await connectCustom(tester, fake!.url);
      await back(tester);
      expect(find.text(en.mcpSettingsDiscardTitle), findsOneWidget);
      expect(find.text(en.mcpSettingsDiscardBody), findsOneWidget);
      await tapText(tester, en.actionKeepEditing);
      expect(find.byType(McpServerSetupScreen), findsOneWidget);
      expect(find.text('Search'), findsOneWidget, reason: 'nothing lost');

      // A field changed after Connect clears the tools; it still asks.
      await tester.enterText(
        find.widgetWithText(TextField, en.mcpSettingsName),
        'Notes 2',
      );
      await tester.pump();
      expect(find.text('Search'), findsNothing);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.text(en.mcpSettingsDiscardTitle), findsOneWidget);
      await tapText(tester, en.mcpSettingsDiscard);
      expect(find.byType(McpServerSetupScreen), findsNothing);
      expect(find.byType(McpServersScreen), findsOneWidget);
      expect(await tester.runAsync(repo.all), isEmpty);
      await finish(tester);
    });

    // REG-320 A (owner, 2026-11-30): the notification centre's link to Call
    // goes back through the pages under it as Back would; this page asks
    // the same question there, and the walk stops where the user stays.
    testWidgets('the walk back to the first page asks after Connect too: '
        'Keep editing stops it here, Discard goes on', (tester) async {
      final fake = await tester.runAsync(
        () => start(modernHandler(tools: [tool])),
      );
      await pumpPages(tester);
      await chooseNew(tester, en.mcpSettingsAdd, en.agentNewFromScratch);
      await settle(tester);
      await connectCustom(tester, fake!.url);
      final navigator = tester.state<NavigatorState>(
        find.byType(Navigator).first,
      );

      var walk = EditorBack.toFirstRoute(navigator);
      await settle(tester);
      expect(find.text(en.mcpSettingsDiscardTitle), findsOneWidget);
      await tapText(tester, en.actionKeepEditing);
      expect(await walk, isFalse);
      expect(find.byType(McpServerSetupScreen), findsOneWidget);
      expect(find.text('Search'), findsOneWidget, reason: 'nothing lost');

      walk = EditorBack.toFirstRoute(navigator);
      await settle(tester);
      await tapText(tester, en.mcpSettingsDiscard);
      expect(await walk, isTrue);
      expect(find.byType(McpServerSetupScreen), findsNothing);
      expect(find.byType(McpServersScreen), findsOneWidget);
      expect(await tester.runAsync(repo.all), isEmpty);
      await finish(tester);
    });

    testWidgets(
      'on iOS the back swipe leaves before Connect and asks after it',
      (tester) async {
        final fake = await tester.runAsync(
          () => start(modernHandler(tools: [tool])),
        );
        await pumpPages(tester);
        await chooseNew(tester, en.mcpSettingsAdd, en.agentNewFromScratch);
        await settle(tester);
        expect(find.byType(CupertinoPageTransition), findsWidgets);
        // Nothing connected: the page's own swipe takes it back (past half
        // the 1280 px window, so it completes).
        // The page's own push animation must finish first (iOS's is 500 ms).
        await tester.pumpAndSettle();
        await tester.timedDragFrom(
          const Offset(5, 400),
          const Offset(1000, 0),
          const Duration(milliseconds: 300),
        );
        await settle(tester);
        expect(find.byType(McpServerSetupScreen), findsNothing);
        expect(find.text(en.mcpSettingsDiscardTitle), findsNothing);

        await chooseNew(tester, en.mcpSettingsAdd, en.agentNewFromScratch);

        await settle(tester);
        await connectCustom(tester, fake!.url);
        await tester.dragFrom(const Offset(5, 400), const Offset(200, 0));
        await settle(tester);
        expect(find.text(en.mcpSettingsDiscardTitle), findsOneWidget);
        await tapText(tester, en.actionKeepEditing);
        expect(find.text('Search'), findsOneWidget, reason: 'still here');

        await tester.dragFrom(const Offset(5, 400), const Offset(200, 0));
        await settle(tester);
        await tapText(tester, en.mcpSettingsDiscard);
        await tester.pumpAndSettle();
        expect(find.byType(McpServerSetupScreen), findsNothing);
        await finish(tester);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets("Context7: Connect then Back asks; Save doesn't, and the "
        'list shows what Connect found without asking again', (tester) async {
      final fake = await tester.runAsync(
        () => start(modernHandler(tools: [tool])),
      );
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) =>
                handler.next(options.copyWith(path: fake!.url)),
          ),
        );
      await pumpPages(tester, dio: dio);
      // Context7's setup page, as an imported file or a Workshop card opens
      // it: built in, it is never added from Add.
      unawaited(
        GoRouter.of(
          tester.element(find.byType(McpServersScreen)),
        ).push<bool>('${McpServersScreen.route}/add/context7'),
      );
      await settle(tester);
      await tapText(tester, en.mcpSettingsConnect);
      await until(tester, find.text('Search'));
      await back(tester);
      expect(find.text(en.mcpSettingsDiscardTitle), findsOneWidget);
      await tapText(tester, en.actionKeepEditing);

      await tapText(tester, en.actionSave);
      await until(tester, find.text(en.mcpSettingsIntro));
      expect(find.text(en.mcpSettingsDiscardTitle), findsNothing);
      for (var i = 0; i < 5; i++) {
        await settle(tester);
      }
      expect(
        find.textContaining(en.mcpSettingsStatusConnected),
        findsOneWidget,
      );
      expect(lists(fake!), 1, reason: "Connect's list only");
      final row = (await tester.runAsync(repo.all))!.single;
      expect(row.status.listedHashes, {'search': hash});
      expect(row.status.checkedAt, isNotNull);
      await finish(tester);
    });
  });

  testWidgets('with nothing added, the list is the built-in servers under '
      'the search row (UNC-292 B; owner, 2026-11-21)', (tester) async {
    await pumpPages(tester);
    await until(tester, find.text('Context7'));
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text(en.mcpSettingsEmpty), findsNothing);
    expect(find.byType(AgentsSearchRow), findsOneWidget);
    await finish(tester);
  });

  testWidgets('the list searches servers by name or host as you type, and '
      'says so when none match', (tester) async {
    // Notes beside the built-in servers.
    await tester.runAsync(
      () => repo.upsert(saved('https://notes.example.com/mcp')),
    );
    await pumpPages(tester);
    await until(tester, find.byType(AgentsSearchRow));
    expect(find.text('Notes'), findsOneWidget);
    expect(find.text('Context7'), findsOneWidget);
    expect(find.text('GitHub'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'ctx');
    await tester.pump();
    expect(find.text('Notes'), findsNothing);
    expect(find.text('GitHub'), findsNothing);
    expect(find.text('Context7'), findsOneWidget, reason: 'by name');

    await tester.enterText(find.byType(TextField), 'example.com');
    await tester.pump();
    expect(find.text('Notes'), findsOneWidget, reason: 'by host');
    expect(find.text('Context7'), findsNothing);

    await tester.enterText(find.byType(TextField), 'zzz');
    await tester.pump();
    expect(find.text(en.historyNoMatches), findsOneWidget);
    expect(newButton(en.mcpSettingsAdd), findsOneWidget, reason: 'Add stays');

    await tester.enterText(find.byType(TextField), '');
    await tester.pump();
    expect(find.text('Notes'), findsOneWidget);
    expect(find.text('Context7'), findsOneWidget);
    await finish(tester);
  });

  group('a chat turn', () {
    late DateTime now;
    late McpServerService service;

    setUp(() {
      now = DateTime(2026, 3, 1, 12);
      service = McpServerService(repo: repo, keys: keys, now: () => now);
      addTearDown(service.dispose);
    });

    /// The row once the service's status write has landed.
    Future<McpServerConfig> row(String id) async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      return (await repo.byId(id))!;
    }

    final changed = fakeTool('other', title: 'Other', description: 'New.');

    McpServerConfig server(String url) => McpServerConfig(
      id: 'n',
      title: 'Notes',
      url: url,
      toolPolicy: {
        'search': McpToolInfo.fromJson(tool)!.policy(on: true),
        // Changed on the server since it was chosen: never offered.
        'other': const McpToolPolicy(on: true, hash: 'old'),
      },
      createdAt: DateTime(2026),
    );

    test('lists the tools once, then not again until 24 h have passed; the '
        'changed tool stays out and the status is saved', () async {
      final fake = await start(modernHandler(tools: [tool, changed]));
      await repo.upsert(server(fake.url));

      var turn = await mcpTurnTools(service, {'n'});
      expect(turn.tools.map((t) => t.toolTitle), ['Search']);
      expect(lists(fake), 1);
      var saved = await row('n');
      expect(saved.status.checkedAt, now);
      expect(saved.status.changedCount(saved.toolPolicy), 1);

      now = now.add(const Duration(hours: 23));
      turn = await mcpTurnTools(service, {'n'});
      expect(turn.tools, hasLength(1));
      expect(lists(fake), 1, reason: 'the list is current');

      now = now.add(const Duration(hours: 2));
      turn = await mcpTurnTools(service, {'n'});
      expect(turn.tools.map((t) => t.toolTitle), ['Search']);
      expect(lists(fake), 2, reason: 'older than 24 h: listed again');
      saved = await row('n');
      expect(saved.status.checkedAt, now);
    });

    test("a server's ttlMs sets when its list expires", () async {
      final modern = modernHandler(tools: [tool]);
      final fake = await start((r) {
        if (r.method != 'tools/list') return modern(r);
        return r.json(
          r.result({
            'resultType': 'complete',
            'tools': [tool],
            'ttlMs': 60000,
          }),
        );
      });
      await repo.upsert(server(fake.url));
      await mcpTurnTools(service, {'n'});
      now = now.add(const Duration(seconds: 30));
      await mcpTurnTools(service, {'n'});
      expect(lists(fake), 1);
      now = now.add(const Duration(seconds: 31));
      await mcpTurnTools(service, {'n'});
      expect(lists(fake), 2);
    });

    // REG-263 line 20: a ttlMs past what a date can hold made every list
    // fail after it was taken, with nothing recorded. Past a year it counts
    // as no ttlMs (24 h), like a negative one; up to a year it is kept.
    for (final (ttlMs, current) in [
      (9007199254740991, const Duration(hours: 23)),
      (366 * 24 * 60 * 60 * 1000, const Duration(hours: 23)),
      (365 * 24 * 60 * 60 * 1000, const Duration(days: 364)),
    ]) {
      test('a ttlMs of $ttlMs lists the tools and records the status, and '
          'keeps the list for ${current.inHours} h', () async {
        final modern = modernHandler(tools: [tool]);
        final fake = await start((r) {
          if (r.method != 'tools/list') return modern(r);
          return r.json(
            r.result({
              'resultType': 'complete',
              'tools': [tool],
              'ttlMs': ttlMs,
            }),
          );
        });
        await repo.upsert(server(fake.url));

        final turn = await mcpTurnTools(service, {'n'});
        expect(turn.tools.map((t) => t.toolTitle), ['Search']);
        final saved = await row('n');
        expect(saved.status.checkedAt, now);
        expect(saved.status.error, isNull);
        expect(await service.tools(saved, refresh: true), hasLength(1));
        expect(lists(fake), 2);

        now = now.add(current);
        await mcpTurnTools(service, {'n'});
        expect(lists(fake), 2, reason: 'the list is current');
        now = now.add(const Duration(days: 2));
        await mcpTurnTools(service, {'n'});
        expect(lists(fake), 3, reason: 'expired: listed again');
      });
    }

    test('a server whose key is missing offers nothing, is not contacted, '
        'and its saved status is left alone', () async {
      final fake = await start(modernHandler(tools: [tool]));
      await repo.upsert(
        McpServerConfig(
          id: 'k',
          title: 'Keyed',
          url: fake.url,
          authKind: McpAuthKind.bearer,
          toolPolicy: {'search': McpToolInfo.fromJson(tool)!.policy(on: true)},
          createdAt: DateTime(2026),
        ),
      );
      final turn = await mcpTurnTools(service, {'k'});
      expect(turn.tools, isEmpty);
      expect(fake.requests, isEmpty);
      expect((await row('k')).status.checkedAt, isNull);
    });
  });

  testWidgets("the tool-steps card's rows line up with the web searches "
      "card's and with its own header icon; the highlight keeps 4 px around "
      'them', (tester) async {
    await tester.pumpWidget(
      l10nProviderHost(
        container(),
        const Scaffold(
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 360,
                child: SearchesBlock(
                  key: Key('web'),
                  searches: [
                    SearchEntry(query: 'flutter', ok: true, engine: 'brave'),
                  ],
                  fontSize: 13,
                ),
              ),
              SizedBox(
                width: 360,
                child: McpToolStepsBlock(
                  key: Key('mcp'),
                  fontSize: 13,
                  replyFontSize: 15,
                  initiallyExpanded: true,
                  steps: [
                    ToolStep(
                      serverId: 'n',
                      server: 'Notes',
                      tool: 'Search',
                      ok: true,
                      input: {},
                      output: 'ok',
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(
      find.text('${en.chatWebAccess} · ${en.chatSearchCount(1)}'),
    );
    await tester.pumpAndSettle();

    double left(String card, Finder f) =>
        tester
            .getTopLeft(find.descendant(of: find.byKey(Key(card)), matching: f))
            .dx -
        tester.getTopLeft(find.byKey(Key(card))).dx;
    final ok = find.byIcon(AppIcons.statusSuccess);
    final webRow = left('web', ok);
    expect(webRow, AppSpacing.sm, reason: "the web searches rows' inset");
    expect(left('mcp', ok), webRow, reason: 'the status icons line up');
    expect(
      left('mcp', find.byIcon(AppIcons.mcpServers)),
      webRow,
      reason: 'and with the header icon',
    );
    expect(
      left('mcp', find.text('Search')),
      left('web', find.text('flutter')),
      reason: 'the labels start together',
    );
    expect(
      left('mcp', find.byType(InkWell).last),
      webRow - AppSpacing.xs,
      reason: 'the row highlight keeps 4 px before the icon',
    );
  });

  test('a v6 database gains the servers\' saved status at v7, keeping them '
      'unchecked', () async {
    final root = await Directory.systemTemp.createTemp('mcp-status-');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/buddy.sqlite');
    var v7 = AppDatabase(NativeDatabase(file));
    await v7.customSelect('SELECT 1').get();
    await v7.close();
    final raw = sqlite.sqlite3.open(file.path);
    for (final column in ['checked_at', 'last_error', 'listed_hashes']) {
      raw.execute('ALTER TABLE mcp_servers DROP COLUMN $column');
    }
    raw.execute(
      'INSERT INTO mcp_servers (id, title, url, created_at) '
      "VALUES ('old', 'Old', 'https://example.com/mcp', 1)",
    );
    raw.execute('PRAGMA user_version = 6');
    raw.close();

    v7 = AppDatabase(
      NativeDatabase.createBackgroundConnection(
        file,
        setup: (raw) => PreMigrationBackup.run(
          raw,
          targetVersion: AppDatabase.currentSchemaVersion,
        ),
      ),
    );
    try {
      final version = await v7.customSelect('PRAGMA user_version').getSingle();
      expect(
        version.read<int>('user_version'),
        AppDatabase.currentSchemaVersion,
      );
      final servers = McpServerRepo(v7);
      final old = (await servers.byId('old'))!;
      expect(old.title, 'Old');
      expect(old.status.checkedAt, isNull);
      expect(old.status.listedHashes, isNull);
      await servers.recordStatus(
        'old',
        McpServerStatus(checkedAt: DateTime(2026, 5), error: 'timeout'),
      );
      final checked = (await servers.byId('old'))!;
      expect(checked.status.checkedAt, DateTime(2026, 5));
      expect(checked.status.error, 'timeout');
    } finally {
      await v7.close();
    }
  });
}

/// Unmounts the pages and lets the clients' 30 s timeouts lapse, so no timer
/// outlives the test.
Future<void> finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 31));
  await settle(tester);
}

/// Pumps, letting real I/O (the fake server, the database) run, until
/// [finder] finds something (or, with [present] false, nothing).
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
  // A pushed page's transition (450 ms on Android, REG-315.6 A) ends
  // within it.
  await tester.pump(const Duration(milliseconds: 500));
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
