import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart'
    show AppDatabase, AttachmentsCompanion;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/services/llm/session_title.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

class _BudgetAttachments extends AttachmentStore {
  _BudgetAttachments(super.db);
  int reads = 0;
  @override
  Future<Uint8List?> bytesOf(String id) async {
    reads++;
    return img.encodePng(img.Image(width: 1, height: 1));
  }
}

class CountingTool implements BuddyTool {
  @override
  String get name => 'noop';
  int runs = 0;
  @override
  ToolNetwork get network => ToolNetwork.none;
  @override
  ToolSpec spec(ToolContext ctx) => const ToolSpec(
    name: 'noop',
    description: '',
    parameters: {'type': 'object'},
  );
  @override
  Future<ToolResult> run(Map<String, dynamic> input, ToolContext ctx) async {
    runs++;
    return const ToolResult('ok');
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

  Future<LlmService> service(
    APIClient adapter,
    String model, {
    String baseUrl = 'https://api.deepseek.com',
    ModelCapabilities caps = const ModelCapabilities(tools: true),
  }) async {
    await repo.upsertProvider(
      Provider(
        id: 'p',
        name: 'p',
        kind: adapter.kind,
        baseUrl: baseUrl,
        keyRef: 'key',
      ),
    );
    await repo.upsertModel(
      Model(
        id: 'm',
        providerId: 'p',
        apiName: model,
        displayName: model,
        caps: caps,
      ),
    );
    return LlmService(
      adapters: {adapter.kind: adapter},
      providers: repo,
      keys: keys,
      attachments: AttachmentStore(db),
    );
  }

  Dio scripted(List<String> frames, List<Map<String, dynamic>> bodies) => Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          bodies.add(
            jsonDecode(options.data as String) as Map<String, dynamic>,
          );
          handler.resolve(
            Response<ResponseBody>(
              requestOptions: options,
              data: ResponseBody.fromString(frames[bodies.length - 1], 200),
            ),
          );
        },
      ),
    );
  ChatTurnRequest turn(CountingTool tool) => ChatTurnRequest(
    modelRef: 'p/m',
    messages: const [
      Message(role: Role.user, parts: [TextPart('go')]),
    ],
    extraTools: [tool],
  );

  test(
    'raw attachment budget refuses accumulated history before another upload',
    () async {
      final bodies = <Map<String, dynamic>>[];
      final adapter = OpenAiAdapter(dio: scripted([], bodies));
      await service(adapter, 'model');
      for (final id in ['a', 'b', 'c']) {
        await db
            .into(db.attachments)
            .insert(
              AttachmentsCompanion.insert(
                id: id,
                path: '$id.png',
                mime: 'image/png',
                bytes: 8 * 1024 * 1024,
                createdAt: 1,
              ),
            );
      }
      final store = _BudgetAttachments(db);
      final llm = LlmService(
        adapters: {adapter.kind: adapter},
        providers: repo,
        keys: keys,
        attachments: store,
      );
      final events = await llm
          .chat(
            const ChatTurnRequest(
              modelRef: 'p/m',
              messages: [
                Message(
                  role: Role.user,
                  parts: [ImagePart('a'), ImagePart('b'), ImagePart('c')],
                ),
              ],
            ),
          )
          .toList();
      expect(
        events.whereType<StreamError>().single.error.kind,
        LlmErrorKind.badRequest,
      );
      expect(
        events.whereType<StreamError>().single.error.message,
        contains('payload'),
      );
      expect(
        bodies,
        isEmpty,
        reason: 'nothing is uploaded beyond the common request budget',
      );
      expect(
        store.reads,
        2,
        reason: 'the over-budget third file is never read',
      );
    },
  );

  test(
    'Gemini 4 title uses lowest level in one request without learned rejection',
    () async {
      final bodies = <Map<String, dynamic>>[];
      final llm = await service(
        GoogleGenAiAdapter(
          dio: scripted([
            'data: {"candidates":[{"content":{"parts":[{"text":"Garden plans"}]},"finishReason":"STOP"}]}\n\n',
          ], bodies),
        ),
        'gateway/google/gemini-4-argon',
        caps: ModelCapabilities.infer('gemini-4-argon'),
      );
      expect(
        await generateSessionTitle(
          llm: llm,
          modelRef: 'p/m',
          userText: 'Make a garden plan',
          assistantText: 'Plant herbs.',
        ),
        'Garden plans',
      );
      expect(bodies, hasLength(1));
      expect(bodies.single['generationConfig']['thinkingConfig'], {
        'thinkingLevel': 'low',
      });
      expect(
        (await repo.modelsFor('p')).single.caps.learnedRejectedParameters,
        isEmpty,
      );
    },
  );

  // Gemini counts thinking against maxOutputTokens: a reply whose thinking
  // fills the cap ends with MAX_TOKENS and no text (python-genai #811). The
  // fake spends the thinking budget first, then answers in what is left.
  for (final (model, configured, cap, budget) in [
    ('gemini-2.5-pro', 0, 256, 128),
    ('gateway/google/gemini-2.5-pro', 0, 256, 128),
    ('gemini-2.5-pro', 200, 200, 128),
    ('gemini-2.5-flash', 0, 128, 0),
  ]) {
    test('a title on $model (model limit $configured) asks for $cap tokens '
        'with thinking budget $budget, leaving the title room (LLM-54 '
        'line 1)', () async {
      final bodies = <Map<String, dynamic>>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              final body =
                  jsonDecode(options.data as String) as Map<String, dynamic>;
              bodies.add(body);
              final config = body['generationConfig'] as Map<String, dynamic>;
              final left =
                  (config['maxOutputTokens'] as int) -
                  (config['thinkingConfig']['thinkingBudget'] as int);
              final frame = left <= 0
                  ? 'data: {"candidates":[{"content":{"parts":[{"text":'
                        '"Weighing a headline.","thought":true}]},'
                        '"finishReason":"MAX_TOKENS"}]}\n\n'
                  : 'data: {"candidates":[{"content":{"parts":[{"text":'
                        '"Balcony herb garden"}]},"finishReason":"STOP"}]}\n\n';
              handler.resolve(
                Response<ResponseBody>(
                  requestOptions: options,
                  data: ResponseBody.fromString(frame, 200),
                ),
              );
            },
          ),
        );
      final llm = await service(
        GoogleGenAiAdapter(dio: dio),
        model,
        caps: ModelCapabilities.infer(
          model,
        ).copyWith(maxOutputTokens: configured),
      );
      expect(
        await generateSessionTitle(
          llm: llm,
          modelRef: 'p/m',
          userText: 'How do I start a herb garden on my balcony?',
          assistantText: 'Pick a sunny spot, use pots with drainage holes.',
        ),
        'Balcony herb garden',
      );
      final config = bodies.single['generationConfig'] as Map;
      expect(config['maxOutputTokens'], cap);
      expect(config['thinkingConfig'], {'thinkingBudget': budget});
    });
  }

  test('a reasoning-on request keeps the cap it asks for on Gemini 2.5 Pro '
      '(LLM-54 line 1)', () async {
    final bodies = <Map<String, dynamic>>[];
    final llm = await service(
      GoogleGenAiAdapter(
        dio: scripted([
          'data: {"candidates":[{"content":{"parts":[{"text":"OK"}]},'
              '"finishReason":"STOP"}]}\n\n',
        ], bodies),
      ),
      'gemini-2.5-pro',
      caps: ModelCapabilities.infer('gemini-2.5-pro'),
    );
    await llm
        .chat(
          const ChatTurnRequest(
            modelRef: 'p/m',
            maxOutputTokens: 3000,
            messages: [
              Message(role: Role.user, parts: [TextPart('hi')]),
            ],
          ),
        )
        .toList();
    expect(bodies.single['generationConfig']['maxOutputTokens'], 3000);
  });

  test(
    'Gemini 4 Auto chat receives the reasoning-model default output cap',
    () async {
      final bodies = <Map<String, dynamic>>[];
      final llm = await service(
        GoogleGenAiAdapter(
          dio: scripted([
            'data: {"candidates":[{"content":{"parts":[{"text":"OK"}]},"finishReason":"STOP"}]}\n\n',
          ], bodies),
        ),
        'gateway/google/gemini-4-argon',
        caps: ModelCapabilities.infer('gemini-4-argon'),
      );
      await llm
          .chat(
            const ChatTurnRequest(
              modelRef: 'p/m',
              messages: [
                Message(role: Role.user, parts: [TextPart('hi')]),
              ],
            ),
          )
          .toList();
      expect(bodies.single['generationConfig']['maxOutputTokens'], 8192);
    },
  );

  test(
    'Gemini underscore rejection learns one level, never all reasoning',
    () async {
      final bodies = <Map<String, dynamic>>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) {
              bodies.add(jsonDecode(o.data as String) as Map<String, dynamic>);
              if (bodies.length == 1) {
                h.reject(
                  DioException(
                    requestOptions: o,
                    type: DioExceptionType.badResponse,
                    response: Response(
                      requestOptions: o,
                      statusCode: 400,
                      data: {
                        'error': {
                          'status': 'INVALID_ARGUMENT',
                          'message':
                              'Unable to submit request because thinking_level MINIMAL is not supported by this model.',
                        },
                      },
                    ),
                  ),
                );
              } else {
                h.resolve(
                  Response<ResponseBody>(
                    requestOptions: o,
                    data: ResponseBody.fromString(
                      'data: {"candidates":[{"content":{"parts":[{"text":"OK"}]},"finishReason":"STOP"}]}\n\n',
                      200,
                    ),
                  ),
                );
              }
            },
          ),
        );
      final llm = await service(
        GoogleGenAiAdapter(dio: dio),
        'gemini-3.6-flash',
        caps: ModelCapabilities.infer('gemini-3.6-flash'),
      );
      const request = ChatTurnRequest(
        modelRef: 'p/m',
        reasoning: ReasoningEffort.minimal,
        messages: [
          Message(role: Role.user, parts: [TextPart('hi')]),
        ],
      );
      final events = await llm.chat(request).toList();
      expect(events.whereType<StreamError>(), isEmpty);
      expect(bodies, hasLength(2));
      expect(
        bodies.last['generationConfig']['thinkingConfig']['thinkingLevel'],
        'low',
      );
      final learned = (await repo.modelsFor('p')).single.caps;
      expect(learned.learnedUnsupportedReasoningLevels, ['minimal']);
      expect(learned.learnedRejectedParameters, isEmpty);
      expect(learned.acceptsReasoningEffort, isTrue);
      await llm.chat(request).toList();
      expect(bodies, hasLength(3));
      expect(
        bodies.last['generationConfig']['thinkingConfig']['thinkingLevel'],
        'low',
      );
    },
  );

  for (final kind in [
    ProviderKind.openai,
    ProviderKind.anthropic,
    ProviderKind.googleGenAI,
  ]) {
    for (final exhaust in [false, true]) {
      test(
        '$kind titles retry unsupported reasoning off without learning normal effort away exhaust=$exhaust',
        () async {
          final bodies = <Map<String, dynamic>>[];
          final dio = Dio()
            ..interceptors.add(
              InterceptorsWrapper(
                onRequest: (options, handler) {
                  bodies.add(
                    jsonDecode(options.data as String) as Map<String, dynamic>,
                  );
                  if (bodies.length == 1) {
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
                                  'thinking disabled is not supported for this model',
                            },
                          },
                        ),
                      ),
                    );
                    return;
                  }
                  final frame = switch (kind) {
                    ProviderKind.anthropic =>
                      'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"Garden plans"}}\n\ndata: {"type":"message_stop"}\n\n',
                    ProviderKind.googleGenAI =>
                      'data: {"candidates":[{"content":{"parts":[{"text":"Garden plans"}]},"finishReason":"STOP"}]}\n\n',
                    _ =>
                      'data: {"choices":[{"delta":{"content":"Garden plans"},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n',
                  };
                  handler.resolve(
                    Response<ResponseBody>(
                      requestOptions: options,
                      data: ResponseBody.fromString(frame, 200),
                    ),
                  );
                },
              ),
            );
          final adapter = switch (kind) {
            ProviderKind.anthropic => AnthropicAdapter(dio: dio),
            ProviderKind.googleGenAI => GoogleGenAiAdapter(dio: dio),
            _ => OpenAiAdapter(dio: dio),
          };
          final llm = await service(
            adapter,
            'model',
            baseUrl: 'https://example.com',
          );
          final String? title;
          if (exhaust) {
            final events = await llm
                .chat(
                  const ChatTurnRequest(
                    modelRef: 'p/m',
                    reasoningEnabled: false,
                    maxOutputTokens: 128,
                    messages: [
                      Message(
                        role: Role.user,
                        parts: [TextPart('Make a garden plan')],
                      ),
                    ],
                  ),
                )
                .toList();
            title = events.whereType<TextDelta>().map((e) => e.text).join();
          } else {
            title = await generateSessionTitle(
              llm: llm,
              modelRef: 'p/m',
              userText: 'Make a garden plan',
              assistantText: 'Plant herbs.',
            );
          }
          expect(title, 'Garden plans');
          expect(bodies, hasLength(2));
          if (kind == ProviderKind.openai) {
            expect(bodies.first['reasoning_effort'], 'none');
            expect(bodies.last.containsKey('reasoning_effort'), isFalse);
          } else if (kind == ProviderKind.anthropic) {
            expect(bodies.first['thinking'], {'type': 'disabled'});
            expect(bodies.last.containsKey('thinking'), isFalse);
          } else {
            expect(
              bodies
                  .first['generationConfig']['thinkingConfig']['thinkingBudget'],
              0,
            );
            expect(
              (bodies.last['generationConfig'] as Map).containsKey(
                'thinkingConfig',
              ),
              isFalse,
            );
          }
          expect(
            (await repo.modelsFor('p')).single.caps.learnedRejectedParameters,
            isEmpty,
            reason:
                'a rejected title off switch does not disable normal chat reasoning',
          );
        },
      );
    }
  }

  test(
    'Gemini replays original signed parts in order across two tool rounds',
    () async {
      final bodies = <Map<String, dynamic>>[];
      final rounds = [
        [
          {'text': 'before', 'thoughtSignature': 'text-sig'},
          {
            'functionCall': {'name': 'noop', 'args': <String, dynamic>{}},
            'thoughtSignature': 'call-sig',
          },
          {'text': 'after'},
          {
            'functionCall': {'name': 'noop', 'args': <String, dynamic>{}},
          },
        ],
        [
          {'text': 'next', 'thought': true, 'thoughtSignature': 'thought-sig'},
          {
            'functionCall': {'name': 'noop', 'args': <String, dynamic>{}},
            'thoughtSignature': 'round-two-sig',
          },
        ],
      ];
      final frames = [
        for (final parts in rounds)
          'data: ${jsonEncode({
            'candidates': [
              {
                'content': {'role': 'model', 'parts': parts},
                'finishReason': 'STOP',
              },
            ],
          })}\n\n',
        'data: {"candidates":[{"content":{"parts":[{"text":"done"}]},"finishReason":"STOP"}]}\n\n',
      ];
      final llm = await service(
        GoogleGenAiAdapter(dio: scripted(frames, bodies)),
        'gemini-3.1-pro',
      );
      await llm.chat(turn(CountingTool())).toList();
      final contents = bodies.last['contents'] as List;
      expect(
        contents
            .where((c) => c['role'] == 'model')
            .map((c) => c['parts'])
            .toList(),
        rounds,
      );
      expect(
        contents
            .where((c) => c['role'] == 'user')
            .skip(1)
            .map((c) => (c['parts'] as List).length),
        [2, 1],
      );
    },
  );

  const deepseek = 'https://api.deepseek.com';
  const gateway = 'https://gateway.example.com';
  for (final scenario in [
    (ProviderKind.openAiCompatible, deepseek, true),
    (ProviderKind.openAiCompatible, gateway, true),
    (ProviderKind.openAiCompatible, gateway, false),
    (ProviderKind.openai, deepseek, true),
    (ProviderKind.openai, gateway, true),
  ]) {
    test(
      '${scenario.$1.name} ${scenario.$2} replays supported per-turn reasoning when reasoning=${scenario.$3}',
      () async {
        final bodies = <Map<String, dynamic>>[];
        final frames = [
          for (var round = 0; round < 2; round++)
            'data: ${jsonEncode({
              'choices': [
                {
                  'delta': {
                    if (scenario.$3) 'reasoning_content': 'reason-$round',
                    'tool_calls': [
                      {
                        'index': 0,
                        'id': 'call-$round',
                        'type': 'function',
                        'function': {'name': 'noop', 'arguments': '{}'},
                      },
                    ],
                  },
                  'finish_reason': 'tool_calls',
                },
              ],
            })}\n\ndata: [DONE]\n\n',
          'data: {"choices":[{"delta":{"content":"done"},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n',
        ];
        final llm = await service(
          OpenAiAdapter(kind: scenario.$1, dio: scripted(frames, bodies)),
          'reasoner',
          baseUrl: scenario.$2,
        );
        final events = await llm.chat(turn(CountingTool())).toList();
        expect(
          events.whereType<ReasoningDelta>().map((e) => e.text),
          scenario.$3 ? ['reason-0', 'reason-1'] : isEmpty,
        );
        final assistants = (bodies.last['messages'] as List).where(
          (m) => m['role'] == 'assistant',
        );
        if (scenario.$2 == deepseek && scenario.$3) {
          final reasoning = assistants.map((m) => m['reasoning_content']);
          expect(reasoning, ['reason-0', 'reason-1']);
        } else {
          final fields = assistants.map(
            (m) => m.containsKey('reasoning_content'),
          );
          expect(fields, [false, false]);
        }
      },
    );
  }

  // Kimi's thinking models ask for each tool call's thinking back: "After
  // executing the tool locally, first append the complete assistant message
  // from the response (including `reasoning_content` and `tool_calls`)
  // unchanged" (platform.kimi.ai/docs/api/chat.md), and refuse the next
  // request without it ("thinking is enabled but reasoning_content is
  // missing in assistant tool call message at index 2"). Kimi is REG-27 A's
  // documented exception: its hosts or a kimi- model (the owner's LLM-56 A,
  // 2026-11-30); any other endpoint, Groq's among them, gets none.
  for (final (baseUrl, model, kimi) in [
    ('https://api.moonshot.ai/v1', 'kimi-k3.1-pro', true),
    ('https://api.moonshot.cn/v1', 'kimi-k3', true),
    ('https://api.moonshot.ai/v1', 'moonshot-v1-thinking', true),
    ('https://gateway.example.com/v1', 'moonshotai/kimi-k2.6', true),
    ('https://api.groq.com/openai/v1', 'openai/gpt-oss-120b', false),
    ('https://gateway.example.com/v1', 'qwen3-thinking', false),
  ]) {
    test('$model at $baseUrl ${kimi ? 'sends' : 'never sends'} a tool '
        "call's thinking back", () async {
      final bodies = <Map<String, dynamic>>[];
      String frame(Map<String, dynamic> delta, String finish) =>
          'data: ${jsonEncode({
            'choices': [
              {'delta': delta, 'finish_reason': finish},
            ],
          })}\n\ndata: [DONE]\n\n';
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              final body =
                  jsonDecode(options.data as String) as Map<String, dynamic>;
              bodies.add(body);
              if (bodies.length == 1) {
                handler.resolve(
                  Response<ResponseBody>(
                    requestOptions: options,
                    data: ResponseBody.fromString(
                      frame({
                        'reasoning_content': 'I should run it.',
                        'tool_calls': [
                          {
                            'index': 0,
                            'id': 'call-0',
                            'type': 'function',
                            'function': {'name': 'noop', 'arguments': '{}'},
                          },
                        ],
                      }, 'tool_calls'),
                      200,
                    ),
                  ),
                );
                return;
              }
              final call = (body['messages'] as List)
                  .cast<Map<String, dynamic>>()
                  .firstWhere((m) => m['tool_calls'] != null);
              if (kimi && call['reasoning_content'] == null) {
                handler.reject(
                  DioException(
                    requestOptions: options,
                    type: DioExceptionType.badResponse,
                    response: Response<ResponseBody>(
                      requestOptions: options,
                      statusCode: 400,
                      data: ResponseBody.fromString(
                        jsonEncode({
                          'error': {
                            'message':
                                'thinking is enabled but reasoning_content '
                                'is missing in assistant tool call message '
                                'at index 2',
                            'type': 'invalid_request_error',
                          },
                        }),
                        400,
                      ),
                    ),
                  ),
                  true,
                );
                return;
              }
              handler.resolve(
                Response<ResponseBody>(
                  requestOptions: options,
                  data: ResponseBody.fromString(
                    frame({'content': 'It ran.'}, 'stop'),
                    200,
                  ),
                ),
              );
            },
          ),
        );
      final tool = CountingTool();
      final llm = await service(
        OpenAiAdapter(kind: ProviderKind.openAiCompatible, dio: dio),
        model,
        baseUrl: baseUrl,
      );
      final events = await llm.chat(turn(tool)).toList();
      expect(events.whereType<StreamError>(), isEmpty);
      expect(
        events.whereType<TextDelta>().map((e) => e.text).join(),
        'It ran.',
      );
      expect(tool.runs, 1);
      expect(bodies, hasLength(2));
      final call = (bodies.last['messages'] as List)
          .cast<Map<String, dynamic>>()
          .singleWhere((m) => m['role'] == 'assistant');
      expect(call['tool_calls'], isNotNull);
      expect(call['reasoning_content'], kimi ? 'I should run it.' : null);
      expect(call.containsKey('reasoning_content'), kimi);
    });
  }
  // An empty argument string is a call with no arguments (`{}`), as several
  // providers stream it; only malformed or non-object JSON is rejected.
  for (final raw in ['{', '[]', 'null', '"string"', '{}', '']) {
    final runs = raw == '{}' || raw.isEmpty;
    test(
      'tool arguments "$raw" ${runs ? 'run' : 'return a parse error without running'}',
      () async {
        final bodies = <Map<String, dynamic>>[];
        final frames = [
          'data: ${jsonEncode({
            'choices': [
              {
                'delta': {
                  'tool_calls': [
                    {
                      'index': 0,
                      'id': 'call',
                      'function': {'name': 'noop', 'arguments': raw},
                    },
                  ],
                },
                'finish_reason': 'tool_calls',
              },
            ],
          })}\n\ndata: [DONE]\n\n',
          'data: {"choices":[{"delta":{"content":"done"},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n',
        ];
        final llm = await service(
          OpenAiAdapter(dio: scripted(frames, bodies)),
          'm',
        );
        final tool = CountingTool();
        await llm.chat(turn(tool)).toList();
        expect(tool.runs, runs ? 1 : 0);
        if (!runs) {
          expect(
            (bodies.last['messages'] as List).last['content'],
            contains('Invalid tool arguments'),
          );
        }
      },
    );
  }

  // LLM-57: Gemini 3 and later through Google's OpenAI-compatible endpoint
  // put the thought signature on a streamed tool call's `extra_content`
  // (openai/openai-agents-js#2786) and, per Google's thought-signature
  // guide, give a 4xx when the next request lacks it. Only a parallel
  // step's first call carries one.
  for (final laterChunk in [false, true]) {
    test(
      'a compatible tool call\'s extra_content goes back on that call '
      '(signature in ${laterChunk ? 'a later' : 'the first'} chunk)',
      () async {
        const signed = {
          'google': {'thought_signature': 'SIG-A'},
        };
        Map<String, dynamic> frame(List<Map<String, dynamic>> calls) => {
          'choices': [
            {
              'index': 0,
              'delta': {'role': 'assistant', 'tool_calls': calls},
            },
          ],
        };
        final first = [
          if (laterChunk) ...[
            frame([
              {
                'index': 0,
                'id': 'function-call-1',
                'type': 'function',
                'function': {'name': 'noop', 'arguments': ''},
              },
            ]),
            frame([
              {
                'index': 0,
                'function': {'arguments': '{}'},
                'extra_content': signed,
              },
            ]),
          ] else
            frame([
              {
                'index': 0,
                'id': 'function-call-1',
                'type': 'function',
                'function': {'name': 'noop', 'arguments': '{}'},
                'extra_content': signed,
              },
            ]),
          frame([
            {
              'index': 1,
              'id': 'function-call-2',
              'type': 'function',
              'function': {'name': 'noop', 'arguments': '{}'},
            },
          ]),
          {
            'choices': [
              {
                'index': 0,
                'delta': <String, dynamic>{},
                'finish_reason': 'tool_calls',
              },
            ],
          },
        ];
        final bodies = <Map<String, dynamic>>[];
        final dio = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) {
                final body =
                    jsonDecode(options.data as String) as Map<String, dynamic>;
                bodies.add(body);
                String sse(List<Map<String, dynamic>> frames) => [
                  for (final f in frames) 'data: ${jsonEncode(f)}\n\n',
                  'data: [DONE]\n\n',
                ].join();
                if (bodies.length == 1) {
                  handler.resolve(
                    Response<ResponseBody>(
                      requestOptions: options,
                      data: ResponseBody.fromString(sse(first), 200),
                    ),
                  );
                  return;
                }
                final call = (body['messages'] as List).firstWhere(
                  (m) => m['tool_calls'] != null,
                );
                final firstCall = (call['tool_calls'] as List).first as Map;
                if (firstCall['extra_content'] == null) {
                  // Google's wording for a missing signature.
                  handler.reject(
                    DioException(
                      requestOptions: options,
                      type: DioExceptionType.badResponse,
                      response: Response<dynamic>(
                        requestOptions: options,
                        statusCode: 400,
                        data: {
                          'error': {
                            'code': 400,
                            'message':
                                'Function call `noop` in the `1.` content '
                                'block is missing a `thought_signature`.',
                            'status': 'INVALID_ARGUMENT',
                          },
                        },
                      ),
                    ),
                  );
                  return;
                }
                handler.resolve(
                  Response<ResponseBody>(
                    requestOptions: options,
                    data: ResponseBody.fromString(
                      sse([
                        {
                          'choices': [
                            {
                              'index': 0,
                              'delta': {'content': 'Done.'},
                              'finish_reason': 'stop',
                            },
                          ],
                        },
                      ]),
                      200,
                    ),
                  ),
                );
              },
            ),
          );
        final llm = await service(
          OpenAiAdapter(kind: ProviderKind.openAiCompatible, dio: dio),
          'gemini-3.1-pro-preview',
          baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai/',
        );
        final tool = CountingTool();
        final events = await llm.chat(turn(tool)).toList();

        expect(events.whereType<StreamError>(), isEmpty);
        expect(
          events.whereType<TextDelta>().map((e) => e.text).join(),
          'Done.',
        );
        expect(tool.runs, 2);
        expect(bodies, hasLength(2));
        final replayed =
            ((bodies.last['messages'] as List).firstWhere(
                      (m) => m['tool_calls'] != null,
                    )['tool_calls']
                    as List)
                .cast<Map<String, dynamic>>();
        expect(replayed.map((c) => c['id']), [
          'function-call-1',
          'function-call-2',
        ]);
        expect(replayed.first['extra_content'], signed);
        expect(
          replayed.last.containsKey('extra_content'),
          isFalse,
          reason: 'a call that came without extra_content goes back without',
        );
      },
    );
  }

  // LLM-58 line 5: Gemini 3 returns "a unique `id`" with every
  // functionCall; "Include this exact `id` in your `functionResponse`"
  // (Google's function-calling guide). Gemini 2.5 gives none.
  for (final ids in [
    ['8f2b1a3c', '4d5e6f70'],
    [null, null],
  ]) {
    final given = ids.first != null;
    test(
      'a Gemini step of two calls ${given ? 'sends each call\'s id back '
                'in its functionResponse' : 'without ids sends none'}',
      () async {
        final bodies = <Map<String, dynamic>>[];
        final call = [
          for (final (index, id) in ids.indexed)
            {
              'functionCall': {
                'id': ?id,
                'name': 'noop',
                'args': {'n': index},
              },
              if (index == 0) 'thoughtSignature': 'SIG',
            },
        ];
        final llm = await service(
          GoogleGenAiAdapter(
            dio: scripted([
              'data: ${jsonEncode({
                'candidates': [
                  {
                    'content': {'role': 'model', 'parts': call},
                    'finishReason': 'STOP',
                  },
                ],
              })}\n\n',
              'data: {"candidates":[{"content":{"parts":[{"text":"Done."}]},"finishReason":"STOP"}]}\n\n',
            ], bodies),
          ),
          'gemini-3.1-pro-preview',
          baseUrl: 'https://generativelanguage.googleapis.com',
        );
        final tool = CountingTool();
        final events = await llm.chat(turn(tool)).toList();

        expect(events.whereType<StreamError>(), isEmpty);
        expect(tool.runs, 2);
        final contents = (bodies.last['contents'] as List)
            .cast<Map<String, dynamic>>();
        expect(
          contents[1]['parts'],
          call,
          reason: 'the calls go back verbatim',
        );
        final responses = [
          for (final part in contents[2]['parts'] as List)
            (part as Map)['functionResponse'] as Map,
        ];
        expect(responses.map((r) => r['name']), ['noop', 'noop']);
        expect(
          responses.map((r) => r['id']),
          ids,
          reason: 'each response names its own call',
        );
        if (!given) {
          expect(responses.any((r) => r.containsKey('id')), isFalse);
        }
      },
    );
  }

  // LLM-58 line 9: a parameter is learned as rejected only when the retry
  // without it succeeded. A 400 naming the temperature followed by a retry
  // that fails for another reason proves nothing: learning it would drop the
  // user's temperature from every later request and warn about it. The retry
  // fails before any text (a failing gateway's 502) or after some (the
  // connection drops mid-answer).
  for (final midAnswer in [false, true]) {
    test('a retry without a rejected parameter that fails '
        '${midAnswer ? 'mid-answer' : 'with a 502'} learns nothing', () async {
      final bodies = <Map<String, dynamic>>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              bodies.add(
                jsonDecode(options.data as String) as Map<String, dynamic>,
              );
              if (bodies.length > 1 && midAnswer) {
                final bytes = StreamController<Uint8List>();
                bytes.add(
                  utf8.encode(
                    'data: {"choices":[{"delta":{"content":"Hel"}}]}\n\n',
                  ),
                );
                bytes.addError(const SocketException('Connection reset'));
                bytes.close();
                handler.resolve(
                  Response<ResponseBody>(
                    requestOptions: options,
                    data: ResponseBody(bytes.stream, 200),
                  ),
                );
                return;
              }
              final first = bodies.length == 1;
              handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.badResponse,
                  response: Response<dynamic>(
                    requestOptions: options,
                    statusCode: first ? 400 : 502,
                    data: {
                      'error': {
                        'message': first
                            ? "This model does not support 'temperature'"
                            : 'upstream unavailable',
                      },
                    },
                  ),
                ),
              );
            },
          ),
        );
      final adapter = OpenAiAdapter(
        kind: ProviderKind.openAiCompatible,
        dio: dio,
      );
      await service(
        adapter,
        'model-x',
        baseUrl: 'https://gateway.example.com/v1',
        caps: const ModelCapabilities(acceptsTemperature: true),
      );
      final notices = <String>[];
      final llm = LlmService(
        adapters: {adapter.kind: adapter},
        providers: repo,
        keys: keys,
        attachments: AttachmentStore(db),
        onLearnedOverride: (model, parameter) => notices.add(parameter),
      );
      final events = await llm
          .chat(
            const ChatTurnRequest(
              modelRef: 'p/m',
              temperature: 0.7,
              keepsCutOffReply: true,
              messages: [
                Message(role: Role.user, parts: [TextPart('hi')]),
              ],
            ),
          )
          .toList();

      expect(bodies, hasLength(2), reason: 'retried once');
      expect(bodies.first['temperature'], 0.7);
      expect(bodies.last.containsKey('temperature'), isFalse);
      if (midAnswer) {
        expect(events.whereType<TextDelta>().map((e) => e.text).join(), 'Hel');
        expect(events.whereType<StreamDone>().last.reason, FinishReason.error);
      } else {
        expect(events.whereType<StreamError>().map((e) => e.error.kind), [
          LlmErrorKind.server,
        ]);
      }
      expect(
        (await repo.modelsFor('p')).single.caps.learnedRejectedParameters,
        isEmpty,
      );
      expect(notices, isEmpty);
    });
  }
}
