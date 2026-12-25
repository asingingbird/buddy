// Deterministic contract fixtures for every LLM adapter (OpenAI, Anthropic,
// Google GenAI, on-device).
//
// This file is NOT redundant with the per-vendor tests elsewhere (openai_
// mapper_test.dart, anthropic_mapper_test.dart, gemini_mapper_test.dart,
// adapter_image_test.dart): those check each vendor's OWN wire shape in
// isolation. This file asserts the CROSS-VENDOR CONTRACT every network
// adapter must honor for the same abstract [LlmRequest]/[LlmStreamEvent]
// input — the invariants `LlmService` and the UI actually rely on:
//
//  1. A basic chat request always produces SOME request body (never crashes
//     building the wire payload) and reaches the network exactly once.
//  2. A tool-call + tool-result round trip is encoded with REAL content
//     (not silently dropped/empty) on every adapter that supports tools.
//  3. Every adapter's SSE mapper, given the SAME class of malformed frame,
//     degrades to "skip the bad frame" rather than throwing — so one bad
//     chunk from any vendor never kills the whole stream.
//  4. Every adapter maps a 401/403 to [LlmErrorKind.authInvalid]
//     (keeping the status, so the user reads a 403 as a refused
//     request, not a rejected key), a 402 to
//     [LlmErrorKind.quotaExceeded], a 429 to
//     [LlmErrorKind.rateLimited], a 5xx to [LlmErrorKind.server], a
//     connection failure to [LlmErrorKind.network] and a cancel to
//     [LlmErrorKind.cancelled] the same way, so `LlmService`'s
//     retry/learn logic, what the user is told and an image
//     translation's stop after a refused key (all switching on
//     [LlmErrorKind]) behave uniformly whichever vendor is configured.
//
// All fixtures are static strings / scripted dio adapters — no network, no
// timing dependence, no external services.
import 'dart:convert';

import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

const _creds = ProviderCredentials(apiKey: 'k', baseUrl: 'https://x');

/// Captures the outgoing request body (assumed JSON) without any network call.
class _CapturingInterceptor extends Interceptor {
  Map<String, dynamic>? body;
  int requestCount = 0;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    requestCount++;
    final data = options.data;
    if (data is String) body = jsonDecode(data) as Map<String, dynamic>;
    handler.reject(DioException(requestOptions: options, message: 'stop'));
  }
}

/// Serves a scripted streamed SSE body (as an OK 200 response), so a mapper
/// under test consumes real bytes through the real dio streaming path rather
/// than a hand-built `Stream<String>`.
Dio _dioStreamingSse(String sseBody) {
  final dio = Dio();
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        handler.resolve(
          Response<ResponseBody>(
            requestOptions: options,
            statusCode: 200,
            data: ResponseBody.fromBytes(utf8.encode(sseBody), 200),
          ),
        );
      },
    ),
  );
  return dio;
}

/// Serves a scripted HTTP error status + JSON body (no network), so the
/// adapter's own error-mapping path runs end-to-end.
Dio _dioError(int status, Map<String, dynamic> body) {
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
        );
      },
    ),
  );
  return dio;
}

LlmRequest _basicChat() => LlmRequest(
  messages: const [
    Message(role: Role.user, parts: [TextPart('hi')]),
  ],
  modelApiName: 'm',
);

LlmRequest _toolRoundTrip() => LlmRequest(
  messages: const [
    Message(role: Role.user, parts: [TextPart('weather in SF?')]),
    Message(
      role: Role.assistant,
      parts: [
        ToolCallPart('call_1', 'get_weather', {'city': 'SF'}),
      ],
    ),
    Message(role: Role.tool, parts: [ToolResultPart('call_1', 'sunny, 68F')]),
  ],
  modelApiName: 'm',
);

