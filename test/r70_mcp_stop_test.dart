import 'dart:async';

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
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/mcp_chat_tools.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:buddy/services/mcp/mcp_server_service.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart' show mcpStoppedCode;
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Round 70, McpLoop70: an MCP call the user stopped while it ran keeps a
/// Stopped row in Chat and the Workshop (C67-1 A, owner, 2026-11-15; agent
/// Test's case went with agent Test: owner, 2026-11-16, request 31); and
/// "Allow for this reply" lasts every Continue of the reply, not the next
/// message (coordinator, 2026-11-15). The real tool loop runs; the model and
/// the MCP tool are scripted.
void main() {
  late AppDatabase db;
  late _Script model;
  late _Tool tool;

  /// More tools the GitHub server offers, after [tool].
  var more = <_Tool>[];
  late ProviderContainer c;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    model = _Script();
    tool = _Tool();
    more = [];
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
        caps: ent.ModelCapabilities(tools: true, contextWindow: 128000),
      ),
    );
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(keys),
        mcpServerServiceProvider.overrideWithValue(
          _Service(() => [tool, ...more]),
        ),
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
    await c
        .read(mcpServerRepoProvider)
        .upsert(
          McpServerConfig(
            id: 'gh',
            title: 'GitHub',
            url: 'https://example.com/mcp',
            createdAt: DateTime(2026),
          ),
        );
  });

  tearDown(() async {
    tool.release();
    await pumpEventQueue();
    c.dispose();
    await db.close();
  });

  Future<void> until(bool Function() done) async {
    final end = DateTime.now().add(const Duration(seconds: 10));
    while (!done()) {
      if (DateTime.now().isAfter(end)) fail('timed out');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  group('C67-1 A: Stop while an MCP call runs', () {
    test('Chat keeps a Stopped row with no output, also after reopening the '
        'chat', () async {
      await c.read(providersControllerProvider.future);
      final chat = c.read(chatControllerProvider.notifier)
        ..setModel('p1/m1')
        ..setMcpServer('gh', true);
      model.calls.add(('GitHub__create_issue', '{"title":"Bug"}'));
      final sent = chat.send('File it');
      await until(() => tool.started);
      chat.stop();
      await sent;
      ChatMessage reply() => c
          .read(chatControllerProvider)
          .messages
          .lastWhere((m) => m.role == Role.assistant);
      expect(tool.runs, 1, reason: 'the server had the call');
      final step = reply().toolSteps.single;
      expect((step.stopped, step.ok, step.declined), (true, false, false));
      expect(step.output, isEmpty);
      expect(step.failure, isNull);
      expect(step.tool, 'Create issue');

      final id = chat.currentSessionId;
      chat.newSession();
      await chat.openSession(id);
      expect(reply().toolSteps.single.stopped, isTrue);
    });

    test('the Workshop keeps a Stopped row', () async {
      await c.read(providersControllerProvider.future);
      c.listen(workshopControllerProvider, (_, _) {});
      final ws = c.read(workshopControllerProvider.notifier)
        ..start()
        ..setModel('p1/m1')
        ..setMcpServer('gh', true);
      model.calls.add(('GitHub__create_issue', '{"title":"Bug"}'));
      final sent = ws.send('File it');
      await until(() => tool.started);
      ws.stop();
      await sent;
      await until(
        () => c
            .read(workshopControllerProvider)
            .messages
            .any((m) => m.role == Role.assistant && m.toolSteps.isNotEmpty),
      );
      final step = c
          .read(workshopControllerProvider)
          .messages
          .lastWhere((m) => m.role == Role.assistant)
          .toolSteps
          .single;
      expect((step.stopped, step.output), (true, ''));
    });
  });

  // Coordinator, 2026-11-15: Continue appends to the same reply, so a tool
  // allowed for this reply stays allowed through every Continue of it; the
  // next message asks again.
  test('Allow for this reply lasts through Continue; the next message asks '
      'again', () async {
    tool = _Tool(slow: false, approval: ToolApprovalPolicy.alwaysAsk);
    await c.read(providersControllerProvider.future);
    final asked = <PendingToolApproval>[];
    c.listen(chatControllerProvider, (_, next) {
      for (final m in next.messages) {
        final pending = m.pendingApproval;
        if (pending != null && !asked.contains(pending)) {
          asked.add(pending);
          scheduleMicrotask(
            () => pending.answer(ToolApprovalAnswer.allowForReply),
          );
        }
      }
    });
    final chat = c.read(chatControllerProvider.notifier)
      ..setModel('p1/m1')
      ..setMcpServer('gh', true);
    ChatMessage reply() => c
        .read(chatControllerProvider)
        .messages
        .lastWhere((m) => m.role == Role.assistant);

    // The first reply calls the tool (asked, allowed for this reply), then
    // is cut off at its length limit.
    model.calls.add(('GitHub__create_issue', '{"title":"1"}'));
    model.finishes.add(FinishReason.length);
    await chat.send('File them');
    expect(asked, hasLength(1));
    expect(reply().incomplete, isTrue);

    // Continue calls it again, twice over two Continues: no card.
    for (final title in ['2', '3']) {
      model.calls.add(('GitHub__create_issue', '{"title":"$title"}'));
      model.finishes.add(FinishReason.length);
      await chat.continueReply(reply().id);
      expect(asked, hasLength(1), reason: 'Continue $title');
    }
    expect(tool.runs, 3);

    // The next message asks again.
    model.calls.add(('GitHub__create_issue', '{"title":"4"}'));
    await chat.send('One more');
    expect(asked, hasLength(2));
    expect(tool.runs, 4);
  });

  // Coordinator, 2026-11-15 (D1): each version of a reply keeps its own
  // allowance, and Continue uses the shown version's.
  test('Allow for this reply is kept per reply version', () async {
    tool = _Tool(slow: false, approval: ToolApprovalPolicy.alwaysAsk);
    final other = _Tool(
      slow: false,
      approval: ToolApprovalPolicy.alwaysAsk,
      name: 'GitHub__add_comment',
    );
    more = [other];
    await c.read(providersControllerProvider.future);
    final asked = <String>[];
    final seen = <PendingToolApproval>{};
    c.listen(chatControllerProvider, (_, next) {
      for (final m in next.messages) {
        final pending = m.pendingApproval;
        if (pending != null && seen.add(pending)) {
          asked.add(pending.request.toolName);
          scheduleMicrotask(
            () => pending.answer(ToolApprovalAnswer.allowForReply),
          );
        }
      }
    });
    final chat = c.read(chatControllerProvider.notifier)
      ..setModel('p1/m1')
      ..setMcpServer('gh', true);
    ChatMessage reply() => c
        .read(chatControllerProvider)
        .messages
        .lastWhere((m) => m.role == Role.assistant);

    // Version 1 allows create_issue and is cut off.
    model.calls.add(('GitHub__create_issue', '{}'));
    model.finishes.add(FinishReason.length);
    await chat.send('File it');
    final id = reply().id;
    // Version 2 allows add_comment and is cut off.
    model.calls.add(('GitHub__add_comment', '{}'));
    model.finishes.add(FinishReason.length);
    await chat.regenerate(id);
    expect(reply().versions, hasLength(2));
    expect(asked, ['GitHub__create_issue', 'GitHub__add_comment']);

    // Back on version 1, Continue: create_issue runs unasked, add_comment
    // (version 2's) asks.
    chat.selectVersion(id, 0);
    model.calls.add(('GitHub__create_issue', '{}'));
    model.finishes.add(FinishReason.length);
    await chat.continueReply(id);
    expect(asked, hasLength(2), reason: "version 1's allowance");
    model.calls.add(('GitHub__add_comment', '{}'));
    model.finishes.add(FinishReason.length);
    await chat.continueReply(id);
    expect(asked, [
      'GitHub__create_issue',
      'GitHub__add_comment',
      'GitHub__add_comment',
    ]);

    // Version 2's Continue keeps its own: add_comment unasked.
    chat.selectVersion(id, 1);
    model.calls.add(('GitHub__add_comment', '{}'));
    await chat.continueReply(id);
    expect(asked, hasLength(3));
    expect(other.runs, 3);
  });
}

/// GitHub's create_issue, as an MCP tool runs: a [slow] one runs until the
/// user stops the turn (it polls Stop, as `_McpTool` does), then reports
/// Stopped.
class _Tool implements ThirdPartyTool {
  _Tool({
    this.slow = true,
    this.approval = ToolApprovalPolicy.alwaysAllow,
    this.name = 'GitHub__create_issue',
  });

  final bool slow;
  var runs = 0;
  var started = false;
  var _released = false;

  void release() => _released = true;

  @override
  final ToolApprovalPolicy approval;
  @override
  final String name;
  @override
  String get serverId => 'gh';
  @override
  String get serverTitle => 'GitHub';
  @override
  String get mcpName => name;
  @override
  String get toolTitle => 'Create issue';
  @override
  bool get readOnly => false;
  @override
  bool get fromGallery => true;
  @override
  bool get destructiveHint => false;
  @override
  ToolNetwork get network => ToolNetwork.thirdParty;
  @override
  ToolSpec spec(ToolContext ctx) => ToolSpec(
    name: name,
    description: 'Creates an issue.',
    parameters: const {'type': 'object', 'properties': <String, Object?>{}},
  );
  @override
  Future<ToolResult> run(Map<String, dynamic> input, ToolContext ctx) async {
    runs++;
    started = true;
    if (!slow) return const ToolResult('Created.', summary: 'GitHub');
    while (!(ctx.isCancelled?.call() ?? false) && !_released) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    return const ToolResult.error(
      'Stopped.',
      summary: 'GitHub · Create issue',
      failure: mcpStoppedCode,
    );
  }
}

/// Offers the GitHub tools for a turn that has GitHub on.
class _Service extends Fake implements McpServerService {
  _Service(this.offered);
  final List<_Tool> Function() offered;
  @override
  Future<List<ThirdPartyTool>> toolsForTurn(
    Iterable<String> serverIds, {
    Set<String> reserved = const {},
  }) async => [if (serverIds.contains('gh')) ...offered()];
}

/// Each request that isn't answering a tool makes the next of [calls];
/// otherwise it answers, ending as the next of [finishes] says (default
/// stop). A request with no tools (a chat title) takes neither.
class _Script extends APIClient {
  final calls = <(String, String)>[];
  final finishes = <FinishReason>[];
  final requests = <LlmRequest>[];

  @override
  ProviderKind get kind => ProviderKind.openAiCompatible;

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    requests.add(request);
    if (request.tools.isEmpty) {
      yield const TextDelta('Title');
      yield const StreamDone(FinishReason.stop);
      return;
    }
    final answered = request.messages.last.role == Role.tool;
    if (!answered && calls.isNotEmpty) {
      final (name, args) = calls.removeAt(0);
      yield ToolCallStart('c${requests.length}', name);
      yield ToolCallArgsDelta('c${requests.length}', args);
      yield ToolCallEnd('c${requests.length}');
      yield const StreamDone(FinishReason.toolCalls);
      return;
    }
    yield const TextDelta('Answer. ');
    yield StreamDone(
      finishes.isEmpty ? FinishReason.stop : finishes.removeAt(0),
    );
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
