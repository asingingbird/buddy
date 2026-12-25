import 'dart:convert';
import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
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
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:buddy/ui/widgets/form_dialog.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/row_menu.dart';
import 'support/speed_dial.dart';
import 'support/tooltip_finder.dart';

/// The owner's request 29 (2026-11-16): Settings › MCP servers only lists
/// the servers, each with Share (asking first whether to include its key)
/// and a red Delete; the Settings on/off switch is gone (each conversation
/// turns a server on or off); and a dialog's Cancel closes it (Add key's
/// didn't).
void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  final context7 = McpServerConfig(
    id: 'c7',
    title: 'Context7',
    url: 'https://mcp.context7.com/mcp',
    galleryId: 'context7',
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
  // A custom server: the built-in ones (Context7, GitHub) are never deleted.
  final notes = McpServerConfig(
    id: 'nt',
    title: 'Notes',
    url: 'https://notes.example.com/mcp',
    authKind: McpAuthKind.bearer,
    createdAt: DateTime(2026, 1, 3),
  );

  late AppDatabase db;
  late _Keys keys;
  late ProviderContainer container;
  late _Files files;
  late FileSelectorPlatform previousFiles;
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('r74-mcp-');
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
    String location = McpServersScreen.route,
    List<McpServerConfig> servers = const [],
  }) async {
    // Share saves through the desktop's Save as… (the fake [_Files]).
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      for (final s in servers) {
        await container.read(mcpServerRepoProvider).upsert(s);
      }
    });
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
          locale: const Locale('en'),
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

  group('the list only lists: Share and a red Delete, no switch', () {
    // In each row's ⋮ since the owner's MENU-1 A (2026-11-19); buttons of
    // the row before (test/r86_agents_menu_test.dart). A built-in server
    // has Share alone (owner, 2026-11-21).
    testWidgets('each row\'s ⋮ has Share and Delete, Delete in the error '
        'colour, and no on/off switch; a built-in one has Share alone', (
      tester,
    ) async {
      await pumpPages(tester, servers: [context7, github, notes]);
      expect(find.byType(AppSwitch), findsNothing);
      for (final name in ['Context7', 'GitHub']) {
        await tester.tap(findTooltip(en.moreActionsNamed(name)));
        await tester.pumpAndSettle();
        expect(find.text(en.actionShare), findsOneWidget);
        expect(find.text(en.actionDelete), findsNothing);
        await tester.tap(findTooltip(en.moreActionsNamed(name)));
        await tester.pumpAndSettle();
      }
      for (final name in ['Notes']) {
        await tester.tap(findTooltip(en.moreActionsNamed(name)));
        await tester.pumpAndSettle();
        expect(find.text(en.actionShare), findsOneWidget);
        final delete = find.ancestor(
          of: find.text(en.actionDelete),
          matching: find.byType(MenuItemButton),
        );
        expect(delete, findsOneWidget);
        final icon = tester.widget<RichText>(
          find.descendant(
            of: find.descendant(
              of: delete,
              matching: find.byIcon(AppIcons.delete),
            ),
            matching: find.byType(RichText),
          ),
        );
        expect(icon.text.style?.color, AppTheme.light().colorScheme.error);
        // The ⋮ again closes it.
        await tester.tap(findTooltip(en.moreActionsNamed(name)));
        await tester.pumpAndSettle();
      }
      await finish(tester);
    });

    testWidgets('Delete asks first; Cancel keeps the server, Delete removes '
        'it and its key', (tester) async {
      keys.values[notes.keyRef] = 'notes-SECRET';
      await pumpPages(tester, servers: [context7, notes]);
      await chooseRowAction(tester, en, 'Notes', en.actionDelete);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text(en.mcpSettingsDeleteConfirm('Notes')), findsOneWidget);
      await tester.tap(find.text(en.actionCancel));
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(
        await tester.runAsync(
          () => container.read(mcpServerRepoProvider).all(),
        ),
        hasLength(2),
      );

      await chooseRowAction(tester, en, 'Notes', en.actionDelete);
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.mcpSettingsDelete).last);
      await settle(tester);
      expect(keys.values, contains(notes.keyRef));
      container.read(notificationServiceProvider.notifier).closeUndoWindows();
      await settle(tester);
      await tester.runAsync(() async {
        for (var i = 0; i < 100 && keys.values.containsKey(notes.keyRef); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      final left = await tester.runAsync(
        () => container.read(mcpServerRepoProvider).all(),
      );
      expect([for (final s in left!) s.id], ['c7']);
      expect(keys.values, isNot(contains(notes.keyRef)));
      expect(find.text('Notes'), findsNothing);
      await finish(tester);
    });
  });

  group('Share asks whether to include the key', () {
    Future<Map<String, Object?>> shared(WidgetTester tester) async {
      final text = await tester.runAsync(
        () => File('${root.path}/shared.bs').readAsString(),
      );
      return jsonDecode(text!) as Map<String, Object?>;
    }

    testWidgets('Cancel closes the question and shares nothing', (
      tester,
    ) async {
      keys.values[github.keyRef] = 'github_pat_SECRET';
      await pumpPages(tester, servers: [github]);
      await chooseRowAction(tester, en, 'GitHub', en.actionShare);
      await tester.pumpAndSettle();
      expect(find.text(en.mcpShareKeyTitle('GitHub')), findsOneWidget);
      await tester.tap(find.text(en.actionCancel));
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(files.saves, 0);
      await finish(tester);
    });

    for (final withKey in [false, true]) {
      testWidgets(
        withKey
            ? 'Include key puts the key in the file'
            : 'Share without key (the default) leaves it out',
        (tester) async {
          keys.values[github.keyRef] = 'github_pat_SECRET';
          await pumpPages(tester, servers: [github]);
          await chooseRowAction(tester, en, 'GitHub', en.actionShare);
          await tester.pumpAndSettle();
          // Without the key is the filled, focused button.
          final without = find.widgetWithText(
            FilledButton,
            en.mcpShareWithoutKey,
          );
          expect(without, findsOneWidget);
          expect(tester.widget<FilledButton>(without).autofocus, isTrue);
          await tester.tap(withKey ? find.text(en.mcpShareWithKey) : without);
          await settle(tester);
          expect(files.saves, 1);
          expect(files.suggestedName, 'GitHub.bs');
          final doc = await shared(tester);
          expect(doc['format'], mcpShareFormat);
          expect(doc['server'], {
            'title': 'GitHub',
            'url': 'https://api.githubcopilot.com/mcp/',
            'authKind': 'bearer',
            'galleryId': 'github',
          });
          if (withKey) {
            expect(doc['key'], 'github_pat_SECRET');
            expect(keys.reads, [github.keyRef]);
          } else {
            expect(doc, isNot(contains('key')));
            // Asked without reading the key (a keyring may unlock for it).
            expect(keys.reads, isEmpty);
          }
          await finish(tester);
        },
      );
    }

    testWidgets('a server without a key is shared without asking', (
      tester,
    ) async {
      await pumpPages(tester, servers: [context7]);
      await chooseRowAction(tester, en, 'Context7', en.actionShare);
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(files.saves, 1);
      final doc = await shared(tester);
      expect(doc, isNot(contains('key')));
      expect((doc['server']! as Map)['galleryId'], 'context7');
      await finish(tester);
    });

    testWidgets('a server whose key is not saved (Needs a key) is shared '
        'without asking', (tester) async {
      await pumpPages(tester, servers: [github]);
      await chooseRowAction(tester, en, 'GitHub', en.actionShare);
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(files.saves, 1);
      final doc = await shared(tester);
      expect(doc, isNot(contains('key')));
      expect((doc['server']! as Map)['authKind'], 'bearer');
      await finish(tester);
    });

    // ChkMcp74: an address whose path is the secret (ModelScope's Hosted
    // servers) must not leak through Share without key.
    const personalUrl =
        'https://mcp.api-inference.modelscope.net/3f9a0c1b2d4e4a7b/mcp';
    test('a long id with letters and digits in the path looks personal; '
        '/mcp and the gallery addresses do not', () {
      expect(mcpAddressMayHoldSecret(personalUrl), isTrue);
      expect(
        mcpAddressMayHoldSecret(
          'https://x.example/s/123e4567-e89b-12d3-a456-426614174000',
        ),
        isTrue,
      );
      for (final url in [
        'https://home.example/mcp',
        'https://home.example/mcp/',
        context7.url,
        github.url,
        'https://api.githubcopilot.com/mcp/readonly',
        'https://x.example/mcp_server/streamable',
      ]) {
        expect(mcpAddressMayHoldSecret(url), isFalse, reason: url);
      }
    });

    for (final withKey in [false, true]) {
      testWidgets(
        withKey
            ? 'a personal address with no key: Include address keeps the '
                  'address'
            : 'a personal address with no key asks, and Share without '
                  'address leaves the address out',
        (tester) async {
          final personal = McpServerConfig(
            id: 'ms',
            title: 'ModelScope',
            url: personalUrl,
            createdAt: DateTime(2026),
          );
          await pumpPages(tester, servers: [personal]);
          await chooseRowAction(tester, en, 'ModelScope', en.actionShare);
          await tester.pumpAndSettle();
          // With no key saved, the question is the address's (owner,
          // 2026-11-18, REG-276.9 A).
          expect(find.text(en.mcpShareAddressBody), findsOneWidget);
          await tester.tap(
            find.text(
              withKey ? en.mcpShareWithAddress : en.mcpShareWithoutAddress,
            ),
          );
          await settle(tester);
          final text = await tester.runAsync(
            () => File('${root.path}/shared.bs').readAsString(),
          );
          final server =
              (jsonDecode(text!) as Map<String, Object?>)['server']! as Map;
          if (withKey) {
            expect(server['url'], personalUrl);
          } else {
            expect(server, isNot(contains('url')));
            expect(text, isNot(contains('3f9a0c1b2d4e4a7b')));
          }
          await finish(tester);
        },
      );
    }

    testWidgets('a gallery server is shared with its address, without the '
        'address note', (tester) async {
      // An address that would look personal on a custom server: a gallery
      // entry's is the gallery's.
      const longUrl = 'https://api.githubcopilot.com/mcp/x9f3a2b7c4d1e8f6a';
      expect(mcpAddressMayHoldSecret(longUrl), isTrue);
      final work = McpServerConfig(
        id: 'gw',
        title: 'Work GitHub',
        url: longUrl,
        authKind: McpAuthKind.bearer,
        galleryId: 'github',
        createdAt: DateTime(2026, 1, 4),
      );
      keys.values[work.keyRef] = 'github_pat_SECRET';
      await pumpPages(tester, servers: [work]);
      await chooseRowAction(tester, en, 'Work GitHub', en.actionShare);
      await tester.pumpAndSettle();
      expect(find.textContaining(en.mcpShareAddressNote), findsNothing);
      await tester.tap(find.text(en.mcpShareWithoutKey));
      await settle(tester);
      final doc = await shared(tester);
      expect((doc['server']! as Map)['url'], longUrl);
      expect(jsonEncode(doc), isNot(contains('github_pat_SECRET')));
      await finish(tester);
    });
  });

  group('a shared server file imports where servers are added', () {
    test('a file reads back as the add page it opens and its fields', () {
      final custom = McpServerConfig(
        id: 'x',
        title: 'Home',
        url: 'https://home.example/mcp',
        authKind: McpAuthKind.header,
        headerName: 'X-Home-Key',
        createdAt: DateTime(2026),
      );
      final doc = McpShareDocument.parse(
        McpShareDocument.encode(custom, key: ' k1 '),
      );
      expect(doc.entryId, mcpCustomServerId);
      expect(doc.prefill.title, 'Home');
      expect(doc.prefill.url, 'https://home.example/mcp');
      expect(doc.prefill.authKind, McpAuthKind.header);
      expect(doc.prefill.headerName, 'X-Home-Key');
      expect(doc.prefill.secret, 'k1');

      final gallery = McpShareDocument.parse(McpShareDocument.encode(github));
      expect(gallery.entryId, 'github');
      expect(gallery.prefill.secret, isNull);
    });

    test('a custom server shared without its address opens with the URL '
        'empty; a gallery entry needs its address', () {
      final doc = McpShareDocument.parse(
        '{"format": "buddy.mcpServer/1", '
        '"server": {"title": "ModelScope", "authKind": "none"}}',
      );
      expect(doc.entryId, mcpCustomServerId);
      expect(doc.prefill.title, 'ModelScope');
      expect(doc.prefill.url, '');
      expect(
        () => McpShareDocument.parse(
          '{"format": "buddy.mcpServer/1", '
          '"server": {"title": "GitHub", "authKind": "bearer", '
          '"galleryId": "github"}}',
        ),
        throwsFormatException,
      );
    });

    for (final (label, text) in [
      ('not JSON', 'hello'),
      ('an agent file', '{"format": "buddy.agent/1", "agent": {}}'),
      ('another version', '{"format": "buddy.mcpServer/2", "server": {}}'),
      (
        'an address that is not http',
        '{"format": "buddy.mcpServer/1", '
            '"server": {"title": "x", "url": "file:///etc/passwd"}}',
      ),
      (
        'an authentication this build does not know',
        '{"format": "buddy.mcpServer/1", "server": {"title": "x", '
            '"url": "https://x.example/mcp", "authKind": "oauth"}}',
      ),
      (
        'a header name HTTP does not allow',
        '{"format": "buddy.mcpServer/1", "server": {"title": "x", '
            '"url": "https://x.example/mcp", "authKind": "header", '
            '"headerName": "Bad Header"}}',
      ),
    ]) {
      test('$label is not a server file', () {
        expect(() => McpShareDocument.parse(text), throwsFormatException);
      });
    }

    testWidgets('Import opens the add page filled in from the file', (
      tester,
    ) async {
      files.open = XFile.fromData(
        Uint8List.fromList(
          utf8.encode(
            McpShareDocument.encode(
              McpServerConfig(
                id: 'x',
                title: 'Home',
                url: 'https://home.example/mcp',
                authKind: McpAuthKind.bearer,
                createdAt: DateTime(2026),
              ),
              key: 'home-token',
            ),
          ),
        ),
        name: 'Home.bs',
        path: '${root.path}/Home.bs',
      );
      await pumpPages(tester);
      await chooseNew(tester, en.mcpSettingsAdd, en.agentImport);
      await settle(tester);
      final setup = tester.widget<McpServerSetupScreen>(
        find.byType(McpServerSetupScreen),
      );
      expect(setup.entryId, mcpCustomServerId);
      final fields = tester
          .widgetList<TextField>(find.byType(TextField))
          .map((f) => f.controller?.text)
          .toList();
      expect(fields, containsAll(['Home', 'https://home.example/mcp']));
      expect(fields, contains('home-token'));
      await finish(tester);
    });

    testWidgets('a file that is not a server says so and opens nothing', (
      tester,
    ) async {
      files.open = XFile.fromData(
        Uint8List.fromList(utf8.encode('{"format": "buddy.agent/1"}')),
        name: 'agent.json',
        path: '${root.path}/agent.json',
      );
      await pumpPages(tester);
      await chooseNew(tester, en.mcpSettingsAdd, en.agentImport);
      await settle(tester);
      expect(find.byType(McpServerSetupScreen), findsNothing);
      expect(
        container
            .read(notificationServiceProvider.notifier)
            .pendingToast
            ?.notice
            .message,
        en.mcpImportNotValid,
      );
      await finish(tester);
    });
  });

  group('Cancel closes a dialog', () {
    // The owner's report: Add key, then Cancel, left the dialog up (the
    // form's Cancel popped `false` into a dialog that returns the key).
    testWidgets("Add key's Cancel closes it and saves nothing", (tester) async {
      await pumpPages(
        tester,
        location: '${McpServersScreen.route}/server/c7',
        servers: [context7],
      );
      await tester.tap(find.text(en.mcpSettingsAddKey));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'typed');
      await tester.tap(find.text(en.actionCancel));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.byType(AlertDialog), findsNothing);
      final saved = await tester.runAsync(
        () => container.read(mcpServerRepoProvider).byId('c7'),
      );
      expect(saved!.authKind, McpAuthKind.none);
      expect(keys.values, isEmpty);
      await finish(tester);
    });

    testWidgets("a form dialog's Cancel closes a dialog of any result type", (
      tester,
    ) async {
      String? result = 'unset';
      await tester.pumpWidget(
        l10nHost(
          Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showDialog<String>(
                  context: context,
                  builder: (context) => FormDialog(
                    title: 'Name',
                    submitLabel: en.actionSave,
                    cancelLabel: en.actionCancel,
                    onSubmit: () => Navigator.pop(context, 'saved'),
                    children: const [TextField()],
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
          scaffold: true,
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.actionCancel));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(AlertDialog), findsNothing);
      expect(result, isNull);
    });
  });
}

/// The file dialogs: Save as… to [savePath], counting saves; Open… gives
/// [open].
class _Files extends FileSelectorPlatform {
  _Files(this.savePath);
  final String savePath;
  var saves = 0;
  String? suggestedName;
  XFile? open;

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    saves++;
    suggestedName = options.suggestedName;
    return FileSaveLocation(savePath);
  }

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
  final reads = <String>[];
  @override
  Future<void> write(String keyRef, String secret) async =>
      values[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async {
    reads.add(keyRef);
    return values[keyRef];
  }

  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);
}
