import 'dart:convert';
import 'dart:io';

import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final previous = HttpOverrides.current;
  setUp(() => HttpOverrides.global = null);
  tearDown(() => HttpOverrides.global = previous);

  Future<Map<String, dynamic>> body(
    APIClient adapter,
    LlmRequest request,
  ) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    Map<String, dynamic>? result;
    final subscription = server.listen((incoming) async {
      result =
          jsonDecode(await utf8.decoder.bind(incoming).join())
              as Map<String, dynamic>;
      incoming.response.headers.contentType = ContentType(
        'text',
        'event-stream',
      );
      await incoming.response.close();
    });
    addTearDown(subscription.cancel);
    await adapter
        .streamChat(
          request,
          ProviderCredentials(
            apiKey: 'key',
            baseUrl: 'http://127.0.0.1:${server.port}',
          ),
          cancelToken: LlmCancelToken().dioToken,
        )
        .toList();
    return result!;
  }

  test(
    'empty omitted reply preserves both prompts in one compatible user turn',
    () async {
      final payload = await body(
        OpenAiAdapter(kind: ProviderKind.openAiCompatible),
        const LlmRequest(
          modelApiName: 'strict-template',
          messages: [
            Message(role: Role.user, parts: [TextPart('First')]),
            Message(role: Role.user, parts: [TextPart('Second')]),
          ],
        ),
      );
      expect(payload['messages'], [
        {'role': 'user', 'content': 'First\n\nSecond'},
      ]);
    },
  );

  test(
    'native OpenAI kind replays DeepSeek reasoning without changing other hosts',
    () async {
      final payload = await body(
        OpenAiAdapter(),
        const LlmRequest(
          modelApiName: 'deepseek-chat',
          messages: [
            Message(
              role: Role.assistant,
              parts: [
                ThinkingPart(thinking: 'plan'),
                TextPart('answer'),
              ],
            ),
          ],
        ),
      );
      expect((payload['messages'] as List).single['reasoning_content'], 'plan');
    },
  );

  for (final model in ['gateway/claude-fable-5-1', 'vendor.claude-mythos-5']) {
    test('$model uses adaptive thinking', () async {
      final payload = await body(
        AnthropicAdapter(),
        LlmRequest(
          modelApiName: model,
          reasoning: ReasoningEffort.low,
          messages: const [],
        ),
      );
      expect(payload['thinking'], {
        'type': 'adaptive',
        'display': 'summarized',
      });
    });
  }

  for (final pair in [
    (ReasoningEffort.minimal, 2048),
    (ReasoningEffort.low, 2048),
    (ReasoningEffort.medium, 6144),
    (ReasoningEffort.high, 6144),
    (ReasoningEffort.max, 6144),
  ]) {
    test(
      'budget mode respects ${pair.$1.name} within shared output limit',
      () async {
        final payload = await body(
          AnthropicAdapter(),
          LlmRequest(
            modelApiName: 'claude-sonnet-4',
            reasoning: pair.$1,
            maxOutputTokens: 8192,
            messages: const [],
          ),
        );
        expect(payload['thinking']['budget_tokens'], pair.$2);
        expect(payload['max_tokens'], 8192);
        expect(
          (payload['max_tokens'] as int) -
              (payload['thinking']['budget_tokens'] as int),
          greaterThanOrEqualTo(2048),
        );
      },
    );
  }

  for (final adapter in <APIClient>[
    OpenAiAdapter(),
    AnthropicAdapter(),
    GoogleGenAiAdapter(),
  ]) {
    test('${adapter.kind} classifies HTTP 413 as payload rejection', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final subscription = server.listen((incoming) async {
        await incoming.drain<void>();
        incoming.response.statusCode = 413;
        incoming.response.write('Request entity too large');
        await incoming.response.close();
      });
      addTearDown(subscription.cancel);
      final events = await adapter
          .streamChat(
            const LlmRequest(modelApiName: 'm', messages: []),
            ProviderCredentials(
              apiKey: 'key',
              baseUrl: 'http://127.0.0.1:${server.port}',
            ),
            cancelToken: LlmCancelToken().dioToken,
          )
          .toList();
      expect(
        events.whereType<StreamError>().single.error.kind,
        LlmErrorKind.badRequest,
      );
      expect(events.whereType<StreamError>().single.error.httpStatus, 413);
    });
  }

  test('Google HTTP 400 API_KEY_INVALID reports an invalid key', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final subscription = server.listen((incoming) async {
      await incoming.drain<void>();
      incoming.response.statusCode = 400;
      incoming.response.headers.contentType = ContentType.json;
      incoming.response.write(
        jsonEncode({
          'error': {'message': 'API_KEY_INVALID'},
        }),
      );
      await incoming.response.close();
    });
    addTearDown(subscription.cancel);
    final events = await GoogleGenAiAdapter()
        .streamChat(
          const LlmRequest(modelApiName: 'm', messages: []),
          ProviderCredentials(
            apiKey: 'bad-key',
            baseUrl: 'http://127.0.0.1:${server.port}',
          ),
          cancelToken: LlmCancelToken().dioToken,
        )
        .toList();
    expect(
      events.whereType<StreamError>().single.error.kind,
      LlmErrorKind.authInvalid,
    );
  });

  test(
    'title retry removes unsupported hard-off control without changing the original',
    () {
      const request = LlmRequest(
        modelApiName: 'm',
        messages: [],
        reasoningEnabled: false,
      );
      final retry = LlmService.withoutRejectedParam(
        request,
        const LlmError(
          LlmErrorKind.badRequest,
          'thinking.type.disabled is not supported for this model',
        ),
      )!;
      expect(retry.reasoningEnabled, isTrue);
      expect(request.reasoningEnabled, isFalse);
    },
  );

  test(
    'Haiku and Fable infer visible reasoning without changing cap policy',
    () {
      for (final model in ['claude-haiku-5-5', 'claude-fable-5-1']) {
        expect(ModelCapabilities.infer(model).reasoningOutput, isTrue);
      }
    },
  );
}
