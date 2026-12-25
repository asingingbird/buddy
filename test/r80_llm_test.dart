import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/anthropic/anthropic_mapper.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/session_title.dart';
import 'package:buddy/services/search/search_backend.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

const spendErrors = [
  (
    429,
    {
      'type': 'rate_limit_error',
      'message': 'Monthly spend cap reached',
      'details': {'error_code': 'enforced_spend_limit_reached'},
    },
  ),
  (
    400,
    {
      'type': 'invalid_request_error',
      'message': 'You have reached your specified API usage limits.',
    },
  ),
  (
    400,
    {
      'type': 'invalid_request_error',
      'message': 'You have reached your specified workspace API usage limits.',
    },
  ),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  for (final (status, error) in spendErrors) {
    test(
      'LLM-45 HTTP $status ${error['message']} is quota without replay',
      () async {
        var requests = 0;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) async {
          requests++;
          await request.drain<void>();
          request.response.statusCode = status;
          request.response.headers.contentType = ContentType.json;
          request.response.write(jsonEncode({'error': error}));
          await request.response.close();
        });
        final (llm, db) = await service(server.port);
        addTearDown(db.close);
        final events = await llm
            .chat(
              const ChatTurnRequest(
                modelRef: 'p/m',
                messages: [
                  Message(role: Role.user, parts: [TextPart('hi')]),
                ],
              ),
            )
            .toList();
        expect(
          events.whereType<StreamError>().single.error.kind,
          LlmErrorKind.quotaExceeded,
        );
        expect(requests, 1);
      },
    );
    test('LLM-45 stream $status ${error['message']} is quota', () async {
      final events = await mapAnthropicSse(
        Stream.value(AnthropicFrame('error', {'error': error})),
      ).toList();
      expect(
        events.whereType<StreamError>().single.error.kind,
        LlmErrorKind.quotaExceeded,
      );
    });
  }

  test('LLM-45 ramp limit remains rate limited', () async {
    final events = await mapAnthropicSse(
      Stream.value(
        const AnthropicFrame('error', {
          'error': {
            'type': 'rate_limit_error',
            'message': 'Ramp limit',
            'details': {'error_code': 'ramp_limit_exceeded'},
          },
        }),
      ),
    ).toList();
    expect(
      events.whereType<StreamError>().single.error.kind,
      LlmErrorKind.rateLimited,
    );
  });

  test(
    'REG-24 documented Sonnet thinking-off refusal retries title only',
    () async {
      final sent = <Map<String, dynamic>>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        final body =
            jsonDecode(await utf8.decoder.bind(request).join())
                as Map<String, dynamic>;
        sent.add(body);
        if ((body['thinking'] as Map?)?['type'] == 'disabled') {
          request.response.statusCode = 400;
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'error': {
                'type': 'invalid_request_error',
                'message':
                    'To turn thinking off on this model, send "thinking": {"type": "between_tools"} instead of {"type": "disabled"}. The model does not think before responding.',
              },
            }),
          );
        } else {
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
          );
          request.response.write(
            'event: content_block_delta\ndata: {"index":0,"delta":{"type":"text_delta","text":"Balcony Herbs"}}\n\nevent: message_stop\ndata: {}\n\n',
          );
        }
        await request.response.close();
      });
      // Sonnet 5.5's own off control goes first, so nothing is refused
      // (LLM-48 line 1).
      final (sonnet, sonnetDb) = await service(server.port);
      addTearDown(sonnetDb.close);
      expect(
        await generateSessionTitle(
          llm: sonnet,
          modelRef: 'p/m',
          userText: 'Grow balcony herbs',
          assistantText: 'Use deep pots',
        ),
        'Balcony Herbs',
      );
      expect(sent.single['thinking'], {'type': 'between_tools'});
      sent.clear();
      // A model the table doesn't know is still retried without the
      // control it refuses.
      final (llm, db) = await service(server.port, apiName: 'claude-house');
      addTearDown(db.close);
      expect(
        await generateSessionTitle(
          llm: llm,
          modelRef: 'p/m',
          userText: 'Grow balcony herbs',
          assistantText: 'Use deep pots',
        ),
        'Balcony Herbs',
      );
      expect(sent.length, 2);
      expect(sent.first['thinking'], {'type': 'disabled'});
      expect((sent.last['thinking'] as Map?)?['type'], isNot('disabled'));
      sent.clear();
      await llm
          .chat(
            const ChatTurnRequest(
              modelRef: 'p/m',
              reasoning: ReasoningEffort.low,
              messages: [
                Message(role: Role.user, parts: [TextPart('hi')]),
              ],
            ),
          )
          .toList();
      expect(sent.single['thinking'], isNotNull);
    },
  );

  test(
    'UNC-390 Tavily uses documented Bearer auth, not body credentials',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      String? auth;
      Map<String, dynamic>? body;
      server.listen((request) async {
        auth = request.headers.value('Authorization');
        body =
            jsonDecode(await utf8.decoder.bind(request).join())
                as Map<String, dynamic>;
        request.response.headers.contentType = ContentType.json;
        request.response.write('{"results":[],"answer":"local"}');
        await request.response.close();
      });
      final response = await TavilySearchBackend().search(
        const SearchQuery('herbs'),
        apiKey: 'fake-key',
        baseUrlOverride: 'http://127.0.0.1:${server.port}/search',
      );
      expect(response.answer, 'local');
      expect(auth, 'Bearer fake-key');
      expect(body!.containsKey('api_key'), isFalse);
      expect(body!['query'], 'herbs');
    },
  );
}

Future<(LlmService, AppDatabase)> service(
  int port, {
  String apiName = 'claude-sonnet-5-5',
}) async {
  FlutterSecureStorage.setMockInitialValues({});
  final db = AppDatabase(NativeDatabase.memory());
  final repo = ProviderRepo(db);
  final keys = KeyringSecureKeyStore();
  await keys.write('key', 'fake-key');
  await repo.upsertProvider(
    ent.Provider(
      id: 'p',
      name: 'Claude',
      kind: ProviderKind.anthropic,
      baseUrl: 'http://127.0.0.1:$port',
      keyRef: 'key',
    ),
  );
  await repo.upsertModel(
    ent.Model(
      id: 'm',
      providerId: 'p',
      apiName: apiName,
      displayName: 'Claude',
      caps: ent.ModelCapabilities(acceptsReasoningEffort: true),
    ),
  );
  return (
    LlmService(
      adapters: {ProviderKind.anthropic: AnthropicAdapter()},
      providers: repo,
      keys: keys,
      attachments: AttachmentStore(db),
    ),
    db,
  );
}
