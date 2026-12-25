import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/settings/mcp/mcp_servers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/mcp/mcp_client.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:buddy/ui/theme.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_mcp_server.dart';
import 'support/row_menu.dart';

/// Seventeenth-review fix round (round 78), MCP:
/// - REG-282: an address whose %-escape isn't UTF-8 made the address rule
///   throw, so every backup without keys failed and Share did nothing.
/// - REG-284 line 9: a shared legacy handshake ran under the first caller's
///   cancel token, so one call's Stop failed every call waiting on it.

final _en = AppLocalizationsEn();

/// Connect saves such a path when a server answers there (Dio sends the
/// escape unchanged); an import or a Workshop card can fill it in too.
const _oddPath = 'https://mcp.example.com/caf%E9/mcp';

final _odd = McpServerConfig(
  id: 'mcp-0dd0dd0dd0dd',
  title: 'Cafe',
  url: _oddPath,
  createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
);

void main() {
  group('REG-282: an address with a %-escape that is not UTF-8', () {
    test('counts as personal and never throws', () {
      for (final url in [
        _oddPath,
        'https://mcp.example.com/%FF/mcp',
        'https://a%C3.tools.example.com/mcp',
      ]) {
        expect(mcpAddressMayHoldSecret(url), isTrue, reason: url);
      }
      // Ordinary escapes still decode and are judged as before.
      expect(mcpAddressMayHoldSecret('https://a.example.com/caf%C3%A9'), false);
    });

    test('a backup without keys is made, leaving that address out', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final keys = _Keys();
      await McpServerRepo(db).upsert(_odd);
      final config = ConfigService(
        ProviderRepo(db),
        SessionRepo(db),
        DrawingsRepo(db),
        AttachmentStore(db),
        SearchConfigRepo(SettingsRepo(db), keys),
        SettingsRepo(db),
        SavedWordsRepo(db),
        CallRepo(db),
        keys,
        AgentRepo(db),
        McpServerRepo(db),
      );

      // What the Back up page's preview asks for: Providers on, keys off.
      final plan = await config.prepareBackup(
        const BackupSelection(providers: true, secrets: false),
      );
      final entry = plan.entries.singleWhere((e) => e.kind == 'mcpServers');
      final bytes = await entry.open().expand((b) => b).toList();
      final rows =
          (jsonDecode(utf8.decode(bytes)) as Map)['mcpServers'] as List;
      final row = rows.cast<Map<String, Object?>>().single;
      expect(row['id'], _odd.id);
      expect(row, isNot(contains('url')));
    });

    group('Share', () {
      late Directory root;
      late AppDatabase db;
      late ProviderContainer container;
      late _Files files;
      late FileSelectorPlatform previousFiles;

      // Outside the widget test's fake clock, as the database needs.
      setUp(() async {
        root = await Directory.systemTemp.createTemp('r78-mcp-share-');
        db = AppDatabase(NativeDatabase.memory());
        files = _Files('${root.path}/shared.bs');
        previousFiles = FileSelectorPlatform.instance;
        FileSelectorPlatform.instance = files;
        container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            secureKeyStoreProvider.overrideWithValue(_Keys()),
          ],
        );
      });

      tearDown(() async {
        FileSelectorPlatform.instance = previousFiles;
        container.dispose();
        await db.close();
        await root.delete(recursive: true);
      });

      testWidgets('asks, and Share without key leaves the address out', (
        tester,
      ) async {
        // Share saves through the desktop's Save as… (the fake [_Files]).
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.runAsync(
          () => container.read(mcpServerRepoProvider).upsert(_odd),
        );
        final router = GoRouter(
          initialLocation: McpServersScreen.route,
          routes: [
            GoRoute(
              path: McpServersScreen.route,
              builder: (_, _) => const McpServersScreen(),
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
        await _settle(tester);

        await chooseRowAction(tester, _en, 'Cafe', _en.actionShare);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(AlertDialog), findsOneWidget);
        // With no key saved, the question is the address's (owner,
        // 2026-11-18, REG-276.9 A).
        expect(find.text(_en.mcpShareAddressBody), findsOneWidget);
        await tester.tap(find.text(_en.mcpShareWithoutAddress));
        await _settle(tester);

        expect(files.saves, 1);
        final text = await tester.runAsync(
          () => File(files.savePath).readAsString(),
        );
        final server =
            (jsonDecode(text!) as Map<String, Object?>)['server']! as Map;
        expect(server, isNot(contains('url')));

        debugDefaultTargetPlatformOverride = null;
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 31));
      });
    });
  });

  group('REG-284 line 9: a shared legacy re-handshake', () {
    late FakeMcpServer server;
    final previous = HttpOverrides.current;
    // The widget-test binding answers every HTTP request 400.
    setUp(() => HttpOverrides.global = null);
    tearDown(() async {
      HttpOverrides.global = previous;
      await server.close();
    });

    /// A legacy server that forgets its session on the first tools/call
    /// (404, after [forgetAfter]) and holds the second initialize until
    /// [release] completes.
    Future<McpClient> forgetful(
      Completer<void> release, {
      Duration timeout = McpClient.defaultTimeout,
      Duration forgetAfter = Duration.zero,
    }) async {
      var session = 'one';
      var expired = false;
      var handshakes = 0;
      server = await FakeMcpServer.start((r) async {
        if (r.method == 'tools/call' && !expired) {
          expired = true;
          session = 'two';
          await Future<void>.delayed(forgetAfter);
          return r.status(404);
        }
        if (r.method == 'initialize' && ++handshakes == 2) {
          await release.future;
        }
        return legacyHandler(session: session)(r);
      });
      final client = McpClient(server.url, timeout: timeout);
      await client.listTools();
      return client;
    }

    test('Stop on the call that started it fails only that call', () async {
      final release = Completer<void>();
      final client = await forgetful(release);
      final stopA = CancelToken();
      final a = client.callTool('a', {}, cancel: stopA);
      final aDone = expectLater(a, throwsA(isA<McpCancelledException>()));
      await _until(() => server.calls('initialize').length == 2);
      // B joins the re-handshake A started.
      final b = client.callTool('b', {});
      await Future<void>.delayed(const Duration(milliseconds: 50));
      stopA.cancel();
      await aDone;
      release.complete();

      expect((await b).asText, 'legacy ran b');
      expect(server.calls('initialize'), hasLength(2));
    });

    test(
      'the handshake keeps its own deadline, not the first call\'s',
      () async {
        final release = Completer<void>();
        final client = await forgetful(
          release,
          timeout: const Duration(milliseconds: 1500),
          forgetAfter: const Duration(milliseconds: 700),
        );
        final a = client.callTool('a', {});
        final aDone = expectLater(a, throwsA(isA<McpTimeoutException>()));
        await _until(() => server.calls('initialize').length == 2);
        final b = client.callTool('b', {});
        // Past A's deadline (1.5 s from its start), inside B's and the
        // handshake's own (1.5 s from the 404 at 0.7 s).
        await Future<void>.delayed(const Duration(milliseconds: 1000));
        release.complete();
        await aDone.timeout(const Duration(seconds: 5));

        expect((await b).asText, 'legacy ran b');
      },
    );

    test('Stop on the only waiting call stops the handshake; the next call '
        'starts a new one', () async {
      final release = Completer<void>();
      final client = await forgetful(release);
      final stop = CancelToken();
      final a = client.callTool('a', {}, cancel: stop);
      await _until(() => server.calls('initialize').length == 2);
      stop.cancel();
      await expectLater(a, throwsA(isA<McpCancelledException>()));
      release.complete();
      // The held initialize was dropped: its answer, once sent, starts no
      // session (only round one's notifications/initialized arrived).
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(server.calls('notifications/initialized'), hasLength(1));

      expect((await client.callTool('c', {})).asText, 'legacy ran c');
      expect(server.calls('initialize'), hasLength(3));
      expect(server.calls('notifications/initialized'), hasLength(2));
    });
  });
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// Save as… to [savePath], counting saves.
class _Files extends FileSelectorPlatform {
  _Files(this.savePath);
  final String savePath;
  var saves = 0;

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    saves++;
    return FileSaveLocation(savePath);
  }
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
