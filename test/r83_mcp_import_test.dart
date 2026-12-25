import 'dart:convert';
import 'dart:io';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/settings/mcp/mcp_server_detail_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_server_setup_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_servers_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_sharing.dart';
import 'package:buddy/features/settings/mcp/mcp_widgets.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/incoming/incoming_file_service.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/row_menu.dart';
import 'support/speed_dial.dart';

/// The owner's answers of 2026-11-18 on Settings › MCP servers: SET-41.1 A
/// (Import of a server already added says so, with Open and Add a copy),
/// REG-276.9 A (Share asks about a personal address in its own words when no
/// key is saved) and IMP-27 A (a `.bs` opened from another app opens
/// the filled-in add page, as Import does).
void main() {
  // The phone-width checks measure: drawn with a phone's fonts.
  setUpAll(loadRealFonts);

  // The owner's words (SET-41.1 A; REG-276.9 A).
  String addedTitle(String locale, String name) =>
      locale == 'zh' ? '$name 已添加' : '$name is already added';
  String addedBody(String locale) => locale == 'zh'
      ? '你的 MCP 服务器中已有相同地址的这个服务器。要打开它，还是再添加一份？'
      : 'It is in your MCP servers with the same address. Open it, or add a '
            'second copy?';
  String addCopy(String locale) => locale == 'zh' ? '添加副本' : 'Add a copy';
  String open(String locale) => locale == 'zh' ? '打开' : 'Open';
  String addressTitle(String locale, String name) =>
      locale == 'zh' ? '要包含 $name 的地址吗？' : 'Include the address of $name?';
  String addressBody(String locale) => locale == 'zh'
      ? '它的地址看起来是个人专属的，可能含有密钥。拿到含有该地址的文件的人就能以你的身份使用该服务器。'
            '不包含时，文件不含该地址，导入的人需填写自己的地址。'
      : 'Its address looks personal, so it may hold a secret. Anyone who gets '
            'the file with it can use the server as you. Without it, the file '
            'leaves the address out, and whoever imports it enters their own.';
  String withAddress(String locale) =>
      locale == 'zh' ? '包含地址' : 'Include address';
  String withoutAddress(String locale) =>
      locale == 'zh' ? '不含地址分享' : 'Share without address';

  final home = McpServerConfig(
    id: 'home',
    title: 'Home',
    url: 'https://home.example/mcp',
    authKind: McpAuthKind.bearer,
    createdAt: DateTime(2026),
  );
  final github = McpServerConfig(
    id: 'gh',
    title: 'GitHub',
    url: 'https://api.githubcopilot.com/mcp/',
    authKind: McpAuthKind.bearer,
    galleryId: 'github',
    createdAt: DateTime(2026, 1, 2),
  );
  const personalUrl =
      'https://mcp.api-inference.modelscope.net/3f9a0c1b2d4e4a7b/mcp';

  late AppDatabase db;
  late _Keys keys;
  late ProviderContainer container;
  late _Files files;
  late FileSelectorPlatform previousFiles;
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('r83-mcp-');
    db = AppDatabase(NativeDatabase.memory());
    keys = _Keys();
    files = _Files('${root.path}/shared.bs');
    previousFiles = FileSelectorPlatform.instance;
    FileSelectorPlatform.instance = files;
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(keys),
      ],
    );
  });

  tearDown(() async {
    FileSelectorPlatform.instance = previousFiles;
    container.dispose();
    await db.close();
    await root.delete(recursive: true);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  Future<GoRouter> pumpPages(
    WidgetTester tester, {
    String locale = 'en',
    List<McpServerConfig> servers = const [],
    Size size = const Size(1280, 800),
  }) async {
    // Share saves through the desktop's Save as… (the fake [_Files]).
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      for (final s in servers) {
        await container.read(mcpServerRepoProvider).upsert(s);
      }
    });
    final router = GoRouter(
      initialLocation: McpServersScreen.route,
      routes: [
        GoRoute(
          path: McpServersScreen.route,
          builder: (_, _) => const McpServersScreen(),
        ),
        GoRoute(
          path: '${McpServersScreen.route}/add/:entry',
          builder: (_, s) => McpServerSetupScreen(
            entryId: s.pathParameters['entry']!,
            prefill: s.extra is McpServerPrefill
                ? s.extra! as McpServerPrefill
                : null,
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
        container: container,
        child: MaterialApp.router(
          routerConfig: router,
          theme: AppTheme.light(),
          locale: Locale(locale),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ),
    );
    await settle(tester);
    return router;
  }

  Future<void> finish(WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 31));
  }

  XFile shared(McpServerConfig server, {String? url}) => XFile.fromData(
    Uint8List.fromList(
      utf8.encode(
        McpShareDocument.encode(
          url == null
              ? server
              : McpServerConfig(
                  id: server.id,
                  title: server.title,
                  url: url,
                  authKind: server.authKind,
                  galleryId: server.galleryId,
                  createdAt: server.createdAt,
                ),
        ),
      ),
    ),
    name: '${server.title}.bs',
    path: '${root.path}/${server.title}.bs',
  );

  Future<void> importFile(WidgetTester tester, String locale) async {
    final l10n = lookupAppLocalizations(Locale(locale));
    await chooseNew(tester, l10n.mcpSettingsAdd, l10n.agentImport);
    await settle(tester);
  }

  Future<List<McpServerConfig>> saved(WidgetTester tester) async =>
      (await tester.runAsync(
        () => container.read(mcpServerRepoProvider).all(),
      ))!;

  group('SET-41.1 A: Import of a server already added says so', () {
    for (final locale in ['en', 'zh']) {
      final l10n = lookupAppLocalizations(Locale(locale));

      testWidgets('the same address, any case and a last /: the question, '
          'and Cancel opens nothing ($locale)', (tester) async {
        files.open = shared(home, url: 'https://HOME.example/mcp/');
        final router = await pumpPages(tester, locale: locale, servers: [home]);
        await importFile(tester, locale);
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.text(addedTitle(locale, 'Home')), findsOneWidget);
        expect(find.text(addedBody(locale)), findsOneWidget);
        expect(find.text(l10n.actionCancel), findsOneWidget);
        expect(find.text(addCopy(locale)), findsOneWidget);
        // Open is the filled, focused button.
        final opens = find.widgetWithText(FilledButton, open(locale));
        expect(opens, findsOneWidget);
        expect(tester.widget<FilledButton>(opens).autofocus, isTrue);
        await tester.tap(find.text(l10n.actionCancel));
        await settle(tester);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byType(McpServerSetupScreen), findsNothing);
        expect(router.state.uri.path, McpServersScreen.route);
        expect(await saved(tester), hasLength(1));
        await finish(tester);
      });

      testWidgets('Open opens its page ($locale)', (tester) async {
        files.open = shared(home);
        final router = await pumpPages(tester, locale: locale, servers: [home]);
        await importFile(tester, locale);
        await tester.tap(find.text(open(locale)));
        await settle(tester);
        expect(router.state.uri.path, '${McpServersScreen.route}/server/home');
        expect(find.byType(McpServerDetailScreen), findsOneWidget);
        expect(find.byType(McpServerSetupScreen), findsNothing);
        await finish(tester);
      });

      testWidgets('Add a copy opens the add page filled in, as for a new '
          'one ($locale)', (tester) async {
        files.open = shared(home);
        await pumpPages(tester, locale: locale, servers: [home]);
        await importFile(tester, locale);
        expect(find.text(addedTitle(locale, 'Home')), findsOneWidget);
        await tester.tap(find.text(addCopy(locale)));
        await settle(tester);
        final setup = tester.widget<McpServerSetupScreen>(
          find.byType(McpServerSetupScreen),
        );
        expect(setup.entryId, mcpCustomServerId);
        expect(setup.prefill?.url, 'https://home.example/mcp');
        expect(setup.prefill?.forServer, isNull);
        await finish(tester);
      });

      testWidgets('a built-in server\'s file opens its setup page filled in, '
          'saving as that server, never a copy ($locale)', (tester) async {
        files.open = shared(github);
        await pumpPages(tester, locale: locale, servers: [github]);
        await importFile(tester, locale);
        expect(find.text(addedTitle(locale, 'GitHub')), findsNothing);
        final setup = tester.widget<McpServerSetupScreen>(
          find.byType(McpServerSetupScreen),
        );
        expect(setup.entryId, 'github');
        expect(setup.prefill?.url, 'https://api.githubcopilot.com/mcp/');
        expect(setup.prefill?.forServer?.id, 'gh');
        await finish(tester);
      });
    }

    // The same address: any case, without a query or a last "/".
    for (final (label, saved, shared_) in [
      (
        'a saved query',
        'https://home.example/mcp?region=eu',
        'https://home.example/mcp',
      ),
      (
        'the path\'s case and a last /',
        'https://home.example/MCP',
        'https://home.example/mcp/',
      ),
    ]) {
      testWidgets('$label is still the same address', (tester) async {
        final server = McpServerConfig(
          id: 'q',
          title: 'Queried',
          url: saved,
          authKind: McpAuthKind.bearer,
          createdAt: DateTime(2026),
        );
        files.open = shared(home, url: shared_);
        await pumpPages(tester, servers: [server]);
        await importFile(tester, 'en');
        expect(find.text(addedTitle('en', 'Queried')), findsOneWidget);
        await tester.tap(find.text(open('en')));
        await settle(tester);
        expect(find.byType(McpServerDetailScreen), findsOneWidget);
        await finish(tester);
      });
    }

    testWidgets('a server in its delete\'s Undo window does not count', (
      tester,
    ) async {
      files.open = shared(home);
      final router = await pumpPages(tester, servers: [home]);
      container.read(pendingMcpRemovalsProvider.notifier).add(home.id);
      await settle(tester);
      await importFile(tester, 'en');
      expect(find.byType(AlertDialog), findsNothing);
      expect(router.state.uri.path, '${McpServersScreen.route}/add/custom');
      await finish(tester);
    });

    testWidgets('another address opens the add page at once, as before', (
      tester,
    ) async {
      files.open = shared(home, url: 'https://home.example/other/mcp');
      await pumpPages(tester, servers: [home]);
      await importFile(tester, 'en');
      expect(find.byType(AlertDialog), findsNothing);
      final setup = tester.widget<McpServerSetupScreen>(
        find.byType(McpServerSetupScreen),
      );
      expect(setup.entryId, mcpCustomServerId);
      expect(setup.prefill?.url, 'https://home.example/other/mcp');
      await finish(tester);
    });

    testWidgets('a file that left its personal address out has none to '
        'match: the add page at once', (tester) async {
      final modelScope = McpServerConfig(
        id: 'ms',
        title: 'ModelScope',
        url: personalUrl,
        createdAt: DateTime(2026),
      );
      files.open = XFile.fromData(
        Uint8List.fromList(
          utf8.encode(McpShareDocument.encode(modelScope, withAddress: false)),
        ),
        name: 'ModelScope.bs',
        path: '${root.path}/ModelScope.bs',
      );
      await pumpPages(tester, servers: [modelScope]);
      await importFile(tester, 'en');
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(McpServerSetupScreen), findsOneWidget);
      await finish(tester);
    });
  });

  group('REG-276.9 A: Share asks about the address when no key is saved', () {
    for (final locale in ['en', 'zh']) {
      final l10n = lookupAppLocalizations(Locale(locale));
      for (final keep in [false, true]) {
        testWidgets(
          '${keep ? withAddress('en') : withoutAddress('en')} ($locale)',
          (tester) async {
            final modelScope = McpServerConfig(
              id: 'ms',
              title: 'ModelScope',
              url: personalUrl,
              createdAt: DateTime(2026),
            );
            await pumpPages(tester, locale: locale, servers: [modelScope]);
            await chooseRowAction(tester, l10n, 'ModelScope', l10n.actionShare);
            await tester.pumpAndSettle();
            expect(
              find.text(addressTitle(locale, 'ModelScope')),
              findsOneWidget,
            );
            expect(find.text(addressBody(locale)), findsOneWidget);
            expect(
              find.text(l10n.mcpShareKeyTitle('ModelScope')),
              findsNothing,
            );
            expect(find.textContaining(l10n.mcpShareKeyBody), findsNothing);
            expect(find.text(l10n.actionCancel), findsOneWidget);
            expect(find.text(withAddress(locale)), findsOneWidget);
            // Without the address is the filled, focused button.
            final without = find.widgetWithText(
              FilledButton,
              withoutAddress(locale),
            );
            expect(without, findsOneWidget);
            expect(tester.widget<FilledButton>(without).autofocus, isTrue);
            await tester.tap(keep ? find.text(withAddress(locale)) : without);
            await settle(tester);
            final text = await tester.runAsync(
              () => File('${root.path}/shared.bs').readAsString(),
            );
            final server =
                (jsonDecode(text!) as Map<String, Object?>)['server']! as Map;
            if (keep) {
              expect(server['url'], personalUrl);
            } else {
              expect(server, isNot(contains('url')));
              expect(text, isNot(contains('3f9a0c1b2d4e4a7b')));
            }
            await finish(tester);
          },
        );
      }

      testWidgets('with a key saved, the key question is unchanged '
          '($locale)', (tester) async {
        final keyed = McpServerConfig(
          id: 'ms',
          title: 'ModelScope',
          url: personalUrl,
          authKind: McpAuthKind.bearer,
          createdAt: DateTime(2026),
        );
        keys.values[keyed.keyRef] = 'ms-token';
        await pumpPages(tester, locale: locale, servers: [keyed]);
        await chooseRowAction(tester, l10n, 'ModelScope', l10n.actionShare);
        await tester.pumpAndSettle();
        expect(find.text(l10n.mcpShareKeyTitle('ModelScope')), findsOneWidget);
        expect(
          find.text('${l10n.mcpShareKeyBody}\n\n${l10n.mcpShareAddressNote}'),
          findsOneWidget,
        );
        expect(find.text(l10n.mcpShareWithKey), findsOneWidget);
        expect(find.text(l10n.mcpShareWithoutKey), findsOneWidget);
        expect(find.text(addressTitle(locale, 'ModelScope')), findsNothing);
        await tester.tap(find.text(l10n.actionCancel));
        await settle(tester);
        await finish(tester);
      });
    }
  });

  // The cards drew both questions at 390 px; they hold at 320 px too.
  group('both questions fit a phone', () {
    for (final locale in ['en', 'zh']) {
      final l10n = lookupAppLocalizations(Locale(locale));
      for (final width in [390.0, 320.0]) {
        /// Every one of [buttons] whole inside the open question.
        void fits(WidgetTester tester, List<String> buttons) {
          expect(tester.takeException(), isNull);
          final box = tester.getRect(find.byType(AlertDialog));
          for (final label in buttons) {
            final button = find.text(label);
            expect(button.hitTestable(), findsOneWidget, reason: label);
            final rect = tester.getRect(button);
            expect(rect.left, greaterThanOrEqualTo(box.left), reason: label);
            expect(rect.right, lessThanOrEqualTo(box.right), reason: label);
          }
        }

        testWidgets('already added, $locale, $width px', (tester) async {
          files.open = shared(home);
          await pumpPages(
            tester,
            locale: locale,
            servers: [home],
            size: Size(width, 700),
          );
          await importFile(tester, locale);
          expect(find.text(addedTitle(locale, 'Home')), findsOneWidget);
          fits(tester, [l10n.actionCancel, addCopy(locale), open(locale)]);
          await tester.tap(find.text(l10n.actionCancel));
          await settle(tester);
          await finish(tester);
        });

        testWidgets('the address question, $locale, $width px', (tester) async {
          final modelScope = McpServerConfig(
            id: 'ms',
            title: 'ModelScope Fetch',
            url: personalUrl,
            createdAt: DateTime(2026),
          );
          await pumpPages(
            tester,
            locale: locale,
            servers: [modelScope],
            size: Size(width, 700),
          );
          await chooseRowAction(
            tester,
            l10n,
            'ModelScope Fetch',
            l10n.actionShare,
          );
          await tester.pumpAndSettle();
          expect(
            find.text(addressTitle(locale, 'ModelScope Fetch')),
            findsOneWidget,
          );
          fits(tester, [
            l10n.actionCancel,
            withAddress(locale),
            withoutAddress(locale),
          ]);
          await tester.tap(find.text(l10n.actionCancel));
          await settle(tester);
          await finish(tester);
        });
      }
    }
  });

  group('IMP-27 A: a .bs opened from another app', () {
    /// A desktop `incoming_file` channel with an empty native inbox.
    void desktopInbox(WidgetTester tester) {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('incoming_file'),
        (_) async => <String>[],
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('incoming_file'),
          null,
        ),
      );
    }

    test('opens through the agents\' import, any case, which hands a '
        'server\'s on to the servers\' (owner, 2026-11-21)', () {
      for (final name in ['GitHub.bs', 'Home.BS', 'x.Bs']) {
        expect(
          incomingFileKind(name),
          IncomingFileKind.agentOrSkill,
          reason: name,
        );
      }
      // Buddy's earlier names are not read.
      for (final name in ['GitHub.buddymcp', 'a.buddyagent', 's.buddyskill']) {
        expect(incomingFileKind(name), isNull, reason: name);
      }
    });

    Future<(GoRouter, ProviderContainer)> pumpApp(
      WidgetTester tester,
      String path, {
      List<McpServerConfig> servers = const [],
    }) async {
      desktopInbox(tester);
      final appDb = (await tester.runAsync(returningUserDatabase))!;
      addTearDown(appDb.close);
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const Scaffold(body: Text('Home')),
          ),
          GoRoute(
            path: '${McpServersScreen.route}/add/:entry',
            builder: (_, s) => Scaffold(
              body: Text(
                'Add ${s.pathParameters['entry']} '
                '${(s.extra! as McpServerPrefill).title} '
                '${(s.extra! as McpServerPrefill).url}',
              ),
            ),
          ),
          GoRoute(
            path: '${McpServersScreen.route}/server/:id',
            builder: (_, s) =>
                Scaffold(body: Text('Server ${s.pathParameters['id']}')),
          ),
        ],
      );
      addTearDown(router.dispose);
      final app = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(appDb),
          routerProvider.overrideWithValue(router),
          secureKeyStoreProvider.overrideWithValue(_Keys()),
        ],
      );
      addTearDown(app.dispose);
      await tester.runAsync(() async {
        for (final s in servers) {
          await app.read(mcpServerRepoProvider).upsert(s);
        }
      });
      incomingStartupPaths.add(path);
      addTearDown(incomingStartupPaths.clear);
      await tester.pumpWidget(
        UncontrolledProviderScope(container: app, child: const BuddyApp()),
      );
      return (router, app);
    }

    Future<void> run(WidgetTester tester, bool Function() done) async {
      for (var frame = 0; frame < 400 && !done(); frame++) {
        await tester.pump(const Duration(milliseconds: 10));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
    }

    testWidgets('opens the filled-in add page, as Import does, and leaves '
        'the original where it is', (tester) async {
      final file = File('${root.path}/Home.bs');
      await tester.runAsync(
        () => file.writeAsString(McpShareDocument.encode(home)),
      );
      final (router, _) = await pumpApp(tester, file.path);
      final page = find.text('Add custom Home https://home.example/mcp');
      // Until the page is on stage, not only routed to: a Material page is
      // laid out off stage for its first frame.
      await run(
        tester,
        () => router.state.uri.path != '/' && page.evaluate().isNotEmpty,
      );
      expect(router.state.uri.path, '${McpServersScreen.route}/add/custom');
      expect(page, findsOneWidget);
      expect(await tester.runAsync(file.exists), isTrue);
      await tester.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('one already added asks first, as Import does', (tester) async {
      final file = File('${root.path}/Home.bs');
      await tester.runAsync(
        () => file.writeAsString(McpShareDocument.encode(home)),
      );
      final (router, _) = await pumpApp(tester, file.path, servers: [home]);
      await run(tester, () => find.byType(AlertDialog).evaluate().isNotEmpty);
      expect(find.text(addedTitle('en', 'Home')), findsOneWidget);
      await tester.tap(find.text(open('en')));
      await run(tester, () => router.state.uri.path != '/');
      expect(router.state.uri.path, '${McpServersScreen.route}/server/home');
      await tester.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = null;
    });
  });
}

/// The file dialogs: Save as… to [savePath]; Open… gives [open].
class _Files extends FileSelectorPlatform {
  _Files(this.savePath);
  final String savePath;
  XFile? open;

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async => FileSaveLocation(savePath);

  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => [?open];

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => open;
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
