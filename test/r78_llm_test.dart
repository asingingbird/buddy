import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/anthropic/anthropic_mapper.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/services/llm/openai/openai_mapper.dart';
import 'package:buddy/services/llm/sse_parser.dart';
import 'package:buddy/services/search/search_backend.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// A loopback server that answers every request with [status] and [body]
/// (SSE when [sse]); a held SSE reply writes [body] and never closes.
Future<HttpServer> _serve(
  int status,
  String body, {
  bool sse = false,
  bool hold = false,
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((request) async {
    await request.drain<void>();
    request.response.statusCode = status;
    // A held reply must reach the client now, not when it closes.
    request.response.bufferOutput = !hold;
    request.response.headers.contentType = sse
        ? ContentType('text', 'event-stream')
        : ContentType.json;
    request.response.write(body);
    await request.response.flush();
    if (!hold) await request.response.close();
  });
  return server;
}

ProviderCredentials _creds(HttpServer server) => ProviderCredentials(
  apiKey: 'key',
  baseUrl: 'http://127.0.0.1:${server.port}',
);

const _request = LlmRequest(
  modelApiName: 'm',
  messages: [
    Message(role: Role.user, parts: [TextPart('hi')]),
  ],
);

/// Streams [adapter]'s reply and presses Stop after the first text arrives.
Future<List<LlmStreamEvent>> _stopAfterFirstText(
  APIClient adapter,
  ProviderCredentials creds,
) async {
  final token = CancelToken();
  final events = <LlmStreamEvent>[];
  await for (final event in adapter.streamChat(
    _request,
    creds,
    cancelToken: token,
  )) {
    events.add(event);
    if (event is TextDelta) token.cancel();
  }
  return events;
}

Future<LlmError> _firstError(APIClient adapter, HttpServer server) async {
  final events = await adapter
      .streamChat(_request, _creds(server), cancelToken: CancelToken())
      .toList();
  return events.whereType<StreamError>().single.error;
}

String _sseLines(List<Object> frames) =>
    '${frames.map((f) => 'data: ${jsonEncode(f)}\n\n').join()}data: [DONE]\n\n';

class _StubSearch implements HttpClientAdapter {
  _StubSearch(this.body);
  final String body;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? stream,
    Future<void>? cancel,
  ) async => ResponseBody.fromString(
    body,
    200,
    headers: {
      Headers.contentTypeHeader: [
        body.startsWith('event:') ? 'text/event-stream' : 'application/json',
      ],
    },
  );
  @override
  void close({bool force = false}) {}
}

bool _hasLoneSurrogate(String s) {
  for (var i = 0; i < s.length; i++) {
    final u = s.codeUnitAt(i);
    if (u >= 0xD800 && u <= 0xDBFF) {
      if (i + 1 >= s.length) return true;
      final next = s.codeUnitAt(i + 1);
      if (next < 0xDC00 || next > 0xDFFF) return true;
      i++;
    } else if (u >= 0xDC00 && u <= 0xDFFF) {
      return true;
    }
  }
  return false;
}

Dio _dioReplying(int status, Object body) => Dio()
  ..interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) => handler.reject(
        DioException(
          requestOptions: options,
          response: Response<dynamic>(
            requestOptions: options,
            statusCode: status,
            data: body,
          ),
          type: DioExceptionType.badResponse,
        ),
        true,
      ),
    ),
  );

