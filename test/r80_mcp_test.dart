import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/services/mcp/mcp_client.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_mcp_server.dart';

void main() {
  test('REG-284.3 images after four eligible pictures say not shown', () {
    final bytes = Uint8List(24);
    bytes.setAll(0, [137, 80, 78, 71, 13, 10, 26, 10]);
    bytes.setAll(12, [73, 72, 68, 82]);
    ByteData.sublistView(bytes).setUint32(16, 16);
    ByteData.sublistView(bytes).setUint32(20, 16);
    final image = {
      'type': 'image',
      'mimeType': 'image/png',
      'data': base64Encode(bytes),
    };
    final result = McpClient.mapToolCallResult({
      'content': [
        {'type': 'image', 'mimeType': 'image/png', 'data': 'invalid!'},
        ...List.generate(5, (_) => image),
      ],
    });
    expect(
      RegExp(r', shown to the user').allMatches(result.asText),
      hasLength(4),
    );
    expect(
      RegExp(r', not shown to the user').allMatches(result.asText),
      hasLength(2),
    );
  });
  test(
    'DOC-V02 address rules and DOC-V16 Undo lists match owner decisions',
    () {
      for (final path in [
        'docs/BACKUP_SECRETS_DESIGN.md',
        'docs/MCP_PLAN.md',
      ]) {
        final text = File(path).readAsStringSync();
        expect(text, contains('undecodable'));
        expect(
          text,
          contains('punycode host labels count as words, not tokens'),
        );
      }
      expect(
        File('website/content/en/settings/index.md').readAsStringSync(),
        contains('agents and skills, MCP servers,'),
      );
      expect(
        File('website/content/zh/settings/index.md').readAsStringSync(),
        contains('智能体与技能、MCP 服务器、'),
      );
    },
  );
  test('REG-291.6 saved stream never reloads for pending changes', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = McpServerRepo(db);
    await repo.upsert(
      McpServerConfig(
        id: 'a',
        title: 'Notes',
        url: 'https://notes.example.org',
        createdAt: DateTime(2026),
      ),
    );
    final container = ProviderContainer(
      overrides: [mcpServerRepoProvider.overrideWithValue(repo)],
    );
    final states = <AsyncValue<List<McpServerConfig>>>[];
    container.listen(mcpServersProvider, (_, next) => states.add(next));
    await container.read(mcpServersProvider.future);
    states.clear();
    container.read(pendingMcpRemovalsProvider.notifier).add('a');
    await Future<void>.delayed(Duration.zero);
    // The built-in servers stay listed.
    List<String> ids() => [
      for (final s in container.read(mcpServersProvider).requireValue) s.id,
    ];
    expect(ids(), ['context7', 'github']);
    container.read(pendingMcpRemovalsProvider.notifier).remove('a');
    await Future<void>.delayed(Duration.zero);
    expect(ids(), ['context7', 'github', 'a']);
    expect(states.every((s) => s is AsyncData), isTrue);
    container.dispose();
    await db.close();
  });
  testWidgets('REG-291.6 cached chat list filters without loading', (
    tester,
  ) async {
    final config = McpServerConfig(
      id: 'a',
      title: 'Notes',
      url: 'https://notes.example.org',
      createdAt: DateTime(2026),
    );
    final container = ProviderContainer(
      overrides: [
        mcpChatServersProvider.overrideWith((ref) async => [config]),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Consumer(
            builder: (context, ref, _) =>
                Text('${watchMcpServers(ref)?.length}'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1'), findsOneWidget);
    container.read(pendingMcpRemovalsProvider.notifier).add('a');
    await tester.pumpAndSettle();
    expect(find.text('0'), findsOneWidget);
    expect(
      container.read(mcpChatServersProvider),
      isA<AsyncData<List<McpServerConfig>>>(),
    );
    container.read(pendingMcpRemovalsProvider.notifier).remove('a');
    await tester.pumpAndSettle();
    expect(find.text('1'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    container.dispose();
  });

  test(
    'REG-291.7 close cancels work and rejects retained tools with shared Dio',
    () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previous);
      final started = Completer<void>();
      final release = Completer<void>();
      final server = await FakeMcpServer.start((r) async {
        if (r.method == 'tools/call') {
          started.complete();
          await release.future;
        }
        return modernHandler()(r);
      });
      addTearDown(server.close);
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      final client = McpClient(server.url, dio: dio);
      final call = client.callTool('a', {});
      // Not a Stop: the user pressed none (REG-303 line 8).
      final stopped = expectLater(call, throwsA(isA<McpNetworkException>()));
      await started.future;
      client.close();
      await stopped;
      await expectLater(
        client.callTool('b', {}),
        throwsA(isA<McpNetworkException>()),
      );
      release.complete();
      expect(server.calls('tools/call'), hasLength(1));
    },
  );
  test('LLM-46.3 simultaneous expired calls share one renewal', () async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    final both = Completer<void>();
    final renewing = Completer<void>();
    final release = Completer<void>();
    var expiredCalls = 0;
    var handshakes = 0;
    final server = await FakeMcpServer.start((r) async {
      if (r.method == 'initialize') {
        handshakes++;
        if (handshakes == 2) {
          renewing.complete();
          await release.future;
        }
      }
      if (r.method == 'tools/call' && expiredCalls < 2) {
        expiredCalls++;
        if (expiredCalls == 2) both.complete();
        await both.future;
        if (r.params['name'] == 'b') await renewing.future;
        return r.status(404);
      }
      return legacyHandler(session: handshakes == 1 ? 'one' : 'two')(r);
    });
    addTearDown(server.close);
    final client = McpClient(server.url);
    addTearDown(client.close);
    await client.listTools();
    final a = client.callTool('a', {});
    final b = client.callTool('b', {});
    final results = Future.wait([a, b]);
    await renewing.future;
    // Keep renewal pending until both expired responses have arrived.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    release.complete();
    expect((await results).map((r) => r.asText), [
      'legacy ran a',
      'legacy ran b',
    ]);
    expect(handshakes, 2);
  });
}
