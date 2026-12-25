import 'dart:async';
import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show ToolApprovalPolicy;
import 'package:buddy/features/settings/mcp/mcp_server_detail_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_server_setup_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_servers_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_widgets.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:buddy/services/mcp/mcp_reviewed_tools.dart';
import 'package:buddy/services/mcp/mcp_server_service.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_mcp_server.dart';
import 'support/speed_dial.dart';
import 'support/tooltip_finder.dart';

final en = lookupAppLocalizations(const Locale('en'));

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

  /// Settings' MCP pages under their own router, starting at [location].
  Future<ProviderContainer> pumpApp(
    WidgetTester tester, {
    String location = McpServersScreen.route,
    Dio? dio,
  }) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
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
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ),
    );
    await settle(tester);
    return container;
  }

  Future<void> tapText(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text).last);
    await tester.tap(find.text(text).last);
    await settle(tester);
  }

  Future<void> enter(WidgetTester tester, String label, String text) async {
    await tester.enterText(find.widgetWithText(TextField, label), text);
    await tester.pump();
  }

  Future<void> chooseAuth(WidgetTester tester, String option) async {
    await tester.tap(find.text(en.mcpSettingsAuthNone));
    await tester.pumpAndSettle();
    await tester.tap(find.text(option).last);
    await tester.pumpAndSettle();
  }

  /// [chooseAuth] from the auth picker now showing [current].
  Future<void> chooseAuthFrom(
    WidgetTester tester,
    String current,
    String option,
  ) async {
    await tester.tap(find.text(current).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text(option).last);
    await tester.pumpAndSettle();
  }

  testWidgets('Context7 and GitHub are built in: listed with nothing added, '
      'never in Add, never deleted; Context7\'s first Refresh tools chooses '
      'its tools, reviewed ones Always allow, saved with no secret', (
    tester,
  ) async {
    final fake = await tester.runAsync(
      () => start(
        modernHandler(
          tools: [
            fakeTool(
              'resolve-library-id',
              title: 'Resolve Context7 Library ID',
            ),
            fakeTool('query-docs', title: 'Query Documentation'),
            fakeTool('rate-docs', title: 'Rate documentation'),
          ],
        ),
      ),
    );
    // Context7's real address, answered by the fake server.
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
    await pumpApp(tester, dio: dio);

    // Nothing stored, yet both are listed, in the owner's order, built in;
    // Context7 ready to use, GitHub waiting for its token.
    expect(await tester.runAsync(repo.all), isEmpty);
    expect(find.text(en.mcpSettingsEmpty), findsNothing);
    final order = [
      'Context7',
      'GitHub',
    ].map((t) => tester.getTopLeft(find.text(t)).dy).toList();
    expect(order, orderedEquals([...order]..sort()));
    expect(
      find.text('${en.mcpBuiltInLabel} · mcp.context7.com'),
      findsOneWidget,
    );
    expect(find.text(en.mcpBuiltInReady), findsOneWidget);
    expect(
      find.text(
        en.mcpSettingsStatusLine(
          en.mcpSettingsStatusNeedsKey,
          en.mcpSettingsToolCount(0),
        ),
      ),
      findsOneWidget,
    );
    expect(asked, isEmpty, reason: 'listing them asks no server');

    // Add is a custom server's page.
    await chooseNew(tester, en.mcpSettingsAdd, en.agentNewFromScratch);
    await settle(tester);
    expect(find.byType(McpServerSetupScreen), findsOneWidget);
    expect(find.text(en.mcpGalleryTitle), findsOneWidget);
    expect(find.text(en.mcpGalleryCustomPurpose), findsOneWidget);
    expect(find.text('Context7'), findsNothing);
    await tester.binding.handlePopRoute();
    await settle(tester);

    // A built-in server's ⋮ has Share alone.
    await tester.tap(findTooltip(en.moreActionsNamed('Context7')));
    await settle(tester);
    expect(find.text(en.actionShare), findsOneWidget);
    expect(find.text(en.actionDelete), findsNothing);
    await tester.tapAt(Offset.zero);
    await settle(tester);

    // Its page says what it is for and where its requests go; no Delete.
    await tapText(tester, 'Context7');
    expect(find.text(en.mcpSettingsDelete), findsNothing);
    expect(
      find.textContaining(en.mcpGalleryLeaves('mcp.context7.com', 'Upstash')),
      findsOneWidget,
    );
    await tapText(tester, en.mcpSettingsRefresh);
    await until(tester, find.text('Query Documentation'));
    expect(asked.first.host, 'mcp.context7.com');
    expect(find.text('Rate documentation'), findsOneWidget);
    await until(
      tester,
      find.text(
        en.mcpSettingsStatusLine(
          en.mcpSettingsStatusConnected,
          en.mcpSettingsToolCount(3),
        ),
      ),
    );

    final saved = (await tester.runAsync(repo.all))!.single;
    expect(saved.id, 'context7');
    expect(saved.galleryId, 'context7');
    expect(saved.url, 'https://mcp.context7.com/mcp');
    expect(saved.authKind, McpAuthKind.none);
    final hash = McpToolInfo.fromJson(
      fakeTool('query-docs', title: 'Query Documentation'),
    )!.definitionHash;
    expect(
      saved.toolPolicy['query-docs'],
      McpToolPolicy(
        on: true,
        approval: ToolApprovalPolicy.alwaysAllow,
        hash: hash,
      ),
    );
    expect(
      saved.toolPolicy['resolve-library-id']!.approval,
      ToolApprovalPolicy.alwaysAllow,
    );
    // Not reviewed: on, but Always ask.
    expect(saved.toolPolicy['rate-docs']!.on, isTrue);
    expect(
      saved.toolPolicy['rate-docs']!.approval,
      ToolApprovalPolicy.alwaysAsk,
    );
    expect(keys.values, isEmpty);
    // No key entered: keyless, nothing sent to sign in.
    expect(
      fake!.requests.every((r) => r.header('authorization') == null),
      isTrue,
    );
    await finish(tester);
  });

  testWidgets('Context7 with an API key sends it as Authorization: Bearer and '
      'keeps its reviewed tools', (tester) async {
    const key = 'ctx7sk-test-key';
    final fake = await tester.runAsync(
      () => start((r) async {
        if (r.header('authorization') != 'Bearer $key') return r.status(401);
        await modernHandler(
          tools: [fakeTool('query-docs', title: 'Query Documentation')],
        )(r);
      }),
    );
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) =>
              handler.next(options.copyWith(path: fake!.url)),
        ),
      );
    await pumpApp(tester, dio: dio);
    await tapText(tester, 'Context7');
    await tapText(tester, en.mcpSettingsAddKey);
    await enter(tester, en.mcpSettingsApiKey, key);
    await tapText(tester, en.actionSave);
    await until(tester, find.text('Query Documentation'));

    final saved = (await tester.runAsync(repo.all))!.single;
    expect(saved.id, 'context7');
    expect(saved.galleryId, 'context7');
    expect(saved.authKind, McpAuthKind.bearer);
    expect(
      saved.toolPolicy['query-docs']!.approval,
      ToolApprovalPolicy.alwaysAllow,
    );
    expect(mcpReviewedReadOnly(saved, 'query-docs'), isTrue);
    expect(keys.values, {'mcp.context7.key': key});
    expect(
      (await tester.runAsync(
        () => db.select(db.mcpServers).get(),
      ))!.single.toString(),
      isNot(contains(key)),
    );
    await finish(tester);
  });

  testWidgets('a keyless Context7 gets a key on its page, then loses it, '
      'keeping its tool choices and reviewed tools', (tester) async {
    const key = 'ctx7sk-added-later';
    final tool = fakeTool('query-docs', title: 'Query Documentation');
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
    // Saved by Connect with its definition: the page shows it unasked.
    final policy = {
      'query-docs': McpToolInfo.fromJson(
        tool,
      )!.policy(on: true, approval: ToolApprovalPolicy.alwaysAllow),
    };
    await tester.runAsync(
      () => repo.upsert(
        McpServerConfig(
          id: 'mcp-c7',
          title: 'Context7',
          url: 'https://mcp.context7.com/mcp',
          galleryId: 'context7',
          toolPolicy: policy,
          createdAt: DateTime(2026),
        ),
      ),
    );
    await pumpApp(tester, dio: dio);
    await tapText(tester, 'Context7');
    await until(tester, find.text('Query Documentation'));
    expect(fake!.requests, isEmpty, reason: 'opening the page asks nothing');
    expect(find.text(en.mcpSettingsRemoveKey), findsNothing);

    // Add key: the stored auth kind and the key store change together.
    await tapText(tester, en.mcpSettingsAddKey);
    await enter(tester, en.mcpSettingsApiKey, key);
    await tapText(tester, en.actionSave);
    await until(tester, find.text(en.mcpSettingsRemoveKey));
    await until(tester, find.text('Query Documentation'));
    var saved = (await tester.runAsync(() => repo.byId('mcp-c7')))!;
    expect(saved.authKind, McpAuthKind.bearer);
    expect(saved.toolPolicy, policy);
    expect(keys.values, {'mcp.mcp-c7.key': key});
    expect(mcpReviewedReadOnly(saved, 'query-docs'), isTrue);
    expect(fake.requests.last.header('authorization'), 'Bearer $key');

    // Remove key: keyless again, the key deleted, nothing sent to sign in.
    await tapText(tester, en.mcpSettingsRemoveKey);
    expect(find.text(en.mcpSettingsRemoveKeyTitle), findsOneWidget);
    final before = fake.requests.length;
    await tapText(tester, en.mcpSettingsRemoveKey);
    await until(tester, find.text(en.mcpSettingsAddKey));
    await until(tester, find.text('Query Documentation'));
    saved = (await tester.runAsync<McpServerConfig?>(
      () => repo.byId('mcp-c7'),
    ))!;
    expect(saved.authKind, McpAuthKind.none);
    expect(saved.toolPolicy, policy);
    expect(keys.values, isEmpty);
    expect(mcpReviewedReadOnly(saved, 'query-docs'), isTrue);
    final after = fake.requests.sublist(before);
    expect(after, isNotEmpty);
    expect(after.every((r) => r.header('authorization') == null), isTrue);
    await finish(tester);
  });

  for (final kind in [
    McpAuthKind.bearer,
    McpAuthKind.header,
    McpAuthKind.url,
  ]) {
    testWidgets('a custom server with ${kind.name} auth keeps its secret only '
        'in the key store', (tester) async {
      const secret = 'Sx9-secret-value';
      final fake = await tester.runAsync(
        () => start((r) async {
          final ok = switch (kind) {
            McpAuthKind.bearer => r.header('authorization') == 'Bearer $secret',
            McpAuthKind.header => r.header('x-api-key') == secret,
            _ => r.raw.uri.queryParameters['token'] == secret,
          };
          if (!ok) return r.status(401);
          await modernHandler(tools: [fakeTool('lookup')])(r);
        }),
      );
      await pumpApp(tester);
      await chooseNew(tester, en.mcpSettingsAdd, en.agentNewFromScratch);
      await settle(tester);

      await enter(tester, en.mcpSettingsName, 'My server');
      switch (kind) {
        case McpAuthKind.bearer:
          await enter(tester, en.mcpSettingsUrl, fake!.url);
          await chooseAuth(tester, en.mcpSettingsAuthBearer);
          await enter(tester, en.mcpSettingsBearerToken, secret);
        case McpAuthKind.header:
          await enter(tester, en.mcpSettingsUrl, fake!.url);
          await chooseAuth(tester, en.mcpSettingsAuthHeader);
          // The header name starts as X-API-Key; the server reads it there.
          expect(
            tester
                .widget<TextField>(
                  find.widgetWithText(TextField, en.mcpSettingsHeaderName),
                )
                .controller!
                .text,
            'X-API-Key',
          );
          await enter(tester, en.mcpSettingsHeaderValue, secret);
        case _:
          await chooseAuth(tester, en.mcpSettingsAuthUrl);
          await enter(
            tester,
            en.mcpSettingsSecretUrl,
            '${fake!.url}?token=$secret',
          );
      }
      await tapText(tester, en.mcpSettingsConnect);
      await until(tester, find.text('lookup'));
      expect(
        find.text(en.mcpSettingsDataNoticeCustom('127.0.0.1')),
        findsOneWidget,
      );
      await tapText(tester, en.actionSave);
      await until(tester, find.text('My server'));

      final rows = (await tester.runAsync(
        () => db.select(db.mcpServers).get(),
      ))!;
      final row = rows.single;
      expect(row.toString(), isNot(contains(secret)));
      expect(row.authKind, kind.name);
      expect(keys.values, {'mcp.${row.id}.key': endsWith(secret)});
      if (kind == McpAuthKind.url) {
        expect(row.url, fake.url);
        expect(keys.values['mcp.${row.id}.key'], '${fake.url}?token=$secret');
      }
      // The list shows only the host.
      expect(find.text('127.0.0.1'), findsOneWidget);
      expect(find.textContaining(secret), findsNothing);
      expect(find.textContaining('token='), findsNothing);
      // The list connects with the secret read back from the key store.
      await until(tester, find.textContaining(en.mcpSettingsStatusConnected));
      await finish(tester);
    });
  }

  for (final kind in [
    McpAuthKind.none,
    McpAuthKind.bearer,
    McpAuthKind.header,
  ]) {
    testWidgets('a URL with a query under ${kind.name} is refused, and one tap '
        'moves it to API key in the URL', (tester) async {
      const secret = 'q-secret';
      final fake = await tester.runAsync(
        () => start((r) async {
          if (r.raw.uri.queryParameters['apiKey'] != secret) {
            return r.status(401);
          }
          await modernHandler(tools: [fakeTool('lookup')])(r);
        }),
      );
      await pumpApp(tester);
      await chooseNew(tester, en.mcpSettingsAdd, en.agentNewFromScratch);
      await settle(tester);
      await enter(tester, en.mcpSettingsName, 'Query server');
      await enter(tester, en.mcpSettingsUrl, '${fake!.url}?apiKey=$secret');
      switch (kind) {
        case McpAuthKind.bearer:
          await chooseAuth(tester, en.mcpSettingsAuthBearer);
          await enter(tester, en.mcpSettingsBearerToken, 'other');
        case McpAuthKind.header:
          await chooseAuth(tester, en.mcpSettingsAuthHeader);
          await enter(tester, en.mcpSettingsHeaderValue, 'other');
        case _:
      }
      await tapText(tester, en.mcpSettingsConnect);
      expect(find.text(en.mcpSettingsErrorUrlQuery), findsOneWidget);
      expect(fake.requests, isEmpty);

      await tapText(tester, en.mcpSettingsUseUrlKey);
      expect(find.text(en.mcpSettingsErrorUrlQuery), findsNothing);
      final url = tester.widget<TextField>(
        find.widgetWithText(TextField, en.mcpSettingsSecretUrl),
      );
      expect(url.controller!.text, '${fake.url}?apiKey=$secret');
      await tapText(tester, en.mcpSettingsConnect);
      await until(tester, find.text('lookup'));
      await tapText(tester, en.actionSave);
      await until(tester, find.text('Query server'));

      final row = (await tester.runAsync(
        () => db.select(db.mcpServers).get(),
      ))!.single;
      expect(row.authKind, McpAuthKind.url.name);
      expect(row.url, fake.url);
      expect(row.toString(), isNot(contains(secret)));
      expect(keys.values, {'mcp.${row.id}.key': '${fake.url}?apiKey=$secret'});
      await finish(tester);
    });
  }

  testWidgets('the endpoint rule: plain HTTP to a remote host and a URL with '
      'a username are refused with their reasons', (tester) async {
    await pumpApp(tester, location: '${McpServersScreen.route}/add/custom');
    await enter(tester, en.mcpSettingsName, 'Remote');
    await enter(tester, en.mcpSettingsUrl, 'http://example.com/mcp');
    await tapText(tester, en.mcpSettingsConnect);
    await until(tester, find.text(en.endpointInsecureRefused));

    await enter(tester, en.mcpSettingsUrl, 'https://me:pw@example.com/mcp');
    expect(find.text(en.endpointInsecureRefused), findsNothing);
    await tapText(tester, en.mcpSettingsConnect);
    await until(tester, find.text(en.mcpSettingsErrorUserinfo));
    expect(find.text(en.actionSave), findsNothing);
    await finish(tester);
  });

  testWidgets('a server on the local network connects over plain HTTP with '
      'no key; with a key it asks for HTTPS (LAN-HTTP C)', (tester) async {
    final fake = await tester.runAsync(
      () => start(modernHandler(tools: [fakeTool('lights')])),
    );
    // The local address, answered by the fake server.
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
    await pumpApp(tester, dio: dio);
    await chooseNew(tester, en.mcpSettingsAdd, en.agentNewFromScratch);
    await settle(tester);
    await enter(tester, en.mcpSettingsName, 'Home');
    await enter(tester, en.mcpSettingsUrl, 'http://192.168.1.20:8123/mcp');
    await chooseAuth(tester, en.mcpSettingsAuthBearer);
    await enter(tester, en.mcpSettingsBearerToken, 'token');
    await tapText(tester, en.mcpSettingsConnect);
    await until(tester, find.text(en.endpointInsecureRefused));
    expect(asked, isEmpty);

    await chooseAuthFrom(
      tester,
      en.mcpSettingsAuthBearer,
      en.mcpSettingsAuthNone,
    );
    await tapText(tester, en.mcpSettingsConnect);
    await until(tester, find.text('lights'));
    expect(asked.first.host, '192.168.1.20');
    await tapText(tester, en.actionSave);
    await until(tester, find.text('Home'));
    final row = (await tester.runAsync(repo.all))!.single;
    expect(row.url, 'http://192.168.1.20:8123/mcp');
    expect(row.authKind, McpAuthKind.none);
    expect(keys.values, isEmpty);
    await finish(tester);
  });

  testWidgets('a changed tool shows Changed; Accept stores its new hash', (
    tester,
  ) async {
    final tool = fakeTool('search', title: 'Search', description: 'Now new.');
    final fake = await tester.runAsync(
      () => start(modernHandler(tools: [tool])),
    );
    await tester.runAsync(
      () => repo.upsert(
        McpServerConfig(
          id: 'mcp-1',
          title: 'Docs',
          url: fake!.url,
          toolPolicy: const {
            'search': McpToolPolicy(
              on: true,
              approval: ToolApprovalPolicy.alwaysAllow,
              hash: 'old',
            ),
          },
          createdAt: DateTime(2026),
          // A chat turn's list found it changed.
          status: McpServerStatus(
            checkedAt: DateTime(2026, 2),
            listedHashes: {
              'search': McpToolInfo.fromJson(tool)!.definitionHash,
            },
          ),
        ),
      ),
    );
    await pumpApp(tester);
    await until(tester, find.textContaining(en.mcpSettingsChangedCount(1)));
    expect(fake!.requests, isEmpty, reason: 'opening the list asks nothing');

    await tapText(tester, 'Docs');
    await until(tester, find.text(en.mcpSettingsChanged));
    await tapText(tester, en.mcpSettingsReview);
    await until(tester, find.text(en.mcpSettingsReviewTitle('Search')));
    expect(find.text('Now new.'), findsWidgets);
    await tapText(tester, en.mcpSettingsAccept);
    await until(tester, find.text(en.mcpSettingsChanged), present: false);

    final policy = (await tester.runAsync(
      () => repo.byId('mcp-1'),
    ))!.toolPolicy['search']!;
    expect(policy.hash, McpToolInfo.fromJson(tool)!.definitionHash);
    // It stays on; not reviewed read-only, it goes back from Always allow
    // to Always ask (coordinator, 2026-11-14; owner, 2026-11-15; MCP_PLAN
    // §12).
    expect(policy.on, isTrue);
    expect(policy.approval, ToolApprovalPolicy.alwaysAsk);
    await finish(tester);
  });

  testWidgets('a server whose key is missing says Needs a key', (tester) async {
    await tester.runAsync(
      () => repo.upsert(
        McpServerConfig(
          id: 'mcp-2',
          title: 'GitHub',
          url: 'https://api.githubcopilot.com/mcp/readonly',
          authKind: McpAuthKind.bearer,
          galleryId: 'github',
          createdAt: DateTime(2026),
        ),
      ),
    );
    await pumpApp(tester);
    await until(tester, find.textContaining(en.mcpSettingsStatusNeedsKey));
    await finish(tester);
  });

  testWidgets('Delete confirms, then removes the server and its secret', (
    tester,
  ) async {
    final fake = await tester.runAsync(
      () => start(modernHandler(tools: [fakeTool('t')])),
    );
    await tester.runAsync(() async {
      final service = McpServerService(repo: repo, keys: keys);
      await service.save(
        McpServerConfig(
          id: 'mcp-3',
          title: 'Mine',
          url: fake!.url,
          authKind: McpAuthKind.bearer,
          createdAt: DateTime(2026),
        ),
        secret: 'tok',
      );
      service.dispose();
    });
    expect(keys.values, {'mcp.mcp-3.key': 'tok'});
    final container = await pumpApp(tester);
    await tapText(tester, 'Mine');
    await tapText(tester, en.mcpSettingsDelete);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text(en.mcpSettingsDeleteConfirm('Mine')), findsOneWidget);
    await tester.tap(find.text(en.mcpSettingsDelete).last);
    await tester.pumpAndSettle();
    // Back on the list, the built-in servers left.
    await until(tester, find.text('GitHub'));
    expect(find.text('Mine'), findsNothing);
    expect(keys.values, {'mcp.mcp-3.key': 'tok'});
    expect(await tester.runAsync(repo.all), hasLength(1));
    final notifications = container.read(notificationServiceProvider.notifier);
    notifications.pendingToast!.action!.onPressed();
    notifications.closeUndoWindows();
    await until(tester, find.text('Mine'));
    expect(keys.values, {'mcp.mcp-3.key': 'tok'});
    await tapText(tester, 'Mine');
    await tapText(tester, en.mcpSettingsDelete);
    await tester.tap(find.text(en.mcpSettingsDelete).last);
    await tester.pumpAndSettle();
    await until(tester, find.text('GitHub'));
    expect(find.text('Mine'), findsNothing);
    await tester.pump(const Duration(seconds: 9));
    container.read(notificationServiceProvider.notifier).closeUndoWindows();
    await settle(tester);
    await tester.runAsync(() async {
      for (var i = 0; i < 100 && keys.values.isNotEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });

    expect(keys.values, isEmpty);
    expect(await tester.runAsync(repo.all), isEmpty);
    await finish(tester);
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
  // A pushed page's transition (450 ms on a phone) ends within it.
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
