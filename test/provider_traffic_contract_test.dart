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
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/provider_traffic_replay.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

/// Only the external tool's implementation is substituted. The actual service
/// dispatches calls, accumulates argument deltas and builds continuation history.
class _FixtureTool implements BuddyTool {
  _FixtureTool(this.name);
  @override
  final String name;
  final inputs = <Map<String, dynamic>>[];
  @override
  ToolNetwork get network => ToolNetwork.none;
  @override
  ToolSpec spec(ToolContext ctx) => ToolSpec(
    name: name,
    description: 'Fixture tool',
    parameters: const {'type': 'object', 'properties': <String, dynamic>{}},
  );
  @override
  Future<ToolResult> run(Map<String, dynamic> input, ToolContext ctx) async {
    inputs.add(input);
    return const ToolResult('<text>');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final provider in ['openai', 'anthropic', 'gemini']) {
    test(
      '$provider documented stream: attachment and real tool continuation',
      () async {
        final fixture = await ProviderTrafficFixture.load('${provider}_llm');
        final root = await Directory.systemTemp.createTemp('provider-contract');
        final previous = PathProviderPlatform.instance;
        PathProviderPlatform.instance = _Paths(root.path);
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(() async {
          await db.close();
          PathProviderPlatform.instance = previous;
          await root.delete(recursive: true);
        });
        final requests = <Map<String, dynamic>>[];
        final dio = fixture.llmDio(requests);
        final kind = switch (provider) {
          'openai' => ProviderKind.openai,
          'anthropic' => ProviderKind.anthropic,
          _ => ProviderKind.googleGenAI,
        };
        final adapter = switch (provider) {
          'openai' => OpenAiAdapter(dio: dio),
          'anthropic' => AnthropicAdapter(dio: dio),
          _ => GoogleGenAiAdapter(dio: dio),
        };
        final repo = ProviderRepo(db);
        await repo.upsertProvider(
          Provider(
            id: 'p',
            name: provider,
            kind: kind,
            baseUrl: 'https://fixture.invalid',
            keyRef: 'key',
          ),
        );
        await repo.upsertModel(
          Model(
            id: 'm',
            providerId: 'p',
            apiName: fixture.scenario['model'] as String,
            displayName: 'fixture',
          ),
        );
        FlutterSecureStorage.setMockInitialValues({});
        final keys = KeyringSecureKeyStore();
        await keys.write('key', 'local-test-key');
        final store = AttachmentStore(db);
        final fileId = await store.save(
          bytes: Uint8List.fromList(utf8.encode('<attachment>')),
          mime: 'text/markdown',
        );
        final tools = (fixture.scenario['tools'] as List)
            .cast<String>()
            .map(_FixtureTool.new)
            .toList();
        final service = LlmService(
          adapters: {kind: adapter},
          providers: repo,
          keys: keys,
          attachments: store,
        );
        final events = await service
            .chat(
              ChatTurnRequest(
                modelRef: 'p/m',
                extraTools: tools,
                messages: [
                  Message(
                    role: Role.user,
                    parts: [
                      const TextPart('<text>'),
                      FilePart(fileId, 'text/markdown', 'notes.md'),
                    ],
                  ),
                ],
              ),
            )
            .toList();
        expect(events.whereType<StreamError>(), isEmpty);
        expect(events.whereType<StreamDone>().last.reason, FinishReason.stop);
        expect(events.whereType<TextDelta>(), isNotEmpty);
        expect(tools.expand((tool) => tool.inputs), isNotEmpty);
        expect(
          requests.length,
          fixture.entries
              .where((e) => e['kind'] == 'sse')
              .map((e) => e['exchange'])
              .toSet()
              .length,
        );
        expect(requests.length, greaterThanOrEqualTo(2));
        // Every continuation retains the local attachment instead of reverting to
        // a PDF-only file block or dropping the user's original file.
        for (final request in requests) {
          expect(jsonEncode(request), contains('notes.md'));
          expect(jsonEncode(request), contains('<attachment>'));
        }
        if (provider == 'gemini') {
          final firstParts = <dynamic>[
            for (final entry in fixture.entries.where(
              (e) => e['kind'] == 'sse' && e['exchange'] == 0,
            ))
              for (final candidate
                  in ((entry['data'] as Map)['candidates'] as List? ??
                      const []))
                ...((candidate['content'] as Map?)?['parts'] as List? ??
                    const []),
          ];
          final calls = firstParts
              .where((p) => p['functionCall'] != null)
              .length;
          expect(calls, greaterThanOrEqualTo(2));
          final contents = requests[1]['contents'] as List;
          final callContent = contents.firstWhere(
            (c) => (c['parts'] as List).any((p) => p['functionCall'] != null),
          );
          expect(
            callContent['parts'],
            firstParts,
          ); // signature, absence and order are verbatim
          final responses = contents
              .where(
                (c) => (c['parts'] as List).any(
                  (p) => p['functionResponse'] != null,
                ),
              )
              .toList();
          expect(responses, hasLength(1));
          expect(
            (responses.single['parts'] as List).where(
              (p) => p['functionResponse'] != null,
            ),
            hasLength(calls),
          );
        }
      },
    );
  }
}
