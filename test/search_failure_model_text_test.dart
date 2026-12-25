// What the model is told when a web search fails (LLM-54 line 2): what
// failed, in fixed words, never the operating system's own text, its error
// number, a file path in the user's folder or the exception's type. Only
// local fakes are contacted: a fake model and a loopback server.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/search/search_backend.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:buddy/services/search/search_service.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/self_signed_cert.dart';

/// Calls web_search on its first turn and answers on the second, keeping
/// every request: the model's view. [onFirstRequest] runs once the tool has
/// been offered, before the search.
class _SearchingModel extends APIClient {
  _SearchingModel(this.onFirstRequest);
  final void Function() onFirstRequest;
  final requests = <LlmRequest>[];

  @override
  ProviderKind get kind => ProviderKind.openAiCompatible;

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    requests.add(request);
    if (requests.length == 1) {
      onFirstRequest();
      yield const ToolCallStart('search', 'web_search');
      yield const ToolCallArgsDelta('search', '{"query":"weather"}');
      yield const ToolCallEnd('search');
      yield const StreamDone(FinishReason.toolCalls);
    } else {
      yield const TextDelta('ok');
      yield const StreamDone(FinishReason.stop);
    }
  }

  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials creds, {
    CancelToken? cancelToken,
  }) async => const ProviderProbeResult(ok: true);
}

/// The error a key store or settings file the app can't open gives: its
/// path, in the user's folder, and the operating system's words.
const _unreadable = PathAccessException(
  '/home/someone/.local/share/app/secure_store.enc',
  OSError('Permission denied', 13),
  'Cannot open file',
);

/// Keys in memory that can no longer be read once [broken].
class _Keys implements SecureKeyStore {
  final map = <String, String>{};
  var broken = false;
  @override
  Future<void> write(String keyRef, String secret) async =>
      map[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async {
    if (broken) throw _unreadable;
    return map[keyRef];
  }

  @override
  Future<void> delete(String keyRef) async => map.remove(keyRef);
  @override
  Future<bool> has(String keyRef) async {
    if (broken) throw _unreadable;
    return map.containsKey(keyRef);
  }
}

/// Search settings that can no longer be loaded once [broken].
class _Config extends SearchConfigRepo {
  _Config(super.settings, super.keys);
  var broken = false;
  @override
  Future<SearchConfig> load() async {
    if (broken) throw _unreadable;
    return super.load();
  }
}

/// A loopback server that reads each request, then resets the connection
/// (SO_LINGER 0 on Linux, then destroy), as a network that breaks off a
/// connection does; elsewhere it closes it, which fails the same way.
Future<ServerSocket> _resettingServer() async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((socket) {
    socket.listen((_) {
      if (Platform.isLinux) {
        socket.setRawOption(
          RawSocketOption(
            RawSocketOption.levelSocket,
            13, // SO_LINGER
            Uint8List.fromList([1, 0, 0, 0, 0, 0, 0, 0]),
          ),
        );
      }
      socket.destroy();
    }, onError: (_) {});
  });
  return server;
}

void main() {
  late AppDatabase db;
  late _Keys keys;
  late _Config config;
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    keys = _Keys();
    config = _Config(SettingsRepo(db), keys);
    await config.setEngineOrder(['tavily']);
    await config.addKey('tavily', 'tvly-k');
  });
  tearDown(() => db.close());

  /// The tool result the model's next request holds after one search, with
  /// [breakIt] run once the tool was offered.
  Future<String> toolResult(void Function() breakIt) async {
    final providers = ProviderRepo(db);
    await providers.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'GW',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://x/v1',
        keyRef: 'p1.key',
      ),
    );
    await providers.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'model-x',
        displayName: 'X',
        caps: ent.ModelCapabilities(tools: true),
      ),
    );
    // The model's own key is kept apart from the search keys.
    final modelKeys = _Keys();
    await modelKeys.write('p1.key', 'sk-x');
    final model = _SearchingModel(breakIt);
    final llm = LlmService(
      adapters: {ProviderKind.openAiCompatible: model},
      providers: providers,
      keys: modelKeys,
      attachments: AttachmentStore(db),
      search: SearchService(
        backends: {'tavily': TavilySearchBackend()},
        config: config,
        sleep: (_) async {},
      ),
    );
    final events = await llm
        .chat(
          const ChatTurnRequest(
            modelRef: 'p1/m1',
            webSearch: true,
            messages: [
              Message(role: Role.user, parts: [TextPart('look it up')]),
            ],
          ),
        )
        .toList();
    expect(events.whereType<StreamError>(), isEmpty);
    expect(model.requests, hasLength(2));
    return model.requests.last.messages
        .where((m) => m.role == Role.tool)
        .expand((m) => m.parts)
        .whereType<ToolResultPart>()
        .single
        .result;
  }

  Matcher toldInFixedWords(String words) => allOf([
    startsWith('Web search failed: $words\n'),
    for (final leak in [
      'OS Error',
      'errno',
      'reset by peer',
      'Permission denied',
      '/home/',
      '127.0.0.1',
      'Exception',
    ])
      isNot(contains(leak)),
  ]);

  test('a connection the network breaks off', () async {
    final server = await _resettingServer();
    addTearDown(server.close);
    await config.setBaseUrl('tavily', 'http://127.0.0.1:${server.port}/s');
    await config.setOverrideEnabled('tavily', true);
    expect(
      await toolResult(() {}),
      toldInFixedWords('Network error: the connection failed.'),
    );
  });

  // Named, as Chat names it, not called a network error (the owner's
  // BD-LLM-MAPPING B, 2026-12-01).
  test('a certificate this device doesn\'t trust', () async {
    final untrusted = selfSignedCertificate();
    final server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      SecurityContext()
        ..useCertificateChainBytes(utf8.encode(untrusted.certificate))
        ..usePrivateKeyBytes(utf8.encode(untrusted.privateKey)),
    );
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      await request.drain<void>();
      await request.response.close();
    });
    await config.setBaseUrl('tavily', 'https://127.0.0.1:${server.port}/s');
    await config.setOverrideEnabled('tavily', true);
    expect(
      await toolResult(() {}),
      toldInFixedWords(
        "The server's certificate isn't trusted on this device.",
      ),
    );
  });

  test('a key store that can no longer be read', () async {
    expect(
      await toolResult(() => keys.broken = true),
      toldInFixedWords(SearchService.settingsUnreadable),
    );
  });

  test('search settings that can no longer be loaded', () async {
    expect(
      await toolResult(() => config.broken = true),
      toldInFixedWords(SearchService.settingsUnreadable),
    );
  });
}
