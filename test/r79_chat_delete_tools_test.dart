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
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/sessions/sessions_controller.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:buddy/services/mcp/mcp_server_service.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Keys extends Fake implements SecureKeyStore {
  @override
  Future<String?> read(String ref) async => 'sk-test';
  @override
  Future<bool> has(String ref) async => true;
}

class _Tool implements ThirdPartyTool {
  int runs = 0;
  @override
  ToolApprovalPolicy get approval => ToolApprovalPolicy.alwaysAllow;
  @override
  String get name => 'GitHub__create_issue';
  @override
  String get serverId => 'gh';
  @override
  String get serverTitle => 'GitHub';
  @override
  String get mcpName => 'create_issue';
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
  ToolSpec spec(ToolContext context) => ToolSpec(
    name: name,
    description: 'Create an issue.',
    parameters: const {'type': 'object', 'properties': <String, Object?>{}},
  );
  @override
  Future<ToolResult> run(
    Map<String, dynamic> input,
    ToolContext context,
  ) async {
    runs++;
    return const ToolResult('Created.', summary: 'GitHub');
  }
}

class _Service extends Fake implements McpServerService {
  _Service(this.tool);
  final _Tool tool;
  @override
  Future<List<ThirdPartyTool>> toolsForTurn(
    Iterable<String> ids, {
    Set<String> reserved = const {},
  }) async => [if (ids.contains('gh')) tool];
}

class _Model extends APIClient {
  final waiting = Completer<void>();
  final release = Completer<void>();
  int calls = 0;
  int titles = 0;
  @override
  ProviderKind get kind => ProviderKind.openAiCompatible;
  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials credentials, {
    required CancelToken cancelToken,
  }) async* {
    if (request.tools.isEmpty) {
      titles++;
      yield const TextDelta('Generated title');
      yield const StreamDone(FinishReason.stop);
      return;
    }
    final index = ++calls;
    if (index == 2) {
      waiting.complete();
      await release.future;
    }
    if (index <= 2) {
      yield const TextDelta('Partial text. ');
      yield ToolCallStart('call$index', 'GitHub__create_issue');
      yield ToolCallArgsDelta('call$index', '{"title":"Issue $index"}');
      yield ToolCallEnd('call$index');
      yield const StreamDone(FinishReason.toolCalls);
    } else {
      yield const TextDelta('Done.');
      yield const StreamDone(FinishReason.stop);
    }
  }

  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials credentials, {
    CancelToken? cancelToken,
  }) async => const ProviderProbeResult(ok: true);
}

void main() {
  for (final background in [false, true]) {
    testWidgets(
      'CHAT-44.2: Delete prevents a later Always allow MCP side effect in ${background ? 'background' : 'open'} chat',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final keys = _Keys();
        final tool = _Tool();
        late _Model model;
        final providers = ProviderRepo(db);
        late ProviderContainer container;
        late ChatController chat;
        late Future<void> sending;
        await tester.runAsync(() async {
          model = _Model();
          await providers.upsertProvider(
            const ent.Provider(
              id: 'p',
              name: 'Test',
              kind: ProviderKind.openAiCompatible,
              baseUrl: 'https://example.test',
              keyRef: 'key',
            ),
          );
          await providers.upsertModel(
            const ent.Model(
              id: 'm',
              providerId: 'p',
              apiName: 'model',
              displayName: 'Model',
              caps: ent.ModelCapabilities(tools: true),
            ),
          );
          container = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              secureKeyStoreProvider.overrideWithValue(keys),
              mcpServerServiceProvider.overrideWithValue(_Service(tool)),
              llmServiceProvider.overrideWithValue(
                LlmService(
                  adapters: {ProviderKind.openAiCompatible: model},
                  providers: providers,
                  keys: keys,
                  attachments: AttachmentStore(db),
                ),
              ),
            ],
          );
          await container
              .read(mcpServerRepoProvider)
              .upsert(
                McpServerConfig(
                  id: 'gh',
                  title: 'GitHub',
                  url: 'https://example.test/mcp',
                  createdAt: DateTime(2026),
                ),
              );
          await container.read(providersControllerProvider.future);
          chat = container.read(chatControllerProvider.notifier);
          await pumpEventQueue(times: 50);
          chat
            ..setModel('p/m')
            ..setMcpServer('gh', true);
          sending = chat.send('Delete tool chat');
          await model.waiting.future.timeout(const Duration(seconds: 5));
          expect(
            tool.runs,
            1,
            reason: 'the first registered Always allow tool ran',
          );
          await container.read(sessionsControllerProvider.future);
          if (background) chat.newSession();
        });
        addTearDown(() async {
          if (!model.release.isCompleted) model.release.complete();
          await tester.runAsync(() async {
            await sending;
            container.dispose();
            await db.close();
          });
        });
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nProviderHost(container, const ChatScreen()),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(findTooltip('History'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        final delete = findTooltip('Delete Delete tool chat');
        expect(tester.getCenter(delete).dx, greaterThan(0));
        await tester.runAsync(() => tester.tap(delete));
        await tester.pump();
        await tester.runAsync(() async {
          model.release.complete();
          await sending;
        });
        await tester.pump();
        await tester.runAsync(() => tester.tap(find.text('Undo')));
        await tester.pump();
        expect(
          tool.runs,
          1,
          reason: 'Delete blocked the later real tool-loop call',
        );
        expect(
          model.titles,
          0,
          reason: 'the stopped turn never asks for a title',
        );
      },
    );
  }
}
