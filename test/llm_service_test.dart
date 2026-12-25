import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeAdapter extends APIClient {
  _FakeAdapter(this._events);
  final List<LlmStreamEvent> _events;
  ProviderCredentials? lastCreds;
  String? lastApiName;
  LlmRequest? lastRequest;

  @override
  ProviderKind get kind => ProviderKind.openai;

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    lastCreds = creds;
    lastApiName = request.modelApiName;
    lastRequest = request;
    for (final e in _events) {
      yield e;
    }
  }

  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials c, {
    CancelToken? cancelToken,
  }) async => const ProviderProbeResult(ok: true);
}

class _RejectMinimalAdapter extends _FakeAdapter {
  _RejectMinimalAdapter() : super(const [StreamDone(FinishReason.stop)]);
  final efforts = <ReasoningEffort?>[];

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    efforts.add(request.reasoning);
    if (request.reasoning == ReasoningEffort.minimal) {
      yield const StreamError(
        LlmError(
          LlmErrorKind.badRequest,
          'Unsupported reasoning_effort value: minimal; supported: low, medium, high',
        ),
      );
      return;
    }
    yield* super.streamChat(request, creds, cancelToken: cancelToken);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late ProviderRepo repo;
  late SecureKeyStore keys;
  late AttachmentStore attachments;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
    keys = KeyringSecureKeyStore();
    attachments = AttachmentStore(db);
    await repo.upsertProvider(
      const Provider(
        id: 'p1',
        name: 'OpenAI',
        kind: ProviderKind.openai,
        baseUrl: 'https://api.openai.com',
        keyRef: 'p1.key',
      ),
    );
    await repo.upsertModel(
      const Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'gpt-4o',
        displayName: 'GPT-4o',
      ),
    );
  });
  tearDown(() => db.close());

  for (final caps in [
    const ModelCapabilities(
      acceptsReasoningEffort: true,
      supportedReasoningLevels: ['low', 'medium', 'high'],
    ),
    const ModelCapabilities(
      acceptsReasoningEffort: true,
      unsupportedReasoningLevels: ['minimal'],
    ),
    const ModelCapabilities(
      acceptsReasoningEffort: true,
      learnedUnsupportedReasoningLevels: ['minimal'],
    ),
  ]) {
    test(
      'unknown model routes stored Min through capability restrictions $caps',
      () async {
        await keys.write('p1.key', 'sk');
        await repo.upsertModel(
          Model(
            id: 'm1',
            providerId: 'p1',
            apiName: 'unknown-reasoner',
            displayName: 'Unknown',
            caps: caps,
          ),
        );
        final fake = _FakeAdapter(const [StreamDone(FinishReason.stop)]);
        await LlmService(
              adapters: {ProviderKind.openai: fake},
              providers: repo,
              keys: keys,
              attachments: attachments,
            )
            .chat(
              const ChatTurnRequest(
                modelRef: 'p1/m1',
                reasoning: ReasoningEffort.minimal,
                messages: [
                  Message(role: Role.user, parts: [TextPart('hello')]),
                ],
              ),
            )
            .drain<void>();
        expect(fake.lastRequest!.reasoning, ReasoningEffort.low);
      },
    );
  }

  test(
    'learned unsupported Min retries Low and never sends Min again',
    () async {
      await keys.write('p1.key', 'sk');
      await repo.upsertModel(
        const Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'unknown-reasoner',
          displayName: 'Unknown',
          caps: ModelCapabilities(acceptsReasoningEffort: true),
        ),
      );
      final fake = _RejectMinimalAdapter();
      final service = LlmService(
        adapters: {ProviderKind.openai: fake},
        providers: repo,
        keys: keys,
        attachments: attachments,
      );
      const turn = ChatTurnRequest(
        modelRef: 'p1/m1',
        reasoning: ReasoningEffort.minimal,
        messages: [
          Message(role: Role.user, parts: [TextPart('hello')]),
        ],
      );
      await service.chat(turn).drain<void>();
      await service.chat(turn).drain<void>();
      expect(fake.efforts, [
        ReasoningEffort.minimal,
        ReasoningEffort.low,
        ReasoningEffort.low,
      ]);
      expect(
        (await repo.modelsFor(
          'p1',
        )).single.caps.learnedUnsupportedReasoningLevels,
        contains('minimal'),
      );
    },
  );

  // Image translation asks for 8,192 output tokens only where the model sets
  // no limit of its own; a limit it sets wins, lower or higher (IMG-2, owner,
  // 2026-11-21).
  for (final (configured, expected) in [
    (0, 8192),
    (2000, 2000),
    (32000, 32000),
  ]) {
    test('a fallback output cap applies only when the model sets none '
        '(model limit $configured)', () async {
      await repo.upsertModel(
        Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'gpt-4o',
          displayName: 'GPT-4o',
          caps: ModelCapabilities(maxOutputTokens: configured),
        ),
      );
      await keys.write('p1.key', 'sk');
      final fake = _FakeAdapter(const [StreamDone(FinishReason.stop)]);
      final service = LlmService(
        adapters: {ProviderKind.openai: fake},
        providers: repo,
        keys: keys,
        attachments: attachments,
      );
      await service
          .chat(
            const ChatTurnRequest(
              modelRef: 'p1/m1',
              messages: [
                Message(role: Role.user, parts: [TextPart('hello')]),
              ],
              reasoningEnabled: false,
              defaultMaxOutputTokens: 8192,
            ),
          )
          .toList();
      expect(fake.lastRequest!.maxOutputTokens, expected);
      expect(fake.lastRequest!.reasoningEnabled, isFalse);
    });
  }

  for (final reasoning in [null, ReasoningEffort.high]) {
    test('default output cap accounts for reasoning $reasoning', () async {
      await keys.write('p1.key', 'sk');
      final fake = _FakeAdapter(const [StreamDone(FinishReason.stop)]);
      final service = LlmService(
        adapters: {ProviderKind.openai: fake},
        providers: repo,
        keys: keys,
        attachments: attachments,
      );
      await service
          .chat(
            ChatTurnRequest(
              modelRef: 'p1/m1',
              messages: const [
                Message(role: Role.user, parts: [TextPart('hello')]),
              ],
              reasoning: reasoning,
            ),
          )
          .toList();
      expect(
        fake.lastRequest!.maxOutputTokens,
        reasoning == null ? 4096 : 8192,
      );
    });
  }

  for (final apiName in [
    'claude-haiku-4-5',
    'claude-haiku-5-5',
    'gateway/claude-fable-5-1',
    'vendor.claude-mythos-5',
    'claude-mythos-5-1',
    'gpt-5',
    'gateway/openai/gpt-5-mini',
  ]) {
    for (final source in <CapabilitySource?>[
      null,
      ...CapabilitySource.values,
    ]) {
      test(
        'saved $apiName reasoning defaults respect provenance $source',
        () async {
          final oldCaps = const ModelCapabilities().stampProvenance({
            'acceptsReasoningEffort': ?source,
            'reasoningOutput': ?source,
          });
          await repo.upsertModel(
            Model(
              id: 'm1',
              providerId: 'p1',
              apiName: apiName,
              displayName: 'Saved model',
              caps: oldCaps,
            ),
          );
          final reloaded = (await repo.modelsFor('p1')).single;
          final refreshed = source == CapabilitySource.inferred;
          expect(reloaded.caps.acceptsReasoningEffort, refreshed);
          expect(reloaded.caps.reasoningOutput, refreshed);
          if (!refreshed) expect(reloaded.caps.toJson(), oldCaps.toJson());
          await keys.write('p1.key', 'sk');
          final fake = _FakeAdapter(const [StreamDone(FinishReason.stop)]);
          final service = LlmService(
            adapters: {ProviderKind.openai: fake},
            providers: repo,
            keys: keys,
            attachments: attachments,
          );
          await service
              .chat(
                const ChatTurnRequest(
                  modelRef: 'p1/m1',
                  messages: [
                    Message(role: Role.user, parts: [TextPart('hello')]),
                  ],
                ),
              )
              .toList();
          expect(fake.lastRequest!.maxOutputTokens, refreshed ? 8192 : 4096);
        },
      );
    }
  }

  test(
    'reasoning refresh preserves per-field overrides and explicit output cap',
    () async {
      final caps = const ModelCapabilities(maxOutputTokens: 12000)
          .stampProvenance({
            'acceptsReasoningEffort': CapabilitySource.manual,
            'reasoningOutput': CapabilitySource.inferred,
          });
      await repo.upsertModel(
        Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'claude-haiku-5-5',
          displayName: 'Haiku',
          caps: caps,
        ),
      );
      final reloaded = (await repo.modelsFor('p1')).single;
      expect(reloaded.caps.acceptsReasoningEffort, isFalse);
      expect(reloaded.caps.reasoningOutput, isTrue);
      expect(reloaded.caps.maxOutputTokens, 12000);
      expect(
        reloaded.caps.capabilityProvenance['acceptsReasoningEffort']!.source,
        CapabilitySource.manual,
      );
      await keys.write('p1.key', 'sk');
      final fake = _FakeAdapter(const [StreamDone(FinishReason.stop)]);
      await LlmService(
            adapters: {ProviderKind.openai: fake},
            providers: repo,
            keys: keys,
            attachments: attachments,
          )
          .chat(
            const ChatTurnRequest(
              modelRef: 'p1/m1',
              messages: [
                Message(role: Role.user, parts: [TextPart('hi')]),
              ],
            ),
          )
          .toList();
      expect(fake.lastRequest!.maxOutputTokens, 12000);
    },
  );

  test('configured output limit wins over the default', () async {
    await keys.write('p1.key', 'sk');
    await repo.upsertModel(
      const Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'model',
        displayName: 'Model',
        caps: ModelCapabilities(maxOutputTokens: 12000),
      ),
    );
    final fake = _FakeAdapter(const [StreamDone(FinishReason.stop)]);
    final service = LlmService(
      adapters: {ProviderKind.openai: fake},
      providers: repo,
      keys: keys,
      attachments: attachments,
    );
    await service
        .chat(
          const ChatTurnRequest(
            modelRef: 'p1/m1',
            messages: [
              Message(role: Role.user, parts: [TextPart('hello')]),
            ],
          ),
        )
        .toList();
    expect(fake.lastRequest!.maxOutputTokens, 12000);
  });

  test('resolves modelRef, injects creds, streams events', () async {
    await keys.write('p1.key', 'sk-test-123');
    final fake = _FakeAdapter(const [
      TextDelta('Hi'),
      StreamDone(FinishReason.stop),
    ]);
    final service = LlmService(
      adapters: {ProviderKind.openai: fake},
      providers: repo,
      keys: keys,
      attachments: attachments,
    );

    final events = await service
        .chat(
          const ChatTurnRequest(
            modelRef: 'p1/m1',
            messages: [
              Message(role: Role.user, parts: [TextPart('hello')]),
            ],
          ),
        )
        .toList();

    expect(events.whereType<TextDelta>().single.text, 'Hi');
    expect(fake.lastApiName, 'gpt-4o');
    expect(fake.lastCreds!.apiKey, 'sk-test-123');
    expect(fake.lastCreds!.baseUrl, 'https://api.openai.com');
  });

  test('applies a learned model override before the first request', () async {
    await keys.write('p1.key', 'sk');
    await repo.upsertModel(
      const Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'gpt-4o',
        displayName: 'GPT-4o',
        caps: ModelCapabilities(
          learnedRejectedParameters: {'reasoning': 'high'},
        ),
      ),
    );
    final fake = _FakeAdapter(const [StreamDone(FinishReason.stop)]);
    final service = LlmService(
      adapters: {ProviderKind.openai: fake},
      providers: repo,
      keys: keys,
      attachments: attachments,
    );

    await service
        .chat(
          const ChatTurnRequest(
            modelRef: 'p1/m1',
            messages: [
              Message(role: Role.user, parts: [TextPart('hi')]),
            ],
            reasoning: ReasoningEffort.high,
          ),
        )
        .drain<void>();

    expect(fake.lastRequest!.reasoning, isNull);
  });

  test('missing key surfaces authMissing', () async {
    final fake = _FakeAdapter(const []);
    final service = LlmService(
      adapters: {ProviderKind.openai: fake},
      providers: repo,
      keys: keys,
      attachments: attachments,
    );

    final events = await service
        .chat(
          const ChatTurnRequest(
            modelRef: 'p1/m1',
            messages: [
              Message(role: Role.user, parts: [TextPart('hi')]),
            ],
          ),
        )
        .toList();

    expect(
      events.whereType<StreamError>().single.error.kind,
      LlmErrorKind.authMissing,
    );
  });

  test('unknown modelRef surfaces badRequest', () async {
    await keys.write('p1.key', 'sk');
    final service = LlmService(
      adapters: {ProviderKind.openai: _FakeAdapter(const [])},
      providers: repo,
      keys: keys,
      attachments: attachments,
    );

    final events = await service
        .chat(
          const ChatTurnRequest(
            modelRef: 'p1/nope',
            messages: [
              Message(role: Role.user, parts: [TextPart('hi')]),
            ],
          ),
        )
        .toList();

    expect(
      events.whereType<StreamError>().single.error.kind,
      LlmErrorKind.badRequest,
    );
  });

  // LLM-58 line 8: a rejected optional parameter is retried only while
  // nothing has reached the caller. Anthropic's in-stream error event and
  // Gemini's in-stream INVALID_ARGUMENT arrive as a badRequest after text;
  // a retry then would show the first words twice ("Hello, Hello, world.").
  test('a parameter rejected after text reached the caller is passed on, '
      'not retried', () async {
    await keys.write('p1.key', 'sk');
    final adapter = _RoundsAdapter([
      const [
        TextDelta('Hello, '),
        StreamError(
          LlmError(
            LlmErrorKind.badRequest,
            "This model does not support 'temperature'",
          ),
        ),
      ],
      const [TextDelta('Hello, world.'), StreamDone(FinishReason.stop)],
    ]);
    final learned = <String>[];
    final events =
        await LlmService(
              adapters: {ProviderKind.openai: adapter},
              providers: repo,
              keys: keys,
              attachments: attachments,
              onLearnedOverride: (model, parameter) => learned.add(parameter),
            )
            .chat(
              const ChatTurnRequest(
                modelRef: 'p1/m1',
                temperature: 0.7,
                messages: [
                  Message(role: Role.user, parts: [TextPart('hi')]),
                ],
              ),
            )
            .toList();

    expect(adapter.requests, hasLength(1));
    expect(events.whereType<TextDelta>().map((e) => e.text).join(), 'Hello, ');
    expect(
      events.whereType<StreamError>().single.error.kind,
      LlmErrorKind.badRequest,
    );
    expect(learned, isEmpty);
  });
}

/// Answers each request with the next of [rounds].
class _RoundsAdapter extends APIClient {
  _RoundsAdapter(this.rounds);
  final List<List<LlmStreamEvent>> rounds;
  final requests = <LlmRequest>[];

  @override
  ProviderKind get kind => ProviderKind.openai;

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    requests.add(request);
    yield* Stream.fromIterable(rounds[requests.length - 1]);
  }

  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials c, {
    CancelToken? cancelToken,
  }) async => const ProviderProbeResult(ok: true);
}
