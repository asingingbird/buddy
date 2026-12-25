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
import 'package:buddy/features/agents/workshop/chat_evidence.dart';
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

/// Round 73, McpLoop73 (fifteenth-review fix round, 2026-11-16), in Chat
/// with the real tool loop: a Stopped call is not outside content for the
/// next message (REG-267 line 7); Retry's new version shows only its own
/// tool calls (REG-267 line 9); the Stopped row stays when a message is sent
/// right after Stop (UNC-327; agent Test's case went with agent Test: owner,
/// 2026-11-16, request 31). The model and the MCP tools are scripted.
void main() {
  late AppDatabase db;
  late _Script model;
  late _Tool create;
  late _Tool comment;
  late _Service service;
  late ProviderContainer c;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    model = _Script();
    create = _Tool('GitHub__create_issue', 'create_issue');
    comment = _Tool(
      'GitHub__add_comment',
      'add_comment',
      slow: false,
      approval: ToolApprovalPolicy.askWhenRisky,
    );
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
          service = _Service(() => [create, comment]),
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
    create.release();
    model.open();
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

  ChatMessage reply() => c
      .read(chatControllerProvider)
      .messages
      .lastWhere((m) => m.role == Role.assistant);

  /// Answers each card [answer], recording the tool's name.
  List<String> answering(ToolApprovalAnswer answer) {
    final asked = <String>[];
    final seen = <PendingToolApproval>{};
    c.listen(chatControllerProvider, (_, next) {
      for (final m in next.messages) {
        final pending = m.pendingApproval;
        if (pending != null && seen.add(pending)) {
          asked.add(pending.request.toolName);
          scheduleMicrotask(() => pending.answer(answer));
        }
      }
    });
    return asked;
  }

  test('REG-267 line 7: after Stop, the next message runs an Ask when risky '
      'tool unasked, as nothing came back', () async {
    await c.read(providersControllerProvider.future);
    final asked = answering(ToolApprovalAnswer.deny);
    final chat = c.read(chatControllerProvider.notifier)
      ..setModel('p1/m1')
      ..setMcpServer('gh', true);
    model.calls.add(('GitHub__create_issue', '{"title":"Bug"}'));
    final sent = chat.send('File it');
    await until(() => create.started);
    chat.stop();
    await sent;
    expect(reply().toolSteps.single.stopped, isTrue);

    model.calls.add(('GitHub__add_comment', '{"body":"Hi"}'));
    await chat.send('Comment on it');
    expect(asked, isEmpty);
    expect(comment.runs, 1);
  });

  test('REG-267 line 7: a call that brought output back still makes the '
      'next message ask', () async {
    await c.read(providersControllerProvider.future);
    final asked = answering(ToolApprovalAnswer.deny);
    create = _Tool('GitHub__create_issue', 'create_issue', slow: false);
    final chat = c.read(chatControllerProvider.notifier)
      ..setModel('p1/m1')
      ..setMcpServer('gh', true);
    model.calls.add(('GitHub__create_issue', '{"title":"Bug"}'));
    await chat.send('File it');
    model.calls.add(('GitHub__add_comment', '{"body":"Hi"}'));
    await chat.send('Comment on it');
    expect(asked, ['GitHub__add_comment']);
  });

  test("REG-267 line 9: Retry's new version shows none of the old version's "
      'tool calls while it runs', () async {
    create = _Tool('GitHub__create_issue', 'create_issue', slow: false);
    await c.read(providersControllerProvider.future);
    final chat = c.read(chatControllerProvider.notifier)
      ..setModel('p1/m1')
      ..setMcpServer('gh', true);
    model.calls.add(('GitHub__create_issue', '{"title":"Bug"}'));
    await chat.send('File it');
    final id = reply().id;
    expect(reply().toolSteps, hasLength(1));

    model.hold();
    final retried = chat.regenerate(id);
    await until(() => model.waiting);
    expect(reply().streaming, isTrue);
    expect(reply().selectedVersion, 1);
    expect(reply().toolSteps, isEmpty);
    model.open();
    await retried;
    expect(reply().toolSteps, isEmpty);
    // The first version keeps its own.
    chat.selectVersion(id, 0);
    expect(reply().toolSteps, hasLength(1));
  });

  // Coordinator ruling (2026-11-16): C67-1 A's Stopped row stays when a
  // message is sent right after Stop (UNC-327).
  test('UNC-327: Stop, then Send at once: the stopped reply keeps its '
      'Stopped row, also after reopening', () async {
    await c.read(providersControllerProvider.future);
    final chat = c.read(chatControllerProvider.notifier)
      ..setModel('p1/m1')
      ..setMcpServer('gh', true);
    model.calls.add(('GitHub__create_issue', '{"title":"Bug"}'));
    final sent = chat.send('File it');
    await until(() => create.started);
    final id = reply().id;
    chat.stop();
    final next = chat.send('Never mind');
    await sent;
    await next;
    ChatMessage stopped() =>
        c.read(chatControllerProvider).messages.firstWhere((m) => m.id == id);
    expect(stopped().toolSteps.map((s) => s.stopped), [true]);
    expect(reply().id, isNot(id));
    expect(reply().toolSteps, isEmpty);

    final session = chat.currentSessionId;
    chat.newSession();
    await chat.openSession(session);
    expect(stopped().toolSteps.map((s) => s.stopped), [true]);
  });

  // The new turn lists the chat's tools (a network call) before it claims
  // the reply, so the stopped turn's late call can arrive while the reply
  // already streams its new version: that version takes no row.
  test('UNC-327: Stop, then Retry at once: the new version takes no late '
      'row', () async {
    await c.read(providersControllerProvider.future);
    final chat = c.read(chatControllerProvider.notifier)
      ..setModel('p1/m1')
      ..setMcpServer('gh', true);
    model.calls.add(('GitHub__create_issue', '{"title":"Bug"}'));
    final sent = chat.send('File it');
    await until(() => create.started);
    final id = reply().id;
    chat.stop();
    service.hold();
    final retried = chat.regenerate(id);
    await until(() => service.waiting);
    await sent;
    // The stopped call has ended by now (it polls Stop every 10 ms).
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(reply().streaming, isTrue);
    expect(reply().selectedVersion, 1);
    expect(reply().toolSteps, isEmpty);
    service.open();
    await retried;
    expect(reply().toolSteps, isEmpty);
  });

  // Coordinator ruling (2026-11-16): Continue in a new chat with a summary
  // keeps REG-259's rule; the summary chat starts as its source's next
  // message would (UNC-326).
  group('UNC-326: a summary chat starts as its source would', () {
    Future<String> summarize(ChatController chat) async {
      final source = chat.currentSessionId;
      await chat.continueInNewChatWithSummary();
      await pumpEventQueue();
      expect(chat.currentSessionId, isNot(source));
      expect(c.read(chatControllerProvider).messages, hasLength(1));
      return chat.currentSessionId;
    }

    test('after MCP output, an Ask when risky tool asks in the new chat, '
        'also after reopening it', () async {
      create = _Tool('GitHub__create_issue', 'create_issue', slow: false);
      await c.read(providersControllerProvider.future);
      final asked = answering(ToolApprovalAnswer.deny);
      final chat = c.read(chatControllerProvider.notifier)
        ..setModel('p1/m1')
        ..setMcpServer('gh', true);
      model.calls.add(('GitHub__create_issue', '{"title":"Bug"}'));
      await chat.send('File it');
      final summary = await summarize(chat);
      expect(reply().summaryOutside, ChatEvidenceOutside.toolOutput);

      chat.setMcpServer('gh', true);
      model.calls.add(('GitHub__add_comment', '{"body":"Hi"}'));
      await chat.send('Comment on it');
      expect(asked, ['GitHub__add_comment']);
      expect(comment.runs, 0);

      // Reopened, the summary still carries it.
      chat.newSession();
      await chat.openSession(summary);
      final seed = c.read(chatControllerProvider).messages.first;
      expect(seed.summaryOutside, ChatEvidenceOutside.toolOutput);
      chat.setMcpServer('gh', true);
      model.calls.add(('GitHub__add_comment', '{"body":"Again"}'));
      await chat.send('Comment again');
      expect(asked, ['GitHub__add_comment', 'GitHub__add_comment']);
    });

    test(
      'a summary of a chat with no outside content starts trusted',
      () async {
        await c.read(providersControllerProvider.future);
        final asked = answering(ToolApprovalAnswer.deny);
        final chat = c.read(chatControllerProvider.notifier)
          ..setModel('p1/m1')
          ..setMcpServer('gh', true);
        await chat.send('Hello');
        await summarize(chat);
        expect(reply().summaryOutside, ChatEvidenceOutside.none);

        chat.setMcpServer('gh', true);
        model.calls.add(('GitHub__add_comment', '{"body":"Hi"}'));
        await chat.send('Comment on it');
        expect(asked, isEmpty);
        expect(comment.runs, 1);
      },
    );

    // ChkMcp73 (2026-11-16): the mark follows the messages the summary was
    // written from, so a reply shown while it runs counts.
    test(
      'a reply with MCP output shown while the summary runs counts',
      () async {
        create = _Tool('GitHub__create_issue', 'create_issue', slow: false);
        await c.read(providersControllerProvider.future);
        final asked = answering(ToolApprovalAnswer.deny);
        final chat = c.read(chatControllerProvider.notifier)
          ..setModel('p1/m1')
          ..setMcpServer('gh', true);
        model.calls.add(('GitHub__create_issue', '{"title":"Bug"}'));
        await chat.send('File it');
        final id = reply().id;
        await chat.send('Thanks');
        chat.setHidden(id, true);
        await pumpEventQueue();

        final source = chat.currentSessionId;
        model.hold(plain: true);
        final summarizing = chat.continueInNewChatWithSummary();
        await until(() => model.waiting);
        chat.setHidden(id, false);
        await pumpEventQueue();
        model.open();
        await summarizing;
        await pumpEventQueue();
        expect(chat.currentSessionId, isNot(source));
        expect(reply().summaryOutside, ChatEvidenceOutside.toolOutput);

        chat.setMcpServer('gh', true);
        model.calls.add(('GitHub__add_comment', '{"body":"Hi"}'));
        await chat.send('Comment on it');
        expect(asked, ['GitHub__add_comment']);
      },
    );
  });
}

