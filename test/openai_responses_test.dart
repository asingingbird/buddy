import 'dart:convert';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/services/llm/openai/openai_responses_encoder.dart';
import 'package:buddy/services/llm/openai/openai_responses_mapper.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

// Synthetic official-protocol fixtures, not live gateway evidence.
const _reasoning = <String, dynamic>{
  'type': 'reasoning',
  'id': 'rs_1',
  'summary': [
    {'type': 'summary_text', 'text': 'Check the label.'},
  ],
  'encrypted_content': 'opaque-final-encrypted-reasoning',
  'status': 'completed',
};
const _function = <String, dynamic>{
  'type': 'function_call',
  'id': 'fc_1',
  'call_id': 'call_1',
  'name': 'lookup',
  'arguments': '{"label":"BALCONY-42"}',
  'status': 'completed',
};
const _tool = ToolSpec(
  name: 'lookup',
  description: 'Look up a label.',
  parameters: {
    'type': 'object',
    'properties': {
      'label': {'type': 'string'},
    },
  },
);

Map<String, dynamic> _terminal({
  String status = 'completed',
  List<Map<String, dynamic>> output = const [],
  Map<String, dynamic>? error,
  Map<String, dynamic>? incomplete,
}) => {
  'type': 'response.$status',
  'response': {
    'id': 'resp_1',
    'status': status,
    'output': output,
    'usage': {'input_tokens': 17, 'output_tokens': 9},
    'error': ?error,
    'incomplete_details': ?incomplete,
  },
};

List<Map<String, dynamic>> _toolFrames() => [
  {
    'type': 'response.output_item.added',
    'output_index': 0,
    'item': {
      ..._reasoning,
      'encrypted_content': 'provisional',
      'status': 'in_progress',
      'summary': <Map<String, dynamic>>[],
    },
  },
  {
    'type': 'response.reasoning_summary_text.delta',
    'item_id': 'rs_1',
    'summary_index': 0,
    'delta': 'Check the ',
  },
  {
    'type': 'response.reasoning_summary_text.done',
    'item_id': 'rs_1',
    'summary_index': 0,
    'text': 'Check the label.',
  },
  {'type': 'response.output_item.done', 'output_index': 0, 'item': _reasoning},
  {
    'type': 'response.output_item.added',
    'output_index': 1,
    'item': {..._function, 'arguments': '', 'status': 'in_progress'},
  },
  {
    'type': 'response.function_call_arguments.delta',
    'output_index': 1,
    'item_id': 'fc_1',
    'delta': '{"label":',
  },
  {
    'type': 'response.function_call_arguments.delta',
    'output_index': 1,
    'item_id': 'fc_1',
    'delta': '"BALCONY-42"}',
  },
  {
    'type': 'response.function_call_arguments.done',
    'output_index': 1,
    'item_id': 'fc_1',
    'arguments': _function['arguments'],
  },
  {'type': 'response.output_item.done', 'output_index': 1, 'item': _function},
  _terminal(output: [_reasoning, _function]),
];

Future<List<LlmStreamEvent>> _events(List<Map<String, dynamic>> frames) =>
    mapOpenAiResponsesSse(Stream.fromIterable(frames.map(jsonEncode))).toList();

