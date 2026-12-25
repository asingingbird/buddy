import 'dart:convert';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/services/llm/reasoning_profile.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('learned temperature rejection applies only to effective effort', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = ProviderRepo(db);
    final keys = KeyringSecureKeyStore();
    await keys.write('key', 'test-key');
    await repo.upsertProvider(
      const Provider(
        id: 'p',
        name: 'p',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://gateway.example/v1',
        keyRef: 'key',
      ),
    );
    await repo.upsertModel(
      const Model(
        id: 'm',
        providerId: 'p',
        apiName: 'gateway-reasoner',
        displayName: 'reasoner',
        caps: ModelCapabilities(acceptsReasoningEffort: true),
      ),
    );
    final bodies = <Map<String, dynamic>>[];
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final body =
                jsonDecode(options.data as String) as Map<String, dynamic>;
            bodies.add(body);
            if (bodies.length == 1) {
              handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.badResponse,
                  response: Response<dynamic>(
                    requestOptions: options,
                    statusCode: 400,
                    data: {
                      'error': {
                        'message':
                            'temperature is not supported with high reasoning_effort',
                      },
                    },
                  ),
                ),
              );
            } else {
              handler.resolve(
                Response<ResponseBody>(
                  requestOptions: options,
                  data: ResponseBody.fromString(
                    'data: {"choices":[{"delta":{"content":"ok"},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n',
                    200,
                  ),
                ),
              );
            }
          },
        ),
      );
    final llm = LlmService(
      adapters: {
        ProviderKind.openAiCompatible: OpenAiAdapter(
          dio: dio,
          kind: ProviderKind.openAiCompatible,
        ),
      },
      providers: repo,
      keys: keys,
      attachments: AttachmentStore(db),
    );
    Future<void> chat({required bool reasoningEnabled}) async {
      final events = await llm
          .chat(
            ChatTurnRequest(
              modelRef: 'p/m',
              temperature: 0.2,
              reasoning: ReasoningEffort.high,
              reasoningEnabled: reasoningEnabled,
              messages: const [
                Message(role: Role.user, parts: [TextPart('hi')]),
              ],
            ),
          )
          .toList();
      expect(events.whereType<StreamError>(), isEmpty);
    }

    await chat(reasoningEnabled: true);
    final learned = (await repo.modelsFor(
      'p',
    )).single.caps.learnedRejectedParameters;
    expect(learned.keys, ['temperature:high']);
    await chat(reasoningEnabled: true);
    await chat(reasoningEnabled: false);
    expect(bodies.map((body) => body['temperature']), [0.2, null, null, 0.2]);
    expect(bodies.last['reasoning_effort'], 'none');
  });

  for (final enabled in [false, true]) {
    test('GPT-5.4 sampling is gated by effective reasoning $enabled', () async {
      Map<String, dynamic>? body;
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              body = jsonDecode(options.data as String) as Map<String, dynamic>;
              handler.resolve(
                Response<ResponseBody>(
                  requestOptions: options,
                  data: ResponseBody.fromString('data: [DONE]\n\n', 200),
                ),
              );
            },
          ),
        );
      await OpenAiAdapter(dio: dio)
          .streamChat(
            LlmRequest(
              modelApiName: 'gpt-5.4',
              messages: const [],
              reasoning: ReasoningEffort.high,
              reasoningEnabled: enabled,
              temperature: 0.2,
            ),
            const ProviderCredentials(
              apiKey: 'key',
              baseUrl: 'https://api.openai.com',
            ),
            cancelToken: CancelToken(),
          )
          .toList();
      expect(body!['temperature'], enabled ? isNull : 0.2);
      expect(body!['reasoning_effort'], enabled ? 'high' : 'none');
    });
  }

  // LLM-49 line 1: image batches, the OCR tool's vision reading and titles
  // turn reasoning off; a model that takes no reasoning control was sent
  // `reasoning_effort: none`, refused, and asked again without it.
  group('reasoning off on a model that takes no reasoning control', () {
    Future<Map<String, dynamic>> bodyOf(
      ProviderKind kind,
      String model, {
      ReasoningEffort? reasoning,
    }) async {
      Map<String, dynamic>? body;
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              body = jsonDecode(options.data as String) as Map<String, dynamic>;
              handler.resolve(
                Response<ResponseBody>(
                  requestOptions: options,
                  data: ResponseBody.fromString('data: [DONE]\n\n', 200),
                ),
              );
            },
          ),
        );
      await OpenAiAdapter(dio: dio, kind: kind)
          .streamChat(
            LlmRequest(
              modelApiName: model,
              messages: const [],
              reasoning: reasoning,
              reasoningEnabled: false,
              temperature: 0,
            ),
            const ProviderCredentials(
              apiKey: 'key',
              baseUrl: 'https://api.example.com/v1',
            ),
            cancelToken: CancelToken(),
          )
          .toList();
      return body!;
    }

    for (final (kind, model) in [
      (ProviderKind.openai, 'gpt-4o'),
      (ProviderKind.openai, 'gpt-4o-mini'),
      (ProviderKind.openai, 'gpt-4.1'),
      (ProviderKind.openai, 'gpt-4.1-mini'),
      (ProviderKind.openai, 'gpt-3.5-turbo'),
      (ProviderKind.openai, 'chatgpt-4o-latest'),
      (ProviderKind.openAiCompatible, 'openai/gpt-4o'),
      (ProviderKind.openAiCompatible, 'qwen3-vl-plus'),
      (ProviderKind.openAiCompatible, 'kimi-k2-0905-preview'),
    ]) {
      test(
        '$model is sent no reasoning_effort, its temperature kept',
        () async {
          for (final reasoning in [null, ReasoningEffort.high]) {
            final body = await bodyOf(kind, model, reasoning: reasoning);
            expect(body.containsKey('reasoning_effort'), isFalse);
            expect(body['temperature'], 0);
          }
          expect(
            ReasoningProfile.effectiveOpenAiMode(model, false, null),
            'default',
          );
        },
      );
    }

    for (final (kind, model, effort) in [
      (ProviderKind.openai, 'gpt-5-mini', 'minimal'),
      (ProviderKind.openai, 'gpt-5.4', 'none'),
      (ProviderKind.openAiCompatible, 'gpt-oss-120b', 'none'),
      (ProviderKind.openAiCompatible, 'gpt-40', 'none'),
      (ProviderKind.openAiCompatible, 'qwen3.8-max', 'none'),
      (ProviderKind.openAiCompatible, 'gateway-model', 'none'),
    ]) {
      test('$model is still sent reasoning_effort $effort', () async {
        expect((await bodyOf(kind, model))['reasoning_effort'], effort);
      });
    }

    test('DeepSeek is still sent its own switch', () async {
      final body = await bodyOf(
        ProviderKind.openAiCompatible,
        'deepseek-v4-flash',
      );
      expect(body.containsKey('reasoning_effort'), isFalse);
      expect(body['thinking'], {'type': 'disabled'});
    });

    test('two image batches on gpt-4o take one request each', () async {
      FlutterSecureStorage.setMockInitialValues({});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = ProviderRepo(db);
      final keys = KeyringSecureKeyStore();
      await keys.write('key', 'test-key');
      await repo.upsertProvider(
        const Provider(
          id: 'p',
          name: 'p',
          kind: ProviderKind.openai,
          baseUrl: 'https://api.example.com/v1',
          keyRef: 'key',
        ),
      );
      await repo.upsertModel(
        const Model(
          id: 'm',
          providerId: 'p',
          apiName: 'gpt-4o',
          displayName: 'GPT-4o',
          caps: ModelCapabilities(acceptsReasoningEffort: true),
        ),
      );
      final bodies = <Map<String, dynamic>>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              final body =
                  jsonDecode(options.data as String) as Map<String, dynamic>;
              bodies.add(body);
              // gpt-4o refuses any reasoning_effort, in OpenAI's words.
              if (body.containsKey('reasoning_effort')) {
                handler.reject(
                  DioException(
                    requestOptions: options,
                    type: DioExceptionType.badResponse,
                    response: Response<dynamic>(
                      requestOptions: options,
                      statusCode: 400,
                      data: {
                        'error': {
                          'message':
                              "Unsupported parameter: 'reasoning_effort' is "
                              'not supported with this model.',
                          'param': 'reasoning_effort',
                          'code': 'unsupported_parameter',
                        },
                      },
                    ),
                  ),
                );
              } else {
                handler.resolve(
                  Response<ResponseBody>(
                    requestOptions: options,
                    data: ResponseBody.fromString(
                      'data: {"choices":[{"delta":{"content":"ok"},'
                      '"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n',
                      200,
                    ),
                  ),
                );
              }
            },
          ),
        );
      final llm = LlmService(
        adapters: {ProviderKind.openai: OpenAiAdapter(dio: dio)},
        providers: repo,
        keys: keys,
        attachments: AttachmentStore(db),
      );
      for (var batch = 0; batch < 2; batch++) {
        final events = await llm
            .chat(
              const ChatTurnRequest(
                modelRef: 'p/m',
                temperature: 0,
                reasoningEnabled: false,
                defaultMaxOutputTokens: 8192,
                messages: [
                  Message(role: Role.user, parts: [TextPart('{"1":"Hi"}')]),
                ],
              ),
            )
            .toList();
        expect(events.whereType<StreamError>(), isEmpty);
        expect(events.whereType<TextDelta>().map((e) => e.text).join(), 'ok');
      }
      expect(bodies, hasLength(2));
      expect(bodies.map((b) => b['temperature']), [0, 0]);
    });
  });

  // LLM-58 line 6. Google's OpenAI compatibility page
  // (aistudio.google.com/docs/openai, 2026-11-30): reasoning_effort takes
  // minimal, low, medium, high and xhigh (two Gemini 4 models); "If you
  // want to disable thinking, you can set `reasoning_effort` to `"none"`
  // for 2.5 models." and "Reasoning cannot be turned off for Gemini 2.5
  // Pro, Gemini 3, or Gemini 4 models." No max.
  group('Gemini through Google\'s OpenAI-compatible endpoint', () {
    Future<Object?> effortSent(
      String model, {
      bool reasoningEnabled = true,
      ReasoningEffort? reasoning,
    }) async {
      Map<String, dynamic>? body;
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              body = jsonDecode(options.data as String) as Map<String, dynamic>;
              handler.resolve(
                Response<ResponseBody>(
                  requestOptions: options,
                  data: ResponseBody.fromString('data: [DONE]\n\n', 200),
                ),
              );
            },
          ),
        );
      await OpenAiAdapter(dio: dio, kind: ProviderKind.openAiCompatible)
          .streamChat(
            LlmRequest(
              modelApiName: model,
              messages: const [],
              reasoning: reasoning,
              reasoningEnabled: reasoningEnabled,
            ),
            const ProviderCredentials(
              apiKey: 'key',
              baseUrl:
                  'https://generativelanguage.googleapis.com/v1beta/openai/',
            ),
            cancelToken: CancelToken(),
          )
          .toList();
      return body!['reasoning_effort'];
    }

    for (final (model, effort) in [
      ('gemini-3.1-pro-preview', 'low'),
      ('google/gemini-3.1-pro-preview', 'low'),
      ('gemini-3-flash-preview', 'minimal'),
      ('gemini-4-argon', 'low'),
      ('gemini-2.5-pro', 'low'),
      ('gemini-2.5-flash', 'none'),
      ('gemini-2.5-flash-lite', 'none'),
    ]) {
      test('reasoning off on $model sends $effort', () async {
        for (final reasoning in [null, ReasoningEffort.high]) {
          expect(
            await effortSent(
              model,
              reasoningEnabled: false,
              reasoning: reasoning,
            ),
            effort,
          );
        }
      });
    }

    for (final (model, requested, effort) in [
      ('gemini-2.5-pro', ReasoningEffort.max, 'high'),
      ('gemini-2.5-pro', ReasoningEffort.xhigh, 'high'),
      ('gemini-2.5-flash', ReasoningEffort.max, 'high'),
      ('gemini-3.1-pro-preview', ReasoningEffort.max, 'high'),
      ('gemini-2.5-pro', ReasoningEffort.medium, 'medium'),
    ]) {
      test('${requested.name} on $model sends $effort', () async {
        expect(await effortSent(model, reasoning: requested), effort);
      });
    }
  });
}
