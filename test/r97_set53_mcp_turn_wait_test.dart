import 'dart:async';
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/services/mcp/mcp_client.dart';
import 'package:buddy/services/mcp/mcp_server_service.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/services/mcp/remote_mcp_server.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_mcp_server.dart';

/// The owner's SET-53 A (2026-11-28): a Chat, Workshop or Free talk
/// message waits at most about 10 s for a server's tools, where it waited
/// 30 s; a server that misses it offers no tools for that message and its
/// row reads Error (time-out), and the next message asks it again (SET-52.2
/// A). Connect and Refresh tools keep 30 s. With it, a never-used built-in
/// server is set up together with the other servers, no longer before them.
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

  /// Lets the service's unawaited status writes run.
  Future<void> written() =>
      Future<void>.delayed(const Duration(milliseconds: 200));

  final tool = McpToolInfo.fromJson(fakeTool('find'))!;

  /// A stored custom server with its tool on, as listed before.
  McpServerConfig notes({McpAuthKind auth = McpAuthKind.none}) =>
      McpServerConfig(
        id: 'notes',
        title: 'Notes',
        url: 'https://notes.example.com/mcp',
        authKind: auth,
        toolPolicy: {'find': tool.policy(on: true)},
        createdAt: DateTime(2026),
        status: McpServerStatus(
          checkedAt: DateTime(2026, 11, 27),
          listedHashes: {'find': tool.definitionHash},
        ),
      );

  test('a message waits 10 s for a server; Connect and Refresh tools '
      '30 s', () {
    expect(mcpTurnToolsTimeout, const Duration(seconds: 10));
    expect(McpClient.defaultTimeout, const Duration(seconds: 30));
  });

  test('a server that never answers holds a message about 10 s, offers '
      'nothing and reads Error (time-out)', () async {
    final fake = await FakeMcpServer.start((r) => Completer<void>().future);
    addTearDown(fake.close);
    final service = McpServerService(repo: repo, keys: keys, dio: toFake(fake));
    addTearDown(service.dispose);
    await repo.upsert(notes());
    final watch = Stopwatch()..start();
    final offered = await service.toolsForTurn(['notes']);
    final took = watch.elapsed;
    expect(offered, isEmpty);
    expect(fake.calls('tools/list'), hasLength(1));
    expect(took, greaterThanOrEqualTo(const Duration(milliseconds: 9500)));
    expect(took, lessThan(const Duration(seconds: 13)), reason: '$took');
    await written();
    final row = (await repo.byId('notes'))!;
    expect(row.status.error, 'timeout');
    expect(row.status.listedHashes, {'find': tool.definitionHash});
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('a never-used Context7 that never answers no longer holds back a '
      'server that does', () async {
    final watch = Stopwatch();
    final asked = <String, Duration>{};
    final answer = modernHandler(tools: [fakeTool('find')]);
    final fake = await FakeMcpServer.start((r) {
      final notes = r.header('authorization') == 'Bearer notes-key';
      asked.putIfAbsent(notes ? 'notes' : 'context7', () => watch.elapsed);
      if (notes) return answer(r);
      return Completer<void>().future;
    });
    addTearDown(fake.close);
    final service = McpServerService(repo: repo, keys: keys, dio: toFake(fake));
    addTearDown(service.dispose);
    final stored = notes(auth: McpAuthKind.bearer);
    await repo.upsert(stored);
    await keys.write(stored.keyRef, 'notes-key');
    watch.start();
    final offered = await service.toolsForTurn(['context7', 'notes']);
    final took = watch.elapsed;
    expect(offered.map((t) => t.serverId), ['notes']);
    expect(asked['notes'], lessThan(const Duration(seconds: 2)));
    expect(asked['context7'], lessThan(const Duration(seconds: 2)));
    expect(took, lessThan(const Duration(seconds: 13)), reason: '$took');
    await written();
    // Its failed first use is stored with the error (SET-52.2 A).
    final context7 = (await repo.byId('context7'))!;
    expect(context7.status.error, 'timeout');
    expect(context7.neverListed, isTrue);
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('Refresh tools and Connect still wait past 10 s; a message that '
      'joins Refresh tools\' list waits about 10 s and leaves it '
      'running', () async {
    final fake = await FakeMcpServer.start((r) => Completer<void>().future);
    addTearDown(fake.close);
    final service = McpServerService(repo: repo, keys: keys, dio: toFake(fake));
    addTearDown(service.dispose);
    final stored = notes();
    await repo.upsert(stored);
    final refreshStop = CancelToken();
    final connectStop = CancelToken();
    Object? refreshEnd;
    Object? connectEnd;
    final watch = Stopwatch()..start();
    final refresh = service
        .tools(stored, refresh: true, cancel: refreshStop)
        .then<Object?>((t) => t, onError: (Object e) => e)
        .then((e) => refreshEnd = e);
    final connect = service
        .connect(stored, cancel: connectStop)
        .then<Object?>((t) => t, onError: (Object e) => e)
        .then((e) => connectEnd = e);
    while (fake.calls('tools/list').length < 2) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final offered = await service.toolsForTurn(['notes']);
    final took = watch.elapsed;
    expect(offered, isEmpty);
    expect(took, lessThan(const Duration(seconds: 13)), reason: '$took');
    // The message shared Refresh tools' list: no request of its own.
    expect(fake.calls('tools/list'), hasLength(2));
    // Past a message's 10 s, well before the client's 30 s.
    final past = const Duration(seconds: 11) - watch.elapsed;
    if (past > Duration.zero) await Future<void>.delayed(past);
    expect(refreshEnd, isNull, reason: 'Refresh tools still waits');
    expect(connectEnd, isNull, reason: 'Connect still waits');
    refreshStop.cancel();
    connectStop.cancel();
    await refresh;
    await connect;
    expect(refreshEnd, isA<McpCancelledException>());
    expect(connectEnd, isA<McpCancelledException>());
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('the next message asks again, as SET-52.2 A has it', () async {
    final fake = await FakeMcpServer.start((r) => Completer<void>().future);
    addTearDown(fake.close);
    final service = McpServerService(
      repo: repo,
      keys: keys,
      dio: toFake(fake),
      turnToolsTimeout: const Duration(milliseconds: 300),
    );
    addTearDown(service.dispose);
    await repo.upsert(notes());
    for (var turn = 1; turn <= 2; turn++) {
      final watch = Stopwatch()..start();
      expect(await service.toolsForTurn(['notes']), isEmpty);
      expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
      expect(fake.calls('tools/list'), hasLength(turn));
    }
    await written();
    expect((await repo.byId('notes'))!.status.error, 'timeout');
  });

  test('a list a message started that answers in time is kept', () async {
    final fake = await FakeMcpServer.start(
      modernHandler(tools: [fakeTool('find')]),
    );
    addTearDown(fake.close);
    final server = RemoteMcpServer.fromConfig(notes().copyWith(url: fake.url));
    addTearDown(server.close);
    final tools = await server.listTools(
      timeout: const Duration(milliseconds: 500),
    );
    expect(tools.map((t) => t.name), ['find']);
    expect(server.cachedTools?.map((t) => t.name), ['find']);
  });
}

/// A Dio that sends every request to [fake], whatever its address.
Dio toFake(FakeMcpServer fake) => Dio()
  ..interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) =>
          handler.next(options.copyWith(path: fake.url)),
    ),
  );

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
