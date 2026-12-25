import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/chat/mcp_chat_tools.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_mcp_server.dart';

/// C67-6 A in the Workshop (owner, 2026-11-15, "Show it as Declined in the
/// Workshop too"): a page the user declined to open after an MCP tool's
/// output is saved with the helper's reply as declined (the line it draws:
/// r70_workshop_declined_line_test). Plain `test`s: the fake MCP server needs
/// a real HttpClient, which a widget test's binding replaces.
void main() {
  late AppDatabase db;
  late _Script model;
  late _Fetch fetch;
  late ProviderContainer container;
  late FakeMcpServer server;
  late List<PendingToolApproval> asked;

  final tools = [fakeTool('query-docs', title: 'Query Documentation')];

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    server = await FakeMcpServer.start(
      (r) => modernHandler(
        tools: tools,
        call: (name, args) => {
          'content': [
            {'type': 'text', 'text': 'See https://example.org/riverpod-guide'},
          ],
        },
      )(r),
    );
    model = _Script();
    fetch = _Fetch();
    final keys = _Keys()..values['p1.key'] = 'sk-x';
    final providerRepo = ProviderRepo(db);
    await providerRepo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'P',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.com/v1',
        keyRef: 'p1.key',
      ),
    );
    await providerRepo.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'm1',
        displayName: 'M1',
        caps: ent.ModelCapabilities(tools: true),
      ),
    );
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(keys),
        llmServiceProvider.overrideWithValue(
          LlmService(
            adapters: {ProviderKind.openAiCompatible: model},
            providers: providerRepo,
            keys: keys,
            attachments: AttachmentStore(db),
            webFetch: fetch,
          ),
        ),
      ],
    );
    await container.read(providersControllerProvider.future);
    await container
        .read(mcpServerRepoProvider)
        .upsert(
          McpServerConfig(
            id: 'ctx',
            title: 'Context7',
            url: server.url,
            toolPolicy: {
              for (final t in tools)
                t['name']! as String: McpToolPolicy(
                  on: true,
                  approval: ToolApprovalPolicy.alwaysAllow,
                  hash: McpToolInfo.fromJson(t)!.definitionHash,
                ),
            },
            createdAt: DateTime(2026),
          ),
        );
    asked = [];
    container.listen(workshopControllerProvider, (_, next) {
      for (final m in next.messages) {
        final pending = m.pendingApproval;
        if (pending != null && !asked.contains(pending)) asked.add(pending);
      }
    });
  });

  tearDown(() async {
    await pumpEventQueue();
    container.dispose();
    await server.close();
    await db.close();
  });

  WorkshopController ws() =>
      container.read(workshopControllerProvider.notifier);
  WorkshopState state() => container.read(workshopControllerProvider);

  Future<void> until(bool Function() done) async {
    final end = DateTime.now().add(const Duration(seconds: 10));
    while (!done()) {
      if (DateTime.now().isAfter(end)) fail('timed out');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  /// A helper reply that reads Context7, then wants a page, which the user
  /// [answer]s; the session's id.
  Future<String> run(ToolApprovalAnswer answer) async {
    ws()
      ..start()
      ..setModel('p1/m1');
    // The session's saved options and the server list load first.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    ws()
      ..setMcpServer('ctx', true)
      ..setWebEnabled(true);
    model.calls
      ..add(('Context7__query-docs', '{"q":"riverpod"}'))
      ..add(('web_fetch', '{"url":"https://example.org/riverpod-guide"}'));
    final sent = ws().send('How do I use riverpod?');
    await until(() => asked.isNotEmpty);
    expect(asked.single.request.toolName, 'web_fetch');
    asked.single.answer(answer);
    await sent;
    await until(() => !state().sending);
    return state().sessionId!;
  }

  Future<SearchEntry> savedPage(String sessionId) async {
    final stored = await container
        .read(sessionRepoProvider)
        .messagesFor(sessionId);
    final reply = stored.lastWhere((m) => m.message.role == Role.assistant);
    return reply.versions!.first.searches.singleWhere(
      (s) => s.engine == 'web_fetch',
    );
  }

  test('Deny: the page is saved as declined', () async {
    final id = await run(ToolApprovalAnswer.deny);
    expect(fetch.urls, isEmpty);
    final page = await savedPage(id);
    expect(page.ok, isFalse);
    expect(page.toJson()['no'], isTrue);
  });

  test('Allow once: a page read, not declined', () async {
    final id = await run(ToolApprovalAnswer.allowOnce);
    final page = await savedPage(id);
    expect(page.ok, isTrue);
    expect(page.toJson().containsKey('no'), isFalse);
  });
}

/// Each model call makes the next of [calls] once, then answers.
class _Script extends APIClient {
  final calls = <(String, String)>[];

  @override
  ProviderKind get kind => ProviderKind.openAiCompatible;

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    // A title request offers no tools; it never takes a call.
    if (request.tools.isNotEmpty && calls.isNotEmpty) {
      final (name, args) = calls.removeAt(0);
      yield ToolCallStart('c${calls.length}', name);
      yield ToolCallArgsDelta('c${calls.length}', args);
      yield ToolCallEnd('c${calls.length}');
      yield const StreamDone(FinishReason.toolCalls);
      return;
    }
    yield const TextDelta('Answer.');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials creds, {
    CancelToken? cancelToken,
  }) async => const ProviderProbeResult(ok: true);
}

/// A `web_fetch` that records the pages it opened.
class _Fetch implements BuddyTool {
  final urls = <String>[];
  @override
  String get name => 'web_fetch';
  @override
  ToolNetwork get network => ToolNetwork.openWeb;
  @override
  ToolSpec spec(ToolContext ctx) => const ToolSpec(
    name: 'web_fetch',
    description: 'read a page',
    parameters: {
      'type': 'object',
      'properties': {
        'url': {'type': 'string'},
      },
    },
  );
  @override
  Future<ToolResult> run(Map<String, dynamic> input, ToolContext ctx) async {
    final url = '${input['url']}';
    urls.add(url);
    return ToolResult(
      'page text',
      summary: 'Page',
      sources: [Citation(title: 'Page', url: url)],
    );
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
