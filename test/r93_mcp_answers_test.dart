import 'dart:async';
import 'dart:collection';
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
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/mcp/mcp_gallery.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:buddy/services/mcp/mcp_server_service.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/ui/theme.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_mcp_server.dart';

final en = lookupAppLocalizations(const Locale('en'));
final zh = lookupAppLocalizations(const Locale('zh'));

/// The owner's answers of 2026-11-25 on an MCP server's pages in Settings:
/// a missing key's message, row and dialog all say Add key (SET-49.3 A); a
/// server never listed says so (SET-49.8 A); Context7 restored without its
/// key connects keyless from its setup page (SET-49.2 A); the key dialog's
/// Save waits for a key (XC-70.5 A).
void main() {
  group('screens', () {
    late AppDatabase db;
    late McpServerRepo repo;
    late _Keys keys;
    late ProviderContainer c;

    /// What the pages asked of pumpApp's default Dio, which sends nothing.
    late List<Uri> sent;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = McpServerRepo(db);
      keys = _Keys();
      sent = [];
    });

    tearDown(() async {
      await db.close();
      // A case that passes no Dio expects no request (PLAT-35 line 7).
      expect(sent, isEmpty, reason: 'requests nothing was meant to send');
    });

    /// A Dio that sends nothing: it notes each request in [sent] and
    /// refuses it, so a page expected to send none can't reach a real
    /// server.
    Dio refusing(List<Uri> sent) => Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            sent.add(options.uri);
            handler.reject(
              DioException(requestOptions: options, message: 'no network'),
            );
          },
        ),
      );

    /// Settings' MCP pages under one router, in [locale]; [dio] answers the
    /// built-in servers' addresses. Without one, every request is refused
    /// and noted in [sent]: Context7's page and the others here open real
    /// addresses, which a test must never reach.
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
              dio: dio ?? refusing(sent),
            );
            ref.onDispose(service.dispose);
            return service;
          }),
        ],
      );
      addTearDown(c.dispose);
      final router = GoRouter(
        // A page that asks the key store nothing under the pushed ones.
        initialLocation: '/',
        routes: [
          GoRoute(path: '/', builder: (_, _) => const SizedBox.shrink()),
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

    /// A local MCP server answering with [handle], closed after the case.
    /// flutter_test's HTTP mock answers every request with a 400 and sends
    /// nothing; this case turns it off, so its Dio, [toFake], can reach the
    /// server on the loopback address. Every other case keeps the mock.
    Future<FakeMcpServer> startFake(
      WidgetTester tester,
      FutureOr<void> Function(FakeMcpRequest request) handle,
    ) async {
      final mock = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = mock);
      final fake = (await tester.runAsync(() => FakeMcpServer.start(handle)))!;
      addTearDown(fake.close);
      return fake;
    }

    /// A Dio that sends every request to [fake], whatever its address.
    Dio toFake(FakeMcpServer fake) => Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) =>
              handler.next(options.copyWith(path: fake.url)),
        ),
      );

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

    // SET-49.3 A: the message named Replace key, a button no page with a
    // missing key shows; a URL-kind server's Add key opened Replace URL.
    test('the missing key message names Add key, in both languages', () {
      expect(
        en.mcpSettingsErrorMissingSecret,
        'No key is saved for this server on this device. Add it with Add key.',
      );
      expect(zh.mcpSettingsErrorMissingSecret, '此设备上没有保存这个服务器的密钥。请通过“添加密钥”添加。');
      expect(en.mcpSettingsErrorMissingSecret, contains(en.mcpSettingsAddKey));
      expect(zh.mcpSettingsErrorMissingSecret, contains(zh.mcpSettingsAddKey));
      expect(
        en.mcpSettingsErrorMissingSecretSetup,
        'No key is saved for this server on this device. Enter its key above.',
      );
      expect(
        zh.mcpSettingsErrorMissingSecretSetup,
        '此设备上没有保存这个服务器的密钥。请在上方输入密钥。',
      );
    });

    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = lookupAppLocalizations(locale);
      for (final (kind, label) in [
        (McpAuthKind.bearer, l10n.mcpSettingsBearerToken),
        (McpAuthKind.header, l10n.mcpSettingsHeaderValue),
        (McpAuthKind.url, l10n.mcpSettingsSecretUrl),
      ]) {
        testWidgets('a ${kind.name} server without its key: the message, the '
            'row and the dialog all say Add key ($locale)', (tester) async {
          await tester.runAsync(
            () => repo.upsert(
              McpServerConfig(
                id: 'notes',
                title: 'Notes',
                url: 'https://notes.example.com/mcp',
                authKind: kind,
                headerName: kind == McpAuthKind.header ? 'X-API-Key' : null,
                createdAt: DateTime(2026),
              ),
            ),
          );
          final router = await pumpApp(tester, locale: locale);
          unawaited(router.push('${McpServersScreen.route}/server/notes'));
          await until(tester, find.text(l10n.mcpSettingsErrorMissingSecret));
          expect(find.text(l10n.mcpSettingsAddKey), findsOneWidget);
          expect(find.text(l10n.mcpSettingsReplaceKey), findsNothing);
          expect(find.text(l10n.mcpSettingsReplaceUrl), findsNothing);

          await tester.tap(find.text(l10n.mcpSettingsAddKey));
          await settle(tester);
          expect(dialogTitle(l10n.mcpSettingsAddKey), findsOneWidget);
          expect(
            find.descendant(
              of: find.byType(Dialog),
              matching: find.widgetWithText(TextField, label),
            ),
            findsOneWidget,
            reason: 'the field keeps its kind\'s label',
          );
          await finish(tester);
        });
      }
    }

    testWidgets('a key that is there is still replaced: Replace key, and '
        'Replace URL for a URL-kind server', (tester) async {
      await tester.runAsync(() async {
        for (final (id, kind) in [
          ('bearer', McpAuthKind.bearer),
          ('url', McpAuthKind.url),
        ]) {
          await repo.upsert(
            McpServerConfig(
              id: id,
              title: id,
              url: 'https://$id.example.com/mcp',
              authKind: kind,
              toolPolicy: {
                'find': McpToolInfo.fromJson(
                  fakeTool('find'),
                )!.policy(on: true),
              },
              createdAt: DateTime(2026),
            ),
          );
          await keys.write(McpServerConfig.keyRefFor(id), 'secret');
        }
      });
      final router = await pumpApp(tester);
      for (final (id, title) in [
        ('bearer', en.mcpSettingsReplaceKey),
        ('url', en.mcpSettingsReplaceUrl),
      ]) {
        unawaited(router.push('${McpServersScreen.route}/server/$id'));
        await until(tester, find.text(title));
        expect(find.text(en.mcpSettingsAddKey), findsNothing);
        await tester.tap(find.text(title));
        await settle(tester);
        expect(dialogTitle(title), findsOneWidget);
        await tester.tap(find.text(en.actionCancel));
        await settle(tester);
        router.pop();
        await settle(tester);
      }
      await finish(tester);
    });

    // SET-49.3 A: the setup page has no Add key row; its field is above.
    testWidgets('a setup page whose Connect finds no saved key says to enter '
        'it above, in both languages', (tester) async {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        final l10n = lookupAppLocalizations(locale);
        await tester.runAsync(
          () => repo.upsert(
            mcpContext7
                .draft()
                .copyWith(authKind: McpAuthKind.bearer)
                .withIdentity('mcp-c7', DateTime(2026)),
          ),
        );
        // The key is there as Connect asks, and gone when it is read.
        keys
          ..values['mcp.mcp-c7.key'] = 'ctx7sk-saved'
          ..hasAnswers.addAll([true, false]);
        // Nothing may go out: a Connect that went on would ask Context7's
        // real address.
        final router = await pumpApp(tester, locale: locale);
        unawaited(router.push('${McpServersScreen.route}/add/context7'));
        await settle(tester);
        await tester.tap(find.text(l10n.mcpSettingsConnect));
        await until(tester, find.text(l10n.mcpSettingsErrorMissingSecretSetup));
        expect(find.text(l10n.mcpSettingsErrorMissingSecret), findsNothing);
        expect(sent, isEmpty);
        await finish(tester);
        keys.hasAnswers.clear();
      }
    });

    // SET-49.8 A: Context7 on a fresh install said "This server offers no
    // tools." until first used.
    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = lookupAppLocalizations(locale);
      testWidgets('Context7 on a fresh install says its tools are not listed '
          'yet, not that it offers none ($locale)', (tester) async {
        final router = await pumpApp(tester, locale: locale);
        unawaited(router.push('${McpServersScreen.route}/server/context7'));
        await until(tester, find.text(l10n.mcpSettingsToolsNotListed));
        expect(find.text(l10n.mcpSettingsNoTools), findsNothing);
        expect(find.text(l10n.mcpSettingsRefresh), findsOneWidget);
        await finish(tester);
        // Opening the page lists nothing; Refresh tools does. A listing
        // started on opening shows the same sentence while it loads, so
        // only what was asked tells them apart (PLAT-35 line 7).
        expect(sent, isEmpty);
      });
    }

    test('the not-listed sentence names Refresh tools, in both languages', () {
      expect(
        en.mcpSettingsToolsNotListed,
        'Tools not listed yet. Refresh tools lists them.',
      );
      expect(zh.mcpSettingsToolsNotListed, '尚未列出工具。点“刷新工具”即可列出。');
      expect(en.mcpSettingsToolsNotListed, contains(en.mcpSettingsRefresh));
      expect(zh.mcpSettingsToolsNotListed, contains(zh.mcpSettingsRefresh));
    });

    testWidgets('a server whose listing offered no tools still says it '
        'offers none', (tester) async {
      await tester.runAsync(
        () => repo.upsert(
          McpServerConfig(
            id: 'empty',
            title: 'Empty',
            url: 'https://empty.example.com/mcp',
            createdAt: DateTime(2026),
            status: McpServerStatus(
              checkedAt: DateTime(2026, 11, 25),
              listedHashes: const {},
            ),
          ),
        ),
      );
      final router = await pumpApp(tester);
      unawaited(router.push('${McpServersScreen.route}/server/empty'));
      await until(tester, find.text(en.mcpSettingsNoTools));
      expect(find.text(en.mcpSettingsToolsNotListed), findsNothing);
      await finish(tester);
    });

    // SET-49.2 A: a backup made without keys restores Context7 with its
    // key's kind and no key; its setup page kept that missing key.
    testWidgets('Context7 restored without its key: Connect with the field '
        'empty lists its tools keyless, and Save stores it keyless', (
      tester,
    ) async {
      final tool = fakeTool('query-docs', title: 'Query Documentation');
      final fake = await startFake(tester, (r) async {
        // Keyless, as Context7 serves without a key.
        if (r.header('authorization') != null) return r.status(401);
        await modernHandler(tools: [tool])(r);
      });
      await tester.runAsync(
        () => repo.upsert(
          mcpContext7
              .draft()
              .copyWith(
                authKind: McpAuthKind.bearer,
                toolPolicy: {
                  'query-docs': McpToolInfo.fromJson(tool)!.policy(
                    on: false,
                    approval: ToolApprovalPolicy.alwaysAllow,
                  ),
                },
              )
              .withIdentity('mcp-c7', DateTime(2026)),
        ),
      );
      final router = await pumpApp(tester, dio: toFake(fake));
      unawaited(router.push('${McpServersScreen.route}/server/mcp-c7'));
      await until(tester, find.text(en.mcpSettingsErrorMissingSecret));
      // Its Add key is Context7's setup page.
      await tester.tap(find.text(en.mcpSettingsAddKey));
      await settle(tester);
      expect(find.byType(McpServerSetupScreen), findsOneWidget);
      await tester.tap(find.text(en.mcpSettingsConnect));
      await until(tester, find.text('Query Documentation'));
      expect(find.text(en.mcpSettingsErrorMissingSecretSetup), findsNothing);
      expect(fake.calls('tools/list'), hasLength(1));
      await tester.ensureVisible(find.text(en.actionSave));
      await tester.tap(find.text(en.actionSave));
      await until(tester, find.byType(McpServerSetupScreen), present: false);
      final row = (await tester.runAsync(repo.all))!.single;
      expect(row.id, 'mcp-c7');
      expect(row.authKind, McpAuthKind.none);
      expect(keys.values, isEmpty);
      expect(row.toolPolicy['query-docs']!.on, isFalse, reason: 'kept');
      // Back on its page: keyless, its key there to add.
      await until(tester, find.text(en.mcpSettingsAddKey));
      expect(find.text(en.mcpSettingsErrorMissingSecret), findsNothing);
      await finish(tester);
    });

    // XC-70.5 A: Save closed the dialog on a blank key, saving nothing.
    for (final (kind, row, adding) in [
      (McpAuthKind.bearer, en.mcpSettingsReplaceKey, false),
      (McpAuthKind.url, en.mcpSettingsReplaceUrl, false),
      (McpAuthKind.header, en.mcpSettingsAddKey, true),
    ]) {
      testWidgets('the key dialog ($row, ${kind.name}) greys Save until the '
          'field holds more than spaces; Enter on a blank field does '
          'nothing', (tester) async {
        final fake = await startFake(
          tester,
          modernHandler(tools: [fakeTool('find')]),
        );
        await tester.runAsync(() async {
          await repo.upsert(
            McpServerConfig(
              id: 'notes',
              title: 'Notes',
              url: fake.url,
              authKind: kind,
              headerName: kind == McpAuthKind.header ? 'X-API-Key' : null,
              createdAt: DateTime(2026),
            ),
          );
          if (!adding) await keys.write('mcp.notes.key', 'old');
        });
        final router = await pumpApp(tester, dio: toFake(fake));
        unawaited(router.push('${McpServersScreen.route}/server/notes'));
        await until(tester, find.text(row));
        await tester.tap(find.text(row));
        await settle(tester);
        expect(find.byType(Dialog), findsOneWidget);
        expect(save(tester, en).onPressed, isNull, reason: 'empty');

        await tester.enterText(find.byType(TextField), '   ');
        await tester.pump();
        expect(save(tester, en).onPressed, isNull, reason: 'spaces only');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await settle(tester);
        expect(
          find.byType(Dialog),
          findsOneWidget,
          reason: 'Enter: still open',
        );
        expect(keys.values['mcp.notes.key'], adding ? isNull : 'old');

        final secret = kind == McpAuthKind.url ? '${fake.url}?k=new' : 'new';
        await tester.enterText(find.byType(TextField), secret);
        await tester.pump();
        expect(save(tester, en).onPressed, isNotNull);
        await tester.tap(find.text(en.actionSave));
        await settle(tester);
        expect(find.byType(Dialog), findsNothing);
        await until(tester, find.text('find'));
        expect(keys.values['mcp.notes.key'], secret);
        await finish(tester);
      });
    }
  });
}

class _Keys implements SecureKeyStore {
  final values = <String, String>{};

  /// What [has] answers next, ahead of [values]: a key there as one page
  /// asks and gone when the next reads it.
  final hasAnswers = Queue<bool>();

  @override
  Future<void> write(String keyRef, String secret) async =>
      values[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async => values[keyRef];
  @override
  Future<bool> has(String keyRef) async => hasAnswers.isNotEmpty
      ? hasAnswers.removeFirst()
      : values.containsKey(keyRef);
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
