import 'dart:convert';

import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/anthropic/anthropic_mapper.dart';
import 'package:buddy/services/llm/google/gemini_mapper.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/services/llm/openai/openai_mapper.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

const _creds = ProviderCredentials(
  apiKey: 'key',
  baseUrl: 'https://example.com',
);

void main() {
  test('LLM-13 interrupted OpenAI stream is not a successful stop', () async {
    final events = await mapOpenAiSse(
      Stream.fromIterable(['{"choices":[{"delta":{"content":"partial"}}]}']),
    ).toList();
    expect(events.whereType<StreamDone>().single.reason, FinishReason.error);
  });
  test('LLM-13 Gemini prompt block is a content-filter ending', () async {
    final events = await mapGeminiSse(
      Stream.fromIterable(['{"promptFeedback":{"blockReason":"SAFETY"}}']),
    ).toList();
    expect(
      events.whereType<StreamDone>().single.reason,
      FinishReason.contentFilter,
    );
  });
  test('LLM-13 interrupted Anthropic stream has an error ending', () async {
    final events = await mapAnthropicSse(
      Stream.fromIterable([
        const AnthropicFrame('content_block_delta', {
          'delta': {'type': 'text_delta', 'text': 'partial'},
        }),
      ]),
    ).toList();
    expect(events.whereType<StreamDone>().single.reason, FinishReason.error);
  });
  test('LLM-13 indexless tool calls stay separate', () async {
    final events = await mapOpenAiSse(
      Stream.fromIterable([
        jsonEncode({
          'choices': [
            {
              'delta': {
                'tool_calls': [
                  {
                    'id': 'one',
                    'function': {
                      'name': 'lookup',
                      'arguments': '{"city":"Paris"}',
                    },
                  },
                  {
                    'id': 'two',
                    'function': {
                      'name': 'lookup',
                      'arguments': '{"city":"Tokyo"}',
                    },
                  },
                ],
              },
            },
          ],
        }),
        '[DONE]',
      ]),
    ).toList();

    expect(events.whereType<ToolCallStart>().map((event) => event.id), [
      'one',
      'two',
    ]);
    expect(
      events.whereType<ToolCallArgsDelta>().map((event) => event.jsonChunk),
      ['{"city":"Paris"}', '{"city":"Tokyo"}'],
    );
  });
  for (final path in ['/v1beta/openai', '/inference']) {
    test('LLM-13 compatible endpoint preserves $path', () async {
      String? url;
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              url = options.uri.path;
              handler.reject(DioException(requestOptions: options));
            },
          ),
        );
      addTearDown(dio.close);

      await OpenAiAdapter(dio: dio, kind: ProviderKind.openAiCompatible)
          .streamChat(
            const LlmRequest(modelApiName: 'model', messages: []),
            ProviderCredentials(
              apiKey: 'key',
              baseUrl: 'https://example.com$path/',
            ),
            cancelToken: CancelToken(),
          )
          .toList();

      expect(url, '$path/chat/completions');
    });
  }
  for (final kind in [ProviderKind.openai, ProviderKind.openAiCompatible]) {
    test(
      'LLM-02 $kind routes output limit by kind with a custom URL',
      () async {
        Map<String, dynamic>? body;
        final dio = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) {
                body =
                    jsonDecode(options.data as String) as Map<String, dynamic>;
                handler.reject(DioException(requestOptions: options));
              },
            ),
          );
        addTearDown(dio.close);

        await OpenAiAdapter(dio: dio, kind: kind)
            .streamChat(
              const LlmRequest(
                modelApiName: 'gpt-5',
                maxOutputTokens: 42,
                messages: [
                  Message(role: Role.user, parts: [TextPart('hello')]),
                ],
              ),
              _creds,
              cancelToken: CancelToken(),
            )
            .toList();

        final parameter = kind == ProviderKind.openai
            ? 'max_completion_tokens'
            : 'max_tokens';
        expect(body![parameter], 42);
        expect(
          body!.containsKey(
            parameter == 'max_tokens' ? 'max_completion_tokens' : 'max_tokens',
          ),
          isFalse,
        );
      },
    );
  }
  for (final model in ['claude-sonnet-4-20250514', 'claude-opus-4-20250514']) {
    test('$model keeps budget thinking on chat and probe requests', () async {
      Map<String, dynamic>? body;
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              body = jsonDecode(options.data as String) as Map<String, dynamic>;
              handler.reject(DioException(requestOptions: options));
            },
          ),
        );
      addTearDown(dio.close);
      final adapter = AnthropicAdapter(dio: dio);

      await adapter
          .streamChat(
            LlmRequest(
              modelApiName: model,
              reasoning: ReasoningEffort.low,
              maxOutputTokens: 4096,
              messages: const [
                Message(role: Role.user, parts: [TextPart('hi')]),
              ],
            ),
            _creds,
            cancelToken: CancelToken(),
          )
          .toList();

      expect(body!['thinking'], {'type': 'enabled', 'budget_tokens': 2048});
      expect(body!['output_config'], isNull);
      expect(
        adapter.reasoningProbeRawForModelLevel(model, ReasoningEffort.low),
        {
          'thinking': {'type': 'enabled', 'budget_tokens': 2048},
        },
      );
    });
  }
  for (final model in [
    'us.anthropic.claude-sonnet-5-5',
    'bedrock/us.anthropic.claude-opus-4-7',
  ]) {
    test('$model uses adaptive thinking for probes', () {
      final adapter = AnthropicAdapter();

      final raw = adapter.reasoningProbeRawForModelLevel(
        model,
        ReasoningEffort.low,
      );

      expect(raw, {
        'thinking': {'type': 'adaptive', 'display': 'summarized'},
        'output_config': {'effort': 'low'},
      });
    });
  }

  for (final page in <Map<String, dynamic>>[
    {},
    {'data': <Map<String, dynamic>>[], 'has_more': true},
    {
      'data': [
        {'id': 'a'},
      ],
      'has_more': true,
      'last_id': 'a',
    },
  ]) {
    test(
      'Anthropic paging stops on malformed or repeated progress: $page',
      () async {
        var requests = 0;
        final dio = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) {
                requests++;
                if (requests > 5) {
                  handler.reject(DioException(requestOptions: options));
                } else {
                  handler.resolve(
                    Response(requestOptions: options, data: page),
                  );
                }
              },
            ),
          );
        addTearDown(dio.close);

        final result = await AnthropicAdapter(dio: dio).probe(_creds);

        expect(result.ok, isFalse);
        expect(requests, lessThanOrEqualTo(2));
        expect(result.message, isNotEmpty);
      },
    );
  }
  test(
    'Anthropic paging has a finite page cap even with unique cursors',
    () async {
      var requests = 0;
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              requests++;
              if (requests > 100) {
                handler.reject(DioException(requestOptions: options));
              } else {
                handler.resolve(
                  Response(
                    requestOptions: options,
                    data: {
                      'data': [
                        {'id': '$requests'},
                      ],
                      'has_more': true,
                      'last_id': '$requests',
                    },
                  ),
                );
              }
            },
          ),
        );
      addTearDown(dio.close);

      final result = await AnthropicAdapter(dio: dio).probe(_creds);

      expect(result.ok, isFalse);
      expect(requests, lessThanOrEqualTo(100));
    },
  );

  test('OpenAI malformed stored URL returns a stream error', () async {
    final adapter = OpenAiAdapter();
    const credentials = ProviderCredentials(
      apiKey: 'key',
      baseUrl: 'https://[bad',
    );
    const request = LlmRequest(
      modelApiName: 'gpt',
      maxOutputTokens: 100,
      messages: [
        Message(role: Role.user, parts: [TextPart('hi')]),
      ],
    );

    final events = await adapter
        .streamChat(request, credentials, cancelToken: CancelToken())
        .toList();

    expect(events.single, isA<StreamError>());
    expect(
      events.whereType<StreamError>().single.error.kind,
      LlmErrorKind.badRequest,
    );
    expect(
      events.whereType<StreamError>().single.error.providerCode,
      'invalid_base_url',
    );
  });
  test('OpenAI malformed stored URL returns typed error with tools', () async {
    final adapter = OpenAiAdapter();
    const credentials = ProviderCredentials(
      apiKey: 'key',
      baseUrl: 'https://[bad',
    );
    const request = LlmRequest(
      modelApiName: 'deepseek',
      tools: [ToolSpec(name: 'tool', description: 'tool', parameters: {})],
      messages: [
        Message(role: Role.assistant, parts: [TextPart('hi')]),
      ],
    );

    final response = await adapter
        .streamChat(request, credentials, cancelToken: CancelToken())
        .toList();
    expect(
      response.whereType<StreamError>().single.error.kind,
      LlmErrorKind.badRequest,
    );
  });
}
