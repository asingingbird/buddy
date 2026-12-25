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

/// The owner's SET53-REFRESH B (2026-11-29): when Refresh tools joins a
/// message's request for a server's tools, that request runs on to the
/// client's 30 s from its start; the message still stops waiting at its
/// 10 s (SET-53 A) and goes on without the server's tools. The shared
/// request stops once nothing waits on it, recorded as a time-out when a
/// message's wait was the last.
///
/// The waits here are shortened (a 2 s client, a 300 ms message) so the
/// tests run quickly; r97_set53_mcp_turn_wait_test keeps the real 10 s.
void main() {
  final previous = HttpOverrides.current;
  setUp(() => HttpOverrides.global = null);
  tearDown(() => HttpOverrides.global = previous);

  final tool = McpToolInfo.fromJson(fakeTool('find'))!;

  McpServerConfig notes({String url = 'https://notes.example.com/mcp'}) =>
      McpServerConfig(
        id: 'notes',
        title: 'Notes',
        url: url,
        toolPolicy: {'find': tool.policy(on: true)},
        createdAt: DateTime(2026),
        status: McpServerStatus(
          checkedAt: DateTime(2026, 11, 27),
          listedHashes: {'find': tool.definitionHash},
        ),
      );

  const client = Duration(seconds: 2);
  const message = Duration(milliseconds: 300);

  /// Waits until [fake] has had [n] tools lists.
  Future<void> listed(FakeMcpServer fake, int n) async {
    while (fake.calls('tools/list').length < n) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  /// [future]'s end, value or error, once it comes.
  Future<Object?> end(Future<Object?> future) =>
      future.then<Object?>((v) => v, onError: (Object e) => e);

  group('one server', () {
    late FakeMcpServer fake;
    late RemoteMcpServer server;
    late List<(Duration, Object?)> records;
    late Stopwatch watch;

    setUp(() async {
      fake = await FakeMcpServer.start((r) => Completer<void>().future);
      records = [];
      watch = Stopwatch()..start();
      server = RemoteMcpServer.fromConfig(
        notes(url: fake.url),
        timeout: client,
        onListed: (tools, error) => records.add((watch.elapsed, error)),
      );
    });

    tearDown(() async {
      server.close();
      await fake.close();
    });

    test('Refresh tools that joins a message\'s list keeps the client\'s '
        'deadline from its start; the message leaves at its wait', () async {
      final turn = end(server.listTools(timeout: message));
      await listed(fake, 1);
      Object? refreshEnd;
      final refresh = end(
        server.listTools(refresh: true, cancel: CancelToken()),
      ).then((e) => refreshEnd = e);
      expect(await turn, isA<McpTimeoutException>());
      expect(watch.elapsed, lessThan(const Duration(milliseconds: 1200)));
      await Future<void>.delayed(const Duration(seconds: 1) - watch.elapsed);
      expect(refreshEnd, isNull, reason: 'Refresh tools still waits');
      expect(records, isEmpty, reason: 'no time-out yet');
      await refresh;
      final took = watch.elapsed;
      expect(refreshEnd, isA<McpTimeoutException>());
      expect(took, greaterThanOrEqualTo(const Duration(milliseconds: 1900)));
      expect(took, lessThan(const Duration(seconds: 3)), reason: '$took');
      // One request, the message's, recorded once at its end.
      expect(fake.calls('tools/list'), hasLength(1));
      expect(records, hasLength(1));
      expect(records.single.$2, isA<McpTimeoutException>());
    });

    test('a message that is the last to wait cuts the request off as a '
        'time-out, recorded once; the next ask starts its own', () async {
      expect(
        await end(server.listTools(timeout: message)),
        isA<McpTimeoutException>(),
      );
      expect(watch.elapsed, lessThan(const Duration(milliseconds: 1200)));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(records, hasLength(1));
      expect(records.single.$2, isA<McpTimeoutException>());
      expect(
        await end(server.listTools(timeout: message)),
        isA<McpTimeoutException>(),
      );
      expect(fake.calls('tools/list'), hasLength(2));
    });

    test('a Refresh tools Stopped while a message still waits leaves the '
        'request to the message\'s wait', () async {
      final turn = end(server.listTools(timeout: message * 2));
      await listed(fake, 1);
      final stop = CancelToken();
      final refresh = end(server.listTools(refresh: true, cancel: stop));
      stop.cancel();
      expect(await refresh, isA<McpCancelledException>());
      expect(await turn, isA<McpTimeoutException>());
      final took = watch.elapsed;
      expect(took, greaterThanOrEqualTo(message * 2 * 0.9));
      expect(took, lessThan(const Duration(milliseconds: 1500)));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(records, hasLength(1));
      expect(records.single.$2, isA<McpTimeoutException>());
    });

    test('Refresh tools\' Stop after the message left stops the request, '
        'which nothing then waits on', () async {
      final stop = CancelToken();
      final refresh = end(server.listTools(refresh: true, cancel: stop));
      await listed(fake, 1);
      expect(
        await end(server.listTools(timeout: message)),
        isA<McpTimeoutException>(),
      );
      expect(records, isEmpty, reason: 'Refresh tools still waits');
      stop.cancel();
      expect(await refresh, isA<McpCancelledException>());
      expect(watch.elapsed, lessThan(const Duration(milliseconds: 1500)));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      // The Stop's end, not the client's time-out at its deadline.
      expect(records, hasLength(1));
      expect(records.single.$2, isA<McpCancelledException>());
      expect(records.single.$1, lessThan(const Duration(milliseconds: 1500)));
    });
  });

  group('Settings and a message', () {
    late AppDatabase db;
    late McpServerRepo repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = McpServerRepo(db);
    });
    tearDown(() => db.close());

    /// Lets the service's unawaited status writes run.
    Future<void> written() =>
        Future<void>.delayed(const Duration(milliseconds: 200));

    test('a server that answers after the message\'s wait gives Refresh '
        'tools its list, and its row no error', () async {
      final answer = modernHandler(tools: [fakeTool('find')]);
      final fake = await FakeMcpServer.start((r) async {
        await Future<void>.delayed(const Duration(seconds: 1));
        await answer(r);
      });
      addTearDown(fake.close);
      final service = McpServerService(
        repo: repo,
        keys: _Keys(),
        dio: _toFake(fake),
        turnToolsTimeout: message,
      );
      addTearDown(service.dispose);
      final stored = notes();
      await repo.upsert(stored);
      final watch = Stopwatch()..start();
      final turn = service.toolsForTurn(['notes']);
      await listed(fake, 1);
      final refresh = end(
        service.tools(stored, refresh: true, cancel: CancelToken()),
      );
      expect(await turn, isEmpty, reason: 'the message goes on without it');
      expect(watch.elapsed, lessThan(const Duration(milliseconds: 900)));
      final tools = await refresh;
      expect(tools, isA<List<McpToolInfo>>());
      expect((tools! as List<McpToolInfo>).map((t) => t.name), ['find']);
      expect(fake.calls('tools/list'), hasLength(1));
      await written();
      final row = (await repo.byId('notes'))!;
      expect(row.status.error, isNull);
      expect(row.status.checkedAt!.isAfter(DateTime(2026, 11, 28)), isTrue);
    });

    test('a Refresh tools that joins a message\'s list still waits past '
        'the message\'s wait', () async {
      final fake = await FakeMcpServer.start((r) => Completer<void>().future);
      addTearDown(fake.close);
      final service = McpServerService(
        repo: repo,
        keys: _Keys(),
        dio: _toFake(fake),
        turnToolsTimeout: message,
      );
      addTearDown(service.dispose);
      final stored = notes();
      await repo.upsert(stored);
      final watch = Stopwatch()..start();
      final turn = service.toolsForTurn(['notes']);
      await listed(fake, 1);
      final stop = CancelToken();
      Object? refreshEnd;
      final refresh = end(
        service.tools(stored, refresh: true, cancel: stop),
      ).then((e) => refreshEnd = e);
      expect(await turn, isEmpty);
      await Future<void>.delayed(
        const Duration(milliseconds: 1500) - watch.elapsed,
      );
      expect(refreshEnd, isNull, reason: 'Refresh tools still waits');
      await written();
      expect((await repo.byId('notes'))!.status.error, isNull);
      stop.cancel();
      await refresh;
      expect(refreshEnd, isA<McpCancelledException>());
      expect(fake.calls('tools/list'), hasLength(1));
      await written();
      // The Stop says nothing about the server (REG-315 line 4).
      final row = (await repo.byId('notes'))!;
      expect(row.status.error, isNull);
      expect(row.status.checkedAt, DateTime(2026, 11, 27));
    });
  });

  test('the client\'s deadline stays 30 s', () {
    expect(McpClient.defaultTimeout, const Duration(seconds: 30));
    expect(mcpTurnToolsTimeout, const Duration(seconds: 10));
  });
}

/// A Dio that sends every request to [fake], whatever its address.
Dio _toFake(FakeMcpServer fake) => Dio()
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
