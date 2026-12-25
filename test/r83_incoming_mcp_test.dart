import 'dart:io';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/settings/mcp/mcp_servers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/incoming/incoming_file_service.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/returning_user_db.dart';

/// The owner's IMP-27 A (2026-11-18): a server's share file (`.bs` since
/// 2026-11-21) opened from another app goes where Import goes, so what
/// Import refuses is refused here too: a server's past the importer's 64 KiB
/// says "This file isn't a Buddy MCP server."; one that isn't JSON or UTF-8,
/// or has a format Buddy doesn't read, could have held any of the three and
/// says so; neither opens a page, and a computer's original stays where it
/// is.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  late Directory root;
  setUp(() async => root = await Directory.systemTemp.createTemp('r83-in-'));
  tearDown(() => root.delete(recursive: true));

  /// Buddy on a computer with [path] opened in it, the add page a route.
  Future<(GoRouter, ProviderContainer)> pumpApp(
    WidgetTester tester,
    String path,
  ) async {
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
    final db = (await tester.runAsync(returningUserDatabase))!;
    addTearDown(db.close);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: Text('Home')),
        ),
        GoRoute(
          path: '${McpServersScreen.route}/add/:entry',
          builder: (_, _) => const Scaffold(body: Text('Add page')),
        ),
        GoRoute(
          path: '${McpServersScreen.route}/server/:id',
          builder: (_, _) => const Scaffold(body: Text('Server page')),
        ),
      ],
    );
    addTearDown(router.dispose);
    final app = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        routerProvider.overrideWithValue(router),
        secureKeyStoreProvider.overrideWithValue(_Keys()),
      ],
    );
    addTearDown(app.dispose);
    incomingStartupPaths.add(path);
    addTearDown(incomingStartupPaths.clear);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: app, child: const BuddyApp()),
    );
    return (router, app);
  }

  /// What Buddy said about the file, waiting for it (real file reads).
  Future<String?> said(WidgetTester tester, ProviderContainer app) async {
    String? message;
    for (var frame = 0; frame < 300 && message == null; frame++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      message =
          app
              .read(notificationServiceProvider.notifier)
              .pendingToast
              ?.notice
              .message ??
          [
            en.mcpImportNotValid,
            en.shareImportNotValid,
          ].where((m) => find.text(m).evaluate().isNotEmpty).firstOrNull;
    }
    return message;
  }

  for (final (label, content) in [
    (
      'past 64 KiB, though otherwise a server file',
      '{"format":"buddy.mcpServer/1","server":{"title":"Big",'
          '"url":"https://big.example/mcp","authKind":"none"},'
          '"pad":"${'x' * 70000}"}',
    ),
    ('not JSON', 'this is not json'),
    ('of a format Buddy doesn\'t read', '{"format":"buddy.other/1"}'),
    ('not UTF-8', null),
  ]) {
    testWidgets('a .bs $label is refused and left in place', (tester) async {
      final file = File('${root.path}/Shared.bs');
      await tester.runAsync(
        () => content == null
            ? file.writeAsBytes([0xff, 0xfe, 0x00, 0x7b])
            : file.writeAsString(content),
      );
      final (router, app) = await pumpApp(tester, file.path);
      // A server's is past the servers' limit; any other could have held
      // any of the three.
      expect(
        await said(tester, app),
        label.startsWith('past')
            ? en.mcpImportNotValid
            : en.shareImportNotValid,
      );
      expect(router.state.uri.path, '/');
      expect(find.text('Add page'), findsNothing);
      expect(await tester.runAsync(file.exists), isTrue);
      expect(app.read(incomingFileProvider), isNull);
      await tester.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('a server file just under the limit still opens the add page', (
    tester,
  ) async {
    final file = File('${root.path}/Big.bs');
    await tester.runAsync(
      () => file.writeAsString(
        '{"format":"buddy.mcpServer/1","server":{"title":"Big",'
        '"url":"https://big.example/mcp","authKind":"none"},'
        '"pad":"${'x' * 60000}"}',
      ),
    );
    final (router, _) = await pumpApp(tester, file.path);
    for (var frame = 0; frame < 300 && router.state.uri.path == '/'; frame++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    expect(router.state.uri.path, '${McpServersScreen.route}/add/custom');
    expect(await tester.runAsync(file.exists), isTrue);
    await tester.pumpWidget(const SizedBox());
    debugDefaultTargetPlatformOverride = null;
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
