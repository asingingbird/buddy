import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm.dart';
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

class _Echo implements BuddyTool {
  final inputs = <Map<String, dynamic>>[];
  @override
  String get name => 'echo_label';
  @override
  ToolNetwork get network => ToolNetwork.none;
  @override
  ToolSpec spec(ToolContext context) => ToolSpec(
    name: name,
    description: 'Echo label.',
    parameters: const {
      'type': 'object',
      'properties': {
        'label': {'type': 'string'},
      },
      'required': ['label'],
    },
  );
  @override
  Future<ToolResult> run(
    Map<String, dynamic> input,
    ToolContext context,
  ) async {
    inputs.add(input);
    return const ToolResult('<text>');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'recorded gateway Responses turn replays attachment and tool continuation',
    () async {
      final fixture = await ProviderTrafficFixture.load(
        'gateway_openai_responses',
      );
      expect(fixture.json['provenance'], 'recorded-redacted');
      expect(fixture.json['provider'], 'openai_compatible_gateway_responses');
      final root = await Directory.systemTemp.createTemp(
        'buddy-responses-fixture',
      );
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await db.close();
        PathProviderPlatform.instance = previous;
        await root.delete(recursive: true);
      });
      final repo = ProviderRepo(db);
      final model = fixture.scenario['model'] as String;
      await repo.upsertProvider(
        const Provider(
          id: 'p',
          name: 'Hub fixture',
          kind: ProviderKind.openai,
          baseUrl: 'https://fixture.invalid',
          keyRef: 'key',
        ),
      );
      await repo.upsertModel(
        Model(
          id: 'm',
          providerId: 'p',
          apiName: model,
          displayName: model,
          caps: ModelCapabilities.infer(model),
        ),
      );
      FlutterSecureStorage.setMockInitialValues({});
      final keys = KeyringSecureKeyStore();
      await keys.write('key', 'local-key');
      final store = AttachmentStore(db);
      final fileId = await store.save(
        bytes: Uint8List.fromList(utf8.encode('<attachment>')),
        mime: 'text/plain',
      );
      final requests = <Map<String, dynamic>>[];
      final adapter = OpenAiAdapter(dio: fixture.llmDio(requests));
      final service = LlmService(
        adapters: {ProviderKind.openai: adapter},
        providers: repo,
        keys: keys,
        attachments: store,
      );
      final tool = _Echo();
      final events = await service
          .chat(
            ChatTurnRequest(
              modelRef: 'p/m',
              reasoning: ReasoningEffort.minimal,
              maxOutputTokens: 512,
              extraTools: [tool],
              messages: [
                Message(
                  role: Role.user,
                  parts: [
                    const TextPart('<text>'),
                    FilePart(fileId, 'text/plain', 'notes.txt'),
                  ],
                ),
              ],
            ),
          )
          .toList();
      expect(events.whereType<StreamError>(), isEmpty);
      expect(events.whereType<StreamDone>().single.reason, FinishReason.stop);
      expect(events.whereType<TextDelta>(), isNotEmpty);
      expect(tool.inputs, [
        {'label': '<text>'},
      ]);
      expect(requests, hasLength(2));
      expect(requests.first['reasoning']['effort'], 'low');
      final content = (requests.first['input'] as List).last['content'] as List;
      expect(content.last['type'], 'input_file');
      expect(content.last['filename'], 'notes.txt');
      expect(content.last['file_data'], startsWith('data:text/plain;base64,'));
      final replay = requests.last['input'] as List;
      final call = replay
          .where((item) => item['type'] == 'function_call')
          .single;
      final output = replay
          .where((item) => item['type'] == 'function_call_output')
          .single;
      expect(output['call_id'], call['call_id']);
      expect(call['id'], isNot(call['call_id']));
      expect(jsonDecode(call['arguments'] as String), tool.inputs.single);
      for (final request in requests) {
        expect(request['store'], false);
        expect(request['include'], ['reasoning.encrypted_content']);
      }
      final recordedUsage = fixture.entries
          .where(
            (entry) =>
                entry['kind'] == 'sse' &&
                entry['data'] is Map &&
                entry['data']['type'] == 'response.completed',
          )
          .map((entry) => entry['data']['response']['usage'] as Map)
          .toList();
      final usage = events.whereType<UsageReport>().toList();
      expect(usage, hasLength(recordedUsage.length));
      for (var i = 0; i < usage.length; i++) {
        expect(usage[i].promptTokens, recordedUsage[i]['input_tokens']);
        expect(usage[i].completionTokens, recordedUsage[i]['output_tokens']);
      }
    },
  );
}