/// A GitHub tool as an MCP tool runs: a [slow] one runs until the user
/// stops the turn (it polls Stop, as `_McpTool` does), then reports Stopped.
class _Tool implements ThirdPartyTool {
  _Tool(
    this.name,
    this.mcpName, {
    this.slow = true,
    this.approval = ToolApprovalPolicy.alwaysAllow,
  });

  final bool slow;
  var runs = 0;
  var started = false;
  var _released = false;

  void release() => _released = true;

  @override
  final String name;
  @override
  final String mcpName;
  @override
  final ToolApprovalPolicy approval;
  @override
  String get serverId => 'gh';
  @override
  String get serverTitle => 'GitHub';
  @override
  String get toolTitle => mcpName;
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
    description: 'GitHub',
    parameters: const {'type': 'object', 'properties': <String, Object?>{}},
  );
  @override
  Future<ToolResult> run(Map<String, dynamic> input, ToolContext ctx) async {
    runs++;
    started = true;
    if (!slow) return const ToolResult('Done.', summary: 'GitHub');
    while (!(ctx.isCancelled?.call() ?? false) && !_released) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    return const ToolResult.error(
      'Stopped.',
      summary: 'GitHub',
      failure: mcpStoppedCode,
    );
  }
}

/// Offers the GitHub tools for a turn that has GitHub on. While [hold] is
/// on, listing them waits for [open].
class _Service extends Fake implements McpServerService {
  _Service(this.offered);
  final List<_Tool> Function() offered;
  Completer<void>? _gate;
  var waiting = false;

