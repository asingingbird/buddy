import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

const credentials = ProviderCredentials(
  apiKey: 'key',
  baseUrl: 'https://api.example/v1/',
);
const completed =
    'data: {"type":"response.completed","response":{"id":"r","status":"completed","output":[],"usage":{"input_tokens":3,"output_tokens":2}}}\n\n';

void main() {
  for (final scenario in [
    (ProviderKind.openai, 'gpt-6.1-sol', '/v1/responses'),
    (ProviderKind.openai, 'gateway/gpt-7-sol', '/v1/responses'),
    (ProviderKind.openAiCompatible, 'gpt-6.1-sol', '/v1/chat/completions'),
    (ProviderKind.openai, 'gpt-5.4', '/v1/chat/completions'),
    (ProviderKind.openai, 'deepseek-chat', '/v1/chat/completions'),
  ]) {
    test('${scenario.$1} ${scenario.$2} selects ${scenario.$3}', () async {
      late RequestOptions wire;
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              wire = options;
              handler.resolve(
                Response<ResponseBody>(
                  requestOptions: options,
                  data: ResponseBody.fromString(
                    scenario.$3.endsWith('/responses')
                        ? completed
                        : 'data: [DONE]\n\n',
                    200,
                  ),
                ),
              );
            },
          ),
        );
      await OpenAiAdapter(dio: dio, kind: scenario.$1)
          .streamChat(
            LlmRequest(
              modelApiName: scenario.$2,
              messages: const [
                Message(role: Role.user, parts: [TextPart('hi')]),
              ],
              reasoning: ReasoningEffort.minimal,
              maxOutputTokens: 128,
              temperature: 0.2,
            ),
            credentials,
            cancelToken: CancelToken(),
          )
          .toList();
      expect(wire.uri.path, scenario.$3);
      final body = jsonDecode(wire.data as String) as Map<String, dynamic>;
      if (scenario.$3.endsWith('/responses')) {
        expect(body['reasoning']['effort'], 'low');
        expect(body['max_output_tokens'], 128);
        expect(body['store'], false);
        expect(body['include'], contains('reasoning.encrypted_content'));
        expect(body.containsKey('messages'), false);
        expect(body.containsKey('temperature'), false);
      } else {
        expect(body.containsKey('messages'), true);
        expect(body.containsKey('input'), false);
      }
    });
  }

  test(
    'native probes send real tiers and connection still uses models',
    () async {
      final bodies = <Map<String, dynamic>>[];
      final paths = <String>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              paths.add(options.uri.path);
              if (options.method == 'GET') {
                handler.resolve(
                  Response<Map<String, dynamic>>(
                    requestOptions: options,
                    data: {
                      'data': [
                        {'id': 'gpt-6.1-sol'},
                      ],
                    },
                  ),
                );
              } else {
                bodies.add(
                  jsonDecode(options.data as String) as Map<String, dynamic>,
                );
                handler.resolve(
                  Response<ResponseBody>(
                    requestOptions: options,
                    data: ResponseBody.fromString(completed, 200),
                  ),
                );
              }
            },
          ),
        );
      final adapter = OpenAiAdapter(dio: dio);
      expect((await adapter.probe(credentials)).ok, true);
      final result = await adapter.probeReasoningLevels(
        credentials,
        'gpt-6.1-sol',
      );
      expect(paths.first, '/v1/models');
      expect(bodies.map((body) => body['reasoning']['effort']), [
        'low',
        'medium',
        'high',
        'xhigh',
        'max',
      ]);
      expect(result!.unsupported, contains(ReasoningEffort.minimal));
      expect(
        result.supported,
        containsAll([ReasoningEffort.xhigh, ReasoningEffort.max]),
      );
      expect(paths.skip(1), everyElement('/v1/responses'));
    },
  );

  test(
    'sampling capability probes none mode rather than an omitted field',
    () async {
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
      final adapter = OpenAiAdapter(dio: dio);
      final result = await adapter.probeCapabilities(
        credentials,
        'gpt-5.4',
        only: ProbeTarget.temperature,
      );
      expect(result.temperature, true);
      expect(body!['reasoning_effort'], 'none');
      expect(body!['temperature'], 0.5);
      body = null;
      final mandatory = await adapter.probeCapabilities(
        credentials,
        'gpt-6.1-sol',
        only: ProbeTarget.temperature,
      );
      expect(mandatory.temperature, false);
      expect(body, isNull);
    },
  );

  test('Responses cancellation after headers stays typed control flow', () async {
    final token = CancelToken();
    final stream = StreamController<Uint8List>();
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.resolve(
              Response<ResponseBody>(
                requestOptions: options,
                data: ResponseBody(stream.stream, 200),
              ),
            );
          },
        ),
      );
    final events = <LlmStreamEvent>[];
    final started = Completer<void>();
    final future = OpenAiAdapter(dio: dio)
        .streamChat(
          const LlmRequest(modelApiName: 'gpt-6.1-sol', messages: []),
          credentials,
          cancelToken: token,
        )
        .forEach((event) {
          events.add(event);
          if (event is TextDelta) started.complete();
        });
    stream.add(
      Uint8List.fromList(
        utf8.encode(
          'data: {"type":"response.output_text.delta","item_id":"msg","delta":"partial"}\n\n',
        ),
      ),
    );
    await started.future;
    token.cancel();
    await future;
    await stream.close();
    expect(
      events.whereType<StreamError>().single.error.kind,
      LlmErrorKind.cancelled,
    );
    expect(events.whereType<StreamDone>(), isEmpty);
  });
}
