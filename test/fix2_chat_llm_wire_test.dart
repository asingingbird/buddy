import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

class _ReasoningProbe extends APIClient {
  bool cancelled = false;
  bool started = false;
  @override
  ProviderKind get kind => ProviderKind.openai;
  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials creds, {
    CancelToken? cancelToken,
  }) async => const ProviderProbeResult(ok: true);
  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) {
    started = true;
    final stream = StreamController<LlmStreamEvent>();
    final timer = Timer.periodic(const Duration(seconds: 1), (_) {
      stream.add(const ReasoningDelta('thinking'));
    });
    stream.onCancel = () {
      cancelled = true;
      timer.cancel();
      // Keep cancellation completion on the test's fake clock as well.
      return Future<void>.value();
    };
    stream.add(const ReasoningDelta('first reasoning'));
    return stream.stream;
  }
}

void main() {
  testWidgets(
    'tools probe accepts first reasoning delta before the hard deadline',
    (tester) async {
      final adapter = _ReasoningProbe();
      ProbedCapabilities? result;
      Object? failure;
      unawaited(
        adapter
            .probeCapabilities(
              const ProviderCredentials(
                apiKey: 'k',
                baseUrl: 'https://unused.test',
              ),
              'thinking-model',
              only: ProbeTarget.tools,
            )
            .then<void>(
              (value) {
                result = value;
              },
              onError: (Object e) {
                failure = e;
              },
            ),
      );
      await tester.pump();
      expect(failure, isNull);
      expect(adapter.started, isTrue);
      expect(adapter.cancelled, isTrue);
      expect(result, isNotNull);
      expect(result!.tools, isTrue);
      expect(result!.probed, {ProbeTarget.tools});
      expect(adapter.cancelled, isTrue);
      await tester.pump(const Duration(seconds: 21));
      expect(failure, isNull);
    },
  );

  for (final kind in [ProviderKind.openai, ProviderKind.openAiCompatible]) {
    test(
      'folded $kind users preserve prompt and attachment order with tool ids',
      () async {
        Map<String, dynamic>? payload;
        final dio = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) {
                payload =
                    jsonDecode(options.data as String) as Map<String, dynamic>;
                handler.resolve(
                  Response(
                    requestOptions: options,
                    data: ResponseBody.fromString('', 200),
                  ),
                );
              },
            ),
          );
        await OpenAiAdapter(dio: dio, kind: kind)
            .streamChat(
              LlmRequest(
                modelApiName: 'm',
                messages: [
                  Message(
                    role: Role.user,
                    parts: [
                      const TextPart('Read PDF A'),
                      InlineFilePart(
                        Uint8List.fromList([1]),
                        'application/pdf',
                        'A.pdf',
                      ),
                    ],
                  ),
                  Message(
                    role: Role.user,
                    parts: [
                      const TextPart('Describe photo B'),
                      InlineImagePart(Uint8List.fromList([2]), 'image/png'),
                    ],
                  ),
                  const Message(
                    role: Role.assistant,
                    parts: [ToolCallPart('call-1', 'fetch', {})],
                  ),
                  const Message(
                    role: Role.tool,
                    parts: [ToolResultPart('call-1', 'result')],
                  ),
                ],
              ),
              const ProviderCredentials(
                apiKey: 'key',
                baseUrl: 'https://unused.test',
              ),
              cancelToken: CancelToken(),
            )
            .toList();
        final messages = payload!['messages'] as List;
        expect(messages, hasLength(3));
        expect(messages.first['content'], [
          {'type': 'text', 'text': 'Read PDF A'},
          {
            'type': 'file',
            'file': {
              'filename': 'A.pdf',
              'file_data': 'data:application/pdf;base64,AQ==',
            },
          },
          {'type': 'text', 'text': '\n\n'},
          {'type': 'text', 'text': 'Describe photo B'},
          {
            'type': 'image_url',
            'image_url': {'url': 'data:image/png;base64,Ag=='},
          },
        ]);
        expect(messages[1]['tool_calls'][0]['id'], 'call-1');
        expect(messages[2], {
          'role': 'tool',
          'tool_call_id': 'call-1',
          'content': 'result',
        });
      },
    );
  }

  for (final endpoint in [
    ('api.moonshot.ai', 'kimi-k3.1-pro'),
    ('api.moonshot.cn', 'kimi-k3.1-pro'),
    ('api.deepseek.com', 'claude-haiku-4-5'),
  ]) {
    test(
      '${endpoint.$1} missing catalog uses its accepted probe model',
      () async {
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
                expect(body['max_tokens'], 1);
                if (body['model'] != endpoint.$2) {
                  handler.reject(
                    DioException(
                      requestOptions: options,
                      response: Response(
                        requestOptions: options,
                        statusCode: 400,
                        data: {
                          'error': {'message': 'Unsupported model'},
                        },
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
          ProviderCredentials(
            apiKey: 'key',
            baseUrl: 'https://${endpoint.$1}/anthropic',
          ),
        );
        expect(result.ok, isTrue);
        expect(requests, hasLength(2));
        expect(requests.last.uri.path, '/anthropic/v1/messages');
      },
    );
  }

  test('MiniMax catalog avoids the Claude fallback entirely', () async {
    final requests = <RequestOptions>[];
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options);
            expect(options.method, 'GET');
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'data': [
                    {'id': 'MiniMax-M2.5'},
                  ],
                  'has_more': false,
                },
              ),
            );
          },
        ),
      );
    final result = await AnthropicAdapter(dio: dio).probe(
      const ProviderCredentials(
        apiKey: 'key',
        baseUrl: 'https://api.minimax.io/anthropic',
      ),
    );
    expect(result.ok, isTrue);
    expect(result.models, ['MiniMax-M2.5']);
    expect(requests.single.uri.path, '/anthropic/v1/models');
  });
}