  void hold() => _gate = Completer<void>();
  void open() {
    final gate = _gate;
    _gate = null;
    if (gate != null && !gate.isCompleted) gate.complete();
  }

  @override
  Future<List<ThirdPartyTool>> toolsForTurn(
    Iterable<String> serverIds, {
    Set<String> reserved = const {},
  }) async {
    if (_gate case final gate?) {
      waiting = true;
      await gate.future;
      waiting = false;
    }
    return [if (serverIds.contains('gh')) ...offered()];
  }
}

/// Each request that isn't answering a tool makes the next of [calls];
/// otherwise it answers. A request with no tools (a chat title, a summary)
/// answers at once. While [hold] is on, a request with tools waits for
/// [open]; with `plain: true`, one with no tools does.
class _Script extends APIClient {
  final calls = <(String, String)>[];
  Completer<void>? _gate;
  var _gatePlain = false;
  var waiting = false;

  void hold({bool plain = false}) {
    _gate = Completer<void>();
    _gatePlain = plain;
  }

  void open() {
    final gate = _gate;
    _gate = null;
    if (gate != null && !gate.isCompleted) gate.complete();
  }

  @override
  ProviderKind get kind => ProviderKind.openAiCompatible;

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    if (_gate case final gate? when request.tools.isEmpty == _gatePlain) {
      waiting = true;
      await gate.future;
      waiting = false;
    }
    if (request.tools.isEmpty) {
      yield const TextDelta('Title');
      yield const StreamDone(FinishReason.stop);
      return;
    }
    final answered = request.messages.last.role == Role.tool;
    if (!answered && calls.isNotEmpty) {
      final (name, args) = calls.removeAt(0);
      // Some text first, so a stopped reply is kept in the next turn's
      // history.
      yield const TextDelta('On it. ');
      yield ToolCallStart('c$name', name);
      yield ToolCallArgsDelta('c$name', args);
      yield ToolCallEnd('c$name');
      yield const StreamDone(FinishReason.toolCalls);
      return;
    }
    yield const TextDelta('Answer. ');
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
