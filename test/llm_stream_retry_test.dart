import 'dart:convert';
import 'dart:io' show HttpDate;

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

class _Tool implements BuddyTool {
  int calls = 0;
  @override
  String get name => 'tool';
  @override
  ToolNetwork get network => ToolNetwork.none;
  @override
  ToolSpec spec(ToolContext ctx) => const ToolSpec(
    name: 'tool',
    description: 'test tool',
    parameters: {'type': 'object'},
  );
  @override
  Future<ToolResult> run(Map<String, dynamic> input, ToolContext ctx) async {
    calls++;
    return const ToolResult('result');
  }
}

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

  Future<LlmService> service(ProviderKind kind, _Wire wire) async {
    await repo.upsertProvider(
      Provider(
        id: 'p',
        name: 'provider',
        kind: kind,
        baseUrl: 'https://example.test',
        keyRef: 'key',
      ),
    );
    await repo.upsertModel(
      const Model(
        id: 'm',
        providerId: 'p',
        apiName: 'model',
        displayName: 'model',
      ),
    );
    final dio = Dio()..interceptors.add(wire);
    return LlmService(
      adapters: {kind: _adapter(kind, dio)},
      providers: repo,
      keys: keys,
      attachments: AttachmentStore(db),
    );
  }

  for (final kind in [
    ProviderKind.openai,
    ProviderKind.anthropic,
    ProviderKind.googleGenAI,
  ]) {
    for (final status in [429, 529]) {
      test('$kind retries HTTP $status once and succeeds', () async {
        final wire = _Wire([
          _Reply(_error(kind), status: status, retryAfter: '0'),
          _Reply(_success(kind)),
        ]);
        final llm = await service(kind, wire);
        final events = await llm.chat(_request).toList();
        expect(wire.calls, 2);
        expect(events.whereType<StreamRetrying>().single.delay, Duration.zero);
        expect(events.whereType<TextDelta>().map((e) => e.text).join(), 'ok');
        expect(events.whereType<StreamError>(), isEmpty);
      });
    }

    test(
      '$kind retries overloaded provider code without HTTP failure',
      () async {
        final error = _error(kind);
        final body = kind == ProviderKind.anthropic
            ? 'event: error\ndata: $error\n\n'
            : 'data: $error\n\n';
        final wire = _Wire([_Reply(body), _Reply(_success(kind))]);
        final llm = await service(kind, wire);
        final events = await llm.chat(_request).toList();
        expect(wire.calls, 2);
        expect(
          events.whereType<StreamRetrying>().single.delay,
          const Duration(seconds: 1),
        );
        expect(events.whereType<TextDelta>().map((e) => e.text).join(), 'ok');
        expect(events.whereType<StreamError>(), isEmpty);
      },
    );
  }
  for (final initiallyOverloaded in [false, true]) {
    test(
      'later tool round never retries (initial retry: $initiallyOverloaded)',
      () async {
        final error = _Reply(
          _error(ProviderKind.openai),
          status: 529,
          retryAfter: '0',
        );
        final wire = _Wire([
          if (initiallyOverloaded) error,
          const _Reply(
            'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c","function":{"name":"tool","arguments":"{}"}}]},"finish_reason":null}]}\n\n'
            'data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}\n\n'
            'data: [DONE]\n\n',
          ),
          error,
        ]);
        final llm = await service(ProviderKind.openai, wire);
        final tool = _Tool();
        final events = await llm
            .chat(
              ChatTurnRequest(
                modelRef: _request.modelRef,
                messages: _request.messages,
                extraTools: [tool],
              ),
            )
            .toList();
        expect(tool.calls, 1);
        expect(wire.calls, initiallyOverloaded ? 3 : 2);
        expect(
          events.whereType<StreamRetrying>(),
          hasLength(initiallyOverloaded ? 1 : 0),
        );
        expect(events.whereType<StreamError>().single.error.httpStatus, 529);
      },
    );
  }

  for (final delta in [
    {'content': 'partial'},
    {'reasoning_content': 'thinking'},
    {
      'tool_calls': [
        {
          'index': 0,
          'id': 'c',
          'function': {'name': 'tool', 'arguments': '{'},
        },
      ],
    },
  ]) {
    test('never retries after generated $delta', () async {
      final body =
          'data: ${jsonEncode({
            'choices': [
              {'delta': delta},
            ],
          })}\n\n'
          'data: ${_error(ProviderKind.openai)}\n\n';
      final wire = _Wire([_Reply(body)]);
      final llm = await service(ProviderKind.openai, wire);
      final events = await llm.chat(_request).toList();
      expect(wire.calls, 1);
      expect(events.whereType<StreamRetrying>(), isEmpty);
      expect(
        events.whereType<StreamError>().single.error.providerCode,
        'overloaded',
      );
    });
  }

  test('a second overload is terminal rather than replayed again', () async {
    final error = _Reply(
      _error(ProviderKind.openai),
      status: 529,
      retryAfter: '0',
    );
    final wire = _Wire([error, error]);
    final llm = await service(ProviderKind.openai, wire);
    final events = await llm.chat(_request).toList();
    expect(wire.calls, 2);
    expect(events.whereType<StreamRetrying>(), hasLength(1));
    expect(events.whereType<StreamError>().single.error.httpStatus, 529);
  });

  for (final retryAfter in [
    '120',
    HttpDate.format(DateTime.now().toUtc().add(const Duration(minutes: 5))),
    'invalid',
  ]) {
    test(
      'Retry-After $retryAfter backoff cancels without a second request',
      () async {
        final wire = _Wire([
          _Reply(
            _error(ProviderKind.openai),
            status: 429,
            retryAfter: retryAfter,
          ),
        ]);
        final llm = await service(ProviderKind.openai, wire);
        final token = LlmCancelToken();
        final events = <LlmStreamEvent>[];
        final watch = Stopwatch()..start();
        await for (final event in llm.chat(_request, cancel: token)) {
          events.add(event);
          if (event is StreamRetrying) token.cancel();
        }
        expect(
          events.whereType<StreamRetrying>().single.delay,
          Duration(seconds: retryAfter == 'invalid' ? 1 : 30),
        );
        expect(
          events.whereType<StreamError>().single.error.kind,
          LlmErrorKind.cancelled,
        );
        expect(wire.calls, 1);
        expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      },
    );
  }

  // LLM-48 line 2: the adapters cut every Retry-After to 30 s, so Translate's
  // rule that a wait asked for over a minute fails the batch never applied.
  // The error carries the provider's wait; the service caps its own (above).
  for (final kind in [
    ProviderKind.openai,
    ProviderKind.anthropic,
    ProviderKind.googleGenAI,
  ]) {
    test("$kind's error carries the wait the provider asks for", () async {
      Future<Duration?> asked(String retryAfter) async {
        final dio = Dio()
          ..interceptors.add(
            _Wire([_Reply(_error(kind), status: 429, retryAfter: retryAfter)]),
          );
        final events = await _adapter(kind, dio)
            .streamChat(
              const LlmRequest(
                messages: [
                  Message(role: Role.user, parts: [TextPart('hi')]),
                ],
                modelApiName: 'model',
              ),
              const ProviderCredentials(
                apiKey: 'k',
                baseUrl: 'https://example.test',
              ),
              cancelToken: CancelToken(),
            )
            .toList();
        return events.whereType<StreamError>().single.error.retryAfter;
      }

      expect(await asked('600'), const Duration(minutes: 10));
      expect(await asked('20'), const Duration(seconds: 20));
      expect(await asked('99999999999999'), const Duration(days: 1));
      final date = await asked(
        HttpDate.format(
          DateTime.now().toUtc().add(const Duration(minutes: 10)),
        ),
      );
      expect(date!.inSeconds, inInclusiveRange(590, 600));
      expect(
        await asked(
          HttpDate.format(
            DateTime.now().toUtc().subtract(const Duration(minutes: 1)),
          ),
        ),
        Duration.zero,
      );
    });
  }

  for (final fixture in [
    (
      server: 'OpenAI',
      kind: ProviderKind.openai,
      code: 'context_length_exceeded',
      body: {
        'error': {
          'message':
              "This model's maximum context length is 8192 tokens. However, you requested 10000 tokens (9500 in the messages, 500 in the completion). Please reduce the length of the messages or completion.",
          'type': 'invalid_request_error',
          'param': 'messages',
          'code': 'context_length_exceeded',
        },
      },
    ),
    (
      server: 'Anthropic',
      kind: ProviderKind.anthropic,
      code: 'invalid_request_error',
      body: {
        'type': 'error',
        'error': {
          'type': 'invalid_request_error',
          'message': 'prompt is too long: 208310 tokens > 200000 maximum',
        },
      },
    ),
    (
      server: 'Gemini',
      kind: ProviderKind.googleGenAI,
      code: 'INVALID_ARGUMENT',
      body: {
        'error': {
          'code': 400,
          'message':
              'The input token count (208310) exceeds the maximum number of tokens allowed (200000).',
          'status': 'INVALID_ARGUMENT',
        },
      },
    ),
    // OpenAI-compatible local servers send no `context_length_exceeded`
    // code, only the numeric code 400: llama.cpp names the overflow in
    // `type`, vLLM only in its message (current, 0.18–0.31 with "at least",
    // and 0.10–0.19 wording).
    (
      server: 'llama.cpp',
      kind: ProviderKind.openAiCompatible,
      code: '400',
      body: {
        'error': {
          'code': 400,
          'message':
              'the request exceeds the available context size, try increasing it',
          'type': 'exceed_context_size_error',
          'n_prompt_tokens': 5000,
          'n_ctx': 4096,
        },
      },
    ),
    (
      server: 'vLLM',
      kind: ProviderKind.openAiCompatible,
      code: '400',
      body: {
        'error': {
          'message':
              "This model's maximum context length is 4096 tokens. However, your prompt contains 5000 input tokens, which exceeds this limit even without any output tokens. Please reduce the length of the input prompt.",
          'type': 'BadRequestError',
          'param': 'input_tokens',
          'code': 400,
        },
      },
    ),
    // LLM-21: vLLM stopped counting the prompt once it passed the window less
    // the output cap (vllm/renderers/params.py, 0.18–0.31).
    (
      server: 'vLLM 0.18-0.31',
      kind: ProviderKind.openAiCompatible,
      code: '400',
      body: {
        'error': {
          'message':
              "This model's maximum context length is 200000 tokens. However, you requested 16000 output tokens and your prompt contains at least 184001 input tokens, for a total of at least 200001 tokens. Please reduce the length of the input prompt or the number of requested output tokens.",
          'type': 'BadRequestError',
          'param': 'input_tokens',
          'code': 400,
        },
      },
    ),
    (
      server: 'vLLM 0.10-0.19',
      kind: ProviderKind.openAiCompatible,
      code: '400',
      body: {
        'error': {
          'message':
              "This model's maximum context length is 4096 tokens. However, your request has 5000 input tokens. Please reduce the length of the input messages.",
          'type': 'BadRequestError',
          'param': 'input_tokens',
          'code': 400,
        },
      },
    ),
  ]) {
    for (final streamed in [false, true]) {
      test(
        '${fixture.server} preserves ${streamed ? 'SSE' : 'HTTP'} context overflow classification',
        () async {
          final json = jsonEncode(fixture.body);
          final wire = _Wire([
            _Reply(
              streamed
                  ? '${fixture.kind == ProviderKind.anthropic ? 'event: error\n' : ''}data: $json\n\n'
                  : json,
              status: streamed ? 200 : 400,
            ),
          ]);
          final llm = await service(fixture.kind, wire);
          final events = await llm.chat(_request).toList();
          final error = events.whereType<StreamError>().single.error;
          expect(error.kind, LlmErrorKind.contextLengthExceeded);
          expect(error.providerCode, fixture.code);
          expect(error.message, (fixture.body['error'] as Map)['message']);
          if (!streamed) expect(error.httpStatus, 400);
          expect(events.whereType<StreamRetrying>(), isEmpty);
          expect(wire.calls, 1);
        },
      );
    }
  }

  // vLLM also names "maximum context length" when the prompt fits but the
  // requested output cap doesn't (Buddy's default caps on a 4K model): the
  // remedy is a smaller cap, not a summary of the chat.
  for (final message in [
    "'max_tokens' or 'max_completion_tokens' is too large: 4096. This model's maximum context length is 4096 tokens and your request has 20 input tokens (4096 > 4096 - 20).",
    "This model's maximum context length is 4096 tokens. However, you requested 4096 output tokens and your prompt contains 20 input tokens, for a total of 4116 tokens. Please reduce the length of the input prompt or the number of requested output tokens.",
    "This model's maximum context length is 4096 tokens. However, you requested 4116 tokens (20 in the messages, 4096 in the completion). Please reduce the length of the messages or completion.",
  ]) {
    for (final streamed in [false, true]) {
      test(
        'vLLM output-cap refusal is no ${streamed ? 'SSE' : 'HTTP'} context overflow: $message',
        () async {
          final json = jsonEncode({
            'error': {
              'message': message,
              'type': 'BadRequestError',
              'param': 'max_tokens',
              'code': 400,
            },
          });
          final wire = _Wire([
            _Reply(
              streamed ? 'data: $json\n\n' : json,
              status: streamed ? 200 : 400,
            ),
          ]);
          final llm = await service(ProviderKind.openAiCompatible, wire);
          final events = await llm.chat(_request).toList();
          final error = events.whereType<StreamError>().single.error;
          expect(error.kind, isNot(LlmErrorKind.contextLengthExceeded));
          if (!streamed) expect(error.kind, LlmErrorKind.badRequest);
        },
      );
    }
  }

  // LLM-51 line 1: Gemini names maxOutputTokens when the Max output setting
  // is above the model's cap; a smaller cap is its remedy, as for vLLM.
  for (final message in [
    'Unable to submit request because it has a maxOutputTokens value of '
        '100000 but the supported range is from 1 (inclusive) to 65537 '
        '(exclusive). Update the value and try again.',
    'The max_output_tokens value 100000 is above the supported limit of '
        '65536 tokens.',
  ]) {
    for (final streamed in [false, true]) {
      test(
        'Gemini output-cap refusal is no ${streamed ? 'SSE' : 'HTTP'} context overflow: $message',
        () async {
          final json = jsonEncode({
            'error': {
              'code': 400,
              'message': message,
              'status': 'INVALID_ARGUMENT',
            },
          });
          final wire = _Wire([
            _Reply(
              streamed ? 'data: $json\n\n' : json,
              status: streamed ? 200 : 400,
            ),
          ]);
          final llm = await service(ProviderKind.googleGenAI, wire);
          final events = await llm.chat(_request).toList();
          final error = events.whereType<StreamError>().single.error;
          expect(error.kind, LlmErrorKind.badRequest);
          expect(error.message, message);
        },
      );
    }
  }

  test('ordinary server/network errors do not qualify for overload retry', () {
    expect(
      const LlmError(
        LlmErrorKind.server,
        'error',
        httpStatus: 500,
      ).isOverloaded,
      isFalse,
    );
    expect(
      const LlmError(LlmErrorKind.network, 'offline').isOverloaded,
      isFalse,
    );
    expect(
      const LlmError(
        LlmErrorKind.quotaExceeded,
        'quota',
        providerCode: 'insufficient_quota',
      ).isOverloaded,
      isFalse,
    );
  });
}