void main() {
  group('contract: a basic chat request builds exactly one request', () {
    test('OpenAI', () async {
      final i = _CapturingInterceptor();
      final a = OpenAiAdapter(dio: Dio()..interceptors.add(i));
      await a
          .streamChat(_basicChat(), _creds, cancelToken: CancelToken())
          .toList();
      expect(i.requestCount, 1);
      expect(i.body, isNotNull);
    });

    test('Anthropic', () async {
      final i = _CapturingInterceptor();
      final a = AnthropicAdapter(dio: Dio()..interceptors.add(i));
      await a
          .streamChat(_basicChat(), _creds, cancelToken: CancelToken())
          .toList();
      expect(i.requestCount, 1);
      expect(i.body, isNotNull);
    });

    test('Google GenAI', () async {
      final i = _CapturingInterceptor();
      final a = GoogleGenAiAdapter(dio: Dio()..interceptors.add(i));
      await a
          .streamChat(_basicChat(), _creds, cancelToken: CancelToken())
          .toList();
      expect(i.requestCount, 1);
      expect(i.body, isNotNull);
    });
  });

  group('contract: tool-call + tool-result round trip carries REAL content '
      '(never silently empty)', () {
    test('OpenAI', () async {
      final i = _CapturingInterceptor();
      final a = OpenAiAdapter(dio: Dio()..interceptors.add(i));
      await a
          .streamChat(_toolRoundTrip(), _creds, cancelToken: CancelToken())
          .toList();
      final messages = i.body!['messages'] as List;
      final assistant = messages.firstWhere((m) => m['role'] == 'assistant');
      final toolCalls = assistant['tool_calls'] as List;
      expect(toolCalls.single['function']['name'], 'get_weather');
      final toolMsg = messages.firstWhere((m) => m['role'] == 'tool');
      expect(toolMsg['content'], 'sunny, 68F');
      expect(toolMsg['tool_call_id'], 'call_1');
    });

    test('Anthropic', () async {
      final i = _CapturingInterceptor();
      final a = AnthropicAdapter(dio: Dio()..interceptors.add(i));
      await a
          .streamChat(_toolRoundTrip(), _creds, cancelToken: CancelToken())
          .toList();
      final messages = i.body!['messages'] as List;
      // No `tool` role on this API: roles alternate user/assistant/user.
      expect(messages.map((m) => m['role']).toList(), [
        'user',
        'assistant',
        'user',
      ]);
      final assistantContent = messages[1]['content'] as List;
      final toolUse = assistantContent.firstWhere(
        (b) => b['type'] == 'tool_use',
      );
      expect(toolUse['name'], 'get_weather');
      expect(toolUse['input'], {'city': 'SF'});
      final resultContent = messages[2]['content'] as List;
      final toolResult = resultContent.firstWhere(
        (b) => b['type'] == 'tool_result',
      );
      expect(toolResult['content'], 'sunny, 68F');
    });

    test('Google GenAI', () async {
      final i = _CapturingInterceptor();
      final a = GoogleGenAiAdapter(dio: Dio()..interceptors.add(i));
      await a
          .streamChat(_toolRoundTrip(), _creds, cancelToken: CancelToken())
          .toList();
      final contents = i.body!['contents'] as List;
      final assistantParts = contents[1]['parts'] as List;
      final fnCall = assistantParts.firstWhere(
        (p) => (p as Map).containsKey('functionCall'),
      )['functionCall'];
      expect(fnCall['name'], 'get_weather');
      final resultParts = contents[2]['parts'] as List;
      final fnResponse = resultParts.firstWhere(
        (p) => (p as Map).containsKey('functionResponse'),
      )['functionResponse'];
      expect(fnResponse['name'], 'get_weather');
      expect(fnResponse['response'], {'result': 'sunny, 68F'});
    });
  });

  group('contract: a malformed SSE frame is skipped, not fatal, on every '
      'network adapter', () {
    test(
      'OpenAI: a non-object data payload does not kill the stream',
      () async {
        const sse =
            'data: [1,2,3]\n\n'
            'data: {"choices":[{"delta":{"content":"ok"}}]}\n\n'
            'data: [DONE]\n\n';
        final a = OpenAiAdapter(dio: _dioStreamingSse(sse));
        final events = await a
            .streamChat(_basicChat(), _creds, cancelToken: CancelToken())
            .toList();
        expect(events.whereType<TextDelta>().single.text, 'ok');
      },
    );

    test('Anthropic: a data line that is not valid JSON does not kill the '
        'stream', () async {
      const sse =
          'event: content_block_delta\n'
          'data: not json at all\n\n'
          'event: content_block_delta\n'
          'data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"ok"}}\n\n'
          'event: message_stop\n'
          'data: {"type":"message_stop"}\n\n';
      final a = AnthropicAdapter(dio: _dioStreamingSse(sse));
      final events = await a
          .streamChat(_basicChat(), _creds, cancelToken: CancelToken())
          .toList();
      expect(events.whereType<TextDelta>().single.text, 'ok');
    });

    test(
      'Google GenAI: a non-object data payload does not kill the stream',
      () async {
        const sse =
            'data: [1,2,3]\n\n'
            'data: {"candidates":[{"content":{"parts":[{"text":"ok"}]},"finishReason":"STOP"}]}\n\n';
        final a = GoogleGenAiAdapter(dio: _dioStreamingSse(sse));
        final events = await a
            .streamChat(_basicChat(), _creds, cancelToken: CancelToken())
            .toList();
        expect(events.whereType<TextDelta>().single.text, 'ok');
      },
    );
  });

  group('contract: a pre-header cancellation (the request was cancelled before '
      'any response arrived, e.g. the user hit Stop) is CONTROL FLOW, not an '
      'unknown provider error — every network adapter maps it to '
      'LlmErrorKind.cancelled, never LlmErrorKind.unknown', () {
    Dio dioPreHeaderCancel() {
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            // Simulates dio rejecting BEFORE any response headers arrive,
            // exactly what happens when CancelToken.cancel() fires while
            // still connecting/sending — the real shape `stop()` produces.
            handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.cancel,
                error: 'cancelled by user',
              ),
            );
          },
        ),
      );
      return dio;
    }

    test('OpenAI', () async {
      final a = OpenAiAdapter(dio: dioPreHeaderCancel());
      final events = await a
          .streamChat(_basicChat(), _creds, cancelToken: CancelToken())
          .toList();
      expect((events.single as StreamError).error.kind, LlmErrorKind.cancelled);
    });

    test('Anthropic', () async {
      final a = AnthropicAdapter(dio: dioPreHeaderCancel());
      final events = await a
          .streamChat(_basicChat(), _creds, cancelToken: CancelToken())
          .toList();
      expect((events.single as StreamError).error.kind, LlmErrorKind.cancelled);
    });

    test('Google GenAI', () async {
      final a = GoogleGenAiAdapter(dio: dioPreHeaderCancel());
      final events = await a
          .streamChat(_basicChat(), _creds, cancelToken: CancelToken())
          .toList();
      expect((events.single as StreamError).error.kind, LlmErrorKind.cancelled);
    });
  });

  group('contract: HTTP status -> LlmErrorKind mapping is uniform across '
      'network adapters', () {
    test('OpenAI: 401 -> authInvalid, 429 -> rateLimited', () async {
      final auth = OpenAiAdapter(
        dio: _dioError(401, <String, dynamic>{'error': <String, dynamic>{}}),
      );
      final rate = OpenAiAdapter(
        dio: _dioError(429, <String, dynamic>{'error': <String, dynamic>{}}),
      );
      final authEvents = await auth
          .streamChat(_basicChat(), _creds, cancelToken: CancelToken())
          .toList();
      final rateEvents = await rate
          .streamChat(_basicChat(), _creds, cancelToken: CancelToken())
          .toList();
      expect(
        (authEvents.single as StreamError).error.kind,
        LlmErrorKind.authInvalid,
      );
      expect(
        (rateEvents.single as StreamError).error.kind,
        LlmErrorKind.rateLimited,
      );
    });

    test('Anthropic: 401 -> authInvalid, 429 -> rateLimited', () async {
      final auth = AnthropicAdapter(
        dio: _dioError(401, <String, dynamic>{'error': <String, dynamic>{}}),
      );
      final rate = AnthropicAdapter(
        dio: _dioError(429, <String, dynamic>{'error': <String, dynamic>{}}),
      );
      final authEvents = await auth
          .streamChat(_basicChat(), _creds, cancelToken: CancelToken())
          .toList();
      final rateEvents = await rate
          .streamChat(_basicChat(), _creds, cancelToken: CancelToken())
          .toList();
      expect(
        (authEvents.single as StreamError).error.kind,
        LlmErrorKind.authInvalid,
      );
      expect(
        (rateEvents.single as StreamError).error.kind,
        LlmErrorKind.rateLimited,
      );
    });

    test('Google GenAI: 401 -> authInvalid, 429 -> rateLimited', () async {
      final auth = GoogleGenAiAdapter(
        dio: _dioError(401, <String, dynamic>{'error': <String, dynamic>{}}),
      );
      final rate = GoogleGenAiAdapter(
        dio: _dioError(429, <String, dynamic>{'error': <String, dynamic>{}}),
      );
      final authEvents = await auth
          .streamChat(_basicChat(), _creds, cancelToken: CancelToken())
          .toList();
      final rateEvents = await rate
          .streamChat(_basicChat(), _creds, cancelToken: CancelToken())
          .toList();
      expect(
        (authEvents.single as StreamError).error.kind,
        LlmErrorKind.authInvalid,
      );
      expect(
        (rateEvents.single as StreamError).error.kind,
        LlmErrorKind.rateLimited,
      );
    });

    // LLM-58 line 10: the rest of the table each adapter's error switch
    // holds; any arm dropped reads as unknown ("Something went wrong.").
    DioException status(RequestOptions o, int code) => DioException(
      requestOptions: o,
      type: DioExceptionType.badResponse,
      response: Response<dynamic>(
        requestOptions: o,
        statusCode: code,
        data: '{"error":{"message":"refused"}}',
        headers: Headers.fromMap({
          'content-type': ['application/json'],
        }),
      ),
    );
    final cases =
        <(String, DioException Function(RequestOptions), LlmErrorKind)>[
          ('401', (o) => status(o, 401), LlmErrorKind.authInvalid),
          ('403', (o) => status(o, 403), LlmErrorKind.authInvalid),
          ('402', (o) => status(o, 402), LlmErrorKind.quotaExceeded),
          ('500', (o) => status(o, 500), LlmErrorKind.server),
          ('502', (o) => status(o, 502), LlmErrorKind.server),
          ('503', (o) => status(o, 503), LlmErrorKind.server),
          (
            'connectionError',
            (o) => DioException(
              requestOptions: o,
              type: DioExceptionType.connectionError,
            ),
            LlmErrorKind.network,
          ),
          (
            'cancel',
            (o) =>
                DioException(requestOptions: o, type: DioExceptionType.cancel),
            LlmErrorKind.cancelled,
          ),
        ];
    for (final (name, adapter) in <(String, APIClient Function(Dio))>[
      ('OpenAI', (dio) => OpenAiAdapter(dio: dio)),
      ('Anthropic', (dio) => AnthropicAdapter(dio: dio)),
      ('Google GenAI', (dio) => GoogleGenAiAdapter(dio: dio)),
    ]) {
      for (final (label, fail, kind) in cases) {
        test('$name: $label -> ${kind.name}', () async {
          final dio = Dio()
            ..interceptors.add(
              InterceptorsWrapper(
                onRequest: (options, handler) =>
                    handler.reject(fail(options), true),
              ),
            );
          final events = await adapter(dio)
              .streamChat(_basicChat(), _creds, cancelToken: CancelToken())
              .toList();
          expect(events.whereType<StreamError>().map((e) => e.error.kind), [
            kind,
          ]);
          // The status is kept, so a 403 (the request refused) reads apart
          // from a 401 (the key rejected) (owner, 2026-11-30, LLM-58.3 A).
          if (int.tryParse(label) case final code?) {
            expect(
              events.whereType<StreamError>().single.error.httpStatus,
              code,
            );
          }
        });
      }
    }
  });
}
