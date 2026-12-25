import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/drop_server.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  final routes = <(String, APIClient, String, String)>[
    (
      'Claude',
      AnthropicAdapter(),
      'claude-x',
      'event: content_block_delta\ndata: {"index":0,"delta":{"type":"text_delta","text":"Hello there"}}\n\n',
    ),
    (
      'Gemini',
      GoogleGenAiAdapter(),
      'gemini-x',
      'data: {"candidates":[{"content":{"parts":[{"text":"Hello there"}]}}]}\n\n',
    ),
    (
      'Compatible',
      OpenAiAdapter(kind: ProviderKind.openAiCompatible),
      'model-x',
      'data: {"choices":[{"index":0,"delta":{"content":"Hello there"}}]}\n\n',
    ),
    (
      'Responses',
      OpenAiAdapter(),
      'gpt-6',
      'data: {"type":"response.output_text.delta","item_id":"m1","content_index":0,"delta":"Hello there"}\n\n',
    ),
  ];
  for (final (name, adapter, model, frame) in routes) {
    for (final mode in ['chunked', 'length', 'clean']) {
      test(
        'LLM-46.2 Chat $name $mode stores partial text without an error',
        () async {
          FlutterSecureStorage.setMockInitialValues({});
          final db = AppDatabase(NativeDatabase.memory());
          addTearDown(db.close);
          final server = await dropServer(frame, mode);
          addTearDown(server.close);
          final repo = ProviderRepo(db);
          final keys = KeyringSecureKeyStore();
          await keys.write('key', 'fake');
          await repo.upsertProvider(
            ent.Provider(
              id: 'p',
              name: 'local',
              kind: adapter.kind,
              baseUrl: 'http://127.0.0.1:${server.port}',
              keyRef: 'key',
            ),
          );
          await repo.upsertModel(
            ent.Model(
              id: 'm',
              providerId: 'p',
              apiName: model,
              displayName: model,
            ),
          );
          final llm = LlmService(
            adapters: {adapter.kind: adapter},
            providers: repo,
            keys: keys,
            attachments: AttachmentStore(db),
          );
          final container = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              llmServiceProvider.overrideWithValue(llm),
            ],
          );
          addTearDown(container.dispose);
          final controller = container.read(chatControllerProvider.notifier);
          controller.setModel('p/m');
          await controller.send('hello');
          final message = container.read(chatControllerProvider).messages.last;
          expect(message.text, 'Hello there');
          expect(message.incomplete, isTrue);
          expect(message.error, isNull);
        },
      );
    }
  }
  for (final (name, adapter, model, frame) in routes) {
    for (final mode in ['chunked', 'length', 'clean']) {
      test(
        'LLM-46.2 $name $mode early end retains text and finishes stopped',
        () async {
          final server = await dropServer(frame, mode);
          addTearDown(server.close);
          final events = await adapter
              .streamChat(
                LlmRequest(
                  modelApiName: model,
                  messages: const [
                    Message(role: Role.user, parts: [TextPart('hi')]),
                  ],
                ),
                ProviderCredentials(
                  apiKey: 'fake-key',
                  baseUrl: 'http://127.0.0.1:${server.port}',
                ),
                cancelToken: CancelToken(),
              )
              .toList();
          expect(
            events.whereType<TextDelta>().map((e) => e.text).join(),
            'Hello there',
          );
          expect(events.whereType<StreamError>(), isEmpty);
          expect(
            events.whereType<StreamDone>().single.reason,
            FinishReason.error,
          );
        },
      );
    }
  }
}
