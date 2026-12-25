import 'dart:async';
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/features/settings/mcp/mcp_server_setup_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_servers_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_widgets.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/mcp/mcp_client.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:buddy/services/mcp/mcp_server_service.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/services/notification/durable_removal.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_mcp_server.dart';
import 'support/l10n_host.dart';

class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String ref) async => values[ref];
  @override
  Future<void> write(String ref, String value) async => values[ref] = value;
  @override
  Future<void> delete(String ref) async => values.remove(ref);
  @override
  Future<bool> has(String ref) async => values.containsKey(ref);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Takes the removal's commit for the test to run, as the 8 s window's end
/// does.
class _Removals implements DurableRemovalService {
  Future<void> Function()? commit;
  @override
  Future<void> offer({
    required String successMessage,
    required String failureMessage,
    required void Function() restore,
    required Future<void> Function() commit,
    PendingRemoval? removal,
    bool backedUp = true,
  }) async {
    this.commit = commit;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _en = lookupAppLocalizations(const Locale('en'));

/// A repo whose list can't be read once a server was deleted (a broken
/// database), while its live query still answers.
class _FailingReads extends McpServerRepo {
  _FailingReads(super.db);
  var failing = false;

  @override
  Future<void> delete(String id) async {
    await super.delete(id);
    failing = true;
  }

  @override
  Future<List<McpServerConfig>> all() async {
    if (failing) throw StateError('database read failed');
    return super.all();
  }
}

void main() {
  late HttpOverrides? previousOverrides;
  setUp(() {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
  });
  tearDown(() => HttpOverrides.global = previousOverrides);

  group('REG-303 line 8: a deleted or re-saved server\'s call is "could not '
      'reach the server", not a Stop', () {
    test('a call cut off by close, and one made after it', () async {
      final started = Completer<void>();
      final release = Completer<void>();
      final server = await FakeMcpServer.start((r) async {
        if (r.method == 'tools/call') {
          if (!started.isCompleted) started.complete();
          await release.future;
        }
        return modernHandler()(r);
      });
      addTearDown(server.close);
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      final client = McpClient(server.url, dio: dio);
      final call = client.callTool('a', {});
      final refused = expectLater(call, throwsA(isA<McpNetworkException>()));
      await started.future;
      client.close();
      await refused;
      await expectLater(
        client.callTool('b', {}),
        throwsA(isA<McpNetworkException>()),
      );
      release.complete();
      expect(server.calls('tools/call'), hasLength(1));
    });

    test('the user\'s Stop is still a Stop', () async {
      final started = Completer<void>();
      final release = Completer<void>();
      final server = await FakeMcpServer.start((r) async {
        if (r.method == 'tools/call') {
          if (!started.isCompleted) started.complete();
          await release.future;
        }
        return modernHandler()(r);
      });
      addTearDown(server.close);
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      final client = McpClient(server.url, dio: dio);
      final stop = CancelToken();
      final call = client.callTool('a', {}, cancel: stop);
      final stopped = expectLater(call, throwsA(isA<McpCancelledException>()));
      await started.future;
      stop.cancel();
      await stopped;
      release.complete();
    });

    test('a pending server\'s tool fails as unreachable, and its source is '
        'refused the same way', () async {
      final server = await FakeMcpServer.start(
        modernHandler(
          tools: const [
            {
              'name': 'save_note',
              'inputSchema': {'type': 'object'},
            },
          ],
        ),
      );
      addTearDown(server.close);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = McpServerRepo(db);
      final removing = <String>{};
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      final service = McpServerService(
        repo: repo,
        keys: _Keys(),
        dio: dio,
        removingServers: () => removing,
      );
      addTearDown(service.dispose);
      final config = McpServerConfig(
        id: 'notes',
        title: 'Notes',
        url: server.url,
        createdAt: DateTime(2026),
      );
      final listed = await service.connect(config);
      await service.save(
        config.copyWith(
          toolPolicy: {for (final t in listed) t.name: t.policy(on: true)},
        ),
      );
      final tools = await service.toolsForTurn(['notes']);
      expect(tools, hasLength(1));
      // Delete: the server waits for its commit, its connection dropped.
      removing.add('notes');
      service.stopServer('notes');
      final result = await tools.single.run(const {}, const ToolContext());
      expect(result.ok, isFalse);
      expect(result.failure, 'network');
      expect(result.text, contains('Could not reach the server.'));
      expect(server.calls('tools/call'), isEmpty);
      final saved = (await repo.all()).single;
      await expectLater(
        service.source(saved),
        throwsA(isA<McpNetworkException>()),
      );
    });
  });

  testWidgets('REG-303 line 7: once a Delete commits, Chat\'s Tools row no '
      'longer counts the server', (tester) async {
    late AppDatabase db;
    late McpServerRepo repo;
    await tester.runAsync(() async {
      db = AppDatabase(NativeDatabase.memory());
      repo = McpServerRepo(db);
      await repo.upsert(
        McpServerConfig(
          id: 'mine',
          title: 'Mine',
          url: 'https://mine.example.org/mcp',
          createdAt: DateTime(2026),
        ),
      );
    });
    final removals = _Removals();
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(_Keys()),
        durableRemovalServiceProvider.overrideWithValue(removals),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await tester.runAsync(db.close);
    });
    // The live list as Settings shows it, every value it takes.
    final shown = <List<String>>[];
    container.listen(
      mcpServersProvider,
      (_, next) => shown.add([
        for (final s in next.value ?? const <McpServerConfig>[]) s.id,
      ]),
    );
    const limit = Duration(seconds: 10);
    await tester.runAsync(
      () => container.read(mcpServersProvider.future).timeout(limit),
    );
    // Chat's list, read once, as when the Tools sheet opened.
    await tester.runAsync(
      () => container.read(mcpChatServersProvider.future).timeout(limit),
    );
    final config = (await tester.runAsync(
      () => repo.all().timeout(limit),
    ))!.single;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: l10nHost(
          Scaffold(
            body: Consumer(
              builder: (context, ref, _) => Column(
                children: [
                  // The servers added; the built-in ones stay listed.
                  Text(
                    'count ${watchMcpServers(ref)?.where((s) => !s.builtIn).length}',
                  ),
                  TextButton(
                    onPressed: () => deleteMcpServer(context, ref, config),
                    child: const Text('delete it'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('count 1'), findsOneWidget);
    await tester.tap(find.text('delete it'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, _en.mcpSettingsDelete));
    await tester.pumpAndSettle();
    expect(find.text('count 0'), findsOneWidget);
    // Settings › MCP stayed open: its refresh reads Chat's list again
    // during the window, the pending row still saved.
    container.invalidate(mcpChatServersProvider);
    await tester.runAsync(
      () => container.read(mcpChatServersProvider.future).timeout(limit),
    );
    await tester.pumpAndSettle();
    expect(find.text('count 0'), findsOneWidget);
    // The window ends: the delete commits.
    expect(removals.commit, isNotNull);
    shown.clear();
    // It reads Chat's list again, which rebuilds on the next frame.
    var committed = false;
    await tester.runAsync(() async {
      unawaited(removals.commit!().then((_) => committed = true));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    for (var i = 0; i < 50 && !committed; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    expect(committed, isTrue);
    await tester.pumpAndSettle();
    // Settings' live list never draws the deleted row again at the commit.
    expect(shown.where((ids) => ids.contains('mine')), isEmpty);
    expect(await tester.runAsync(() => repo.all().timeout(limit)), isEmpty);
    expect(container.read(pendingMcpRemovalsProvider), isEmpty);
    expect(find.text('count 0'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('REG-303 line 7: a list that can\'t be read again after a '
      'Delete leaves it done, not reported failed', (tester) async {
    late AppDatabase db;
    late _FailingReads repo;
    await tester.runAsync(() async {
      db = AppDatabase(NativeDatabase.memory());
      repo = _FailingReads(db);
      await repo.upsert(
        McpServerConfig(
          id: 'mine',
          title: 'Mine',
          url: 'https://mine.example.org/mcp',
          createdAt: DateTime(2026),
        ),
      );
    });
    final removals = _Removals();
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        mcpServerRepoProvider.overrideWithValue(repo),
        secureKeyStoreProvider.overrideWithValue(_Keys()),
        durableRemovalServiceProvider.overrideWithValue(removals),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await tester.runAsync(db.close);
    });
    final shown = <List<String>>[];
    container.listen(
      mcpServersProvider,
      (_, next) => shown.add([
        for (final s in next.value ?? const <McpServerConfig>[]) s.id,
      ]),
    );
    const limit = Duration(seconds: 10);
    await tester.runAsync(
      () => container.read(mcpServersProvider.future).timeout(limit),
    );
    await tester.runAsync(
      () => container.read(mcpChatServersProvider.future).timeout(limit),
    );
    final config = (await tester.runAsync(
      () => repo.all().timeout(limit),
    ))!.single;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: l10nHost(
          Scaffold(
            body: Consumer(
              builder: (context, ref, _) => Column(
                children: [
                  // The servers added; the built-in ones stay listed.
                  Text(
                    'count ${watchMcpServers(ref)?.where((s) => !s.builtIn).length}',
                  ),
                  TextButton(
                    onPressed: () => deleteMcpServer(context, ref, config),
                    child: const Text('delete it'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('delete it'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, _en.mcpSettingsDelete));
    await tester.pumpAndSettle();
    expect(find.text('count 0'), findsOneWidget);
    shown.clear();
    // The window ends: the delete commits and Chat's list can't be read.
    Object? failure;
    var committed = false;
    await tester.runAsync(() async {
      unawaited(
        removals.commit!().then(
          (_) => committed = true,
          onError: (Object e) => failure = e,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    for (var i = 0; i < 50 && !committed && failure == null; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    // Done: offerRemovalUndo says "Could not delete" only for a commit
    // that throws.
    expect(failure, isNull);
    expect(committed, isTrue);
    await tester.pumpAndSettle();
    expect(repo.failing, isTrue);
    repo.failing = false;
    expect(await tester.runAsync(() => repo.all().timeout(limit)), isEmpty);
    expect(container.read(pendingMcpRemovalsProvider), isEmpty);
    // Settings' live list settles without it once drift's own read lands
    // (with this read failing, the pending set can clear just before it:
    // one value still holds the row); the built-in servers stay.
    expect(shown.last, ['context7', 'github']);
    // Chat's list, read before the delete, counts it until it is read again
    // (the Tools sheet opening, or Settings' refresh); then it is gone.
    container.invalidate(mcpChatServersProvider);
    await tester.runAsync(
      () => container.read(mcpChatServersProvider.future).timeout(limit),
    );
    await tester.pumpAndSettle();
    expect(find.text('count 0'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  group('SET-44: a field changed while Connect runs is not lost', () {
    testWidgets('the name changed during Connect: Save waits for Connect '
        'again, which saves the new name', (tester) async {
      final hold = Completer<void>();
      final server = (await tester.runAsync(
        () => FakeMcpServer.start((r) async {
          if (r.method == 'tools/list') await hold.future;
          return modernHandler(
            tools: const [
              {
                'name': 'read',
                'inputSchema': {'type': 'object'},
              },
            ],
          )(r);
        }),
      ))!;
      addTearDown(() => tester.runAsync(server.close));
      late AppDatabase db;
      await tester.runAsync(() async {
        db = AppDatabase(NativeDatabase.memory());
      });
      final dio = Dio();
      final repo = McpServerRepo(db);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          mcpServerServiceProvider.overrideWith((ref) {
            final service = McpServerService(
              repo: repo,
              keys: _Keys(),
              dio: dio,
            );
            ref.onDispose(service.dispose);
            return service;
          }),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await tester.runAsync(db.close);
      });
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, _) => const Scaffold()),
          GoRoute(
            path: '/add',
            builder: (_, _) =>
                const McpServerSetupScreen(entryId: mcpCustomServerId),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: l10nRouterHost(router),
        ),
      );
      await tester.pumpAndSettle();
      unawaited(router.push('/add'));
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'My server');
      await tester.enterText(fields.at(1), server.url);
      await tester.pumpAndSettle();
      Future<void> settle() async {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }

      Future<void> until(bool Function() done) async {
        for (var i = 0; i < 100 && !done(); i++) {
          await settle();
        }
        expect(done(), isTrue);
      }

      await tester.tap(find.text(_en.mcpSettingsConnect));
      await until(() => server.calls('tools/list').isNotEmpty);
      // While it connects, the name changes.
      await tester.enterText(fields.at(0), 'Work server');
      await tester.pump();
      hold.complete();
      await until(
        () => find.text(_en.mcpSettingsConnect).evaluate().isNotEmpty,
      );
      for (var i = 0; i < 3; i++) {
        await settle();
      }
      // The listing was for "My server": no Save until Connect again.
      expect(find.text(_en.actionSave), findsNothing);
      await tester.tap(find.text(_en.mcpSettingsConnect));
      await until(() => find.text(_en.actionSave).evaluate().isNotEmpty);
      await tester.ensureVisible(find.text(_en.actionSave));
      await tester.pumpAndSettle();
      await tester.tap(find.text(_en.actionSave));
      for (var i = 0; i < 5; i++) {
        await settle();
      }
      final saved = (await tester.runAsync(repo.all))!;
      expect(saved.map((s) => s.title), ['Work server']);
      await tester.pumpWidget(const SizedBox());
      dio.close(force: true);
      await tester.pump(const Duration(seconds: 5));
    });
  });
}
