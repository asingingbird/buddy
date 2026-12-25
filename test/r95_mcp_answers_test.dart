import 'dart:async';
import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/features/settings/mcp/mcp_server_detail_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_server_setup_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_servers_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/mcp/mcp_gallery.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:buddy/services/mcp/mcp_server_service.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/services/mcp/remote_mcp_server.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_mcp_server.dart';

final en = lookupAppLocalizations(const Locale('en'));
final zh = lookupAppLocalizations(const Locale('zh'));

/// The owner's answers of 2026-11-27 on Settings' MCP pages: GitHub on a
/// fresh install reads Add key before the key store answers (SET-52.4 A);
/// a URL-kind server's key dialog saves only a whole URL (SET-52.3 A); a
/// built-in server's failed first use is stored with its error (SET-52.2 A);
/// Connect becomes a Stop while it runs (SET-52.5 A); Refresh tools is
/// greyed while it runs, its Stop spinning in the Tools card (MCP-REFRESH,
/// the owner's note).
void main() {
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

    /// Settings' MCP pages under one router, in [locale]; [dio] is the
    /// service's, so no request reaches a real server.
    Future<GoRouter> pumpApp(
      WidgetTester tester, {
      Locale locale = const Locale('en'),
      Dio? dio,
    }) async {
      tester.view.physicalSize = const Size(1280, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(keys),
          mcpServerServiceProvider.overrideWith((ref) {
            final service = McpServerService(
              repo: repo,
              keys: keys,
              dio: dio ?? refusing(),
            );
            ref.onDispose(service.dispose);
            return service;
          }),
        ],
      );
      addTearDown(c.dispose);
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(path: '/', builder: (_, _) => const SizedBox.shrink()),
          GoRoute(
            path: '/chat',
            builder: (_, _) => Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showMcpToolsSheet(
                    context,
                    selected: const {'context7'},
                    incognito: false,
                    onChanged: (_, _) {},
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
            theme: AppTheme.light(),
            locale: locale,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ),
      );
      await settle(tester);
      return router;
    }

    /// The dialog's Save.
    FilledButton save(WidgetTester tester, AppLocalizations l10n) =>
        tester.widget<FilledButton>(
          find.descendant(
            of: find.byType(Dialog),
            matching: find.widgetWithText(FilledButton, l10n.actionSave),
          ),
        );

    Finder dialogTitle(String title) =>
        find.descendant(of: find.byType(Dialog), matching: find.text(title));

    /// The key rows a server page shows, in order.
    List<String> keyRows(AppLocalizations l10n) => [
      for (final label in [
        l10n.mcpSettingsAddKey,
        l10n.mcpSettingsReplaceKey,
        l10n.mcpSettingsReplaceUrl,
        l10n.mcpSettingsRemoveKey,
        l10n.mcpSettingsSetUpAgain,
      ])
        if (find.text(label).evaluate().isNotEmpty) label,
    ];

    // SET-52.4 A: until the key store answered, GitHub's page read Replace
    // key, Remove key and Set up again; for good when it can't answer.
    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = lookupAppLocalizations(locale);
      for (final (store, label) in [
        (_Store.held, 'has not answered'),
        (_Store.failing, 'can\'t answer'),
        (_Store.answering, 'answers'),
      ]) {
        testWidgets('GitHub on a fresh install reads Add key alone while the '
            'key store $label ($locale)', (tester) async {
          keys.store = store;
          final router = await pumpApp(tester, locale: locale);
          unawaited(router.push('${McpServersScreen.route}/server/github'));
          await until(tester, find.text(l10n.mcpSettingsRefresh));
          // From the first frame the rows show.
          expect(keyRows(l10n), [l10n.mcpSettingsAddKey]);
          for (var i = 0; i < 5; i++) {
            await settle(tester);
            expect(keyRows(l10n), [l10n.mcpSettingsAddKey]);
          }
          // Its Add key opens GitHub's setup page.
          await tester.tap(find.text(l10n.mcpSettingsAddKey));
          await settle(tester);
          expect(find.byType(McpServerSetupScreen), findsOneWidget);
          await finish(tester);
        });
      }
    }

    testWidgets('other servers keep their label while the key store has not '
        'answered: a set-up GitHub and a custom server', (tester) async {
      final tool = McpToolInfo.fromJson(fakeTool('get_me'))!;
      await tester.runAsync(() async {
        await repo.upsert(
          McpServerConfig(
            id: 'github',
            title: 'GitHub',
            url: 'https://api.githubcopilot.com/mcp/readonly',
            authKind: McpAuthKind.bearer,
            galleryId: 'github',
            toolPolicy: {'get_me': tool.policy(on: true)},
            createdAt: DateTime(2026),
            status: McpServerStatus(
              checkedAt: DateTime(2026, 11, 27),
              listedHashes: {'get_me': tool.definitionHash},
            ),
          ),
        );
        await repo.upsert(
          McpServerConfig(
            id: 'notes',
            title: 'Notes',
            url: 'https://notes.example.com/mcp',
            authKind: McpAuthKind.bearer,
            createdAt: DateTime(2026),
          ),
        );
      });
      keys.store = _Store.held;
      final router = await pumpApp(tester);
      unawaited(router.push('${McpServersScreen.route}/server/github'));
      await until(tester, find.text(en.mcpSettingsRefresh));
      expect(keyRows(en), [
        en.mcpSettingsReplaceKey,
        en.mcpSettingsRemoveKey,
        en.mcpSettingsSetUpAgain,
      ]);
      router.pop();
      await settle(tester);
      unawaited(router.push('${McpServersScreen.route}/server/notes'));
      await until(tester, find.text(en.mcpSettingsRefresh));
      expect(keyRows(en), [en.mcpSettingsReplaceKey]);
      await finish(tester);
    });

    // SET-52.3 A: a URL-kind server's key dialog saved any text as its
    // address: a key typed alone took the address's place, kept in clear in
    // its row and shown as its host, and the server stopped connecting.
    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = lookupAppLocalizations(locale);
      for (final (row, adding) in [
        (l10n.mcpSettingsAddKey, true),
        (l10n.mcpSettingsReplaceUrl, false),
      ]) {
        testWidgets('a URL-kind server\'s $row greys Save for a key typed '
            'alone, saying so under the field, and saves a whole URL '
            '($locale)', (tester) async {
          const address = 'https://notes.example.com/mcp';
          const old = '$address?key=old';
          await tester.runAsync(() async {
            await repo.upsert(
              McpServerConfig(
                id: 'notes',
                title: 'Notes',
                url: address,
                authKind: McpAuthKind.url,
                createdAt: DateTime(2026),
              ),
            );
            if (!adding) await keys.write('mcp.notes.key', old);
          });
          final router = await pumpApp(tester, locale: locale);
          unawaited(router.push('${McpServersScreen.route}/server/notes'));
          await until(tester, find.text(row));
          await tester.tap(find.text(row));
          await settle(tester);
          expect(dialogTitle(row), findsOneWidget);
          expect(save(tester, l10n).onPressed, isNull, reason: 'empty');
          expect(find.text(l10n.mcpSettingsSecretUrlWhole), findsNothing);

          await tester.enterText(find.byType(TextField), 'k3y0f1e2d3c4b5a6978');
          await tester.pump();
          expect(save(tester, l10n).onPressed, isNull, reason: 'a key alone');
          expect(find.text(l10n.mcpSettingsSecretUrlWhole), findsOneWidget);
          await tester.testTextInput.receiveAction(TextInputAction.done);
          await settle(tester);
          expect(find.byType(Dialog), findsOneWidget, reason: 'Enter: open');
          expect(
            (await tester.runAsync(() => repo.byId('notes')))!.url,
            address,
          );
          expect(keys.values['mcp.notes.key'], adding ? isNull : old);

          // An address Connect refuses for its safety says why, as Connect.
          await tester.enterText(
            find.byType(TextField),
            'http://notes.example.com/mcp?key=new',
          );
          await tester.pump();
          expect(save(tester, l10n).onPressed, isNull, reason: 'plain http');
          expect(find.text(l10n.endpointInsecureRefused), findsOneWidget);
          expect(find.text(l10n.mcpSettingsSecretUrlWhole), findsNothing);

          await tester.enterText(find.byType(TextField), '$address?key=new');
          await tester.pump();
          expect(save(tester, l10n).onPressed, isNotNull);
          expect(find.text(l10n.mcpSettingsSecretUrlWhole), findsNothing);
          expect(find.text(l10n.endpointInsecureRefused), findsNothing);
          await tester.tap(find.text(l10n.actionSave));
          await settle(tester);
          expect(find.byType(Dialog), findsNothing);
          await settle(tester);
          expect(keys.values['mcp.notes.key'], '$address?key=new');
          expect(
            (await tester.runAsync(() => repo.byId('notes')))!.url,
            address,
          );
          await finish(tester);
        });
      }
    }

    test('the line under the field, in both languages', () {
      expect(
        en.mcpSettingsSecretUrlWhole,
        "Enter the server's whole URL, with its key in it.",
      );
      expect(zh.mcpSettingsSecretUrlWhole, '请输入服务器的完整 URL，其中包含密钥。');
    });

    test('saving refuses a URL-kind secret that is no http or https address '
        'with a host, keeping the row and its key', () async {
      const address = 'https://notes.example.com/mcp';
      final config = McpServerConfig(
        id: 'notes',
        title: 'Notes',
        url: address,
        authKind: McpAuthKind.url,
        createdAt: DateTime(2026),
      );
      await repo.upsert(config);
      await keys.write('mcp.notes.key', '$address?key=old');
      final service = McpServerService(repo: repo, keys: keys, dio: refusing());
      addTearDown(service.dispose);
      for (final secret in [
        'k3y0f1e2d3c4b5a6978',
        'notes.example.com/mcp?key=new',
        'ftp://notes.example.com/mcp?key=new',
        'https:///mcp?key=new',
      ]) {
        await expectLater(
          service.save(config, secret: secret),
          throwsFormatException,
          reason: secret,
        );
      }
      expect((await repo.byId('notes'))!.url, address);
      expect(keys.values['mcp.notes.key'], '$address?key=old');
      // A whole URL saves as before, its query kept with the key alone.
      final row = await service.save(config, secret: '$address?key=new');
      expect(row.url, address);
      expect((await repo.byId('notes'))!.url, address);
      expect(keys.values['mcp.notes.key'], '$address?key=new');
    });

    // SET-52.2 A: Context7 never stored (a fresh install) whose first use
    // failed left no trace: Settings and the chat's sheet kept "Ready to
    // use", and every later turn tried again, silently without it.
    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = lookupAppLocalizations(locale);
      testWidgets('Context7\'s failed first use reads Error with the reason '
          'in Settings, on its page and in the chat\'s sheet; a later use '
          'that works sets it up ($locale)', (tester) async {
        var up = false;
        final tool = fakeTool('query-docs', title: 'Query Documentation');
        final fake = await tester.runAsync(
          () => FakeMcpServer.start((r) async {
            if (!up) return r.status(503);
            await modernHandler(tools: [tool])(r);
          }),
        );
        addTearDown(() => fake!.close());
        final router = await pumpApp(
          tester,
          locale: locale,
          dio: toFake(fake!),
        );
        final offered = await tester.runAsync(
          () => c.read(mcpServerServiceProvider).toolsForTurn(['context7']),
        );
        expect(offered, isEmpty);
        expect(fake.requests, isNotEmpty);
        // The status is written as the list fails, unawaited.
        await settle(tester);
        final stored = (await tester.runAsync(() => repo.byId('context7')))!;
        expect(stored.galleryId, 'context7');
        expect(stored.url, mcpContext7.url);
        expect(stored.status.error, isNotNull);
        expect(stored.neverListed, isTrue, reason: 'still to set up');
        expect(stored.toolPolicy, isEmpty);

        // Settings › MCP servers: Error, with the reason under it.
        unawaited(router.push(McpServersScreen.route));
        await until(
          tester,
          find.textContaining(l10n.mcpSettingsErrorHttp(503)),
        );
        expect(
          find.text(
            '${l10n.mcpSettingsStatusLine(l10n.mcpSettingsStatusError, l10n.mcpSettingsToolCount(0))}'
            '\n${l10n.mcpSettingsErrorHttp(503)}',
          ),
          findsOneWidget,
        );
        expect(find.text(l10n.mcpBuiltInReady), findsNothing);
        // Its page: Error in its header, the reason in its Tools card.
        await tester.tap(find.text('Context7'));
        await until(tester, find.byType(McpServerDetailScreen));
        expect(
          find.text(
            l10n.mcpSettingsStatusLine(
              l10n.mcpSettingsStatusError,
              l10n.mcpSettingsToolCount(0),
            ),
          ),
          findsOneWidget,
        );
        expect(find.text(l10n.mcpSettingsErrorHttp(503)), findsOneWidget);
        expect(find.text(l10n.mcpSettingsStatusNotChecked), findsNothing);
        router.go('/chat');
        await settle(tester);
        // The chat's MCP servers sheet: Error, as a stored server's.
        await tester.tap(find.text('open sheet'));
        await until(tester, find.text('Context7'));
        Finder row(String name) => find.widgetWithText(ListTile, name);
        expect(
          find.descendant(
            of: row('Context7'),
            matching: find.textContaining(l10n.mcpSettingsStatusError),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: row('Context7'),
            matching: find.textContaining(l10n.mcpBuiltInReady),
          ),
          findsNothing,
        );

        // A later use that works sets it up: its tools chosen, Connected.
        up = true;
        final later = await tester.runAsync(
          () => c.read(mcpServerServiceProvider).toolsForTurn(['context7']),
        );
        expect(later, isNotEmpty);
        await settle(tester);
        final set = (await tester.runAsync(() => repo.byId('context7')))!;
        expect(set.neverListed, isFalse);
        expect(set.toolPolicy['query-docs']!.on, isTrue);
        expect(set.status.error, isNull);
        router.go(McpServersScreen.route);
        await until(
          tester,
          find.textContaining(
            l10n.mcpSettingsStatusLine(
              l10n.mcpSettingsStatusConnected,
              l10n.mcpSettingsToolCount(1),
            ),
          ),
        );
        await finish(tester);
      });
    }

    // REG-315 line 4: a key saved while Refresh tools runs closes the old
    // key's connection, and its list, cut off, ended after the Save's own
    // refresh began: its "Couldn't reach the server" took the Tools card
    // from the new key's list, the spinning Stop gone while it ran, and the
    // row saved the error although the server was never at fault.
    testWidgets('a key saved while Refresh tools runs keeps the spinning Stop '
        "for the new key's list, with no error shown or saved", (tester) async {
      final fake = await tester.runAsync(
        () => FakeMcpServer.start((r) => Completer<void>().future),
      );
      addTearDown(() => fake!.close());
      final tool = McpToolInfo.fromJson(fakeTool('find'))!;
      final checked = DateTime(2026, 11, 26);
      await tester.runAsync(() async {
        await repo.upsert(
          McpServerConfig(
            id: 'notes',
            title: 'Notes',
            url: 'https://notes.example.com/mcp',
            authKind: McpAuthKind.bearer,
            toolPolicy: {'find': tool.policy(on: true)},
            createdAt: DateTime(2026),
            status: McpServerStatus(
              checkedAt: checked,
              listedHashes: {'find': tool.definitionHash},
            ),
          ),
        );
        await keys.write('mcp.notes.key', 'old-key');
      });
      final router = await pumpApp(tester, dio: toFake(fake!));
      unawaited(router.push('${McpServersScreen.route}/server/notes'));
      await until(tester, find.text(en.mcpSettingsRefresh));
      await tester.tap(find.text(en.mcpSettingsRefresh));
      final stop = find.byType(CircleStopButton);
      await until(tester, stop);
      await arrived(tester, fake);

      await tester.tap(find.text(en.mcpSettingsReplaceKey));
      await settle(tester);
      await tester.enterText(find.byType(TextField), 'new-key');
      await tester.pump();
      await tester.tap(find.text(en.actionSave));
      for (
        var i = 0;
        i < 50 &&
            !fake.requests.any(
              (r) => r.header('authorization') == 'Bearer new-key',
            );
        i++
      ) {
        await settle(tester);
      }
      for (var i = 0; i < 5; i++) {
        await settle(tester);
      }
      expect([
        for (final r in fake.requests) r.header('authorization'),
      ], containsAllInOrder(['Bearer old-key', 'Bearer new-key']));
      expect(find.text(en.mcpSettingsErrorNetwork), findsNothing);
      expect(stop, findsOneWidget, reason: "the new key's list still runs");
      expect(tester.widget<CircleStopButton>(stop).spinning, isTrue);
      final row = (await tester.runAsync(() => repo.byId('notes')))!;
      expect(row.status.error, isNull);
      expect(row.status.checkedAt, checked);
      await finish(tester);
    });

    // SET-52.5 A: Connect showed a spinner for up to its 30 s deadline with
    // no Stop; Refresh tools on a server's page did the same.
    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = lookupAppLocalizations(locale);
      final stop = find
          .widgetWithText(FilledButton, l10n.actionStop)
          .hitTestable();
      final connect = find
          .widgetWithText(FilledButton, l10n.mcpSettingsConnect)
          .hitTestable();
      testWidgets('Connect becomes a Stop in its place while it runs; Stop '
          'ends it and gives Connect back with no error ($locale)', (
        tester,
      ) async {
        // A server that never answers.
        final fake = await tester.runAsync(
          () => FakeMcpServer.start((r) => Completer<void>().future),
        );
        addTearDown(() => fake!.close());
        final router = await pumpApp(tester, locale: locale, dio: Dio());
        unawaited(router.push('${McpServersScreen.route}/add/custom'));
        await settle(tester);
        final fields = find.byType(TextField);
        await tester.enterText(fields.at(0), 'Notes');
        await tester.enterText(fields.at(1), fake!.url);
        await tester.pump();
        final idle = tester.getSize(connect);
        expect(stop, findsNothing);

        await tester.tap(connect);
        await until(tester, stop);
        await arrived(tester, fake);
        expect(connect, findsNothing, reason: 'the Stop in its place');
        expect(find.text(l10n.mcpSettingsStatusConnecting), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        // In Connect's place, at the slot's width, its label on one line.
        expect(tester.getSize(stop), idle);
        expect(
          tester.getTopLeft(stop),
          tester.getTopLeft(
            find.widgetWithText(FilledButton, l10n.mcpSettingsConnect),
          ),
        );
        final line = tester.getSize(find.text(l10n.mcpSettingsConnect)).height;
        expect(
          tester.getSize(find.text(l10n.actionStop).hitTestable()).height,
          line,
        );

        await tester.tap(stop);
        await tester.pump();
        expect(connect, findsOneWidget, reason: 'back at once');
        expect(stop, findsNothing);
        expect(
          tester.widget<FilledButton>(connect).onPressed,
          isNotNull,
          reason: 'Connect again',
        );
        // Past the 30 s deadline: the attempt ended, so no error comes.
        await tester.pump(const Duration(seconds: 31));
        await settle(tester);
        for (final error in [
          l10n.mcpSettingsErrorTimeout,
          l10n.mcpSettingsErrorNetwork,
          l10n.errorGeneral,
        ]) {
          expect(find.text(error), findsNothing);
        }
        expect(
          find.text(l10n.mcpSettingsToolsLabel.toUpperCase()),
          findsNothing,
        );
        await finish(tester);
      });

      // MCP-REFRESH, the owner's note (2026-11-27): "grey the refresh
      // button in the row and show the spinning stop button in the card".
      testWidgets('while Refresh tools runs its row is greyed and the Tools '
          "card's spinner is the spinning Stop, which ends it and gives the "
          'page back as it was ($locale)', (tester) async {
        final fake = await tester.runAsync(
          () => FakeMcpServer.start((r) => Completer<void>().future),
        );
        addTearDown(() => fake!.close());
        final tool = McpToolInfo.fromJson(fakeTool('find'))!;
        final checked = DateTime(2026, 11, 26);
        await tester.runAsync(
          () => repo.upsert(
            McpServerConfig(
              id: 'notes',
              title: 'Notes',
              url: fake!.url,
              toolPolicy: {'find': tool.policy(on: true)},
              createdAt: DateTime(2026),
              status: McpServerStatus(
                checkedAt: checked,
                listedHashes: {'find': tool.definitionHash},
              ),
            ),
          ),
        );
        final router = await pumpApp(tester, locale: locale, dio: Dio());
        unawaited(router.push('${McpServersScreen.route}/server/notes'));
        await until(tester, find.text(l10n.mcpSettingsRefresh));
        final refresh = find.widgetWithText(ListTile, l10n.mcpSettingsRefresh);
        final stopRow = find.widgetWithText(ListTile, l10n.actionStop);
        // The Tools card: the second card, under its label.
        final toolsCard = find.byType(SettingsCard).at(1);
        final stop = find.descendant(
          of: toolsCard,
          matching: find.byType(CircleStopButton),
        );
        final rowSize = tester.getSize(refresh);
        expect(tester.widget<ListTile>(refresh).enabled, isTrue);
        expect(stop, findsNothing);

        await tester.tap(refresh);
        await until(tester, stop);
        await arrived(tester, fake!);
        final asked = fake.requests.length;
        // The row stays, greyed: no Stop row in its place.
        expect(refresh, findsOneWidget);
        expect(stopRow, findsNothing);
        expect(tester.widget<ListTile>(refresh).enabled, isFalse);
        expect(tester.widget<ListTile>(refresh).onTap, isNull);
        expect(tester.getSize(refresh), rowSize);
        // A tap on it asks nothing more.
        await tester.tap(refresh, warnIfMissed: false);
        await settle(tester);
        expect(fake.requests, hasLength(asked));
        // The card's one moving sign is the spinning Stop, centred in it,
        // in the list's place; no blue spinner.
        expect(find.byType(CircularProgressIndicator), findsNothing);
        final button = tester.widget<CircleStopButton>(stop);
        expect(button.spinning, isTrue);
        expect(button.progress, isNull);
        expect(
          find.descendant(of: stop, matching: find.byType(StopGlyph)),
          findsOneWidget,
        );
        expect(
          tester.getCenter(stop).dx,
          closeTo(tester.getCenter(toolsCard).dx, 0.5),
        );
        expect(find.text('find'), findsNothing, reason: 'in the list place');

        await tester.tap(stop);
        await tester.pump();
        expect(stop, findsNothing, reason: 'gone at once');
        expect(tester.widget<ListTile>(refresh).enabled, isTrue);
        expect(stopRow, findsNothing);
        expect(find.text('find'), findsOneWidget, reason: 'its tools kept');
        // Past the 30 s deadline: no error comes, and none is saved.
        await tester.pump(const Duration(seconds: 31));
        await settle(tester);
        expect(find.text(l10n.mcpSettingsErrorTimeout), findsNothing);
        expect(find.text(l10n.errorGeneral), findsNothing);
        expect(
          find.text(
            l10n.mcpSettingsStatusLine(
              l10n.mcpSettingsStatusConnected,
              l10n.mcpSettingsToolCount(1),
            ),
          ),
          findsOneWidget,
        );
        final row = (await tester.runAsync(() => repo.byId('notes')))!;
        expect(row.status.error, isNull);
        expect(row.status.checkedAt, checked);
        await finish(tester);
      });
    }

    // MCP-LEAVE A (kept by the owner, 2026-11-27): leaving the setup page
    // ends a running Connect, so its request is not held to the 30 s
    // deadline (SET-54 line 11: nothing tested it).
    testWidgets('leaving the setup page ends a running Connect', (
      tester,
    ) async {
      // A server that never answers.
      final fake = await tester.runAsync(
        () => FakeMcpServer.start((r) => Completer<void>().future),
      );
      addTearDown(() => fake!.close());
      final sent = <CancelToken?>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              sent.add(options.cancelToken);
              handler.next(options);
            },
          ),
        );
      final router = await pumpApp(tester, dio: dio);
      unawaited(router.push('${McpServersScreen.route}/add/custom'));
      await settle(tester);
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'Notes');
      await tester.enterText(fields.at(1), fake!.url);
      await tester.pump();
      await tester.tap(
        find.widgetWithText(FilledButton, en.mcpSettingsConnect).hitTestable(),
      );
      await until(
        tester,
        find.widgetWithText(FilledButton, en.actionStop).hitTestable(),
      );
      await arrived(tester, fake);
      final request = sent.single!;
      expect(request.isCancelled, isFalse, reason: 'still connecting');

      router.pop();
      await settle(tester);
      expect(find.byType(McpServerSetupScreen), findsNothing);
      expect(request.isCancelled, isTrue, reason: 'leaving ended Connect');
      await finish(tester);
    });

    testWidgets('Enter on Refresh tools puts the focus on its Stop in the '
        'Tools card, and the Stop gives it back to Refresh tools', (
      tester,
    ) async {
      final fake = await tester.runAsync(
        () => FakeMcpServer.start((r) => Completer<void>().future),
      );
      addTearDown(() => fake!.close());
      final tool = McpToolInfo.fromJson(fakeTool('find'))!;
      await tester.runAsync(
        () => repo.upsert(
          McpServerConfig(
            id: 'notes',
            title: 'Notes',
            url: fake!.url,
            toolPolicy: {'find': tool.policy(on: true)},
            createdAt: DateTime(2026),
          ),
        ),
      );
      final router = await pumpApp(tester, dio: Dio());
      unawaited(router.push('${McpServersScreen.route}/server/notes'));
      await until(tester, find.text(en.mcpSettingsRefresh));
      final refresh = find.widgetWithText(ListTile, en.mcpSettingsRefresh);
      bool focusedIn(Finder finder) {
        final focus = FocusManager.instance.primaryFocus?.context;
        if (focus == null) return false;
        final target = finder.evaluate().single;
        var found = false;
        (focus as Element).visitAncestorElements((e) {
          found = e == target;
          return !found;
        });
        return found || focus == target;
      }

      for (var i = 0; i < 30 && !focusedIn(refresh); i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      expect(focusedIn(refresh), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      final stop = find.byType(CircleStopButton);
      await until(tester, stop);
      await arrived(tester, fake!);
      expect(focusedIn(stop), isTrue, reason: 'Enter lands on its Stop');
      // A second Enter stops it, and does not start another.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(stop, findsNothing);
      expect(fake.requests, hasLength(1));
      expect(focusedIn(refresh), isTrue, reason: 'back on Refresh tools');

      // Focus moved off the Stop meanwhile stays where it went.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await until(tester, stop);
      expect(focusedIn(stop), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final elsewhere = FocusManager.instance.primaryFocus;
      expect(focusedIn(stop), isFalse);
      await tester.tap(stop);
      await settle(tester);
      expect(FocusManager.instance.primaryFocus, elsewhere);
      await finish(tester);
    });
  });

  group('stop', () {
    final previous = HttpOverrides.current;
    setUp(() => HttpOverrides.global = null);
    tearDown(() => HttpOverrides.global = previous);

    test('a Stop ends only its own wait on a list another caller shares; '
        'alone, it ends the request', () async {
      var gate = Completer<void>();
      final fake = await FakeMcpServer.start((r) async {
        await gate.future;
        await modernHandler(tools: [fakeTool('find')])(r);
      });
      addTearDown(fake.close);
      // Each list's end, as the service records it: its tool count, or
      // why it failed.
      final ends = <Object>[];
      final server = RemoteMcpServer.fromConfig(
        McpServerConfig(
          id: 'notes',
          title: 'Notes',
          url: fake.url,
          createdAt: DateTime(2026),
        ),
        onListed: (tools, error) => ends.add(error ?? tools!.length),
      );
      addTearDown(server.close);
      Future<void> listsEnded(int count) async {
        for (var i = 0; i < 100 && ends.length < count; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(ends, hasLength(count));
      }

      // A chat turn's list (no Stop) and Refresh tools' share one request.
      final turn = server.listTools();
      final refresh = CancelToken();
      final stopped = server.listTools(refresh: true, cancel: refresh);
      refresh.cancel();
      await expectLater(stopped, throwsA(isA<McpCancelledException>()));
      gate.complete();
      expect((await turn).map((t) => t.name), ['find']);
      expect(fake.calls('tools/list'), hasLength(1));
      expect(ends, [1]);

      // Alone, its Stop ends the request: the next list asks again.
      gate = Completer<void>();
      final alone = CancelToken();
      final stoppedAlone = server.listTools(refresh: true, cancel: alone);
      while (fake.calls('tools/list').length < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      alone.cancel();
      await expectLater(stoppedAlone, throwsA(isA<McpCancelledException>()));
      // The request itself ended, unanswered.
      await listsEnded(2);
      expect(ends.last, isA<McpCancelledException>());
      final again = server.listTools(refresh: true);
      while (fake.calls('tools/list').length < 3) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      gate.complete();
      expect((await again).map((t) => t.name), ['find']);
    });

    test('Connect\'s Stop ends the service\'s connect', () async {
      final fake = await FakeMcpServer.start((r) => Completer<void>().future);
      addTearDown(fake.close);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final service = McpServerService(repo: McpServerRepo(db), keys: _Keys());
      addTearDown(service.dispose);
      final cancel = CancelToken();
      final connecting = service.connect(
        McpServerConfig(
          id: 'notes',
          title: 'Notes',
          url: fake.url,
          createdAt: DateTime(2026),
        ),
        cancel: cancel,
      );
      while (fake.requests.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      cancel.cancel();
      await expectLater(connecting, throwsA(isA<McpCancelledException>()));
    });
  });

  group('service', () {
    late AppDatabase db;
    late McpServerRepo repo;
    late _Keys keys;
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

    /// Lets the service's unawaited status writes run.
    Future<void> written() =>
        Future<void>.delayed(const Duration(milliseconds: 200));

    test(
      'a never-stored built-in server whose first use fails is stored '
      'with the error, never listed; GitHub before its token is not',
      () async {
        final fake = await FakeMcpServer.start((r) => r.status(503));
        addTearDown(fake.close);
        final service = McpServerService(
          repo: repo,
          keys: keys,
          dio: toFake(fake),
        );
        addTearDown(service.dispose);
        expect(await service.toolsForTurn(['context7', 'github']), isEmpty);
        await written();
        final context7 = (await repo.byId('context7'))!;
        expect(context7.status.error, 'http:503');
        expect(context7.status.checkedAt, isNotNull);
        expect(context7.status.listedHashes, isNull);
        expect(context7.toolPolicy, isEmpty);
        expect(await repo.byId('github'), isNull, reason: 'needs its key');
        final listed = mcpWithBuiltIns(await repo.all());
        expect(listed.map((s) => s.id), ['context7', 'github']);
        final built = listed.first;
        expect(built.builtIn, isTrue);
        expect(built.neverListed, isTrue);
        expect(built.status.error, 'http:503');
      },
    );

    test('a server no longer stored (a custom one deleted meanwhile) whose '
        'list fails stays gone', () async {
      final fake = await FakeMcpServer.start((r) => r.status(503));
      addTearDown(fake.close);
      final service = McpServerService(
        repo: repo,
        keys: keys,
        dio: toFake(fake),
      );
      addTearDown(service.dispose);
      final notes = McpServerConfig(
        id: 'notes',
        title: 'Notes',
        url: 'https://notes.example.com/mcp',
        createdAt: DateTime(2026),
      );
      await expectLater(service.tools(notes), throwsA(isA<McpException>()));
      await written();
      expect(await repo.byId('notes'), isNull);
    });

    // REG-315 line 4: since dc2bbf04 a call a closed client cut off reads
    // "Could not reach the server." (REG-303 line 8), and the same failure
    // reached the server's saved status: a list Buddy cut off itself (a
    // Save, or a Delete in its Undo window) left the row reading Error.
    for (final how in ['a Delete in its Undo window', 'a Save']) {
      test('a list cut off by $how keeps the row as it was, and reads '
          '"Could not reach the server."', () async {
        final fake = await FakeMcpServer.start((r) => Completer<void>().future);
        addTearDown(fake.close);
        final removing = <String>{};
        final service = McpServerService(
          repo: repo,
          keys: keys,
          dio: toFake(fake),
          removingServers: () => removing,
        );
        addTearDown(service.dispose);
        final tool = McpToolInfo.fromJson(fakeTool('find'))!;
        final checked = DateTime(2026, 11, 27);
        final notes = McpServerConfig(
          id: 'notes',
          title: 'Notes',
          url: 'https://notes.example.com/mcp',
          toolPolicy: {'find': tool.policy(on: true)},
          createdAt: DateTime(2026),
          status: McpServerStatus(
            checkedAt: checked,
            listedHashes: {'find': tool.definitionHash},
          ),
        );
        await repo.upsert(notes);
        final listing = service.tools(notes, refresh: true);
        for (var i = 0; i < 200 && fake.requests.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(fake.requests, isNotEmpty);
        if (how == 'a Save') {
          await service.save(notes);
        } else {
          // What a Delete does until its Undo window closes.
          removing.add('notes');
          service.stopServer('notes');
        }
        await expectLater(
          listing,
          throwsA(
            isA<McpNetworkException>().having(
              (e) => e.message,
              'message',
              'Could not reach the server.',
            ),
          ),
        );
        // A server waiting to be deleted refuses the same way, unrecorded.
        if (removing.isNotEmpty) {
          await expectLater(
            service.tools(notes, refresh: true),
            throwsA(isA<McpNetworkException>()),
          );
        }
        await written();
        final row = (await repo.byId('notes'))!;
        expect(row.status.error, isNull, reason: 'not the server at fault');
        expect(row.status.checkedAt, checked);
        expect(row.status.listedHashes, {'find': tool.definitionHash});
      });
    }

    test('a server that cannot be reached still saves the error', () async {
      final service = McpServerService(repo: repo, keys: keys, dio: refusing());
      addTearDown(service.dispose);
      final notes = McpServerConfig(
        id: 'notes',
        title: 'Notes',
        url: 'https://notes.example.com/mcp',
        createdAt: DateTime(2026),
      );
      await repo.upsert(notes);
      await expectLater(
        service.tools(notes, refresh: true),
        throwsA(isA<McpNetworkException>()),
      );
      await written();
      expect((await repo.byId('notes'))!.status.error, 'network');
    });

    test('a first use that is stopped stores nothing', () async {
      final service = McpServerService(
        repo: repo,
        keys: keys,
        dio: Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) => handler.reject(
                DioException.requestCancelled(
                  requestOptions: options,
                  reason: 'stopped',
                ),
              ),
            ),
          ),
      );
      addTearDown(service.dispose);
      expect(await service.toolsForTurn(['context7']), isEmpty);
      await written();
      expect(await repo.byId('context7'), isNull);
    });

    test('the failure never writes over a row stored meanwhile', () async {
      final tool = McpToolInfo.fromJson(fakeTool('query-docs'))!;
      final set = mcpContext7.unsaved().copyWith(
        toolPolicy: {'query-docs': tool.policy(on: true)},
        status: McpServerStatus(
          checkedAt: DateTime(2026, 11, 27),
          listedHashes: {'query-docs': tool.definitionHash},
        ),
      );
      await repo.upsert(set);
      await repo.insertIfAbsent(
        mcpContext7.unsaved().copyWith(
          status: McpServerStatus(
            checkedAt: DateTime(2026, 11, 28),
            error: 'network',
          ),
        ),
      );
      final row = (await repo.byId('context7'))!;
      expect(row.toolPolicy.keys, ['query-docs']);
      expect(row.status.error, isNull);
      expect(row.status.checkedAt, DateTime(2026, 11, 27));
    });
  });
}

/// A Dio that sends nothing: it refuses every request, so no page reaches
/// a real server.
Dio refusing([List<Uri>? sent]) => Dio()
  ..interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        sent?.add(options.uri);
        handler.reject(
          DioException(requestOptions: options, message: 'no network'),
        );
      },
    ),
  );

/// A Dio that sends every request to [fake], whatever its address.
Dio toFake(FakeMcpServer fake) => Dio()
  ..interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) =>
          handler.next(options.copyWith(path: fake.url)),
    ),
  );

/// How the key store's `has` answers: at once, never (a locked keyring
/// still retrying), or with an error (a store that can't answer).
enum _Store { answering, held, failing }

class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  var store = _Store.answering;

  @override
  Future<void> write(String keyRef, String secret) async =>
      values[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async => values[keyRef];
  @override
  Future<bool> has(String keyRef) => switch (store) {
    _Store.answering => Future.value(values.containsKey(keyRef)),
    _Store.held => Completer<bool>().future,
    _Store.failing => Future.error(StateError('key store unavailable')),
  };
  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);
}

/// Pumps, letting real I/O run, until [fake] has a request.
Future<void> arrived(WidgetTester tester, FakeMcpServer fake) async {
  for (var i = 0; i < 200 && fake.requests.isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  expect(fake.requests, isNotEmpty, reason: 'the request went out');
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
