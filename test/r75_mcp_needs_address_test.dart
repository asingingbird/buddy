import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show ToolApprovalPolicy;
import 'package:buddy/features/agents/mcp_server_picker.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/features/settings/mcp/mcp_server_detail_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_server_setup_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_servers_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_widgets.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/mcp/mcp_gallery.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_mcp_server.dart';

/// DATA-50 A (owner, 2026-11-16): a server restored from a backup made
/// without keys, which left its address out, shows that it needs its address
/// as a server without its key shows Needs a key: on its Settings row and
/// its page, with Enter address (the custom server's setup page, filled in)
/// to enter it. Until then no chat or agent is offered it.
final en = lookupAppLocalizations(const Locale('en'));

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

final _fetchTool = fakeTool('fetch', title: 'Fetch a page');
final _fetchHash = McpToolInfo.fromJson(_fetchTool)!.definitionHash;

/// As a no-keys backup restores a ModelScope Hosted server: no address, no
/// key, its tool choice kept.
final _restored = McpServerConfig(
  id: 'mcp-5c5c5c5c5c5c',
  title: 'ModelScope fetch',
  url: '',
  authKind: McpAuthKind.bearer,
  toolPolicy: {
    'fetch': McpToolPolicy(
      on: true,
      approval: ToolApprovalPolicy.alwaysAllow,
      hash: _fetchHash,
      definition: _fetchTool,
    ),
  },
  createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
);

