import 'dart:convert';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class _Noop implements BuddyTool {
  @override
  String get name => 'noop';
  @override
  ToolNetwork get network => ToolNetwork.none;
  @override
  ToolSpec spec(ToolContext ctx) => const ToolSpec(
    name: 'noop',
    description: '',
    parameters: {'type': 'object'},
  );
  @override
  Future<ToolResult> run(Map<String, dynamic> input, ToolContext ctx) async =>
      const ToolResult('ok');
}

Dio _capture(List<Map<String, dynamic>> bodies) => Dio()
  ..interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        bodies.add(jsonDecode(options.data as String) as Map<String, dynamic>);
        handler.resolve(
          Response<ResponseBody>(
            requestOptions: options,
            data: ResponseBody.fromString('', 200),
          ),
        );
      },
    ),
  );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ProviderRepo repo;
  late KeyringSecureKeyStore keys;
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
    keys = KeyringSecureKeyStore();
    await keys.write('key', 'secret');
  });
  tearDown(() => db.close());

  Future<LlmService> service(
    APIClient adapter,
    String model,
    int configured,
  ) async {
    await repo.upsertProvider(
      Provider(
        id: 'p',
        name: 'p',
        kind: adapter.kind,
        baseUrl: 'https://example.test',
        keyRef: 'key',
      ),
    );
    await repo.upsertModel(
      Model(
        id: 'm',
        providerId: 'p',
        apiName: model,
        displayName: model,
        caps: ModelCapabilities(
          tools: true,
          acceptsReasoningEffort: true,
          reasoningOutput: true,
          maxOutputTokens: configured,
        ),
      ),
    );
    return LlmService(
      adapters: {adapter.kind: adapter},
      providers: repo,
      keys: keys,
      attachments: AttachmentStore(db),
    );
  }

  for (final withTools in [false, true]) {
    for (final scenario in [
      ('claude-sonnet-4', ProviderKind.anthropic),
      ('claude-sonnet-4-7', ProviderKind.anthropic),
      ('gemini-2.5-pro', ProviderKind.googleGenAI),
      ('gpt-5', ProviderKind.openai),
    ]) {
      for (final limits in [
        (0, null, 8192),
        (20000, null, 20000),
        (0, 12000, 12000),
        (6000, 12000, 6000),
        (20000, 12000, 12000),
      ]) {
        test(
          '${scenario.$1} tools=$withTools shares ${limits.$3} without an effort cap',
          () async {
            final bodies = <Map<String, dynamic>>[];
            final dio = _capture(bodies);
            final APIClient adapter = switch (scenario.$2) {
              ProviderKind.anthropic => AnthropicAdapter(dio: dio),
              ProviderKind.googleGenAI => GoogleGenAiAdapter(dio: dio),
              _ => OpenAiAdapter(dio: dio),
            };
            final llm = await service(adapter, scenario.$1, limits.$1);
            await llm
                .chat(
                  ChatTurnRequest(
                    modelRef: 'p/m',
                    messages: const [
                      Message(role: Role.user, parts: [TextPart('go')]),
                    ],
                    reasoning: ReasoningEffort.high,
                    maxOutputTokens: limits.$2,
                    extraTools: withTools ? [_Noop()] : const [],
                  ),
                )
                .toList();
            final body = bodies.single;
            switch (scenario.$1) {
              case 'claude-sonnet-4':
                expect(body['max_tokens'], limits.$3);
                expect(
                  body['thinking']['budget_tokens'],
                  limits.$3 > 18432
                      ? 16384
                      : limits.$3 - (limits.$3 ~/ 4).clamp(1, 2048),
                );
              case 'claude-sonnet-4-7':
                expect(body['max_tokens'], limits.$3);
                expect(body['thinking']['type'], 'adaptive');
                expect(body['output_config']['effort'], 'high');
              case 'gemini-2.5-pro':
                expect(body['generationConfig']['maxOutputTokens'], limits.$3);
                expect(
                  body['generationConfig']['thinkingConfig']['thinkingBudget'],
                  24576,
                );
              default:
                expect(body['max_completion_tokens'], limits.$3);
                expect(body['reasoning_effort'], 'high');
            }
          },
        );
      }
    }
  }

  for (final kind in [ProviderKind.openai, ProviderKind.openAiCompatible]) {
    for (final target in [
      ('https://api.deepseek.com', 'reasoner', true),
      ('https://gateway.test', 'deepseek-chat', true),
      ('https://gateway.test', 'vendor/deepseek-reasoner', true),
      ('https://api.groq.com', 'gpt-oss-120b', false),
      ('https://api.openai.com', 'gpt-5', false),
      // Kimi, REG-27 A's documented exception (the owner's LLM-56 A,
      // 2026-11-30): its hosts, or a model named kimi-.
      ('https://api.moonshot.ai/v1', 'kimi-k3.1-pro', true),
      ('https://api.moonshot.cn/v1', 'moonshot-v1-thinking', true),
      ('https://gateway.test', 'kimi-k2.6', true),
      ('https://gateway.test', 'moonshotai/kimi-k3', true),
      ('https://gateway.test', 'akimi-k3', false),
      ('https://moonshot.ai.example', 'model', false),
    ]) {
      test('$kind replays history only for DeepSeek and Kimi: '
          '${target.$1} ${target.$2}', () async {
        final bodies = <Map<String, dynamic>>[];
        final messages = [
          const Message(
            role: Role.assistant,
            parts: [
              ThinkingPart(thinking: 'local reasoning'),
              TextPart('answer'),
            ],
          ),
          const Message(role: Role.user, parts: [TextPart('follow up')]),
        ];
        await OpenAiAdapter(kind: kind, dio: _capture(bodies))
            .streamChat(
              LlmRequest(modelApiName: target.$2, messages: messages),
              ProviderCredentials(apiKey: 'key', baseUrl: target.$1),
              cancelToken: CancelToken(),
            )
            .toList();
        final assistant = (bodies.single['messages'] as List).first;
        expect(
          assistant['reasoning_content'],
          target.$3 ? 'local reasoning' : null,
        );
        expect(
          messages.first.parts.whereType<ThinkingPart>().single.thinking,
          'local reasoning',
        );
      });
    }
  }

  // Only the replay is Kimi's exception: DeepSeek's thinking switch, sent
  // with reasoning off, is DeepSeek's alone (K3.1 Pro "does not support the
  // thinking parameter", Kimi's thinking guide; LLM-56 A).
  for (final (baseUrl, model, switched) in [
    ('https://api.deepseek.com', 'deepseek-v4-pro', true),
    ('https://api.moonshot.ai/v1', 'kimi-k3.1-pro', false),
    ('https://gateway.test', 'kimi-k2.6', false),
  ]) {
    test('reasoning off sends $model ${switched ? 'a' : 'no'} thinking '
        'switch', () async {
      final bodies = <Map<String, dynamic>>[];
      await OpenAiAdapter(
            kind: ProviderKind.openAiCompatible,
            dio: _capture(bodies),
          )
          .streamChat(
            LlmRequest(
              modelApiName: model,
              reasoningEnabled: false,
              messages: const [
                Message(role: Role.user, parts: [TextPart('hi')]),
              ],
            ),
            ProviderCredentials(apiKey: 'key', baseUrl: baseUrl),
            cancelToken: CancelToken(),
          )
          .toList();
      expect(bodies.single.containsKey('thinking'), switched);
    });
  }

  test(
    'older Claude refuses a limit too small for thinking instead of raising it',
    () async {
      final bodies = <Map<String, dynamic>>[];
      final events = await AnthropicAdapter(dio: _capture(bodies))
          .streamChat(
            const LlmRequest(
              modelApiName: 'claude-sonnet-4',
              messages: [],
              maxOutputTokens: 1024,
              reasoning: ReasoningEffort.high,
            ),
            const ProviderCredentials(
              apiKey: 'key',
              baseUrl: 'https://example.test',
            ),
            cancelToken: CancelToken(),
          )
          .toList();
      expect(bodies, isEmpty);
      expect(
        events.whereType<StreamError>().single.error.kind,
        LlmErrorKind.badRequest,
      );
    },
  );

  for (final model in ['gpt-5', 'gpt-5-mini', 'gateway/openai/gpt-5.4']) {
    test('$model newly inferred capabilities recognize shared thinking', () {
      final caps = ModelCapabilities.infer(model);
      expect(caps.acceptsReasoningEffort, isTrue);
      expect(caps.reasoningOutput, isTrue);
    });
  }

  for (final source in CapabilitySource.values) {
    test('GPT-5 refresh respects independently $source fields', () {
      final effort = const ModelCapabilities()
          .stampProvenance({
            'acceptsReasoningEffort': CapabilitySource.inferred,
            'reasoningOutput': source,
          })
          .refreshCapabilityInference('gpt-5');
      expect(effort.acceptsReasoningEffort, isTrue);
      expect(effort.reasoningOutput, source == CapabilitySource.inferred);
      final output = const ModelCapabilities()
          .stampProvenance({
            'acceptsReasoningEffort': source,
            'reasoningOutput': CapabilitySource.inferred,
          })
          .refreshCapabilityInference('gpt-5');
      expect(output.reasoningOutput, isTrue);
      expect(
        output.acceptsReasoningEffort,
        source == CapabilitySource.inferred,
      );
    });
  }
}