Map<String, dynamic> _body(
  LlmRequest request, {
  ReasoningEffort? effort,
  bool sampling = true,
}) => buildOpenAiResponsesBody(
  request,
  effectiveReasoning: effort,
  temperatureAllowed: sampling,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'REG95 assistant replay uses output_text and preserves refusals and phase',
    () async {
      const output = <String, dynamic>{
        'type': 'message',
        'id': 'msg_refusal',
        'role': 'assistant',
        'status': 'completed',
        'phase': 'final_answer',
        'content': [
          {'type': 'refusal', 'refusal': 'Cannot help.'},
        ],
      };
      final events = await _events([
        _terminal(output: [output]),
      ]);
      expect(events.whereType<OpenAiOutputDone>().single.items, [output]);
      final body = _body(
        const LlmRequest(
          modelApiName: 'gpt-6.1-sol',
          messages: [
            Message(role: Role.user, parts: [TextPart('first')]),
            Message(role: Role.assistant, parts: [TextPart('answer')]),
            Message(
              role: Role.assistant,
              parts: [TextPart('Cannot help.', responsesItem: output)],
            ),
            Message(role: Role.user, parts: [TextPart('second')]),
          ],
        ),
      );
      final input = body['input'] as List;
      expect(input[1]['content'], [
        {'type': 'output_text', 'text': 'answer'},
      ]);
      expect(input[2], output);
      final version = StoredMessageVersion.fromJson(
        jsonDecode(
              jsonEncode(
                const StoredMessageVersion(
                  text: 'Cannot help.',
                  openAiMessages: [output],
                ).toJson(),
              ),
            )
            as Map<String, dynamic>,
      );
      expect(version.openAiMessages, [output]);
    },
  );
  group('Responses encoder', () {
    test(
      'flat tools, native tuning, and forced stateless reasoning replay',
      () {
        final body = _body(
          const LlmRequest(
            modelApiName: 'gpt-6.1-sol',
            messages: [
              Message(role: Role.user, parts: [TextPart('look up')]),
            ],
            tools: [_tool],
            temperature: 0.2,
            maxOutputTokens: 128,
            toolCallsAllowed: false,
            options: ProviderOptions(
              raw: {
                'store': true,
                'include': <String>[],
                'previous_response_id': 'stored_response',
              },
            ),
          ),
          effort: ReasoningEffort.max,
          sampling: false,
        );
        expect(body['model'], 'gpt-6.1-sol');
        expect(body['stream'], isTrue);
        expect(body['store'], isFalse);
        expect(body['include'], ['reasoning.encrypted_content']);
        expect(body.containsKey('previous_response_id'), isFalse);
        expect(body.containsKey('messages'), isFalse);
        expect(body.containsKey('temperature'), isFalse);
        expect(body['max_output_tokens'], 128);
        expect(body['reasoning'], {'effort': 'max', 'summary': 'auto'});
        expect(body['tool_choice'], 'none');
        final tool = (body['tools'] as List).single as Map;
        expect(tool['name'], 'lookup');
        expect(tool['strict'], isFalse);
        expect(tool.containsKey('function'), isFalse);
      },
    );

    test('temperature allowed, default effort and mandatory reasoning off', () {
      final enabled = _body(
        const LlmRequest(
          modelApiName: 'gpt-6.1-terra',
          messages: [],
          temperature: 0.4,
        ),
      );
      expect(enabled['temperature'], 0.4);
      expect(enabled['reasoning'], {'summary': 'auto'});
      for (final model in ['gpt-6-astra', 'gpt-6.1-sol', 'gpt-6.1-terra']) {
        final body = _body(
          LlmRequest(
            modelApiName: model,
            messages: const [],
            reasoningEnabled: false,
          ),
        );
        expect(body['reasoning'], {
          'effort': model.endsWith('terra') ? 'none' : 'low',
        });
      }
    });

    test('a request whose summary was refused asks for none (LLM-55)', () {
      final body = _body(
        const LlmRequest(
          modelApiName: 'gpt-6.2-astra',
          messages: [],
          reasoningSummary: false,
        ),
        effort: ReasoningEffort.medium,
      );
      expect(body['reasoning'], {'effort': 'medium'});
      final auto = _body(
        const LlmRequest(
          modelApiName: 'gpt-6.2-astra',
          messages: [],
          reasoningSummary: false,
        ),
      );
      expect(auto.containsKey('reasoning'), isFalse);
    });

    test('input preserves message/media position and text/PDF file bytes', () {
      final body = _body(
        const LlmRequest(
          modelApiName: 'gpt-6.1-terra',
          messages: [
            Message(role: Role.system, parts: [TextPart('instructions')]),
            Message(
              role: Role.user,
              parts: [
                TextPart('before'),
                InlineImagePart([1, 2], 'image/png'),
                TextPart('middle'),
                InlineFilePart([3, 4], 'application/pdf', 'a.pdf'),
                InlineFilePart([5, 6], 'text/plain', 'notes.txt'),
                TextPart('after'),
              ],
            ),
          ],
        ),
      );
      final input = body['input'] as List;
      expect(input.first['role'], 'system');
      final content = input.last['content'] as List;
      expect(content.map((p) => p['type']), [
        'input_text',
        'input_image',
        'input_text',
        'input_file',
        'input_file',
        'input_text',
      ]);
      expect(content[1]['image_url'], 'data:image/png;base64,AQI=');
      expect(content[3], {
        'type': 'input_file',
        'filename': 'a.pdf',
        'file_data': 'data:application/pdf;base64,AwQ=',
      });
      expect(content[4]['file_data'], 'data:text/plain;base64,BQY=');
    });

    test(
      'reasoning, function call item ID and result call ID replay intact',
      () {
        final body = _body(
          const LlmRequest(
            modelApiName: 'gpt-6.1-sol',
            messages: [
              Message(
                role: Role.assistant,
                parts: [
                  OpenAiReasoningPart(_reasoning),
                  TextPart('Looking up.'),
                  ToolCallPart('call_1', 'lookup', {
                    'label': 'BALCONY-42',
                  }, responseItemId: 'fc_1'),
                ],
              ),
              Message(
                role: Role.tool,
                parts: [ToolResultPart('call_1', 'found')],
              ),
            ],
          ),
        );
        final input = body['input'] as List;
        expect(input.first, _reasoning);
        expect(input[2], {
          'type': 'function_call',
          'id': 'fc_1',
          'call_id': 'call_1',
          'name': 'lookup',
          'arguments': '{"label":"BALCONY-42"}',
        });
        expect(input.last, {
          'type': 'function_call_output',
          'call_id': 'call_1',
          'output': 'found',
        });
      },
    );

    for (final part in <ContentPart>[
      const InlineAudioPart([1], 'audio/wav'),
      const InlineFilePart([1], 'video/mp4', 'clip.mp4'),
      const InlineFilePart([1], 'application/zip', 'archive.zip'),
      const InlineImagePart([1], 'image/svg+xml'),
      const ImagePart('unresolved'),
      const FilePart('unresolved', 'application/pdf', 'x.pdf'),
    ]) {
      test('unsupported/unresolved media ${part.runtimeType} is explicit', () {
        expect(
          () => _body(
            LlmRequest(
              modelApiName: 'gpt-6.1-terra',
              messages: [
                Message(role: Role.user, parts: [part]),
              ],
            ),
          ),
          throwsA(
            isA<LlmError>().having(
              (e) => e.kind,
              'kind',
              LlmErrorKind.badRequest,
            ),
          ),
        );
      });
    }
  });

  group('Responses stream mapper', () {
    test('tool deltas, final encrypted reasoning, usage and status', () async {
      final events = await _events(_toolFrames());
      expect(events.whereType<OpenAiReasoningDone>().single.item, _reasoning);
      expect(
        events.whereType<ReasoningDelta>().map((e) => e.text).join(),
        'Check the label.',
      );
      final start = events.whereType<ToolCallStart>().single;
      expect(start.id, 'call_1');
      expect(start.responseItemId, 'fc_1');
      expect(
        events.whereType<ToolCallArgsDelta>().map((e) => e.jsonChunk).join(),
        _function['arguments'],
      );
      expect(events.whereType<ToolCallEnd>().single.id, 'call_1');
      final usage = events.whereType<UsageReport>().single;
      expect(usage.promptTokens, 17);
      expect(usage.completionTokens, 9);
      final done = events.whereType<StreamDone>().single;
      expect(done.reason, FinishReason.toolCalls);
      expect(done.responseId, 'resp_1');
      expect(done.responseStatus, 'completed');
    });

    test('parallel calls buffer early arguments and never mix IDs', () async {
      final second = {
        ..._function,
        'id': 'fc_2',
        'call_id': 'call_2',
        'arguments': '{"label":"ORBIT-73"}',
      };
      final events = await _events([
        {
          'type': 'response.function_call_arguments.delta',
          'item_id': 'fc_2',
          'delta': '{"label":',
        },
        {
          'type': 'response.output_item.added',
          'item': {..._function, 'arguments': ''},
        },
        {
          'type': 'response.output_item.added',
          'item': {...second, 'arguments': ''},
        },
        {
          'type': 'response.function_call_arguments.delta',
          'item_id': 'fc_1',
          'delta': _function['arguments'],
        },
        {
          'type': 'response.function_call_arguments.delta',
          'item_id': 'fc_2',
          'delta': '"ORBIT-73"}',
        },
        _terminal(output: [_function, second]),
      ]);
      expect(events.whereType<ToolCallStart>().map((e) => e.id), [
        'call_1',
        'call_2',
      ]);
      for (final id in ['call_1', 'call_2']) {
        final args = events
            .whereType<ToolCallArgsDelta>()
            .where((e) => e.id == id)
            .map((e) => e.jsonChunk)
            .join();
        expect(
          jsonDecode(args)['label'],
          id == 'call_1' ? 'BALCONY-42' : 'ORBIT-73',
        );
      }
      expect(events.whereType<ToolCallEnd>(), hasLength(2));
    });

    test('text/refusal snapshots do not duplicate streamed deltas', () async {
      final events = await _events([
        {
          'type': 'response.output_text.delta',
          'item_id': 'msg_1',
          'content_index': 0,
          'delta': 'Hello',
        },
        {
          'type': 'response.output_text.done',
          'item_id': 'msg_1',
          'content_index': 0,
          'text': 'Hello world',
        },
        {
          'type': 'response.refusal.delta',
          'item_id': 'msg_1',
          'content_index': 1,
          'delta': 'Cannot ',
        },
        {
          'type': 'response.refusal.done',
          'item_id': 'msg_1',
          'content_index': 1,
          'refusal': 'Cannot help.',
        },
        _terminal(
          output: [
            {
              'type': 'message',
              'id': 'msg_1',
              'role': 'assistant',
              'content': [
                {'type': 'output_text', 'text': 'Hello world'},
                {'type': 'refusal', 'refusal': 'Cannot help.'},
              ],
            },
          ],
        ),
      ]);
      expect(
        events.whereType<TextDelta>().map((e) => e.text).join(),
        'Hello worldCannot help.',
      );
      expect(
        events.whereType<StreamDone>().single.reason,
        FinishReason.contentFilter,
      );
    });

    for (final reason in [
      'max_output_tokens',
      'max_messages',
      'content_filter',
      'steered',
    ]) {
      test(
        'incomplete $reason retains details and never maps to stop',
        () async {
          final events = await _events([
            _terminal(status: 'incomplete', incomplete: {'reason': reason}),
          ]);
          final done = events.whereType<StreamDone>().single;
          expect(
            done.reason,
            reason == 'content_filter'
                ? FinishReason.contentFilter
                : reason == 'steered'
                ? FinishReason.unknown
                : FinishReason.length,
          );
          expect(done.responseStatus, 'incomplete');
          expect(done.incompleteDetails, {'reason': reason});
        },
      );
    }

    for (final frame in <Map<String, dynamic>>[
      {
        'type': 'error',
        'code': 'invalid_request_error',
        'message': 'Invalid effort',
      },
      {
        'error': {'code': 'server_error', 'message': 'failed'},
      },
      _terminal(
        status: 'failed',
        error: {'code': 'server_error', 'message': 'failed'},
      ),
      {..._terminal(status: 'failed'), 'type': 'response.completed'},
      {'type': 'response.completed'},
    ]) {
      test(
        'failure ${frame['type']} is typed error, not normal completion',
        () async {
          final events = await _events([frame]);
          expect(events.whereType<StreamError>(), hasLength(1));
          expect(
            events.whereType<StreamDone>().single.reason,
            FinishReason.error,
          );
        },
      );
    }

    for (final frames in <List<String>>[
      [],
      ['[DONE]'],
      ['not json', '[]', 'null'],
      [
        jsonEncode({
          'type': 'response.output_text.delta',
          'item_id': 'msg_1',
          'delta': 'partial',
          'content_index': 0,
        }),
      ],
    ]) {
      test(
        'EOF/[DONE] without terminal response is incomplete after ${frames.length} frames',
        () async {
          final events = await mapOpenAiResponsesSse(
            Stream.fromIterable(frames),
          ).toList();
          expect(events.whereType<StreamError>(), isEmpty);
          expect(
            events.whereType<StreamDone>().single.reason,
            FinishReason.error,
          );
        },
      );
    }

    test(
      'malformed unknown frame does not suppress subsequent success',
      () async {
        final events = await mapOpenAiResponsesSse(
          Stream.fromIterable([
            'not json',
            '[]',
            jsonEncode({
              'type': 'response.output_item.added',
              'item': <Object?>[],
            }),
            jsonEncode(_terminal()),
            '[DONE]',
          ]),
        ).toList();
        expect(events.whereType<StreamError>(), isEmpty);
        expect(events.whereType<StreamDone>().single.reason, FinishReason.stop);
      },
    );
  });

  // OpenAI may give reasoning summaries only to a verified organization
  // (reasoning guide: "Before using summarizers with our latest reasoning
  // models, you may need to complete organization verification"); the
  // refusal below is the one reported for gpt-5.1-codex (dyad-sh/dyad#2236).
  group('a refused reasoning summary (LLM-55)', () {
    const unverified = {
      'error': {
        'message':
            'Your organization must be verified to generate reasoning '
            'summaries. Please go to: '
            'https://platform.openai.com/settings/organization/general and '
            'click on Verify Organization. If you just verified, it can take '
            'up to 15 minutes for access to propagate.',
        'type': 'invalid_request_error',
        'param': 'reasoning.summary',
        'code': 'unsupported_value',
      },
    };
    late AppDatabase db;
    late ProviderRepo providers;
    late KeyringSecureKeyStore keys;

    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      db = AppDatabase(NativeDatabase.memory());
      providers = ProviderRepo(db);
      keys = KeyringSecureKeyStore();
      await providers.upsertProvider(
        const Provider(
          id: 'p',
          name: 'OpenAI',
          kind: ProviderKind.openai,
          baseUrl: 'https://api.openai.com/v1',
          keyRef: 'p.key',
        ),
      );
      await providers.upsertModel(
        const Model(
          id: 'm',
          providerId: 'p',
          apiName: 'gpt-6.2-astra',
          displayName: 'Astra',
          caps: ModelCapabilities(
            reasoningOutput: true,
            acceptsReasoningEffort: true,
          ),
        ),
      );
      await keys.write('p.key', 'test-key');
    });
    tearDown(() => db.close());

    // Refuses every request that asks for a summary, as OpenAI does for an
    // organization it has not verified, and answers any other.
    Dio unverifiedOrganization(List<Map<String, dynamic>> bodies) => Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final body =
                jsonDecode(options.data as String) as Map<String, dynamic>;
            bodies.add(body);
            if ((body['reasoning'] as Map?)?.containsKey('summary') ?? false) {
              handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.badResponse,
                  response: Response<dynamic>(
                    requestOptions: options,
                    statusCode: 400,
                    data: unverified,
                  ),
                ),
              );
              return;
            }
            handler.resolve(
              Response<ResponseBody>(
                requestOptions: options,
                data: ResponseBody.fromString(
                  [
                    {
                      'type': 'response.output_text.delta',
                      'item_id': 'msg_1',
                      'output_index': 0,
                      'content_index': 0,
                      'delta': 'Hi',
                    },
                    _terminal(),
                  ].map((frame) => 'data: ${jsonEncode(frame)}\n\n').join(),
                  200,
                ),
              ),
            );
          },
        ),
      );

    for (final effort in [null, ReasoningEffort.medium]) {
      test('effort ${effort?.name ?? 'auto'}: the reply comes without the '
          'summary, which is then left out', () async {
        final bodies = <Map<String, dynamic>>[];
        final notices = <String>[];
        final llm = LlmService(
          adapters: {
            ProviderKind.openai: OpenAiAdapter(
              dio: unverifiedOrganization(bodies),
            ),
          },
          providers: providers,
          keys: keys,
          attachments: AttachmentStore(db),
          onLearnedOverride: (model, parameter) =>
              notices.add('$model $parameter'),
        );
        Future<List<LlmStreamEvent>> send() => llm
            .chat(
              ChatTurnRequest(
                modelRef: 'p/m',
                reasoning: effort,
                messages: const [
                  Message(role: Role.user, parts: [TextPart('hello')]),
                ],
              ),
            )
            .toList();

        final first = await send();
        expect(first.whereType<StreamError>(), isEmpty);
        expect(first.whereType<TextDelta>().map((e) => e.text).join(), 'Hi');
        expect(bodies, hasLength(2));
        expect(bodies.first['reasoning']['summary'], 'auto');
        // The effort the user chose stays; Auto sends no reasoning setting.
        expect(
          bodies.last['reasoning'],
          effort == null ? isNull : {'effort': effort.name},
        );
        expect(
          (await providers.modelsFor(
            'p',
          )).single.caps.learnedRejectedParameters.keys,
          [LlmService.reasoningSummaryParameter],
        );
        expect(notices, ['p/m ${LlmService.reasoningSummaryParameter}']);

        final second = await send();
        expect(second.whereType<StreamError>(), isEmpty);
        expect(bodies, hasLength(3), reason: 'no refused first try again');
        expect(
          bodies.last['reasoning'],
          effort == null ? isNull : {'effort': effort.name},
        );
      });
    }
  });

  group('Responses real LlmService continuation', () {
    late AppDatabase db;
    late ProviderRepo providers;
    late KeyringSecureKeyStore keys;
    late _LookupTool tool;

    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      db = AppDatabase(NativeDatabase.memory());
      providers = ProviderRepo(db);
      keys = KeyringSecureKeyStore();
      tool = _LookupTool();
      await providers.upsertProvider(
        const Provider(
          id: 'p',
          name: 'OpenAI',
          kind: ProviderKind.openai,
          baseUrl: 'https://api.openai.com/v1',
          keyRef: 'p.key',
        ),
      );
      await providers.upsertModel(
        const Model(
          id: 'm',
          providerId: 'p',
          apiName: 'gpt-6.1-sol',
          displayName: 'Sol',
          caps: ModelCapabilities(
            tools: true,
            reasoningOutput: true,
            acceptsReasoningEffort: true,
          ),
        ),
      );
      await keys.write('p.key', 'test-key');
    });
    tearDown(() => db.close());

    Future<List<LlmStreamEvent>> run(_ResponseWireAdapter adapter) =>
        LlmService(
              adapters: {ProviderKind.openai: adapter},
              providers: providers,
              keys: keys,
              attachments: AttachmentStore(db),
            )
            .chat(
              ChatTurnRequest(
                modelRef: 'p/m',
                extraTools: [tool],
                messages: const [
                  Message(role: Role.user, parts: [TextPart('look up')]),
                ],
              ),
            )
            .toList();

    test(
      'native reasoning/call/result IDs survive real tool loop and JSON storage',
      () async {
        final adapter = _ResponseWireAdapter();
        final events = await run(adapter);
        expect(tool.runs, 1);
        expect(tool.lastInput, {'label': 'BALCONY-42'});
        expect(adapter.requests, hasLength(2));
        final continuation = adapter.requests.last;
        final assistant = continuation.messages.firstWhere(
          (m) => m.parts.whereType<ToolCallPart>().isNotEmpty,
        );
        final reasoning = assistant.parts
            .whereType<OpenAiReasoningPart>()
            .single;
        expect(reasoning.item, _reasoning);
        final call = assistant.parts.whereType<ToolCallPart>().single;
        expect(call.id, 'call_1');
        expect(call.responseItemId, 'fc_1');
        expect(
          assistant.parts.indexOf(reasoning),
          lessThan(assistant.parts.indexOf(call)),
        );
        final input = adapter.bodies.last['input'] as List;
        expect(input.where((p) => p['type'] == 'reasoning').single, _reasoning);
        final encodedCall = input
            .where((p) => p['type'] == 'function_call')
            .single;
        expect(encodedCall['id'], 'fc_1');
        expect(encodedCall['call_id'], 'call_1');
        expect(input.where((p) => p['type'] == 'function_call_output').single, {
          'type': 'function_call_output',
          'call_id': 'call_1',
          'output': 'BALCONY-42 found',
        });
        expect(adapter.bodies.last['store'], isFalse);
        expect(
          adapter.bodies.last.containsKey('previous_response_id'),
          isFalse,
        );
        final sessions = SessionRepo(db);
        final restored = sessions.partsFromJson(
          jsonDecode(jsonEncode(sessions.partsToJson(assistant.parts))),
        );
        expect(
          restored.whereType<OpenAiReasoningPart>().single.item,
          _reasoning,
        );
        expect(
          restored.whereType<ToolCallPart>().single.responseItemId,
          'fc_1',
        );
        expect(events.whereType<StreamDone>().single.reason, FinishReason.stop);
        expect(events.whereType<StreamDone>().single.responseId, 'resp_1');
      },
    );

    test('native output item order survives stateless continuation', () async {
      final adapter = _ResponseWireAdapter(
        firstOutput: [_function, _reasoning],
      );
      await run(adapter);
      final input = (adapter.bodies.last['input'] as List)
          .where(
            (item) =>
                item['type'] == 'function_call' || item['type'] == 'reasoning',
          )
          .toList();
      expect(input.map((item) => item['type']), ['function_call', 'reasoning']);
      expect(input.last, _reasoning);
      expect(tool.runs, 1);
    });

    test(
      'REG95 commentary stays before function call with phase intact',
      () async {
        const preamble = <String, dynamic>{
          'type': 'message',
          'id': 'msg_preamble',
          'role': 'assistant',
          'status': 'completed',
          'phase': 'commentary',
          'content': [
            {
              'type': 'output_text',
              'text': 'Looking up.',
              'annotations': <Map<String, dynamic>>[],
            },
          ],
        };
        final adapter = _ResponseWireAdapter(
          firstOutput: [preamble, _function, _reasoning],
        );
        await run(adapter);
        final input = adapter.bodies.last['input'] as List;
        expect(input.map((p) => p['type']), [
          'message',
          'message',
          'function_call',
          'reasoning',
          'function_call_output',
        ]);
        expect(input[1], preamble);
        expect(tool.runs, 1);
      },
    );

    for (final status in ['failed', 'incomplete']) {
      test(
        '$status native tool output never executes a partial tool or stops normally',
        () async {
          final adapter = _ResponseWireAdapter(firstStatus: status);
          final events = await run(adapter);
          expect(tool.runs, 0);
          expect(adapter.requests, hasLength(1));
          expect(events.whereType<ToolRan>(), isEmpty);
          final done = events.whereType<StreamDone>().single;
          expect(
            done.reason,
            status == 'failed' ? FinishReason.error : FinishReason.length,
          );
          expect(done.responseStatus, status);
          expect(done.responseId, 'resp_1');
        },
      );
    }
  });
}

