import 'dart:async';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/search/search_backend.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:buddy/services/search/search_service.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class _Tools extends APIClient {
  @override
  ProviderKind get kind => ProviderKind.openAiCompatible;
  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    yield const ToolCallStart('search', 'web_search');
    yield const ToolCallArgsDelta('search', '{"query":"query"}');
    yield const StreamDone(FinishReason.toolCalls);
  }

  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials creds, {
    CancelToken? cancelToken,
  }) => throw UnimplementedError();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'CHAT-11 cancelling search cancels HTTP without a fallback request',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final keys = KeyringSecureKeyStore();
      final config = SearchConfigRepo(SettingsRepo(db), keys);
      final providers = ProviderRepo(db);
      await keys.write('key', 'test');
      await providers.upsertProvider(
        const Provider(
          id: 'p',
          name: 'P',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.com',
          keyRef: 'key',
        ),
      );
      await providers.upsertModel(
        const Model(id: 'm', providerId: 'p', apiName: 'm', displayName: 'M'),
      );
      final started = Completer<RequestOptions>();
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              started.complete(options);
            },
          ),
        );
      addTearDown(dio.close);
      final service = SearchService(
        backends: {'exa': ExaSearchBackend(dio: dio)},
        config: config,
      );
      final llm = LlmService(
        adapters: {ProviderKind.openAiCompatible: _Tools()},
        providers: providers,
        keys: keys,
        attachments: AttachmentStore(db),
        search: service,
      );
      final cancel = LlmCancelToken();

      final searching = llm
          .chat(
            const ChatTurnRequest(
              modelRef: 'p/m',
              webSearch: true,
              messages: [
                Message(role: Role.user, parts: [TextPart('hello')]),
              ],
            ),
            cancel: cancel,
          )
          .toList();
      final request = await started.future;
      final token = request.cancelToken;
      if (token == null) {
        dio.close(force: true);
        expect(token, isNotNull);
        return;
      }
      cancel.cancel();
      final events = await searching;

      expect(request.cancelToken?.isCancelled, isTrue);
      expect(events.whereType<ToolRan>(), isEmpty);
    },
  );
}
