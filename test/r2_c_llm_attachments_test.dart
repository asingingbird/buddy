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
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:dio/dio.dart';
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
  late AppDatabase db;
  late Directory root;
  late PathProviderPlatform previousPaths;
  late ProviderRepo repo;
  late AttachmentStore attachments;
  late KeyringSecureKeyStore keys;
  late Dio dio;
  late List<Map<String, dynamic>> bodies;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('r2-c-llm');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
    attachments = AttachmentStore(db);
    FlutterSecureStorage.setMockInitialValues({});
    keys = KeyringSecureKeyStore();
    await keys.write('key', 'test-key');
    bodies = [];
    dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            bodies.add(
              jsonDecode(options.data as String) as Map<String, dynamic>,
            );
            handler.reject(DioException(requestOptions: options));
          },
        ),
      );
  });
  tearDown(() async {
    dio.close();
    await db.close();
    PathProviderPlatform.instance = previousPaths;
    root.deleteSync(recursive: true);
  });

  Future<LlmService> service(
    ProviderKind kind, {
    bool video = false,
    bool documents = false,
    String apiName = 'test-model',
  }) async {
    await repo.upsertProvider(
      Provider(
        id: 'p',
        name: 'test',
        kind: kind,
        baseUrl: 'https://example.com',
        keyRef: 'key',
      ),
    );
    await repo.upsertModel(
      Model(
        id: 'm',
        providerId: 'p',
        apiName: apiName,
        displayName: 'test',
        caps: ModelCapabilities(video: video, documents: documents),
      ),
    );
    final APIClient adapter = switch (kind) {
      ProviderKind.anthropic => AnthropicAdapter(dio: dio),
      ProviderKind.googleGenAI => GoogleGenAiAdapter(dio: dio),
      _ => OpenAiAdapter(dio: dio),
    };
    return LlmService(
      adapters: {kind: adapter},
      providers: repo,
      keys: keys,
      attachments: attachments,
    );
  }

  Future<List<LlmStreamEvent>> send(
    LlmService llm,
    String mime,
    String name,
    List<int> bytes,
  ) async {
    final id = await attachments.save(
      bytes: Uint8List.fromList(bytes),
      mime: mime,
    );
    return llm
        .chat(
          ChatTurnRequest(
            modelRef: 'p/m',
            messages: [
              Message(role: Role.user, parts: [FilePart(id, mime, name)]),
            ],
          ),
        )
        .toList();
  }

  for (final kind in [
    ProviderKind.openai,
    ProviderKind.anthropic,
    ProviderKind.googleGenAI,
  ]) {
    for (final file in [
      ('text/plain', 'notes.txt'),
      ('text/markdown', 'notes.md'),
      ('text/csv', 'notes.csv'),
      ('application/json', 'notes.json'),
    ]) {
      test('$kind inlines ${file.$2} as named UTF-8 text', () async {
        final llm = await service(kind);
        final content = 'name,value\nhello,世界';

        await send(llm, file.$1, file.$2, utf8.encode(content));

        final body = bodies.single;
        if (kind == ProviderKind.googleGenAI) {
          final parts = ((body['contents'] as List).single as Map)['parts'];
          expect(parts, [
            {'text': contains(file.$2)},
          ]);
          expect(((parts as List).single as Map)['text'], contains(content));
        } else {
          final text = ((body['messages'] as List).single as Map)['content'];
          expect(text, isA<String>());
          expect(text, contains(file.$2));
          expect(text, contains(content));
        }
      });
    }
    test('$kind retains PDF binary input', () async {
      final llm = await service(kind);
      final bytes = utf8.encode('%PDF-1.4');

      await send(llm, 'application/pdf', 'paper.pdf', bytes);

      final body = bodies.single;
      switch (kind) {
        case ProviderKind.googleGenAI:
          expect(body['contents'], [
            {
              'role': 'user',
              'parts': [
                {
                  'inlineData': {
                    'mimeType': 'application/pdf',
                    'data': base64Encode(bytes),
                  },
                },
              ],
            },
          ]);
        case ProviderKind.anthropic:
          expect(body['messages'], [
            {
              'role': 'user',
              'content': [
                {
                  'type': 'document',
                  'source': {
                    'type': 'base64',
                    'media_type': 'application/pdf',
                    'data': base64Encode(bytes),
                  },
                },
              ],
            },
          ]);
        default:
          expect(body['messages'], [
            {
              'role': 'user',
              'content': [
                {
                  'type': 'file',
                  'file': {
                    'filename': 'paper.pdf',
                    'file_data':
                        'data:application/pdf;base64,${base64Encode(bytes)}',
                  },
                },
              ],
            },
          ]);
      }
    });
  }
  // REG-233.2: Responses keeps a text file as a file input only for a model
  // with document support; without it the file goes as text, as elsewhere.
  for (final documents in [true, false]) {
    test('GPT-6 sends a text file as ${documents ? 'a file input' : 'text'} '
        '${documents ? 'with' : 'without'} document support', () async {
      final llm = await service(
        ProviderKind.openai,
        apiName: 'gpt-6',
        documents: documents,
      );

      await send(llm, 'text/plain', 'notes.md', utf8.encode('hello'));

      expect(
        [
          for (final item in bodies.single['input'] as List)
            for (final part in (item as Map)['content'] as List)
              (part as Map)['type'],
        ],
        [documents ? 'input_file' : 'input_text'],
      );
    });
  }
  // A playable video: it goes byte for byte where it goes at all, as
  // attached (owner, 2026-11-27).
  final clip = [
    ...[0, 0, 0, 16], ...ascii.encode('ftypisom'), ...[0, 0, 2, 0], //
    ...[0, 0, 0, 10], ...ascii.encode('mdat'), 1, 2, //
    ...[0, 0, 0, 8], ...ascii.encode('moov'),
  ];
  test('video unsupported by model is rejected before HTTP', () async {
    final llm = await service(ProviderKind.googleGenAI);

    // A playable video, so it is the model's lack of video input that
    // refuses it.
    final events = await send(llm, 'video/mp4', 'clip.mp4', clip);

    final error = events.whereType<StreamError>().single.error;
    expect(error.kind, LlmErrorKind.badRequest);
    expect(error.message, 'Unsupported attachment type: video/mp4');
    expect(bodies, isEmpty);
  });
  test('video supported by model reaches Gemini as video input', () async {
    final llm = await service(ProviderKind.googleGenAI, video: true);

    await send(llm, 'video/mp4', 'clip.mp4', clip);

    expect(bodies.single['contents'], [
      {
        'role': 'user',
        'parts': [
          {
            'inlineData': {'mimeType': 'video/mp4', 'data': base64Encode(clip)},
          },
        ],
      },
    ]);
  });
  test('unknown binary documents are rejected before HTTP', () async {
    final llm = await service(ProviderKind.openai);

    final events = await send(llm, 'application/octet-stream', 'file.bin', [
      1,
      2,
    ]);

    expect(
      events.whereType<StreamError>().single.error.kind,
      LlmErrorKind.badRequest,
    );
    expect(bodies, isEmpty);
  });
}
