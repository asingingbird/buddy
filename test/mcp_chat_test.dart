import 'dart:async';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/mcp_chat_tools.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_mcp_server.dart';

/// MCP_PLAN §6.2 and §12 in Chat: the chat's servers reach the turn as tools,
/// the approval card's answers, the tool-step card persisted with the reply,
/// Incognito's default and the per-turn cap. A real tool loop and a real MCP
/// client talk to a local fake server; only the model is scripted.
void main() {
  late AppDatabase db;
  late _Script model;
  late ProviderContainer container;
  late FakeMcpServer server;
  late McpServerRepo servers;
  late List<Map<String, Object?>> serverTools;
  late Map<String, Object?> Function(String, Map<String, dynamic>) answer;

  final png =
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

  Future<void> addServer(
    String id, {
    String title = 'Context7',
    List<Map<String, Object?>>? tools,
    ToolApprovalPolicy approval = ToolApprovalPolicy.alwaysAsk,
  }) => servers.upsert(
    McpServerConfig(
      id: id,
      title: title,
      url: server.url,
      galleryId: null,
      toolPolicy: {
        for (final t in tools ?? serverTools)
          t['name']! as String: McpToolPolicy(
            on: true,
            approval: approval,
            hash: McpToolInfo.fromJson(t)!.definitionHash,
          ),
      },
      createdAt: DateTime(2026),
    ),
  );

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    serverTools = [
      fakeTool(
        'query-docs',
        title: 'Query Documentation',
        annotations: {'readOnlyHint': true},
      ),
    ];
    answer = (name, args) => {
      'content': [
        {'type': 'text', 'text': 'docs for ${args['q']}'},
        {'type': 'image', 'data': png, 'mimeType': 'image/png'},
      ],
    };
    server = await FakeMcpServer.start(
      (r) => modernHandler(tools: serverTools, call: answer)(r),
    );
    model = _Script();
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
          ),
        ),
      ],
    );
    servers = container.read(mcpServerRepoProvider);
    await container.read(providersControllerProvider.future);
  });

  tearDown(() async {
    await pumpEventQueue();
    container.dispose();
    await server.close();
    await db.close();
  });

  ChatController chat() => container.read(chatControllerProvider.notifier);
  ChatState state() => container.read(chatControllerProvider);
  ChatMessage reply() =>
      state().messages.lastWhere((m) => m.role == Role.assistant);

  Future<void> until(bool Function() done) async {
    final end = DateTime.now().add(const Duration(seconds: 10));
    while (!done()) {
      if (DateTime.now().isAfter(end)) fail('timed out');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  /// Sends [text] with Context7 on and waits for its approval card.
  Future<(Future<void>, PendingToolApproval)> askedFor(String text) async {
    final sent = chat().send(text);
    await until(
      () =>
          state().messages.any((m) => m.pendingApproval != null) ||
          (!state().sending && state().messages.length > 1),
    );
    final pending = reply().pendingApproval;
    expect(pending, isNotNull, reason: 'the reply shows the approval card');
    return (sent, pending!);
  }

  Future<void> ready({
    ToolApprovalPolicy approval = ToolApprovalPolicy.alwaysAsk,
  }) async {
    await addServer('ctx', approval: approval);
    chat()
      ..setModel('p1/m1')
      ..setMcpServer('ctx', true);
    model.call = ('Context7__query-docs', '{"q":"riverpod"}');
  }

  test('Allow once runs the call; the step card shows server, tool, input, '
      'output and image; the policy stays Always ask', () async {
    await ready();
    final (sent, pending) = await askedFor('How do I use riverpod?');
    expect(pending.request.serverTitle, 'Context7');
    expect(pending.request.toolTitle, 'Query Documentation');
    expect(pending.request.input, {'q': 'riverpod'});
    expect(server.calls('tools/call'), isEmpty, reason: 'nothing runs yet');

    pending.answer(ToolApprovalAnswer.allowOnce);
    await sent;

    expect(server.calls('tools/call'), hasLength(1));
    final step = reply().toolSteps.single;
    expect(
      (step.server, step.tool, step.ok, step.declined),
      ('Context7', 'Query Documentation', true, false),
    );
    expect(step.input, {'q': 'riverpod'});
    expect(step.output, contains('docs for riverpod'));
    expect(step.output, isNot(contains('<tool_result')));
    expect(step.images.single.mime, 'image/png');
    expect(reply().pendingApproval, isNull);
    expect(reply().text, 'Answer.');
    expect(
      (await servers.byId('ctx'))!.toolPolicy['query-docs']!.approval,
      ToolApprovalPolicy.alwaysAsk,
    );
  });

  test('Allow for this reply runs the call and saves nothing: the next '
      'message asks again (owner, 2026-11-15)', () async {
    await ready();
    final (sent, pending) = await askedFor('First');
    pending.answer(ToolApprovalAnswer.allowForReply);
    await sent;
    expect(server.calls('tools/call'), hasLength(1));
    final policy = (await servers.byId('ctx'))!.toolPolicy['query-docs']!;
    expect(
      policy.approval,
      ToolApprovalPolicy.alwaysAsk,
      reason: 'Settings is unchanged',
    );
    expect(policy.on, isTrue);

    chat().setKeepContext(false);
    final (again, next) = await askedFor('Second');
    next.answer(ToolApprovalAnswer.allowOnce);
    await again;
    expect(server.calls('tools/call'), hasLength(2));
    expect(reply().toolSteps.single.ok, isTrue);
  });

  test(
    'Deny runs nothing, tells the model, and the step says declined',
    () async {
      await ready();
      final (sent, pending) = await askedFor('Deny it');
      pending.answer(ToolApprovalAnswer.deny);
      await sent;
      expect(server.calls('tools/call'), isEmpty);
      final step = reply().toolSteps.single;
      expect((step.ok, step.declined, step.output), (false, true, ''));
      expect(
        model.toolResults.last,
        LlmService.toolCallDeclined,
        reason: 'the model is told the user declined',
      );
    },
  );

  test('Stop while the card waits is a deny: the card goes, nothing runs, '
      'the reply is stopped', () async {
    await ready();
    final (sent, pending) = await askedFor('Stop it');
    chat().stop();
    await sent;
    await until(() => pending.answered);
    expect(server.calls('tools/call'), isEmpty);
    expect(reply().pendingApproval, isNull);
    expect(reply().incomplete, isTrue);
    expect(state().sending, isFalse);
  });

  test('the step card is saved with the reply and comes back on reopening '
      'the chat', () async {
    await ready(approval: ToolApprovalPolicy.askWhenRisky);
    await chat().send('Save me');
    final id = chat().currentSessionId;
    final before = reply().toolSteps.single;

    chat().newSession();
    await chat().openSession(id);

    final after = reply().toolSteps.single;
    expect(after.serverId, 'ctx');
    expect(after.server, 'Context7');
    expect(after.tool, 'Query Documentation');
    expect(after.ok, isTrue);
    expect(after.input, before.input);
    expect(after.output, before.output);
    expect(after.images.single.data, png);
  });

  // The owner (2026-11-15): Always allow never asks, even in a chat whose
  // kept earlier reply holds the tool's output, which makes Ask when risky
  // ask (mcp_untrusted_history_test).
  test('Always allow runs unasked in every message, after its own kept '
      'output too', () async {
    await ready(approval: ToolApprovalPolicy.alwaysAllow);
    await chat().send('First');
    await chat().send('Second');
    expect(server.calls('tools/call'), hasLength(2));
    expect(reply().pendingApproval, isNull);
    expect(reply().toolSteps.single.ok, isTrue);
  });

  test('Incognito starts with every server off and keeps its own choice; '
      'leaving it brings the remembered servers back', () async {
    await ready();
    expect(state().mcpServerIds, {'ctx'});
    chat().setIncognito(true);
    expect(state().mcpServerIds, isEmpty);

    model.call = null;
    await chat().send('Private');
    expect(model.requests.last.tools, isEmpty);
    expect(server.calls('tools/list'), isEmpty, reason: 'no server is asked');

    // Turned on for this Incognito chat only: not remembered.
    chat().setMcpServer('ctx', true);
    chat().setMcpServer('ctx', false);
    chat().setIncognito(false);
    expect(state().mcpServerIds, {'ctx'});
    await pumpEventQueue();
    expect(
      await container.read(settingsRepoProvider).getString('chat.mcpServers'),
      '["ctx"]',
    );
  });

  test(
    "an agent's mcp: ids set the chat's servers, but not in Incognito",
    () async {
      await addServer('ctx');
      await addServer('gh', title: 'GitHub');
      final agents = container.read(agentRepoProvider);
      await agents.upsert(
        Agent(
          id: 'a',
          name: 'Docs',
          surface: AgentSurface.chat,
          settings: AgentSettings.fromJson({
            'tools': {'mcp:ctx': true, 'mcp:gh': false},
          }),
        ),
      );
      await container.read(agentRegistryProvider.future);
      await container.read(agentsProvider.future);
      chat()
        ..setModel('p1/m1')
        ..setMcpServer('gh', true)
        ..setAgent('a');
      expect(state().mcpServerIds, {'ctx'});
      expect(state().agentApplied, contains(AgentOption.tools));
      chat().setIncognito(true);
      expect(state().mcpServerIds, isEmpty);
    },
  );

  test('more than 40 tools: the first 40 are offered and the user is told how '
      'many were left out', () async {
    serverTools = [for (var i = 0; i < 45; i++) fakeTool('t$i')];
    await ready();
    model.call = null;
    await chat().send('Many');
    final names = [
      for (final t in model.requests.last.tools)
        if (t.name.startsWith('Context7__')) t.name,
    ];
    expect(names, hasLength(mcpMaxToolsPerTurn));
    expect(names.first, 'Context7__t0');
    final toast = container
        .read(notificationServiceProvider.notifier)
        .pendingToast;
    expect(toast?.notice.message, contains('45'));
    expect(toast?.notice.message, contains('5 were left out'));
  });
}

/// A model that calls [call] once (when set), then answers.
class _Script extends APIClient {
  (String, String)? call;
  final requests = <LlmRequest>[];

  /// The tool results the model was sent, in order.
  List<String> get toolResults => [
    for (final r in requests)
      for (final m in r.messages)
        if (m.role == Role.tool)
          for (final p in m.parts.whereType<ToolResultPart>()) p.result,
  ];

  @override
  ProviderKind get kind => ProviderKind.openAiCompatible;

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    requests.add(request);
    final c = call;
    final answered = request.messages.any((m) => m.role == Role.tool);
    if (c != null && !answered) {
      yield ToolCallStart('c1', c.$1);
      yield ToolCallArgsDelta('c1', c.$2);
      yield const ToolCallEnd('c1');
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
