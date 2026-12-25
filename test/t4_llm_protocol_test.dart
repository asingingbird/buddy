import 'dart:convert';

import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/google/gemini_mapper.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

const creds = ProviderCredentials(apiKey: 'key', baseUrl: 'https://x/v1/');

class Wire {
  final requests = <RequestOptions>[];
  late final Dio dio = Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requests.add(options);
          if (options.method == 'GET') {
            final second = options.queryParameters.isNotEmpty;
            handler.resolve(
              Response(
                requestOptions: options,
                data: {
                  'data': [
                    {'id': second ? 'claude-b' : 'claude-a'},
                  ],
                  'has_more': !second,
                  'last_id': second ? 'claude-b' : 'claude-a',
                  'models': [
                    {'name': second ? 'models/b' : 'models/a'},
                  ],
                  if (!second) 'nextPageToken': 'next',
                },
              ),
            );
          } else {
            handler.reject(
              DioException(requestOptions: options, message: 'captured'),
            );
          }
        },
      ),
    );
  Map<String, dynamic> get body =>
      jsonDecode(requests.last.data as String) as Map<String, dynamic>;
}

LlmRequest request({
  String model = 'm',
  ReasoningEffort? reasoning,
  List<Message>? messages,
}) => LlmRequest(
  modelApiName: model,
  reasoning: reasoning,
  maxOutputTokens: 1536,
  messages:
      messages ??
      const [
        Message(role: Role.user, parts: [TextPart('hi')]),
      ],
);