void main() {
  late AppDatabase db;
  late _Keys keys;
  late ProviderContainer container;
  final previous = HttpOverrides.current;

  setUp(() {
    // The fake server is a real socket on 127.0.0.1.
    HttpOverrides.global = null;
    db = AppDatabase(NativeDatabase.memory());
    keys = _Keys();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(keys),
      ],
    );
  });

  tearDown(() async {
    HttpOverrides.global = previous;
    container.dispose();
    await db.close();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }
  }

  Future<void> until(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 100; i++) {
      await settle(tester);
      if (finder.evaluate().isNotEmpty) return;
    }
    fail('Timed out waiting for $finder');
  }

  McpServerRepo repo() => McpServerRepo(db);

  Future<void> pumpPages(
    WidgetTester tester, {
    String location = McpServersScreen.route,
  }) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() => repo().upsert(_restored));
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
          locale: const Locale('en'),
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
  }

  testWidgets('its Settings row says Needs its address and No address', (
    tester,
  ) async {
    await pumpPages(tester);

    expect(find.text('ModelScope fetch'), findsOneWidget);
    expect(find.text(en.mcpSettingsNoAddress), findsOneWidget);
    expect(
      find.text(
        en.mcpSettingsStatusLine(
          en.mcpSettingsStatusNeedsAddress,
          en.mcpSettingsToolCount(1),
        ),
      ),
      findsOneWidget,
    );
    await finish(tester);
  });

  testWidgets('its page says why, offers Enter address, and that page saves '
      'it as the same server with its tool choice', (tester) async {
    final fake = (await tester.runAsync(
      () => FakeMcpServer.start(modernHandler(tools: [_fetchTool])),
    ))!;
    addTearDown(() => tester.runAsync(fake.close));
    await pumpPages(
      tester,
      location: '${McpServersScreen.route}/server/${_restored.id}',
    );

    expect(find.text(en.mcpSettingsNoAddress), findsOneWidget);
    expect(find.text(en.mcpSettingsErrorMissingAddress), findsOneWidget);
    // Nothing that would ask a server without an address.
    expect(find.text(en.mcpSettingsRefresh), findsNothing);
    expect(find.text(en.mcpSettingsReplaceKey), findsNothing);
    expect(fake.requests, isEmpty);

    await tester.tap(find.text(en.mcpSettingsEnterAddress));
    await settle(tester);
    // The custom server's page, filled in with what the server kept.
    expect(
      tester
          .widget<TextField>(find.widgetWithText(TextField, en.mcpSettingsName))
          .controller!
          .text,
      'ModelScope fetch',
    );
    expect(
      tester
          .widget<TextField>(find.widgetWithText(TextField, en.mcpSettingsUrl))
          .controller!
          .text,
      isEmpty,
    );
    await tester.enterText(
      find.widgetWithText(TextField, en.mcpSettingsUrl),
      fake.url,
    );
    await tester.enterText(
      find.widgetWithText(TextField, en.mcpSettingsBearerToken),
      'ms-token',
    );
    await tester.pump();
    await tester.tap(find.text(en.mcpSettingsConnect));
    await until(tester, find.text('Fetch a page'));
    await tester.ensureVisible(find.text(en.actionSave).last);
    await tester.tap(find.text(en.actionSave).last);
    await until(tester, find.text(en.mcpSettingsRefresh));

    final saved = (await tester.runAsync(repo().all))!.single;
    expect(saved.id, _restored.id);
    expect(saved.url, fake.url);
    expect(saved.createdAt, _restored.createdAt);
    expect(saved.toolPolicy['fetch']!.approval, ToolApprovalPolicy.alwaysAllow);
    expect(keys.values[_restored.keyRef], 'ms-token');
    expect(find.text(en.mcpSettingsEnterAddress), findsNothing);
    expect(find.text(en.mcpSettingsErrorMissingAddress), findsNothing);
    expect(find.text('Fetch a page'), findsOneWidget);
    await finish(tester);
  });

  Future<void> pumpHost(WidgetTester tester, Widget child) async {
    await tester.runAsync(() => repo().upsert(_restored));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: child),
        ),
      ),
    );
    await settle(tester);
  }

  testWidgets('a chat\'s Tools sheet shows it off, Needs its address, and '
      'it cannot be turned on', (tester) async {
    final changes = <(String, bool)>[];
    await pumpHost(
      tester,
      McpToolsSheet(
        selected: {_restored.id},
        incognito: false,
        onChanged: (id, on) => changes.add((id, on)),
      ),
    );

    expect(find.text(en.mcpSettingsStatusNeedsAddress), findsOneWidget);
    // Its row's switch, after the built-in servers'.
    final toggle = tester.widget<AppSwitch>(
      find.descendant(
        of: find.widgetWithText(ListTile, 'ModelScope fetch'),
        matching: find.byType(AppSwitch),
      ),
    );
    expect(toggle.value, isFalse);
    expect(toggle.onChanged, isNull);
    await tester.tap(find.text('ModelScope fetch'));
    await settle(tester);
    expect(changes, isEmpty);
    await finish(tester);
  });

  testWidgets('an agent cannot pick it', (tester) async {
    String? picked = 'unset';
    await pumpHost(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () async => picked = await showMcpServerPicker(context),
          child: const Text('Pick'),
        ),
      ),
    );
    await tester.tap(find.text('Pick'));
    await settle(tester);

    final row = find.widgetWithText(ListTile, 'ModelScope fetch');
    expect(tester.widget<ListTile>(row).enabled, isFalse);
    expect(
      find.descendant(
        of: row,
        matching: find.text(en.mcpSettingsStatusNeedsAddress),
      ),
      findsOneWidget,
    );
    await tester.tap(row);
    await settle(tester);
    expect(picked, 'unset');
    await finish(tester);
  });

  test('one rule for Share and the backup: a custom server\'s personal '
      'address, never a gallery entry\'s', () {
    const personal =
        'https://mcp.api-inference.modelscope.net/3f9a0c1b2d4e4a7b/mcp';
    McpServerConfig server(String url, {String? galleryId}) => McpServerConfig(
      id: 'x',
      title: 'x',
      url: url,
      galleryId: galleryId,
      createdAt: DateTime(2026),
    );
    expect(mcpServerAddressMayHoldSecret(server(personal)), isTrue);
    expect(
      mcpServerAddressMayHoldSecret(server(personal, galleryId: 'context7')),
      isFalse,
    );
    expect(
      mcpServerAddressMayHoldSecret(server('https://home.example/mcp')),
      isFalse,
    );
  });
}
