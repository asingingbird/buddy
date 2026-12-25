import 'dart:async';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:buddy/services/mcp/mcp_server_service.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart' show mcpStoppedCode;
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late _Script model;
  late _Tool create;
  late _Tool comment;
  late ProviderContainer c;
  late _Sessions sessions;
  late _Background background;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    sessions = _Sessions(db);
    background = _Background();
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
        sessionRepoProvider.overrideWithValue(sessions),
        streamBackgroundCoordinatorProvider.overrideWithValue(background),
        secureKeyStoreProvider.overrideWithValue(keys),
        mcpServerServiceProvider.overrideWithValue(
          _Service(() => [create, comment]),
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

  /// A reply whose GitHub call runs, stopped: the chat, its session, the
  /// reply and the first Send.
  Future<(ChatController, String, String, Future<void>)> stopped({
    bool incognito = false,
  }) async {
    await c.read(providersControllerProvider.future);
    final chat = c.read(chatControllerProvider.notifier)..setModel('p1/m1');
    if (incognito) chat.setIncognito(true);
    chat.setMcpServer('gh', true);
    model.calls.add(('GitHub__create_issue', '{"title":"Bug"}'));
    final sent = chat.send('File it');
    await until(() => create.started);
    final session = chat.currentSessionId;
    final id = reply().id;
    chat.stop();
    return (chat, session, id, sent);
  }

  /// A later, ordinary reply in another chat ends with nothing running.
  Future<void> laterReply(ChatController chat) async {
    chat
      ..newSession()
      ..setIncognito(false)
      ..setMcpServer('gh', false);
    await chat.send('Hello again');
    await pumpEventQueue();
    expect(background.counts.last, 0, reason: 'counts ${background.counts}');
  }

  // CHAT-40: the stopped attempt keeps its Stopped row (C67-1 A) when Retry
  // or Continue is pressed at once, also after reopening.
  test('CHAT-40: Stop, then Retry at once: version 1 keeps the Stopped row, '
      'the new version shows none', () async {
    await c.read(providersControllerProvider.future);
    final chat = c.read(chatControllerProvider.notifier)
      ..setModel('p1/m1')
      ..setMcpServer('gh', true);
    model.calls.add(('GitHub__create_issue', '{"title":"Bug"}'));
    final sent = chat.send('File it');
    await until(() => create.started);
    final id = reply().id;
    chat.stop();
    final retried = chat.regenerate(id);
    await sent;
    await retried;
    expect(create.runs, 1);
    expect(reply().id, id);
    expect(reply().selectedVersion, 1);
    expect(reply().toolSteps, isEmpty);
    chat.selectVersion(id, 0);
    expect(reply().toolSteps.map((s) => s.stopped), [true]);

    final session = chat.currentSessionId;
    chat.newSession();
    await chat.openSession(session);
    expect(reply().versions[0].toolSteps.map((s) => s.stopped), [true]);
    expect(reply().versions[1].toolSteps, isEmpty);
  });

  test('CHAT-40: Stop, then Continue at once: the continued reply keeps the '
      'Stopped row', () async {
    await c.read(providersControllerProvider.future);
    final chat = c.read(chatControllerProvider.notifier)
      ..setModel('p1/m1')
      ..setMcpServer('gh', true);
    model.calls.add(('GitHub__create_issue', '{"title":"Bug"}'));
    final sent = chat.send('File it');
    await until(() => create.started);
    final id = reply().id;
    chat.stop();
    final continued = chat.continueReply(id);
    await sent;
    await continued;
    expect(create.runs, 1);
    expect(reply().id, id);
    expect(reply().toolSteps.map((s) => s.stopped), [true]);

    final session = chat.currentSessionId;
    chat.newSession();
    await chat.openSession(session);
    expect(reply().toolSteps.map((s) => s.stopped), [true]);
  });

  // Retry or Continue pressed right after Stop runs as at 24ce017c, for the
  // chat it was pressed in, even if New chat or Send comes at once.
  for (final which in ['Retry', 'Continue']) {
    test('CHAT-40: Stop, $which, then New chat at once: the $which runs for '
        'its chat, the stopped call keeping its row', () async {
      await c.read(providersControllerProvider.future);
      final chat = c.read(chatControllerProvider.notifier)
        ..setModel('p1/m1')
        ..setMcpServer('gh', true);
      model.calls.add(('GitHub__create_issue', '{"title":"Bug"}'));
      final sent = chat.send('File it');
      await until(() => create.started);
      final session = chat.currentSessionId;
      final id = reply().id;
      chat.stop();
      final again = which == 'Retry'
          ? chat.regenerate(id)
          : chat.continueReply(id);
      await Future<void>.delayed(Duration.zero);
      chat.newSession();
      await sent;
      await again;
      expect(model.requests, 2);
      expect(create.runs, 1);
      await chat.openSession(session);
      final r = reply();
      expect(r.id, id);
      if (which == 'Retry') {
        expect(r.versions.map((v) => v.text), ['On it. ', 'Answer. ']);
        expect(r.versions[1].toolSteps, isEmpty);
        expect(r.versions[0].toolSteps.map((s) => s.stopped), [true]);
      } else {
        expect(r.text, 'On it. Answer. ');
        expect(r.toolSteps.map((s) => s.stopped), [true]);
      }
    });
  }

  test('CHAT-40: Send pressed while the Retry after Stop runs, or waits for '
      'the stopped call, does nothing, as while any Retry runs', () async {
    await c.read(providersControllerProvider.future);
    final chat = c.read(chatControllerProvider.notifier)
      ..setModel('p1/m1')
      ..setMcpServer('gh', true);
    model.calls.add(('GitHub__create_issue', '{"title":"Bug"}'));
    final sent = chat.send('File it');
    await until(() => create.started);
    final id = reply().id;
    chat.stop();
    // The Retry's request is held, so it still runs when Send comes.
    model.hold();
    final retried = chat.regenerate(id);
    await Future<void>.delayed(Duration.zero);
    final second = chat.send('Another question');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    model.open();
    await second;
    await sent;
    await retried;
    final messages = c.read(chatControllerProvider).messages;
    expect([for (final m in messages) m.text], ['File it', 'Answer. ']);
    expect(model.requests, 2);
    expect(reply().versions.map((v) => v.text), ['On it. ', 'Answer. ']);
    expect(reply().versions[0].toolSteps.map((s) => s.stopped), [true]);
  });

  // A Retry or Continue whose chat goes while it waits for the stopped call
  // leaves nothing running: Android's keep-alive ends, as at 24ce017c.
  test('CHAT-40: a chat deleted while its Retry waits for the stopped call '
      'leaves no reply running', () async {
    final (chat, session, id, sent) = await stopped();
    model.hold();
    final retried = chat.regenerate(id);
    await Future<void>.delayed(const Duration(milliseconds: 1));
    await chat.detachSessionForDeletion(session);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    model.open();
    await sent;
    await retried;
    await pumpEventQueue();
    expect(background.counts.last, 0, reason: 'counts ${background.counts}');
    await laterReply(chat);
  });

  for (final which in ['Retry', 'Continue']) {
    test('CHAT-40: an Incognito chat left while its $which waits for the '
        'stopped call leaves no reply running', () async {
      final (chat, _, id, sent) = await stopped(incognito: true);
      model.hold();
      final again = which == 'Retry'
          ? chat.regenerate(id)
          : chat.continueReply(id);
      await Future<void>.delayed(const Duration(milliseconds: 1));
      chat.newSession();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      model.open();
      await sent;
      await again;
      await pumpEventQueue();
      expect(background.counts.last, 0, reason: 'counts ${background.counts}');
      await laterReply(chat);
    });
  }

  test('CHAT-40: Stop, Retry, Stop, Retry: the first Retry, replaced while '
      'it waits, saves nothing over the second', () async {
    final (chat, session, id, sent) = await stopped();
    model.hold();
    final first = chat.regenerate(id);
    await Future<void>.delayed(const Duration(milliseconds: 1));
    chat.stop();
    await Future<void>.delayed(const Duration(milliseconds: 1));
    final second = chat.regenerate(id);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    model.open();
    await sent;
    await first;
    await second;
    // No save of the reply with the second Retry's version still empty.
    expect([
      for (final m in sessions.saved)
        if (m.id == id && (m.versions?.length ?? 0) == 3) m.versions![2].text,
    ], everyElement('Answer. '));
    expect(reply().versions.map((v) => v.text), ['On it. ', '', 'Answer. ']);
    expect(reply().versions[0].toolSteps.map((s) => s.stopped), [true]);
    chat.newSession();
    await chat.openSession(session);
    expect(reply().versions.map((v) => v.text), ['On it. ', '', 'Answer. ']);
    expect(reply().versions[0].toolSteps.map((s) => s.stopped), [true]);
  });
}

/// Every reply the store saves.
class _Sessions extends SessionRepo {
  _Sessions(super.db);
  final saved = <StoredMessage>[];

  @override
  Future<void> insertAssistantMessage(StoredMessage m) async {
    saved.add(m);
    await super.insertAssistantMessage(m);
  }
}

/// The running-reply counts Chat gives the keep-alive.
class _Background implements StreamBackgroundCoordinator {
  final counts = <int>[];

  @override
  Future<void> updateActiveStreams(StreamSource source, int activeStreams) {
    if (source == StreamSource.chat) counts.add(activeStreams);
    return Future<void>.value();
  }

  @override
  Stream<void> get expired => const Stream.empty();
  @override
  Stream<void> get backgrounded => const Stream.empty();
  @override
  Future<void> dispose() async {}
}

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

  /// Requests with tools: the chat's turns, not a title.
  var requests = 0;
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
    if (request.tools.isNotEmpty) requests++;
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