void main() {
  for (final model in [
    'gpt-5.1',
    'gpt-6-sol',
    'gateway/claude-opus-4-7',
    'gemini-3.7-flash',
    'gemini-2.5-pro',
    'deepseek-v4-pro',
    'kimi-k3',
    // Kimi's current models take K3's levels (LLM-58.4 A).
    'kimi-k3.1-pro',
    'kimi-k3.1-pro-highspeed',
  ]) {
    for (final kind in [ProviderKind.openai, ProviderKind.openAiCompatible]) {
      test('$kind $model sends Min as Low', () async {
        final wire = Wire();
        await OpenAiAdapter(dio: wire.dio, kind: kind)
            .streamChat(
              request(model: model, reasoning: ReasoningEffort.minimal),
              creds,
              cancelToken: CancelToken(),
            )
            .drain<void>();
        final body = wire.body;
        expect(
          body['reasoning_effort'] ?? (body['reasoning'] as Map?)?['effort'],
          'low',
        );
      });
    }
  }
  // Kimi takes low, high and max only: a saved Med or XHigh goes as high
  // (LLM-58.4 A).
  for (final model in ['kimi-k3.1-pro', 'kimi-k3.1-pro-highspeed']) {
    test('$model sends Med and XHigh as high', () async {
      final sent = <Object?>[];
      for (final level in [ReasoningEffort.medium, ReasoningEffort.xhigh]) {
        final wire = Wire();
        await OpenAiAdapter(dio: wire.dio, kind: ProviderKind.openAiCompatible)
            .streamChat(
              request(model: model, reasoning: level),
              const ProviderCredentials(
                apiKey: 'key',
                baseUrl: 'https://api.moonshot.ai/v1',
              ),
              cancelToken: CancelToken(),
            )
            .drain<void>();
        sent.add(wire.body['reasoning_effort']);
      }
      expect(sent, ['high', 'high']);
    });
  }
  for (final model in ['gpt-5', 'gateway/gemini-3.6-flash']) {
    test('$model retains supported Min on compatible wire', () async {
      final wire = Wire();
      await OpenAiAdapter(dio: wire.dio)
          .streamChat(
            request(model: model, reasoning: ReasoningEffort.minimal),
            creds,
            cancelToken: CancelToken(),
          )
          .drain<void>();
      expect(wire.body['reasoning_effort'], 'minimal');
    });
  }
  test('Gemini 2.5 Min uses the Low budget', () async {
    final wire = Wire();
    await GoogleGenAiAdapter(dio: wire.dio)
        .streamChat(
          request(model: 'gemini-2.5-pro', reasoning: ReasoningEffort.minimal),
          creds,
          cancelToken: CancelToken(),
        )
        .drain<void>();
    expect(
      wire.body['generationConfig']['thinkingConfig']['thinkingBudget'],
      2048,
    );
  });
  test(
    'DeepSeek messages-only connection uses a supported Claude alias',
    () async {
      final models = <String>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              if (options.method == 'GET') {
                handler.reject(
                  DioException(
                    requestOptions: options,
                    response: Response(
                      requestOptions: options,
                      statusCode: 404,
                    ),
                  ),
                );
                return;
              }
              final body =
                  jsonDecode(options.data as String) as Map<String, dynamic>;
              models.add(body['model'] as String);
              expect(body['max_tokens'], 1);
              if (body['model'] != 'claude-haiku-4-5') {
                handler.reject(
                  DioException(
                    requestOptions: options,
                    response: Response(
                      requestOptions: options,
                      statusCode: 400,
                    ),
                  ),
                );
              } else {
                handler.resolve(
                  Response(
                    requestOptions: options,
                    statusCode: 200,
                    data: {'content': <Object?>[]},
                  ),
                );
              }
            },
          ),
        );
      final result = await AnthropicAdapter(dio: dio).probe(
        const ProviderCredentials(
          apiKey: 'key',
          baseUrl: 'https://api.deepseek.com/anthropic',
        ),
      );
      expect(result.ok, isTrue);
      expect(models, ['claude-haiku-4-5']);
    },
  );

  test('Anthropic connection probes messages when listing is absent', () async {
    final requests = <RequestOptions>[];
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options);
            if (options.method == 'GET') {
              handler.reject(
                DioException(
                  requestOptions: options,
                  response: Response(requestOptions: options, statusCode: 404),
                ),
              );
            } else {
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: {'content': <Object?>[]},
                ),
              );
            }
          },
        ),
      );
    final result = await AnthropicAdapter(dio: dio).probe(creds);
    expect(result.ok, isTrue);
    expect(requests.last.path, 'https://x/v1/messages');
    final body =
        jsonDecode(requests.last.data as String) as Map<String, dynamic>;
    expect(body['max_tokens'], 1);
  });
  test('Gemini repeated cursor ends browsing instead of looping', () async {
    var calls = 0;
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            calls++;
            if (calls > 3) {
              handler.reject(DioException(requestOptions: options));
              return;
            }
            handler.resolve(
              Response(
                requestOptions: options,
                data: {
                  'models': [
                    {'name': 'models/a'},
                  ],
                  'nextPageToken': 'same',
                },
              ),
            );
          },
        ),
      );
    final result = await GoogleGenAiAdapter(dio: dio).probe(creds);
    expect(result.ok, isFalse);
    expect(calls, 2);
  });
  test('native OpenAI output limit uses max_completion_tokens', () async {
    final wire = Wire();
    await OpenAiAdapter(dio: wire.dio)
        .streamChat(
          request(model: 'gpt-5'),
          const ProviderCredentials(
            apiKey: 'key',
            baseUrl: 'https://api.openai.com/v1',
          ),
          cancelToken: CancelToken(),
        )
        .toList();
    expect(wire.body['max_completion_tokens'], 1536);
    expect(wire.body.containsKey('max_tokens'), isFalse);
  });
  test('compatible provider kind retains max_tokens', () async {
    final wire = Wire();
    await OpenAiAdapter(
      dio: wire.dio,
      kind: ProviderKind.openAiCompatible,
    ).streamChat(request(), creds, cancelToken: CancelToken()).toList();
    expect(wire.body['max_tokens'], 1536);
    expect(wire.body.containsKey('max_completion_tokens'), isFalse);
  });
  test('Gemini parallel responses share a single ordered content', () async {
    final wire = Wire();
    await GoogleGenAiAdapter(dio: wire.dio)
        .streamChat(
          request(
            messages: const [
              Message(
                role: Role.assistant,
                parts: [
                  ToolCallPart('a', 'first', {}),
                  ToolCallPart('b', 'second', {}),
                ],
              ),
              Message(role: Role.tool, parts: [ToolResultPart('a', 'one')]),
              Message(role: Role.tool, parts: [ToolResultPart('b', 'two')]),
            ],
          ),
          creds,
          cancelToken: CancelToken(),
        )
        .toList();
    expect(wire.body['contents'], [
      {
        'role': 'model',
        'parts': [
          {
            'functionCall': {'name': 'first', 'args': <String, dynamic>{}},
          },
          {
            'functionCall': {'name': 'second', 'args': <String, dynamic>{}},
          },
        ],
      },
      {
        'role': 'user',
        'parts': [
          {
            'functionResponse': {
              'name': 'first',
              'response': {'result': 'one'},
            },
          },
          {
            'functionResponse': {
              'name': 'second',
              'response': {'result': 'two'},
            },
          },
        ],
      },
    ]);
  });
  test('Anthropic models list paginates and normalizes v1', () async {
    final wire = Wire();
    final result = await AnthropicAdapter(dio: wire.dio).probe(creds);
    expect(result.models, ['claude-a', 'claude-b']);
    expect(
      wire.requests.map((r) => r.path),
      everyElement('https://x/v1/models'),
    );
    expect(wire.requests.last.queryParameters['after_id'], 'claude-a');
    expect(wire.requests.first.headers['anthropic-version'], '2023-06-01');
  });
  test('Gemini model list follows nextPageToken', () async {
    final wire = Wire();
    final result = await GoogleGenAiAdapter(dio: wire.dio).probe(creds);
    expect(result.models, ['models/a', 'models/b']);
    expect(wire.requests.last.queryParameters['pageToken'], 'next');
  });
  test('Anthropic messages URL normalizes v1', () async {
    final wire = Wire();
    await AnthropicAdapter(
      dio: wire.dio,
    ).streamChat(request(), creds, cancelToken: CancelToken()).toList();
    expect(wire.requests.single.path, 'https://x/v1/messages');
  });
  test('Opus 4.7 uses adaptive thinking and output effort', () async {
    final wire = Wire();
    await AnthropicAdapter(dio: wire.dio)
        .streamChat(
          request(model: 'claude-opus-4-7', reasoning: ReasoningEffort.minimal),
          creds,
          cancelToken: CancelToken(),
        )
        .toList();
    expect(wire.body['thinking'], {
      'type': 'adaptive',
      'display': 'summarized',
    });
    expect(wire.body['output_config'], {'effort': 'low'});
  });
  test('Opus 4.7 probes use the same adaptive encoding', () {
    expect(
      AnthropicAdapter().reasoningProbeRawForModelLevel(
        'claude-opus-4-7',
        ReasoningEffort.medium,
      ),
      {
        'thinking': {'type': 'adaptive', 'display': 'summarized'},
        'output_config': {'effort': 'medium'},
      },
    );
  });
  for (final part in <ContentPart>[
    const InlineAudioPart([1], 'audio/wav'),
    const InlineFilePart([1], 'video/mp4', 'movie.mp4'),
  ]) {
    test('Anthropic rejects ${part.runtimeType} before HTTP', () async {
      final wire = Wire();
      final events = await AnthropicAdapter(dio: wire.dio)
          .streamChat(
            request(
              messages: [
                Message(role: Role.user, parts: [part]),
              ],
            ),
            creds,
            cancelToken: CancelToken(),
          )
          .toList();
      expect(events.single, isA<StreamError>());
      expect(wire.requests, isEmpty);
    });
  }
  for (final target in [ProbeTarget.audio, ProbeTarget.video]) {
    test('Anthropic reports $target unsupported without HTTP', () async {
      final wire = Wire();
      final result = await AnthropicAdapter(
        dio: wire.dio,
      ).probeCapabilities(creds, 'claude-opus-4-7', only: target);
      expect(
        target == ProbeTarget.audio ? result.audioIn : result.video,
        isFalse,
      );
      expect(result.measured(target), isTrue);
      expect(wire.requests, isEmpty);
    });
  }
  for (final target in [
    ProbeTarget.vision,
    ProbeTarget.temperature,
    ProbeTarget.reasoning,
  ]) {
    test('unrelated parameter rejection leaves $target inconclusive', () async {
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.badResponse,
                  response: Response(
                    requestOptions: options,
                    statusCode: 400,
                    data: {
                      'error': {
                        'message':
                            'Unsupported parameter: max_tokens; use max_completion_tokens',
                      },
                    },
                  ),
                ),
              );
            },
          ),
        );
      final result = await OpenAiAdapter(dio: dio).probeCapabilities(
        creds,
        target == ProbeTarget.temperature ? 'gpt-5.4' : 'gpt-5',
        only: target,
      );
      expect(result.measured(target), isFalse);
    });
  }
  test(
    'temperature deprecated is rejected by both probe and runtime',
    () async {
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.badResponse,
                  response: Response(
                    requestOptions: options,
                    statusCode: 400,
                    data: {
                      'error': {
                        'message': 'temperature is deprecated for this model',
                      },
                    },
                  ),
                ),
              );
            },
          ),
        );
      final result = await OpenAiAdapter(
        dio: dio,
      ).probeCapabilities(creds, 'm', only: ProbeTarget.temperature);
      expect(result.temperature, isFalse);
      expect(
        LlmService.withoutRejectedParam(
          LlmRequest(modelApiName: 'm', temperature: 0.5, messages: const []),
          const LlmError(
            LlmErrorKind.badRequest,
            'temperature is deprecated for this model',
          ),
        )!.temperature,
        isNull,
      );
    },
  );
  test('Gemini internal call ids do not collide across streams', () async {
    const payload =
        '{"candidates":[{"content":{"parts":[{"functionCall":{"name":"noop","args":{}}}]}}]}';
    final first = await mapGeminiSse(Stream.value(payload)).toList();
    final second = await mapGeminiSse(Stream.value(payload)).toList();
    expect(
      first.whereType<ToolCallStart>().single.id,
      isNot(second.whereType<ToolCallStart>().single.id),
    );
  });
  for (final model in [
    'claude-sonnet-5',
    'claude-sonnet-5-5',
    'claude-haiku-5-5',
  ]) {
    test('$model runtime and probe use adaptive effort', () async {
      final wire = Wire();
      final adapter = AnthropicAdapter(dio: wire.dio);
      await adapter
          .streamChat(
            request(model: model, reasoning: ReasoningEffort.high),
            creds,
            cancelToken: CancelToken(),
          )
          .toList();
      expect(wire.body['thinking'], {
        'type': 'adaptive',
        'display': 'summarized',
      });
      expect(wire.body['output_config'], {'effort': 'high'});
      expect(
        adapter.reasoningProbeRawForModelLevel(model, ReasoningEffort.high),
        {
          'thinking': {'type': 'adaptive', 'display': 'summarized'},
          'output_config': {'effort': 'high'},
        },
      );
    });
  }
  test('older Anthropic models retain budget thinking', () async {
    final wire = Wire();
    await AnthropicAdapter(dio: wire.dio)
        .streamChat(
          request(
            model: 'claude-sonnet-4-5',
            reasoning: ReasoningEffort.minimal,
          ),
          creds,
          cancelToken: CancelToken(),
        )
        .toList();
    expect(wire.body['thinking'], {'type': 'enabled', 'budget_tokens': 1152});
    expect(wire.body.containsKey('output_config'), isFalse);
  });
}
