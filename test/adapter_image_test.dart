import 'dart:convert';
import 'dart:typed_data';

import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

/// Captures the request body without hitting the network.
class _CapturingInterceptor extends Interceptor {
  Map<String, dynamic>? body;
  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final data = options.data;
    if (data is String) body = jsonDecode(data) as Map<String, dynamic>;
    handler.reject(DioException(requestOptions: options, message: 'stop'));
  }
}

final _img = InlineImagePart(Uint8List.fromList([0xDE, 0xAD]), 'image/png');
const _creds = ProviderCredentials(apiKey: 'k', baseUrl: 'https://x');
LlmRequest _req() => LlmRequest(
  messages: [
    Message(role: Role.user, parts: [const TextPart('hi'), _img]),
  ],
  modelApiName: 'm',
);

Future<Map<String, dynamic>> _capture(
  _CapturingInterceptor i,
  Stream<LlmStreamEvent> Function() run,
) async {
  await run().toList();
  return i.body!;
}

void main() {
  test('OpenAI encodes image as image_url data URI', () async {
    final i = _CapturingInterceptor();
    final dio = Dio()..interceptors.add(i);
    final a = OpenAiAdapter(dio: dio);
    final body = await _capture(
      i,
      () => a.streamChat(_req(), _creds, cancelToken: CancelToken()),
    );
    final content = (body['messages'] as List).first['content'] as List;
    final imagePart = content.firstWhere((p) => p['type'] == 'image_url');
    expect(
      imagePart['image_url']['url'],
      'data:image/png;base64,${base64Encode([0xDE, 0xAD])}',
    );
  });

  test('Anthropic encodes a ThinkingPart as a signed thinking block, preceding '
      'the tool_use block it led to (Anthropic requires the thinking block '
      'that produced a tool call to precede it unmodified in a continuation, '
      'or the API rejects with a 400)', () async {
    final i = _CapturingInterceptor();
    final a = AnthropicAdapter(dio: Dio()..interceptors.add(i));
    final req = LlmRequest(
      messages: const [
        Message(role: Role.user, parts: [TextPart('weather in SF?')]),
        Message(
          role: Role.assistant,
          parts: [
            ThinkingPart(
              thinking: 'I should look this up.',
              signature: 'sig-abc-123',
            ),
            ToolCallPart('call_1', 'get_weather', {'city': 'SF'}),
          ],
        ),
        Message(
          role: Role.tool,
          parts: [ToolResultPart('call_1', 'sunny, 68F')],
        ),
      ],
      modelApiName: 'claude-sonnet-4-5',
      reasoning: ReasoningEffort.medium,
    );
    await a.streamChat(req, _creds, cancelToken: CancelToken()).toList();
    final messages = i.body!['messages'] as List;
    final assistantContent = messages[1]['content'] as List;
    expect(assistantContent.first['type'], 'thinking');
    expect(assistantContent.first['thinking'], 'I should look this up.');
    expect(assistantContent.first['signature'], 'sig-abc-123');
    final toolUseIdx = assistantContent.indexWhere(
      (b) => b['type'] == 'tool_use',
    );
    expect(toolUseIdx, greaterThan(0));
  });

  test('Anthropic encodes a redacted ThinkingPart as a redacted_thinking block '
      'with its opaque data intact', () async {
    final i = _CapturingInterceptor();
    final a = AnthropicAdapter(dio: Dio()..interceptors.add(i));
    final req = LlmRequest(
      messages: const [
        Message(role: Role.user, parts: [TextPart('weather in SF?')]),
        Message(
          role: Role.assistant,
          parts: [
            ThinkingPart(redactedData: 'opaque-encrypted-blob'),
            ToolCallPart('call_1', 'get_weather', {'city': 'SF'}),
          ],
        ),
        Message(
          role: Role.tool,
          parts: [ToolResultPart('call_1', 'sunny, 68F')],
        ),
      ],
      modelApiName: 'claude-sonnet-4-5',
      reasoning: ReasoningEffort.medium,
    );
    await a.streamChat(req, _creds, cancelToken: CancelToken()).toList();
    final messages = i.body!['messages'] as List;
    final assistantContent = messages[1]['content'] as List;
    expect(assistantContent.first['type'], 'redacted_thinking');
    expect(assistantContent.first['data'], 'opaque-encrypted-blob');
  });

  test('Anthropic encodes image as base64 image block', () async {
    final i = _CapturingInterceptor();
    final dio = Dio()..interceptors.add(i);
    final a = AnthropicAdapter(dio: dio);
    final body = await _capture(
      i,
      () => a.streamChat(_req(), _creds, cancelToken: CancelToken()),
    );
    final content = (body['messages'] as List).first['content'] as List;
    final img = content.firstWhere((p) => p['type'] == 'image');
    expect(img['source']['type'], 'base64');
    expect(img['source']['media_type'], 'image/png');
    expect(img['source']['data'], base64Encode([0xDE, 0xAD]));
  });
  for (final model in [
    'claude-opus-4-7',
    'claude-opus-5-5',
    'claude-fable-5-1',
  ]) {
    test(
      'REG-125 $model retains High routing for a saved XHigh request',
      () async {
        final capture = _CapturingInterceptor();
        final adapter = AnthropicAdapter(dio: Dio()..interceptors.add(capture));
        final body = await _capture(
          capture,
          () => adapter.streamChat(
            LlmRequest(
              modelApiName: model,
              reasoning: ReasoningEffort.xhigh,
              messages: const [
                Message(role: Role.user, parts: [TextPart('hi')]),
              ],
            ),
            _creds,
            cancelToken: CancelToken(),
          ),
        );
        expect(body['output_config'], {'effort': 'high'});
        expect(body['thinking'], {'type': 'adaptive', 'display': 'summarized'});
      },
    );
  }

  for (final limit in [1, 1024, 1025, 1364]) {
    test(
      'Anthropic numeric thinking rejects output limit $limit without a request or crash',
      () async {
        final i = _CapturingInterceptor();
        final a = AnthropicAdapter(dio: Dio()..interceptors.add(i));
        final events = await a
            .streamChat(
              LlmRequest(
                modelApiName: 'claude-sonnet-4-5',
                messages: const [
                  Message(role: Role.user, parts: [TextPart('hi')]),
                ],
                reasoning: ReasoningEffort.minimal,
                maxOutputTokens: limit,
              ),
              _creds,
              cancelToken: CancelToken(),
            )
            .toList();
        // Minimum thinking needs 1,024 tokens plus the reserved answer room.
        // Reject insufficient caller caps rather than increasing them or sending HTTP.
        expect(i.body, isNull);
        final error = events.whereType<StreamError>().single.error;
        expect(error.kind, LlmErrorKind.badRequest);
        expect(error.message, contains('minimum 1,024-token'));
        expect(error.message, contains('visible answer'));
      },
    );
  }

  test(
    'Anthropic minimum valid thinking request keeps a 1,365 output limit and answer room',
    () async {
      final i = _CapturingInterceptor();
      final a = AnthropicAdapter(dio: Dio()..interceptors.add(i));
      final body = await _capture(
        i,
        () => a.streamChat(
          const LlmRequest(
            modelApiName: 'claude-sonnet-4-5',
            messages: [
              Message(role: Role.user, parts: [TextPart('hi')]),
            ],
            reasoning: ReasoningEffort.high,
            maxOutputTokens: 1365,
          ),
          _creds,
          cancelToken: CancelToken(),
        ),
      );
      expect(body['max_tokens'], 1365);
      expect(body['thinking'], {'type': 'enabled', 'budget_tokens': 1024});
      expect(
        (body['max_tokens'] as int) -
            (body['thinking']['budget_tokens'] as int),
        341,
      );
    },
  );

  test(
    'Anthropic thinking-off request preserves a one-token output limit',
    () async {
      final i = _CapturingInterceptor();
      final a = AnthropicAdapter(dio: Dio()..interceptors.add(i));
      final body = await _capture(
        i,
        () => a.streamChat(
          const LlmRequest(
            modelApiName: 'claude-sonnet-4-5',
            messages: [
              Message(role: Role.user, parts: [TextPart('hi')]),
            ],
            reasoning: ReasoningEffort.minimal,
            reasoningEnabled: false,
            maxOutputTokens: 1,
          ),
          _creds,
          cancelToken: CancelToken(),
        ),
      );
      expect(body['max_tokens'], 1);
      expect(body['thinking'], {'type': 'disabled'});
    },
  );

  // LLM-48 line 1: thinking off (image batches, the OCR tool's vision
  // reading, titles) was always the hard off control, which Claude Opus 5.5,
  // Sonnet 5.5, Fable and Mythos and Gemini 2.5 Pro refuse, so a refused
  // request came first and the retry ran at the model's default thinking.
  // Where thinking can't be turned off, the lowest level is asked for (IMG-2
  // A; the Providers guide), and Sonnet 5.5's own off control is used.
  group('thinking off', () {
    Future<Map<String, dynamic>> anthropic(String model) {
      final i = _CapturingInterceptor();
      final a = AnthropicAdapter(dio: Dio()..interceptors.add(i));
      return _capture(
        i,
        () => a.streamChat(
          LlmRequest(
            modelApiName: model,
            messages: const [
              Message(role: Role.user, parts: [TextPart('hi')]),
            ],
            reasoningEnabled: false,
            temperature: 0,
            maxOutputTokens: 8192,
          ),
          _creds,
          cancelToken: CancelToken(),
        ),
      );
    }

    test('Claude: the lowest effort where thinking is always on, Sonnet '
        "5.5's between_tools, else disabled", () async {
      for (final model in [
        'claude-opus-5-5',
        'claude-fable-5-2',
        'claude-fable-5',
        'claude-mythos-5-1',
      ]) {
        final body = await anthropic(model);
        expect(body['thinking']['type'], 'adaptive', reason: model);
        expect(body['output_config'], {'effort': 'low'}, reason: model);
        // Thinking is on: no sampling control goes with it.
        expect(body, isNot(contains('temperature')), reason: model);
      }
      final sonnet = await anthropic('claude-sonnet-5-5');
      expect(sonnet['thinking'], {'type': 'between_tools'});
      expect(sonnet, isNot(contains('output_config')));
      for (final model in [
        'claude-opus-5',
        'claude-opus-4-8',
        'claude-sonnet-5',
        'claude-haiku-5-5',
        'claude-sonnet-4-5',
      ]) {
        final body = await anthropic(model);
        expect(body['thinking'], {'type': 'disabled'}, reason: model);
        expect(body['temperature'], 0, reason: model);
      }
    });

    test('Gemini: the lowest budget where it can\'t be 0, the lowest level '
        'where levels are used', () async {
      Future<Object?> config(String model) async {
        final i = _CapturingInterceptor();
        final a = GoogleGenAiAdapter(dio: Dio()..interceptors.add(i));
        final body = await _capture(
          i,
          () => a.streamChat(
            LlmRequest(
              modelApiName: model,
              messages: const [
                Message(role: Role.user, parts: [TextPart('hi')]),
              ],
              reasoningEnabled: false,
            ),
            _creds,
            cancelToken: CancelToken(),
          ),
        );
        return body['generationConfig']['thinkingConfig'];
      }

      expect(await config('gemini-2.5-pro'), {'thinkingBudget': 128});
      expect(await config('models/gemini-2.5-pro-preview-06-05'), {
        'thinkingBudget': 128,
      });
      expect(await config('gemini-2.5-flash'), {'thinkingBudget': 0});
      expect(await config('gemini-3.7-flash'), {'thinkingLevel': 'low'});
    });
  });

  test('Anthropic routes Min to the Low 2048-token thinking budget', () async {
    final i = _CapturingInterceptor();
    final a = AnthropicAdapter(dio: Dio()..interceptors.add(i));
    await a
        .streamChat(
          LlmRequest(
            modelApiName: 'claude-sonnet-4-5',
            messages: const [
              Message(role: Role.user, parts: [TextPart('hi')]),
            ],
            reasoning: ReasoningEffort.minimal,
            maxOutputTokens: 4096,
          ),
          _creds,
          cancelToken: CancelToken(),
        )
        .toList();
    expect(i.body!['thinking']['budget_tokens'], 2048);
  });

  test('OpenAI-compatible Qwen omits tiered reasoning effort', () async {
    final i = _CapturingInterceptor();
    final a = OpenAiAdapter(dio: Dio()..interceptors.add(i));
    await a
        .streamChat(
          LlmRequest(
            modelApiName: 'qwen3.5-plus',
            messages: const [
              Message(role: Role.user, parts: [TextPart('hi')]),
            ],
            reasoning: ReasoningEffort.high,
          ),
          _creds,
          cancelToken: CancelToken(),
        )
        .toList();
    expect(i.body, isNot(contains('reasoning_effort')));
  });

  test('Qwen reasoning probe matches the normal omitted wire shape', () {
    final adapter = OpenAiAdapter();
    expect(
      adapter.reasoningProbeRawForModelLevel(
        'qwen3.5-plus',
        ReasoningEffort.high,
      ),
      isNull,
    );
  });

  test('OpenAI-compatible routed Gemini promotes minimal to low', () async {
    final i = _CapturingInterceptor();
    final a = OpenAiAdapter(dio: Dio()..interceptors.add(i));
    await a
        .streamChat(
          LlmRequest(
            modelApiName: 'gateway/google/gemini-3.7-flash',
            messages: const [
              Message(role: Role.user, parts: [TextPart('hi')]),
            ],
            reasoning: ReasoningEffort.minimal,
          ),
          _creds,
          cancelToken: CancelToken(),
        )
        .toList();
    expect(i.body!['reasoning_effort'], 'low');
  });

  test('Gemini encodes image as inlineData', () async {
    final i = _CapturingInterceptor();
    final dio = Dio()..interceptors.add(i);
    final a = GoogleGenAiAdapter(dio: dio);
    final body = await _capture(
      i,
      () => a.streamChat(_req(), _creds, cancelToken: CancelToken()),
    );
    final parts = (body['contents'] as List).first['parts'] as List;
    final img =
        parts.firstWhere((p) => (p as Map).containsKey('inlineData')) as Map;
    expect(img['inlineData']['mimeType'], 'image/png');
    expect(img['inlineData']['data'], base64Encode([0xDE, 0xAD]));
  });

  test('Gemini 3.7 sends low when minimal is requested', () async {
    final i = _CapturingInterceptor();
    final a = GoogleGenAiAdapter(dio: Dio()..interceptors.add(i));
    final req = LlmRequest(
      messages: [
        Message(role: Role.user, parts: const [TextPart('hi')]),
      ],
      modelApiName: 'gemini-3.7-flash',
      reasoning: ReasoningEffort.minimal,
    );

    await a.streamChat(req, _creds, cancelToken: CancelToken()).toList();

    expect(
      i.body!['generationConfig']['thinkingConfig']['thinkingLevel'],
      'low',
    );
  });

  test('Gemini 3.6 preserves minimal', () async {
    final i = _CapturingInterceptor();
    final a = GoogleGenAiAdapter(dio: Dio()..interceptors.add(i));
    final req = LlmRequest(
      messages: [
        Message(role: Role.user, parts: const [TextPart('hi')]),
      ],
      modelApiName: 'gemini-3.6-flash',
      reasoning: ReasoningEffort.minimal,
    );

    await a.streamChat(req, _creds, cancelToken: CancelToken()).toList();

    expect(
      i.body!['generationConfig']['thinkingConfig']['thinkingLevel'],
      'minimal',
    );
  });

  for (final model in [
    'gateway/google/gemini-4-argon',
    'gemini-12-pro',
    'gemini-3.1-pro-preview',
  ]) {
    test(
      '$model sends low/minimal coercion and visible thought summaries',
      () async {
        final capture = _CapturingInterceptor();
        final adapter = GoogleGenAiAdapter(
          dio: Dio()..interceptors.add(capture),
        );
        await adapter
            .streamChat(
              LlmRequest(
                modelApiName: model,
                messages: const [
                  Message(role: Role.user, parts: [TextPart('hi')]),
                ],
                reasoning: ReasoningEffort.minimal,
              ),
              _creds,
              cancelToken: CancelToken(),
            )
            .toList();
        expect(capture.body!['generationConfig']['thinkingConfig'], {
          'thinkingLevel': 'low',
          'includeThoughts': true,
        });
      },
    );
  }
  test(
    'Gemini 4 Auto reasoning also requests visible thought summaries',
    () async {
      final capture = _CapturingInterceptor();
      final adapter = GoogleGenAiAdapter(dio: Dio()..interceptors.add(capture));
      await adapter
          .streamChat(
            const LlmRequest(
              modelApiName: 'gemini-4-argon',
              messages: [
                Message(role: Role.user, parts: [TextPart('hi')]),
              ],
            ),
            _creds,
            cancelToken: CancelToken(),
          )
          .toList();
      expect(capture.body!['generationConfig']['thinkingConfig'], {
        'includeThoughts': true,
      });
    },
  );

  test('OpenAI encodes a document as a file part (data URI)', () async {
    final i = _CapturingInterceptor();
    final dio = Dio()..interceptors.add(i);
    final a = OpenAiAdapter(dio: dio);
    final req = LlmRequest(
      messages: [
        Message(
          role: Role.user,
          parts: [
            const TextPart('summarize'),
            const InlineFilePart([1, 2, 3], 'application/pdf', 'doc.pdf'),
          ],
        ),
      ],
      modelApiName: 'm',
    );
    await a.streamChat(req, _creds, cancelToken: CancelToken()).toList();
    final content = (i.body!['messages'] as List).first['content'] as List;
    final f = content.firstWhere((p) => p['type'] == 'file');
    expect(f['file']['filename'], 'doc.pdf');
    expect(
      f['file']['file_data'].toString().startsWith(
        'data:application/pdf;base64,',
      ),
      isTrue,
    );
  });

  test('Anthropic encodes a document block', () async {
    final i = _CapturingInterceptor();
    final dio = Dio()..interceptors.add(i);
    final a = AnthropicAdapter(dio: dio);
    final req = LlmRequest(
      messages: [
        Message(
          role: Role.user,
          parts: [
            const InlineFilePart([1, 2, 3], 'application/pdf', 'd.pdf'),
          ],
        ),
      ],
      modelApiName: 'm',
    );
    await a.streamChat(req, _creds, cancelToken: CancelToken()).toList();
    final content = (i.body!['messages'] as List).first['content'] as List;
    final d = content.firstWhere((p) => p['type'] == 'document');
    expect(d['source']['media_type'], 'application/pdf');
  });

  test('Gemini encodes a document as inlineData', () async {
    final i = _CapturingInterceptor();
    final dio = Dio()..interceptors.add(i);
    final a = GoogleGenAiAdapter(dio: dio);
    final req = LlmRequest(
      messages: [
        Message(
          role: Role.user,
          parts: [
            const InlineFilePart([1, 2, 3], 'application/pdf', 'd.pdf'),
          ],
        ),
      ],
      modelApiName: 'm',
    );
    await a.streamChat(req, _creds, cancelToken: CancelToken()).toList();
    final parts = (i.body!['contents'] as List).first['parts'] as List;
    final d =
        parts.firstWhere((p) => (p as Map).containsKey('inlineData')) as Map;
    expect(d['inlineData']['mimeType'], 'application/pdf');
  });

  group('OpenAI empty-prompt imageGen/imageEdit probe', () {
    // Resolves an images-endpoint POST with a scripted status + JSON body, so we
    // can test the robust empty-prompt classification (never billing a real
    // generation) without a network.
    Dio dioErr(int status, Map<String, dynamic> body) {
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.reject(
              DioException(
                requestOptions: options,
                response: Response<dynamic>(
                  requestOptions: options,
                  statusCode: status,
                  data: jsonEncode(body),
                ),
                type: DioExceptionType.badResponse,
              ),
              true,
            );
          },
        ),
      );
      return dio;
    }

    test(
      'no image route (llm provider not provided) => imageGen false',
      () async {
        // An open model the gateway routes to its own backend — litellm can't
        // resolve a provider.
        final a = OpenAiAdapter(
          kind: ProviderKind.openAiCompatible,
          dio: dioErr(400, {
            'error': {
              'message':
                  'litellm.BadRequestError: LLM Provider NOT provided. '
                  'Pass in the LLM provider you are trying to call. You passed '
                  'model=gateway/deepseek-ai/deepseek-v4-pro',
            },
          }),
        );
        expect(
          await a.probeImageGen(_creds, 'deepseek-ai/deepseek-v4-pro'),
          isFalse,
        );
      },
    );

    test('model does not exist => imageGen false', () async {
      final a = OpenAiAdapter(
        dio: dioErr(400, {
          'error': {
            'message': "OpenAIException - The model 'gpt-5.4' does not exist.",
          },
        }),
      );
      expect(await a.probeImageGen(_creds, 'openai/openai/gpt-5.4'), isFalse);
    });

    test('explicit "does not support" => imageGen false', () async {
      final a = OpenAiAdapter(
        dio: dioErr(400, {
          'error': {'message': 'This model does not support image generation.'},
        }),
      );
      expect(await a.probeImageGen(_creds, 'gpt-4o'), isFalse);
    });

    test('404 (no images route) => imageGen false', () async {
      final a = OpenAiAdapter(
        dio: dioErr(404, {
          'error': {'message': 'Not Found'},
        }),
      );
      expect(await a.probeImageGen(_creds, 'whatever'), isFalse);
    });

    test('explicit prompt-field rejection => imageGen true', () async {
      // The ONLY reliable positive: the backend validated the `prompt` field.
      final a = OpenAiAdapter(
        dio: dioErr(400, {
          'error': {
            'message':
                "OpenAIException - Invalid 'prompt': empty string. "
                'Expected a string with minimum length 1, but got an empty '
                'string instead.',
          },
        }),
      );
      // gpt-image-1 has no "image" boundary token issue; the prompt-field
      // rejection alone proves capability.
      expect(await a.probeImageGen(_creds, 'gpt-image-1'), isTrue);
    });

    // Regression: the Vertex "input cannot be empty" / generic "invalid
    // argument" is emitted IDENTICALLY by gemini CHAT (gemini-2.5-pro, NOT
    // image) and gemini IMAGE models — so it must be ambiguous (null), never a
    // false "true". Captured verbatim.
    test(
      'Vertex "input cannot be empty" on a non-image model => imageGen null',
      () async {
        final a = OpenAiAdapter(
          kind: ProviderKind.openAiCompatible,
          dio: dioErr(400, {
            'error': {
              'message':
                  'litellm.BadRequestError: Vertex_aiException '
                  'BadRequestError - {\n  "error": {\n    "code": 400,\n    '
                  '"message": "Unable to submit request because Model input '
                  'cannot be empty.",\n    "status": "INVALID_ARGUMENT"\n  }\n}',
            },
          }),
        );
        // gemini-2.5-pro id has no image token → stays null (not a false yes).
        expect(
          await a.probeImageGen(_creds, 'gateway/google/gemini-2.5-pro'),
          isNull,
        );
      },
    );

    // Regression: a bare INVALID_ARGUMENT naming NO field is what a non-image
    // model returns on the images endpoints (verified: gemini-3.5-flash 400s
    // with exactly this on both empty AND valid prompts, while a real image
    // model returns an image or a field-specific error). It is a definite "no".
    test('bare INVALID_ARGUMENT (no field) => imageGen false', () async {
      final a = OpenAiAdapter(
        kind: ProviderKind.openAiCompatible,
        dio: dioErr(400, {
          'error': {
            'message':
                'litellm.BadRequestError: Vertex_aiException '
                'BadRequestError - {\n  "error": {\n    "code": 400,\n    '
                '"message": "Request contains an invalid argument.",\n    '
                '"status": "INVALID_ARGUMENT"\n  }\n}',
          },
        }),
      );
      expect(
        await a.probeImageGen(_creds, 'gateway/google/gemini-3.5-flash'),
        isFalse,
      );
    });

    // The model-id heuristic recovers a real image model whose body is the
    // ambiguous Vertex collision: id advertises image output → promote to true.
    test('ambiguous body BUT image model-id => imageGen true', () async {
      final a = OpenAiAdapter(
        kind: ProviderKind.openAiCompatible,
        dio: dioErr(400, {
          'error': {
            'message':
                'litellm.BadRequestError: Vertex_aiException '
                'BadRequestError - {\n  "error": {\n    "code": 400,\n    '
                '"message": "Unable to submit request because Model input '
                'cannot be empty.",\n    "status": "INVALID_ARGUMENT"\n  }\n}',
          },
        }),
      );
      expect(
        await a.probeImageGen(
          _creds,
          'gateway/google/gemini-3-pro-image-preview',
        ),
        isTrue,
      );
    });

    test('imageEdit: explicit prompt-field rejection has no positive; derives '
        'from imageGen', () async {
      // Edit endpoint positives are unreliable; a clean param body is treated as
      // inconclusive and the imageGen verdict decides.
      final a = OpenAiAdapter(
        dio: dioErr(400, {
          'error': {'message': "Invalid 'prompt': empty string."},
        }),
      );
      expect(await a.probeImageEdit(_creds, 'm', imageGen: true), isTrue);
      expect(await a.probeImageEdit(_creds, 'm', imageGen: false), isFalse);
    });

    // CRITICAL regression: the streaming-read artifact is emitted by BOTH
    // capable and non-capable models, so it is NOT a positive. A text model
    // returning ONLY the artifact must NOT be edit=true — it derives from
    // imageGen. Captured verbatim (llama/gpt-5.x/qwen/kimi all match this).
    test(
      'imageEdit: streaming-read artifact alone is NOT a positive',
      () async {
        final a = OpenAiAdapter(
          kind: ProviderKind.openAiCompatible,
          dio: dioErr(500, {
            'error': {
              'message':
                  'litellm.InternalServerError: OpenAIException - Attempted to '
                  'access streaming request content, without having called '
                  '`read()`.',
            },
          }),
        );
        // A text model (imageGen=false) → edit=false, NOT a false positive.
        expect(
          await a.probeImageEdit(_creds, 'llama-3.3-70b', imageGen: false),
          isFalse,
        );
        // An image model (imageGen=true) → edit=true via derivation.
        expect(
          await a.probeImageEdit(_creds, 'gpt-image-2', imageGen: true),
          isTrue,
        );
        // Unknown → undetermined.
        expect(
          await a.probeImageEdit(_creds, 'mystery', imageGen: null),
          isNull,
        );
      },
    );

    // Regression: a non-image model's litellm edit body contains BOTH the
    // streaming-read artifact AND the real fallback rejection ("not supported
    // for Azure AI image editing"). The explicit rejection wins → false.
    // Captured from a litellm gateway for deepseek-ai/deepseek-v4-pro.
    test(
      'imageEdit: streaming-bug + fallback rejection in one body => false',
      () async {
        final a = OpenAiAdapter(
          kind: ProviderKind.openAiCompatible,
          dio: dioErr(500, {
            'error': {
              'message':
                  'litellm.InternalServerError: InternalServerError: '
                  'OpenAIException - Attempted to access streaming request '
                  'content, without having called `read()`.. Received Model '
                  'Group=deepseek-ai/deepseek-v4-pro\n'
                  'Error doing the fallback: litellm.APIConnectionError: '
                  'Azure_aiException - Model FW-DeepSeek-V4-Pro is not '
                  'supported for Azure AI image editing.',
            },
          }),
        );
        // Even if imageGen were wrongly true, the explicit rejection forces false.
        expect(
          await a.probeImageEdit(
            _creds,
            'deepseek-ai/deepseek-v4-pro',
            imageGen: true,
          ),
          isFalse,
        );
      },
    );

    test('imageEdit: "not supported for image editing" => false', () async {
      final a = OpenAiAdapter(
        dio: dioErr(500, {
          'error': {
            'message':
                'Model claude-opus-4-8 is not supported for Azure AI image '
                'editing.',
          },
        }),
      );
      expect(await a.probeImageEdit(_creds, 'claude-opus-4-8'), isFalse);
    });

    test(
      'imageEdit: bare INVALID_ARGUMENT is a definite no (not derived)',
      () async {
        // "Request contains an invalid argument" naming no field => the model is
        // not image-capable, so edit is false even if imageGen were wrongly true.
        final a = OpenAiAdapter(
          kind: ProviderKind.openAiCompatible,
          dio: dioErr(400, {
            'error': {'message': 'Request contains an invalid argument.'},
          }),
        );
        expect(
          await a.probeImageEdit(_creds, 'mystery', imageGen: true),
          isFalse,
        );
        expect(
          await a.probeImageEdit(_creds, 'mystery', imageGen: false),
          isFalse,
        );
      },
    );

    test(
      'imageEdit: unrecognized error derives from the imageGen verdict',
      () async {
        final a = OpenAiAdapter(
          dio: dioErr(400, {
            'error': {'message': 'some unrecognized gateway hiccup'},
          }),
        );
        expect(
          await a.probeImageEdit(_creds, 'mystery', imageGen: true),
          isTrue,
        );
        expect(
          await a.probeImageEdit(_creds, 'mystery', imageGen: false),
          isFalse,
        );
        expect(
          await a.probeImageEdit(_creds, 'mystery', imageGen: null),
          isNull,
        );
      },
    );
  });

  group('Gemini IMAGE-modality capability probes', () {
    Dio probeDio({
      required Map<String, dynamic> imageReply,
      int imageStatus = 200,
      bool textAccepted = true,
      List<Map<String, dynamic>>? bodies,
    }) {
      return Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) {
              final body = jsonDecode(o.data as String) as Map<String, dynamic>;
              bodies?.add(body);
              final imageProbe =
                  body['generationConfig']?['responseModalities'] != null;
              final status = imageProbe
                  ? imageStatus
                  : textAccepted
                  ? 200
                  : 400;
              final reply = imageProbe
                  ? imageReply
                  : textAccepted
                  ? <String, dynamic>{
                      'candidates': [
                        {'finishReason': 'MAX_TOKENS'},
                      ],
                    }
                  : <String, dynamic>{
                      'error': {
                        'status': 'INVALID_ARGUMENT',
                        'message': 'Request contains an invalid argument.',
                      },
                    };
              if (status >= 400) {
                h.reject(
                  DioException(
                    requestOptions: o,
                    type: DioExceptionType.badResponse,
                    response: Response(
                      requestOptions: o,
                      statusCode: status,
                      data: reply,
                    ),
                  ),
                );
              } else {
                h.resolve(
                  Response<dynamic>(
                    requestOptions: o,
                    statusCode: status,
                    data: o.responseType == ResponseType.stream
                        ? ResponseBody.fromString(
                            'data: ${jsonEncode(reply)}\n\n',
                            status,
                          )
                        : reply,
                  ),
                );
              }
            },
          ),
        );
    }

    for (final edit in [false, true]) {
      test(
        'NO_IMAGE proves ${edit ? 'editing' : 'generation'} accepted IMAGE modality',
        () async {
          final bodies = <Map<String, dynamic>>[];
          final adapter = GoogleGenAiAdapter(
            dio: probeDio(
              imageReply: {
                'candidates': [
                  {'finishReason': 'NO_IMAGE'},
                ],
              },
              bodies: bodies,
            ),
          );
          expect(
            edit
                ? await adapter.probeImageEdit(_creds, 'gemini-nano-banana-2.1')
                : await adapter.probeImageGen(_creds, 'gemini-nano-banana-2.1'),
            isTrue,
          );
          expect(bodies, hasLength(1));
          expect(bodies.single['generationConfig'], {
            'responseModalities': ['IMAGE'],
            'maxOutputTokens': 1,
          });
        },
      );
      test(
        'INVALID_ARGUMENT after accepted text means no image ${edit ? 'editing' : 'generation'}',
        () async {
          final bodies = <Map<String, dynamic>>[];
          final adapter = GoogleGenAiAdapter(
            dio: probeDio(
              imageStatus: 400,
              imageReply: {
                'error': {
                  'status': 'INVALID_ARGUMENT',
                  'message': 'Request contains an invalid argument.',
                },
              },
              bodies: bodies,
            ),
          );
          expect(
            edit
                ? await adapter.probeImageEdit(
                    _creds,
                    'gemini-3.8-flash',
                    imageGen: true,
                  )
                : await adapter.probeImageGen(_creds, 'gemini-3.8-flash'),
            isFalse,
          );
          expect(bodies, hasLength(2));
          expect(
            bodies.last['generationConfig'].containsKey('responseModalities'),
            isFalse,
          );
        },
      );
    }
    test(
      'generic INVALID_ARGUMENT remains inconclusive if text also fails',
      () async {
        final adapter = GoogleGenAiAdapter(
          dio: probeDio(
            imageStatus: 400,
            textAccepted: false,
            imageReply: {
              'error': {
                'status': 'INVALID_ARGUMENT',
                'message': 'Request contains an invalid argument.',
              },
            },
          ),
        );
        expect(await adapter.probeImageGen(_creds, 'gemini-3.8-flash'), isNull);
      },
    );
    test('actual image bytes still prove image generation', () async {
      final adapter = GoogleGenAiAdapter(
        dio: probeDio(
          imageReply: {
            'candidates': [
              {
                'content': {
                  'parts': [
                    {
                      'inlineData': {
                        'mimeType': 'image/png',
                        'data': 'aGVsbG8=',
                      },
                    },
                  ],
                },
                'finishReason': 'STOP',
              },
            ],
          },
        ),
      );
      expect(
        await adapter.probeImageGen(_creds, 'gemini-3-pro-image-preview'),
        isTrue,
      );
    });
    test('thought-only and malformed images never prove capability', () async {
      for (final part in [
        {
          'inlineData': {'data': '%%%'},
        },
        {
          'inlineData': {'data': 'aGVsbG8='},
          'thought': true,
        },
      ]) {
        final adapter = GoogleGenAiAdapter(
          dio: probeDio(
            imageReply: {
              'candidates': [
                {
                  'content': {
                    'parts': [part],
                  },
                  'finishReason': 'STOP',
                },
              ],
            },
          ),
        );
        expect(
          await adapter.probeImageGen(_creds, 'gemini-3.1-flash-image'),
          isNull,
        );
      }
    });
  });

  group('per-vendor image capability', () {
    test('Anthropic never reports image generation or editing', () async {
      // Without asking: a request is counted and refused, never sent.
      var calls = 0;
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) {
              calls++;
              h.reject(DioException(requestOptions: o));
            },
          ),
        );
      final a = AnthropicAdapter(dio: dio);
      expect(await a.probeImageGen(_creds, 'claude-opus-4'), isFalse);
      expect(await a.probeImageEdit(_creds, 'claude-opus-4'), isFalse);
      expect(calls, 0);
    });

    test(
      'shut-down Imagen is never probed via :predict or generateContent',
      () async {
        var calls = 0;
        final dio = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (o, h) {
                calls++;
                h.reject(DioException(requestOptions: o));
              },
            ),
          );
        final adapter = GoogleGenAiAdapter(dio: dio);
        expect(
          await adapter.probeImageGen(_creds, 'imagen-4.0-generate-001'),
          isFalse,
        );
        expect(
          await adapter.probeImageEdit(_creds, 'imagen-4.0-generate-001'),
          isFalse,
        );
        expect(calls, 0);
      },
    );
  });

  group('tool call / tool result wire encoding', () {
    // A one-round tool exchange: user asks, assistant calls a tool, the tool
    // result is fed back. Shared across the per-vendor tests below.
    List<Message> convo() => [
      Message(role: Role.user, parts: const [TextPart('weather in SF?')]),
      const Message(
        role: Role.assistant,
        parts: [
          ToolCallPart('call_1', 'get_weather', {'city': 'SF'}),
        ],
      ),
      const Message(
        role: Role.tool,
        parts: [ToolResultPart('call_1', 'sunny, 68F')],
      ),
    ];

    // Two tool calls in the SAME assistant turn, with their results fed back
    // as two separate Role.tool messages — the shape LlmService's tool loop
    // actually produces (one ToolResultPart message per executed call).
    List<Message> multiCallConvo() => [
      Message(
        role: Role.user,
        parts: const [TextPart('weather in SF and NYC?')],
      ),
      const Message(
        role: Role.assistant,
        parts: [
          ToolCallPart('call_1', 'get_weather', {'city': 'SF'}),
          ToolCallPart('call_2', 'get_weather', {'city': 'NYC'}),
        ],
      ),
      const Message(
        role: Role.tool,
        parts: [ToolResultPart('call_1', 'sunny, 68F')],
      ),
      const Message(
        role: Role.tool,
        parts: [ToolResultPart('call_2', 'rainy, 55F')],
      ),
    ];

    test(
      'Anthropic encodes tool_use + tool_result blocks with real content',
      () async {
        final i = _CapturingInterceptor();
        final a = AnthropicAdapter(dio: Dio()..interceptors.add(i));
        await a
            .streamChat(
              LlmRequest(messages: convo(), modelApiName: 'claude-sonnet-4-5'),
              _creds,
              cancelToken: CancelToken(),
            )
            .toList();
        final messages = i.body!['messages'] as List;
        final assistantContent = messages[1]['content'] as List;
        final toolUse = assistantContent.firstWhere(
          (b) => b['type'] == 'tool_use',
        );
        expect(toolUse['id'], 'call_1');
        expect(toolUse['name'], 'get_weather');
        expect(toolUse['input'], {'city': 'SF'});

        final resultContent = messages[2]['content'] as List;
        final toolResult = resultContent.firstWhere(
          (b) => b['type'] == 'tool_result',
        );
        expect(toolResult['tool_use_id'], 'call_1');
        expect(toolResult['content'], 'sunny, 68F');
      },
    );

    test(
      'Anthropic merges a multi-tool-call round into alternating '
      'user/assistant turns with real content (no 400 on roles alternation)',
      () async {
        final i = _CapturingInterceptor();
        final a = AnthropicAdapter(dio: Dio()..interceptors.add(i));
        await a
            .streamChat(
              LlmRequest(
                messages: multiCallConvo(),
                modelApiName: 'claude-sonnet-4-5',
              ),
              _creds,
              cancelToken: CancelToken(),
            )
            .toList();
        final messages = i.body!['messages'] as List;
        // Anthropic hard-rejects two consecutive same-role turns with a 400
        // ("roles must alternate") — the two Role.tool result messages MUST
        // collapse into a single wire `user` turn, not two.
        final roles = messages.map((m) => m['role']).toList();
        expect(roles, ['user', 'assistant', 'user']);

        final resultContent = messages[2]['content'] as List;
        expect(resultContent.length, 2);
        expect(
          resultContent.map((b) => b['tool_use_id']),
          containsAll(['call_1', 'call_2']),
        );
        final byId = {
          for (final b in resultContent) b['tool_use_id']: b['content'],
        };
        expect(byId['call_1'], 'sunny, 68F');
        expect(byId['call_2'], 'rainy, 55F');
      },
    );

    test(
      'Gemini encodes functionCall + functionResponse parts with real '
      'content, resolving the response name from the matching call',
      () async {
        final i = _CapturingInterceptor();
        final a = GoogleGenAiAdapter(dio: Dio()..interceptors.add(i));
        await a
            .streamChat(
              LlmRequest(messages: convo(), modelApiName: 'gemini-2.5-pro'),
              _creds,
              cancelToken: CancelToken(),
            )
            .toList();
        final contents = i.body!['contents'] as List;
        final assistantParts = contents[1]['parts'] as List;
        final fnCall = assistantParts.firstWhere(
          (p) => (p as Map).containsKey('functionCall'),
        )['functionCall'];
        expect(fnCall['name'], 'get_weather');
        expect(fnCall['args'], {'city': 'SF'});

        final resultParts = contents[2]['parts'] as List;
        final fnResponse = resultParts.firstWhere(
          (p) => (p as Map).containsKey('functionResponse'),
        )['functionResponse'];
        // Resolved via the callId -> name index, not hardcoded/empty.
        expect(fnResponse['name'], 'get_weather');
        expect(fnResponse['response'], {'result': 'sunny, 68F'});
        // A tool result rides in a `user` turn (Gemini has no tool role).
        expect(contents[2]['role'], 'user');
      },
    );
  });
}