class _LookupTool implements BuddyTool {
  int runs = 0;
  Map<String, dynamic>? lastInput;
  @override
  String get name => 'lookup';
  @override
  ToolNetwork get network => ToolNetwork.none;
  @override
  ToolSpec spec(ToolContext ctx) => _tool;
  @override
  Future<ToolResult> run(Map<String, dynamic> input, ToolContext ctx) async {
    runs++;
    lastInput = input;
    return ToolResult('${input['label']} found');
  }
}

class _ResponseWireAdapter extends APIClient {
  _ResponseWireAdapter({this.firstStatus = 'completed', this.firstOutput});
  final String firstStatus;
  final List<Map<String, dynamic>>? firstOutput;
  final requests = <LlmRequest>[];
  final bodies = <Map<String, dynamic>>[];
  @override
  ProviderKind get kind => ProviderKind.openai;
  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    requests.add(request);
    bodies.add(_body(request));
    if (requests.length == 1) {
      final frames = firstOutput == null
          ? _toolFrames()
          : [_terminal(output: firstOutput!)];
      frames[frames.length - 1] = _terminal(
        status: firstStatus,
        output: firstOutput ?? [_reasoning, _function],
        error: firstStatus == 'failed'
            ? {'code': 'server_error', 'message': 'generation failed'}
            : null,
        incomplete: firstStatus == 'incomplete'
            ? {'reason': 'max_output_tokens'}
            : null,
      );
      yield* mapOpenAiResponsesSse(Stream.fromIterable(frames.map(jsonEncode)));
    } else {
      yield* mapOpenAiResponsesSse(
        Stream.fromIterable([
          jsonEncode(
            _terminal(
              output: [
                {
                  'type': 'message',
                  'id': 'msg_1',
                  'role': 'assistant',
                  'content': [
                    {'type': 'output_text', 'text': 'BALCONY-42 found'},
                  ],
                },
              ],
            ),
          ),
        ]),
      );
    }
  }

  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials creds, {
    CancelToken? cancelToken,
  }) async => const ProviderProbeResult(ok: true);
}