void main() {
  final previousHttp = HttpOverrides.current;
  setUp(() => HttpOverrides.global = null);
  tearDown(() => HttpOverrides.global = previousHttp);
  final en = lookupAppLocalizations(const Locale('en'));

  group('LLM-41: Stop once the stream is open reads as cancelled', () {
    test('Anthropic', () async {
      final server = await _serve(
        200,
        'event: content_block_delta\n'
        'data: {"type":"content_block_delta","index":0,'
        '"delta":{"type":"text_delta","text":"Hello"}}\n\n',
        sse: true,
        hold: true,
      );
      final events = await _stopAfterFirstText(
        AnthropicAdapter(),
        _creds(server),
      );
      expect(events.whereType<TextDelta>().single.text, 'Hello');
      expect(
        events.whereType<StreamError>().single.error.kind,
        LlmErrorKind.cancelled,
      );
    });

    test('Gemini', () async {
      final server = await _serve(
        200,
        'data: {"candidates":[{"content":{"parts":[{"text":"Hello"}]}}]}\n\n',
        sse: true,
        hold: true,
      );
      final events = await _stopAfterFirstText(
        GoogleGenAiAdapter(),
        _creds(server),
      );
      expect(events.whereType<TextDelta>().single.text, 'Hello');
      expect(
        events.whereType<StreamError>().single.error.kind,
        LlmErrorKind.cancelled,
      );
    });
  });

  group('LLM-42: out-of-credit errors read as quota, never retried', () {
    for (final (name, code) in [
      ('credit_balance_exhausted', 'credit_balance_exhausted'),
      ('insufficient_quota', 'insufficient_quota'),
    ]) {
      test('OpenAI 429 $name', () async {
        final server = await _serve(
          429,
          jsonEncode({
            'error': {
              'message': 'You exceeded your current quota.',
              'type': 'insufficient_quota',
              'code': code,
            },
          }),
        );
        final error = await _firstError(OpenAiAdapter(), server);
        expect(error.kind, LlmErrorKind.quotaExceeded);
        expect(error.isOverloaded, isFalse);
        expect(
          describeError(en, error, context: ErrorContext.chat),
          en.errorQuota,
        );
      });
    }

    test('an OpenAI throttling 429 still reads as a rate limit', () async {
      final server = await _serve(
        429,
        jsonEncode({
          'error': {
            'message': 'Rate limit reached.',
            'type': 'requests',
            'code': 'rate_limit_exceeded',
          },
        }),
      );
      final error = await _firstError(OpenAiAdapter(), server);
      expect(error.kind, LlmErrorKind.rateLimited);
      expect(error.isOverloaded, isTrue);
    });

    test('DeepSeek 402 Insufficient Balance', () async {
      final server = await _serve(
        402,
        jsonEncode({
          'error': {'message': 'Insufficient Balance', 'type': 'unknown_error'},
        }),
      );
      final error = await _firstError(
        OpenAiAdapter(kind: ProviderKind.openAiCompatible),
        server,
      );
      expect(error.kind, LlmErrorKind.quotaExceeded);
      expect(
        describeError(en, error, context: ErrorContext.chat),
        en.errorQuota,
      );
    });

    test('Anthropic 402 billing_error', () async {
      final server = await _serve(
        402,
        jsonEncode({
          'type': 'error',
          'error': {
            'type': 'billing_error',
            'message': 'Your credit balance is too low.',
          },
        }),
      );
      final error = await _firstError(AnthropicAdapter(), server);
      expect(error.kind, LlmErrorKind.quotaExceeded);
      expect(
        describeError(en, error, context: ErrorContext.chat),
        en.errorQuota,
      );
    });

    test('Anthropic in-stream billing_error frame', () async {
      final events = await mapAnthropicSse(
        parseAnthropicSse(
          Stream.value(
            'event: error\n'
            'data: {"type":"error","error":{"type":"billing_error",'
            '"message":"Your credit balance is too low."}}\n\n',
          ),
        ),
      ).toList();
      expect(
        events.whereType<StreamError>().single.error.kind,
        LlmErrorKind.quotaExceeded,
      );
    });

    test('an in-stream OpenAI billing code reads as quota', () async {
      final events = await mapOpenAiSse(
        Stream.value(
          jsonEncode({
            'error': {
              'message': 'You exceeded your current quota.',
              'type': 'insufficient_quota',
              'code': 'organization_spend_limit_exceeded',
            },
          }),
        ),
      ).toList();
      expect(
        events.whereType<StreamError>().single.error.kind,
        LlmErrorKind.quotaExceeded,
      );
    });
  });

  test(
    'LLM-43: Mistral reasoning chunk lists keep text and thinking',
    () async {
      final events = await mapOpenAiSse(
        parseSseData(
          Stream.value(
            _sseLines([
              {
                'choices': [
                  {
                    'delta': {
                      'content': [
                        {
                          'type': 'thinking',
                          'thinking': [
                            {'type': 'text', 'text': 'Six times seven.'},
                          ],
                        },
                      ],
                    },
                  },
                ],
              },
              {
                'choices': [
                  {
                    'delta': {
                      'content': [
                        {
                          'type': 'thinking',
                          'thinking': [
                            {'type': 'text', 'text': ' Done.'},
                          ],
                        },
                        {'type': 'text', 'text': 'The answer'},
                      ],
                    },
                  },
                ],
              },
              {
                'choices': [
                  {
                    'delta': {'content': ' is 42.'},
                    'finish_reason': 'stop',
                  },
                ],
              },
            ]),
          ),
        ),
      ).toList();
      expect(
        events.whereType<TextDelta>().map((e) => e.text).join(),
        'The answer is 42.',
      );
      expect(
        events.whereType<ReasoningDelta>().map((e) => e.text).join(),
        'Six times seven. Done.',
      );
    },
  );

  group('LLM-44 line 1: search snippets keep whole emoji', () {
    final long = '${'a' * 1199}\u{1F600}${'b' * 50}';

    test('Exa', () async {
      final text = 'Title: t\nURL: https://u.example\n$long';
      final body =
          'event: message\ndata: ${jsonEncode({
            'jsonrpc': '2.0',
            'id': 1,
            'result': {
              'content': [
                {'type': 'text', 'text': text},
              ],
            },
          })}\n\n';
      final backend = ExaSearchBackend(
        dio: Dio()..httpClientAdapter = _StubSearch(body),
      );
      final r = await backend.search(const SearchQuery('q'), apiKey: '');
      final snippet = r.results.single.snippet;
      expect(_hasLoneSurrogate(snippet), isFalse);
      expect(snippet, '${'a' * 1199}…');
    });

    test('Parallel', () async {
      final body = jsonEncode({
        'jsonrpc': '2.0',
        'id': 2,
        'result': {
          'structuredContent': {
            'results': [
              {
                'url': 'https://u.example',
                'title': 't',
                'excerpts': [long],
              },
            ],
          },
        },
      });
      final backend = ParallelSearchBackend(
        dio: Dio()..httpClientAdapter = _StubSearch(body),
      );
      final r = await backend.search(const SearchQuery('q'), apiKey: '');
      final snippet = r.results.single.snippet;
      expect(_hasLoneSurrogate(snippet), isFalse);
      expect(snippet, '${'a' * 1199}…');
    });
  });

  group('LLM-44 line 2: a short error page with edge whitespace', () {
    const nginx404 =
        '<html>\r\n<head><title>404 Not Found</title></head>\r\n<body>\r\n'
        '<center><h1>404 Not Found</h1></center>\r\n<hr><center>nginx</center>\r\n'
        '</body>\r\n</html>\r\n';
    const creds = ProviderCredentials(apiKey: 'k', baseUrl: 'https://x');

    test('OpenAI image-edit probe returns and notes the page', () async {
      final adapter = OpenAiAdapter(
        kind: ProviderKind.openAiCompatible,
        dio: _dioReplying(404, nginx404),
      );
      await adapter.probeImageEdit(creds, 'm', imageGen: false);
      // The probe lowercases the body before noting it.
      expect(adapter.lastProbeNote, contains('404 not found'));
    });

    test('Gemini image-modality probe returns and notes the message', () async {
      final adapter = GoogleGenAiAdapter(
        dio: _dioReplying(
          400,
          jsonEncode({
            'error': {
              'code': 400,
              'message': 'Image output is not available here.\n',
              'status': 'FAILED_PRECONDITION',
            },
          }),
        ),
      );
      await adapter.probeImageGen(creds, 'gemini-x');
      expect(adapter.lastProbeNote, contains('Image output is not available'));
    });

    test(
      'LLM-44 line 5: OpenAI notes a CRLF page on one line, no CR',
      () async {
        final adapter = OpenAiAdapter(
          kind: ProviderKind.openAiCompatible,
          dio: _dioReplying(404, nginx404),
        );
        await adapter.probeImageEdit(creds, 'm', imageGen: false);
        final note = adapter.lastProbeNote!;
        expect(note, isNot(contains('\r')));
        expect(note, contains('<html> <head>'));
      },
    );

    test('LLM-44 line 5: Gemini notes a CRLF message on one line', () async {
      final adapter = GoogleGenAiAdapter(
        dio: _dioReplying(
          400,
          jsonEncode({
            'error': {
              'code': 400,
              'message': 'Image output is not available.\r\nTry text.\r\n',
              'status': 'FAILED_PRECONDITION',
            },
          }),
        ),
      );
      await adapter.probeImageGen(creds, 'gemini-x');
      expect(adapter.lastProbeNote, endsWith('not available. Try text.'));
    });
  });

  group('LLM-44 line 3: a missing model reads as a request to check', () {
    test('OpenAI 404 model_not_found', () async {
      final server = await _serve(
        404,
        jsonEncode({
          'error': {
            'message': 'The model `gpt-x` does not exist.',
            'type': 'invalid_request_error',
            'code': 'model_not_found',
          },
        }),
      );
      final error = await _firstError(OpenAiAdapter(), server);
      expect(
        describeError(en, error, context: ErrorContext.chat),
        en.errorBadRequest,
      );
    });

    test('Gemini 404 NOT_FOUND', () async {
      final server = await _serve(
        404,
        jsonEncode({
          'error': {
            'code': 404,
            'message': 'models/gemini-x is not found for API version v1beta.',
            'status': 'NOT_FOUND',
          },
        }),
      );
      final error = await _firstError(GoogleGenAiAdapter(), server);
      expect(
        describeError(en, error, context: ErrorContext.chat),
        en.errorBadRequest,
      );
    });
  });

  test('LLM-44 line 4: one long SSE line splits in linear time', () async {
    // Scaling, not a wall-clock budget, so a slow or busy machine can't fail
    // it: 8× the line in the same 16 KiB chunks takes about 8× the work when
    // splitting is linear, and about 64× when each chunk re-copies and
    // re-scans the whole line so far (eece8b2: 1 MiB 65 ms, 8 MiB 3.6 s).
    List<String> chunksOf(int mib) {
      const chunk = 16 * 1024;
      final line = 'data: ${'x' * (mib * 1024 * 1024)}\n\n';
      return [
        for (var i = 0; i < line.length; i += chunk)
          line.substring(i, i + chunk > line.length ? line.length : i + chunk),
      ];
    }

    // The fastest of three runs, so a pause in one run doesn't count.
    Future<int> work(Future<void> Function() run) async {
      var best = 1 << 62;
      for (var i = 0; i < 3; i++) {
        final watch = Stopwatch()..start();
        await run();
        if (watch.elapsedMicroseconds < best) best = watch.elapsedMicroseconds;
      }
      return best < 1 ? 1 : best;
    }

    final small = chunksOf(1);
    final large = chunksOf(8);
    late List<String> payloads;
    Future<void> sse(List<String> chunks) async =>
        payloads = await parseSseData(Stream.fromIterable(chunks)).toList();
    // Not JSON, so no frame: this measures the line splitting.
    Future<void> anthropic(List<String> chunks) =>
        parseAnthropicSse(Stream.fromIterable(chunks)).drain<void>();

    final sseRatio =
        await work(() => sse(large)) / await work(() => sse(small));
    // The last run was the 1 MiB line: one whole payload.
    expect(payloads.single.length, 1024 * 1024);
    final anthropicRatio =
        await work(() => anthropic(large)) / await work(() => anthropic(small));
    expect(sseRatio, lessThan(24), reason: 'parseSseData 8×: $sseRatio×');
    expect(
      anthropicRatio,
      lessThan(24),
      reason: 'parseAnthropicSse 8×: $anthropicRatio×',
    );
  });

  test('LLM-44 line 4: lines keep their content across any chunking', () {
    final buffer = SseLineBuffer();
    final lines = [
      ...buffer.add('da'),
      ...buffer.add('ta: a\r\n\ndata: '),
      ...buffer.add('b'),
      ...buffer.add('c\n'),
    ];
    expect(lines, ['data: a\r', '', 'data: bc']);
    expect(buffer.add('tail'), isEmpty);
    expect(buffer.close(), 'tail');
    expect(buffer.close(), '');
  });
}