const _request = ChatTurnRequest(
  modelRef: 'p/m',
  messages: [
    Message(role: Role.user, parts: [TextPart('hello')]),
  ],
);

APIClient _adapter(ProviderKind kind, Dio dio) => switch (kind) {
  ProviderKind.anthropic => AnthropicAdapter(dio: dio),
  ProviderKind.googleGenAI => GoogleGenAiAdapter(dio: dio),
  _ => OpenAiAdapter(dio: dio, kind: kind),
};

String _error(ProviderKind kind) => jsonEncode({
  'error': {
    'message': 'busy',
    if (kind == ProviderKind.anthropic) 'type': 'overloaded_error',
    if (kind == ProviderKind.openai) 'code': 'overloaded',
    if (kind == ProviderKind.googleGenAI) 'status': 'UNAVAILABLE',
  },
});

String _success(ProviderKind kind) => switch (kind) {
  ProviderKind.anthropic =>
    'event: content_block_delta\ndata: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"ok"}}\n\n'
        'event: message_delta\ndata: {"type":"message_delta","delta":{"stop_reason":"end_turn"}}\n\n'
        'event: message_stop\ndata: {"type":"message_stop"}\n\n',
  ProviderKind.googleGenAI =>
    'data: {"candidates":[{"content":{"parts":[{"text":"ok"}]},"finishReason":"STOP"}]}\n\n',
  _ =>
    'data: {"choices":[{"delta":{"content":"ok"},"finish_reason":null}]}\n\n'
        'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}\n\n'
        'data: [DONE]\n\n',
};

class _Reply {
  final String body;
  final int status;
  final String? retryAfter;
  const _Reply(this.body, {this.status = 200, this.retryAfter});
}

class _Wire extends Interceptor {
  final List<_Reply> replies;
  int calls = 0;
  _Wire(this.replies);

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final reply = replies[calls++];
    final response = Response<ResponseBody>(
      requestOptions: options,
      statusCode: reply.status,
      headers: Headers.fromMap({
        if (reply.retryAfter != null) 'retry-after': [reply.retryAfter!],
      }),
      data: ResponseBody.fromBytes(utf8.encode(reply.body), reply.status),
    );
    if (reply.status >= 400) {
      handler.reject(
        DioException(
          requestOptions: options,
          response: response,
          type: DioExceptionType.badResponse,
        ),
      );
    } else {
      handler.resolve(response);
    }
  }
}
