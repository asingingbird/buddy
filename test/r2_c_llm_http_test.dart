import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final previousHttp = HttpOverrides.current;
  setUp(() => HttpOverrides.global = null);
  tearDown(() => HttpOverrides.global = previousHttp);
  test(
    'LLM-02 compatible HTTP retries and remembers a rejected token parameter',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final bodies = <Map<String, dynamic>>[];
      final serving = server.listen((request) async {
        final body =
            jsonDecode(await utf8.decoder.bind(request).join())
                as Map<String, dynamic>;
        bodies.add(body);
        if (body.containsKey('max_tokens')) {
          request.response.statusCode = 400;
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'error': {
                'message':
                    "Unsupported parameter: 'max_tokens'. Use 'max_completion_tokens' instead.",
              },
            }),
          );
        } else {
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
          );
          request.response.write(
            'data: {"choices":[{"delta":{"content":"ok"}}]}\n\n'
            'data: [DONE]\n\n',
          );
        }
        await request.response.close();
      });
      addTearDown(serving.cancel);
      final adapter = OpenAiAdapter(kind: ProviderKind.openAiCompatible);
      final credentials = ProviderCredentials(
        apiKey: 'key',
        baseUrl: 'http://127.0.0.1:${server.port}',
      );
      const request = LlmRequest(
        modelApiName: 'reasoner',
        maxOutputTokens: 42,
        messages: [],
      );

      final first = await adapter
          .streamChat(
            request,
            credentials,
            cancelToken: LlmCancelToken().dioToken,
          )
          .toList();
      final second = await adapter
          .streamChat(
            request,
            credentials,
            cancelToken: LlmCancelToken().dioToken,
          )
          .toList();

      expect(first.whereType<TextDelta>().single.text, 'ok');
      expect(second.whereType<StreamError>(), isEmpty);
      expect(bodies, hasLength(3));
      expect(bodies.skip(1).map((body) => body['max_completion_tokens']), [
        42,
        42,
      ]);
    },
  );
  for (final kind in [ProviderKind.openai, ProviderKind.anthropic]) {
    test('$kind text attachment streams a reply through real HTTP', () async {
      final root = Directory.systemTemp.createTempSync('r2-llm-http');
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
      final db = AppDatabase(NativeDatabase.memory());
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
        await db.close();
        PathProviderPlatform.instance = previous;
        root.deleteSync(recursive: true);
      });
      final requests = <Map<String, dynamic>>[];
      final serving = server.listen((request) async {
        final body =
            jsonDecode(await utf8.decoder.bind(request).join())
                as Map<String, dynamic>;
        requests.add(body);
        request.response.headers.contentType = ContentType(
          'text',
          'event-stream',
        );
        if (kind == ProviderKind.openai) {
          request.response.write(
            'data: {"choices":[{"delta":{"content":"summary"}}]}\n\n'
            'data: [DONE]\n\n',
          );
        } else {
          request.response.write(
            'event: content_block_delta\n'
            'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"summary"}}\n\n'
            'event: message_stop\ndata: {"type":"message_stop"}\n\n',
          );
        }
        await request.response.close();
      });
      addTearDown(serving.cancel);
      final repo = ProviderRepo(db);
      await repo.upsertProvider(
        Provider(
          id: 'p',
          name: 'HTTP',
          kind: kind,
          baseUrl: 'http://127.0.0.1:${server.port}',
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
      FlutterSecureStorage.setMockInitialValues({});
      final keys = KeyringSecureKeyStore();
      await keys.write('key', 'test');
      final attachments = AttachmentStore(db);
      final id = await attachments.save(
        bytes: Uint8List.fromList(utf8.encode('hello from disk')),
        mime: 'text/markdown',
      );
      final llm = LlmService(
        adapters: {
          kind: kind == ProviderKind.openai
              ? OpenAiAdapter()
              : AnthropicAdapter(),
        },
        providers: repo,
        keys: keys,
        attachments: attachments,
      );

      final events = await llm
          .chat(
            ChatTurnRequest(
              modelRef: 'p/m',
              messages: [
                Message(
                  role: Role.user,
                  parts: [
                    const TextPart('Compare files'),
                    FilePart(id, 'text/markdown', 'notes.md'),
                    FilePart(id, 'text/markdown', 'other.md'),
                  ],
                ),
              ],
            ),
          )
          .toList();

      expect(events.whereType<TextDelta>().single.text, 'summary');
      expect(events.whereType<StreamError>(), isEmpty);
      final content =
          ((requests.single['messages'] as List).single as Map)['content'];
      expect(
        content,
        'Compare files\n\nnotes.md\nhello from disk\n\n'
        '\n\nother.md\nhello from disk\n\n',
      );
    });
  }
}
