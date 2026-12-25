// GitHub on a fresh install, while the key store hasn't said its key is
// saved (a locked keyring retries for seconds; one that can't answer never
// does): Settings › MCP servers, its page's header and a chat's MCP servers
// sheet read Needs a key, the sheet's switch greyed, as they do once the
// store answers "no key" and as the chat's count already has it (the
// owner's SET-54.4 A, 2026-11-28, taking SET-52.4 A to all three).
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
import 'package:buddy/features/settings/mcp/mcp_servers_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_widgets.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:buddy/services/mcp/mcp_server_service.dart';
import 'package:buddy/services/mcp/mcp_server_status.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

void main() {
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

  /// Settings' MCP pages and a chat's sheet under one router, in [locale];
  /// the service's Dio refuses every request, so nothing reaches a server.
  /// [probeHeld] keeps the key store's probe ([mcpSecretSavedProvider])
  /// waiting while the store itself answers.
  Future<GoRouter> pumpApp(
    WidgetTester tester,
    Locale locale, {
    bool probeHeld = false,
  }) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = ProviderContainer(
      overrides: [
        if (probeHeld)
          mcpSecretSavedProvider.overrideWith(
            (ref, keyRef) => Completer<bool>().future,
          ),
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(keys),
        mcpServerServiceProvider.overrideWith((ref) {
          final service = McpServerService(
            repo: repo,
            keys: keys,
            dio: _refusing(),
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
                  selected: const {'github'},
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
    await _settle(tester);
    return router;
  }

  /// The status line under GitHub's name in Settings' list, or in its
  /// page's header ([page]).
  String githubStatus(WidgetTester tester, {bool page = false}) {
    final line = page
        ? find.byType(McpStatusLine)
        : find.descendant(
            of: find.ancestor(
              of: find.text('GitHub'),
              matching: find.byType(McpServerTile),
            ),
            matching: find.byType(McpStatusLine),
          );
    expect(line, findsOneWidget);
    return tester
        .widgetList<Text>(
          find.descendant(of: line, matching: find.byType(Text)),
        )
        .map((t) => t.data)
        .join();
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    final needsKey = l10n.mcpSettingsStatusLine(
      l10n.mcpSettingsStatusNeedsKey,
      l10n.mcpSettingsToolCount(0),
    );
    for (final (store, label) in [
      (_Store.held, 'has not answered'),
      (_Store.failing, 'can\'t answer'),
      (_Store.answering, 'answers that no key is saved'),
    ]) {
      testWidgets('GitHub on a fresh install reads Needs a key in the list, '
          'its page\'s header and a chat\'s sheet while the key store $label '
          '($locale)', (tester) async {
        keys.store = store;
        final router = await pumpApp(tester, locale);

        // Settings › MCP servers.
        unawaited(router.push(McpServersScreen.route));
        await _until(tester, find.text('GitHub'));
        for (var i = 0; i < 3; i++) {
          await _settle(tester);
          expect(githubStatus(tester), needsKey);
        }

        // Its page's header.
        await tester.tap(find.text('GitHub'));
        await _until(tester, find.text(l10n.mcpSettingsRefresh));
        for (var i = 0; i < 3; i++) {
          await _settle(tester);
          expect(githubStatus(tester, page: true), needsKey);
        }

        // A chat's MCP servers sheet: Needs a key, its switch greyed.
        router.go('/chat');
        await _settle(tester);
        await tester.tap(find.text('open sheet'));
        await _until(tester, find.text('GitHub'));
        await _settle(tester);
        final row = find.widgetWithText(ListTile, 'GitHub');
        expect(
          find.descendant(
            of: row,
            matching: find.textContaining(l10n.mcpSettingsStatusNeedsKey),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: row,
            matching: find.textContaining(l10n.mcpBuiltInReady),
          ),
          findsNothing,
        );
        final toggle = tester.widget<AppSwitch>(
          find.descendant(of: row, matching: find.byType(AppSwitch)),
        );
        expect(toggle.value, isFalse);
        expect(toggle.onChanged, isNull, reason: 'greyed');
        await _finish(tester);
      });
    }

    testWidgets('GitHub with its key saved reads Ready to use once the key '
        'store says so ($locale)', (tester) async {
      keys.values[McpServerConfig.keyRefFor('github')] = 'ghp_saved';
      final router = await pumpApp(tester, locale);
      unawaited(router.push(McpServersScreen.route));
      await _until(tester, find.text('GitHub'));
      await _settle(tester);
      expect(githubStatus(tester), l10n.mcpBuiltInReady);
      router.go('/chat');
      await _settle(tester);
      await tester.tap(find.text('open sheet'));
      await _until(tester, find.text('GitHub'));
      await _settle(tester);
      final row = find.widgetWithText(ListTile, 'GitHub');
      expect(
        find.descendant(
          of: row,
          matching: find.textContaining(l10n.mcpBuiltInReady),
        ),
        findsOneWidget,
      );
      expect(
        tester
            .widget<AppSwitch>(
              find.descendant(of: row, matching: find.byType(AppSwitch)),
            )
            .onChanged,
        isNotNull,
      );
      await _finish(tester);
    });

    testWidgets('GitHub reads Needs a key, not Ready to use, while the probe '
        'of its key is still waiting, though the list found the key '
        '($locale)', (tester) async {
      keys.values[McpServerConfig.keyRefFor('github')] = 'ghp_saved';
      final router = await pumpApp(tester, locale, probeHeld: true);
      unawaited(router.push(McpServersScreen.route));
      await _until(tester, find.text('GitHub'));
      for (var i = 0; i < 3; i++) {
        await _settle(tester);
        expect(githubStatus(tester), needsKey);
      }
      await _finish(tester);
    });
  }
}

/// A Dio that refuses every request.
Dio _refusing() => Dio()
  ..interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) => handler.reject(
        DioException(requestOptions: options, message: 'no network'),
      ),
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

Future<void> _finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 31));
  await _settle(tester);
}

/// Pumps, letting real I/O run, until [finder] finds something.
Future<void> _until(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 200; i++) {
    await _settle(tester);
    if (finder.evaluate().isNotEmpty) return;
  }
  fail('Timed out waiting for $finder');
}

Future<void> _settle(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 20)),
  );
  await tester.pump();
  // A pushed page's transition (450 ms on a phone) ends within it.
  await tester.pump(const Duration(milliseconds: 500));
}
