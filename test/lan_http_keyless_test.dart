// Plain HTTP to a server on the local network, only while no key goes with
// the request (owner, 2026-11-29, LAN-HTTP C): the rule, every place it is
// checked (where an address is saved and where it is used), and a provider
// saved without a key.
import 'dart:io';

import 'package:buddy/core/host_address.dart';
import 'package:buddy/core/remote_endpoint.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/features/agents/workshop/helper_skills.dart';
import 'package:buddy/features/agents/workshop/workshop_helper.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/services/mcp/buddy_agents_server.dart';
import 'package:buddy/services/mcp/mcp_client.dart';
import 'package:buddy/services/mcp/mcp_server_proposal.dart';
import 'package:buddy/services/mcp/mcp_server_service.dart';
import 'package:buddy/services/search/search_backend.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:buddy/services/search/search_service.dart';
import 'package:buddy/ui/widgets/missing_key_banner.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// A key store in memory that says when an absent key was read: a provider
/// saved without a key must never ask for one.
class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  final readsOfAbsent = <String>[];
  @override
  Future<String?> read(String ref) async {
    if (!values.containsKey(ref)) readsOfAbsent.add(ref);
    return values[ref];
  }

  @override
  Future<void> write(String ref, String value) async => values[ref] = value;
  @override
  Future<void> delete(String ref) async => values.remove(ref);
  @override
  Future<bool> has(String ref) async => values.containsKey(ref);
}

/// Records each request and answers it with an empty model list, so nothing
/// leaves the test.
({Dio dio, List<RequestOptions> requests}) _recordingDio() {
  final requests = <RequestOptions>[];
  final dio = Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requests.add(options);
          handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 200,
              data: <String, Object?>{'data': <Object?>[]},
            ),
          );
        },
      ),
    );
  return (dio: dio, requests: requests);
}

class _FakeChat extends APIClient {
  ProviderCredentials? lastCreds;
  @override
  ProviderKind get kind => ProviderKind.openAiCompatible;
  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    lastCreds = creds;
    yield const StreamDone(FinishReason.stop);
  }

  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials c, {
    CancelToken? cancelToken,
  }) async => const ProviderProbeResult(ok: true);
}

class _Backend extends SearchBackend {
  _Backend(this.id, {this.requiresKey = true});
  @override
  final String id;
  @override
  final bool requiresKey;
  final overrides = <String?>[];
  @override
  String get label => id;
  @override
  String get defaultEndpoint => 'https://$id.example/search';
  @override
  Future<SearchResponse> search(
    SearchQuery query, {
    required String apiKey,
    String? baseUrlOverride,
    CancelToken? cancelToken,
  }) async {
    overrides.add(baseUrlOverride);
    return const SearchResponse(
      results: [
        SearchResult(title: 't', url: 'https://r.example', snippet: 's'),
      ],
    );
  }
}

const _lan = [
  'http://192.168.1.10:11434/v1',
  'http://10.0.0.5:1234/v1',
  'http://172.16.0.1/v1',
  'http://172.31.255.254/v1',
  'http://169.254.10.20/v1',
  'http://[fd12:3456::1]:8080/v1',
  'http://[fe80::1%25en0]:11434/v1',
  'http://[::ffff:192.168.1.10]/v1',
  'http://studio.local:1234/v1',
  'http://Studio.Local.:1234/v1',
  'ws://192.168.1.10:8080/socket',
  // The same address written as numbers in other forms (LLM-53's reading).
  'http://3232235786:11434/v1',
  'http://0xc0.0xa8.1.10/v1',
  'http://192.168.266/v1',
  'HTTP:////192.168.1.2:8080',
];

const _notLan = [
  'http://api.example.com/v1',
  'http://8.8.8.8/v1',
  'http://172.15.0.1/v1',
  'http://172.32.0.1/v1',
  'http://100.64.0.1/v1',
  'http://[2001:db8::1]/v1',
  'http://127.0.0.2/v1',
  'http://nas:11434/v1',
  'http://local/v1',
  'http://studio.local.example.com/v1',
  'http://192.168.1.10.nip.io/v1',
  'http://printer..local/v1',
  'http://1.2.3.256/v1',
  'ws://example.com/socket',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the rule', () {
    for (final url in _lan) {
      test('a local network address with no key may use plain HTTP: $url', () {
        expect(requireSafeRemoteEndpoint(url, withKey: false), url);
      });
      test('a key asks for HTTPS again: $url', () {
        expect(
          () => requireSafeRemoteEndpoint(url, withKey: true),
          throwsA(
            isA<EndpointSecurityException>().having(
              (e) => e.reason,
              'reason',
              EndpointSecurityReason.insecureTransport,
            ),
          ),
        );
      });
    }
    for (final url in _notLan) {
      test('any other address still needs HTTPS, key or not: $url', () {
        for (final withKey in [false, true]) {
          expect(
            () => requireSafeRemoteEndpoint(url, withKey: withKey),
            throwsA(isA<EndpointSecurityException>()),
          );
        }
      });
    }
    test('this device and HTTPS are unchanged, with a key too', () {
      for (final url in [
        'http://localhost:11434/v1',
        'http://127.0.0.1:8080',
        'http://[::1]:8080',
        'https://192.168.1.10/v1',
        'https://api.example.com/v1',
      ]) {
        expect(requireSafeRemoteEndpoint(url, withKey: true), url);
      }
    });
    test('a username in the address is refused on the local network too', () {
      expect(
        () => requireSafeRemoteEndpoint(
          'http://user:pass@192.168.1.10/v1',
          withKey: false,
        ),
        throwsA(
          isA<EndpointSecurityException>().having(
            (e) => e.reason,
            'reason',
            EndpointSecurityReason.embeddedCredentials,
          ),
        ),
      );
    });
    test('isLocalNetworkHost reads hosts as URLs give them', () {
      for (final host in [
        '192.168.0.1',
        '10.255.255.255',
        '172.20.1.1',
        '169.254.0.1',
        'fc00::1',
        'fdff::1',
        'fe80::1',
        'febf::1',
        '[fd00::1]',
        'fe80::1%25en0',
        '::ffff:10.0.0.1',
        'printer.local',
        'printer.local.',
        '192.168.1',
        '0300.0250.1.1',
      ]) {
        expect(isLocalNetworkHost(host), isTrue, reason: host);
      }
      for (final host in [
        '',
        'localhost',
        '127.0.0.1',
        '::1',
        '11.0.0.1',
        '192.169.0.1',
        'fec0::1',
        'fbff::1',
        '::ffff:8.8.8.8',
        'local',
        '.local',
        'nas',
        'example.com',
        'site.1',
      ]) {
        expect(isLocalNetworkHost(host), isFalse, reason: host);
      }
    });
  });

  group('providers', () {
    test('a key-less request dials a local server with no Authorization; '
        'one with a key never dials', () async {
      final (:dio, :requests) = _recordingDio();
      final adapter = OpenAiAdapter(
        dio: dio,
        kind: ProviderKind.openAiCompatible,
      );
      const url = 'http://192.168.1.10:11434/v1';
      await adapter.probe(const ProviderCredentials(apiKey: '', baseUrl: url));
      expect(requests, isNotEmpty);
      expect(requests.first.uri.host, '192.168.1.10');
      expect(
        requests.every((r) => !r.headers.containsKey('Authorization')),
        isTrue,
      );
      requests.clear();
      await expectLater(
        adapter.probe(
          const ProviderCredentials(apiKey: 'must-not-leak', baseUrl: url),
        ),
        throwsA(isA<EndpointSecurityException>()),
      );
      expect(requests, isEmpty);
    });

    // The key is checked where it is used, in every adapter (115465b2): a
    // row with a key and a plain-HTTP local address can reach the database
    // by a path the save checks don't see (a restore, below). LLM-58
    // line 11: only the OpenAI-compatible adapter was tested.
    for (final (name, adapter) in <(String, APIClient Function(Dio))>[
      (
        'OpenAI-compatible',
        (dio) => OpenAiAdapter(dio: dio, kind: ProviderKind.openAiCompatible),
      ),
      ('Anthropic', (dio) => AnthropicAdapter(dio: dio)),
      ('Google GenAI', (dio) => GoogleGenAiAdapter(dio: dio)),
    ]) {
      for (final url in [
        'http://192.168.1.10:11434/v1',
        'http://10.0.0.5/v1',
        'http://homeserver.local:11434',
      ]) {
        test('$name never sends a key to $url', () async {
          final (:dio, :requests) = _recordingDio();
          final client = adapter(dio);
          final creds = ProviderCredentials(
            apiKey: 'must-not-leak',
            baseUrl: url,
          );
          await expectLater(
            client.probe(creds),
            throwsA(isA<EndpointSecurityException>()),
          );
          await expectLater(
            client
                .streamChat(
                  const LlmRequest(
                    modelApiName: 'm',
                    messages: [
                      Message(role: Role.user, parts: [TextPart('hi')]),
                    ],
                  ),
                  creds,
                  cancelToken: CancelToken(),
                )
                .toList(),
            throwsA(isA<EndpointSecurityException>()),
          );
          expect(requests, isEmpty);
        });
      }
    }

    late AppDatabase db;
    late _Keys keys;
    late ProviderContainer container;
    late ProvidersController ctl;

    Future<ent.Provider> only() async => (await container.read(
      providersControllerProvider.future,
    )).providers.firstWhere((p) => p.id != ent.kLocalProviderId);

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      keys = _Keys();
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(keys),
        ],
      );
      ctl = container.read(providersControllerProvider.notifier);
      await container.read(providersControllerProvider.future);
    });
    tearDown(() async {
      container.dispose();
      await db.close();
    });

    test('an OpenAI-compatible server is saved without a key, at a plain-HTTP '
        'local address', () async {
      await ctl.addProvider(
        name: 'Ollama',
        kind: ProviderKind.openAiCompatible,
        apiKey: '  ',
        baseUrl: 'http://192.168.1.10:11434/v1',
      );
      final p = await only();
      expect(p.baseUrl, 'http://192.168.1.10:11434/v1');
      expect(p.keyless, isTrue);
      expect(p.keyRef, '');
      expect(p.keyPreview, '');
      expect(keys.values, isEmpty);
      // It needs no key, so the missing-key banner leaves it out.
      expect(MissingKeyBanner.keylessAmong([p]), isEmpty);
    });

    test(
      'with a key, the same address is refused and nothing is stored',
      () async {
        await expectLater(
          ctl.addProvider(
            name: 'Ollama',
            kind: ProviderKind.openAiCompatible,
            apiKey: 'sk-local',
            baseUrl: 'http://192.168.1.10:11434/v1',
          ),
          throwsA(isA<EndpointSecurityException>()),
        );
        expect(keys.values, isEmpty);
        expect(
          (await container.read(
            providersControllerProvider.future,
          )).providers.where((p) => p.id != ent.kLocalProviderId),
          isEmpty,
        );
      },
    );

    test('a vendor\'s own API and cloud speech still need a key', () async {
      for (final (kind, headers) in [
        (ProviderKind.openai, const <String, String>{}),
        (ProviderKind.anthropic, const <String, String>{}),
        (ProviderKind.openAiCompatible, const {'x-voice-vendor': 'openai'}),
      ]) {
        expect(
          providerKeyOptional(kind, extraHeaders: headers),
          isFalse,
          reason: '$kind $headers',
        );
        await expectLater(
          ctl.addProvider(
            name: 'X',
            kind: kind,
            apiKey: '',
            baseUrl: 'https://api.example.com',
            extraHeaders: headers,
          ),
          throwsA(isA<ArgumentError>()),
        );
      }
      expect(providerKeyOptional(ProviderKind.openAiCompatible), isTrue);
    });

    test('setting a key on a plain-HTTP local server asks for HTTPS again; '
        'with HTTPS the key gets a slot', () async {
      await ctl.addProvider(
        name: 'Ollama',
        kind: ProviderKind.openAiCompatible,
        apiKey: '',
        baseUrl: 'http://192.168.1.10:11434/v1',
      );
      final keyless = await only();
      await expectLater(
        ctl.updateProvider(
          keyless,
          name: 'Ollama',
          baseUrl: keyless.baseUrl,
          newKey: 'sk-turned-on',
        ),
        throwsA(isA<EndpointSecurityException>()),
      );
      expect(keys.values, isEmpty);
      expect((await only()).keyless, isTrue);
      // A rename keeps it key-less and allowed.
      await ctl.updateProvider(
        keyless,
        name: 'Studio',
        baseUrl: keyless.baseUrl,
      );
      expect((await only()).name, 'Studio');
      await ctl.updateProvider(
        await only(),
        name: 'Studio',
        baseUrl: 'https://studio.example.com/v1',
        newKey: 'sk-turned-on',
      );
      final keyed = await only();
      expect(keyed.keyless, isFalse);
      expect(keyed.keyRef, '${keyed.id}.key');
      expect(keys.values[keyed.keyRef], 'sk-turned-on');
      // And now the local address is refused for it.
      await expectLater(
        ctl.updateProvider(
          keyed,
          name: 'Studio',
          baseUrl: 'http://192.168.1.10:11434/v1',
        ),
        throwsA(isA<EndpointSecurityException>()),
      );
    });

    test('Test connection: a draft with no key reaches the check, a key is '
        'refused there', () async {
      await expectLater(
        ctl.probeDraft(
          kind: ProviderKind.openAiCompatible,
          apiKey: 'sk-local',
          baseUrl: 'http://192.168.1.10:11434/v1',
        ),
        throwsA(isA<EndpointSecurityException>()),
      );
      expect(
        await ctl.probeDraft(
          kind: ProviderKind.openai,
          apiKey: '',
          baseUrl: 'http://192.168.1.10:11434/v1',
        ),
        isA<FailedProviderProbe>().having(
          (r) => r.error.kind,
          'kind',
          LlmErrorKind.authMissing,
        ),
      );
    });

    test(
      'a chat with a key-less provider sends no key and asks for none',
      () async {
        final repo = ProviderRepo(db);
        await repo.upsertProvider(
          const ent.Provider(
            id: 'lan',
            name: 'Ollama',
            kind: ProviderKind.openAiCompatible,
            baseUrl: 'http://192.168.1.10:11434/v1',
            keyRef: '',
          ),
        );
        await repo.upsertModel(
          const ent.Model(
            id: 'm',
            providerId: 'lan',
            apiName: 'llama',
            displayName: 'Llama',
          ),
        );
        final fake = _FakeChat();
        await LlmService(
              adapters: {ProviderKind.openAiCompatible: fake},
              providers: repo,
              keys: keys,
              attachments: AttachmentStore(db),
            )
            .chat(
              const ChatTurnRequest(
                modelRef: 'lan/m',
                messages: [
                  Message(role: Role.user, parts: [TextPart('hello')]),
                ],
              ),
            )
            .drain<void>();
        expect(fake.lastCreds?.apiKey, '');
        expect(fake.lastCreds?.hasKey, isFalse);
        expect(keys.readsOfAbsent, isEmpty);
      },
    );

    test('a provider whose key a restore left out still asks for it', () async {
      final repo = ProviderRepo(db);
      await repo.upsertProvider(
        const ent.Provider(
          id: 'gw',
          name: 'Gateway',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://gateway.example.com/v1',
          keyRef: 'gw.key',
        ),
      );
      final p = (await repo.allProviders()).firstWhere((p) => p.id == 'gw');
      expect(p.keyless, isFalse);
      expect(MissingKeyBanner.keylessAmong([p]), [p]);
    });
  });

  group('MCP servers', () {
    test('the client refuses a key for a plain-HTTP local server, and takes '
        'none', () {
      const url = 'http://192.168.1.20:8123/mcp';
      expect(McpClient(url).endpoint.host, '192.168.1.20');
      expect(
        () => McpClient(url, headers: const {'Authorization': 'Bearer k'}),
        throwsA(isA<EndpointSecurityException>()),
      );
      // A key in the address is a key too.
      expect(
        () => McpClient('$url?apiKey=k'),
        throwsA(isA<EndpointSecurityException>()),
      );
      expect(
        () => McpClient('http://mcp.example.com/mcp'),
        throwsA(isA<EndpointSecurityException>()),
      );
    });

    // REG-321 line 3: "API key in the URL" may hold its key in the path,
    // which the address alone can't show; Connect sends nothing there.
    test('Connect to a server whose key is in the address\'s path, at a '
        'plain-HTTP local address, is refused before any request', () async {
      const secret = 'http://192.168.1.20:8123/mcp/s3cr3t-t0ken-abcdef';
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final (:dio, :requests) = _recordingDio();
      final service = McpServerService(
        repo: McpServerRepo(db),
        keys: _Keys(),
        dio: dio,
      );
      addTearDown(service.dispose);
      final draft = McpServerConfig(
        id: 'home',
        title: 'Home',
        url: secret,
        authKind: McpAuthKind.url,
        createdAt: DateTime(2026),
      );
      await expectLater(
        service.connect(draft, secret: secret),
        throwsA(isA<EndpointSecurityException>()),
      );
      expect(requests, isEmpty);
      // The same address with no key is still asked (the fake answers no
      // tools list, so that Connect then fails).
      try {
        await service.connect(draft.copyWith(authKind: McpAuthKind.none));
      } on Object catch (_) {}
      expect(requests, isNotEmpty);
      expect(requests.first.uri.toString(), secret);
    });

    test(
      'saving a key for one is refused before anything is written',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final repo = McpServerRepo(db);
        final keys = _Keys();
        final service = McpServerService(repo: repo, keys: keys);
        addTearDown(service.dispose);
        final config = McpServerConfig(
          id: 'home',
          title: 'Home Assistant',
          url: 'http://homeassistant.local:8123/mcp',
          createdAt: DateTime(2026),
        );
        await service.save(config);
        expect((await repo.all()).single.url, config.url);
        await expectLater(
          service.save(
            config.copyWith(authKind: McpAuthKind.bearer),
            secret: 'token',
          ),
          throwsA(isA<EndpointSecurityException>()),
        );
        expect(keys.values, isEmpty);
        expect((await repo.all()).single.authKind, McpAuthKind.none);
      },
    );

    test(
      'the Workshop proposes a key-less local server, not one with a key',
      () {
        Map<String, dynamic> args(String auth) => {
          'name': 'Home',
          'url': 'http://192.168.1.20:8123/mcp',
          'auth': auth,
          'publisher': 'Home Assistant',
          'sourceUrl': 'https://www.home-assistant.io/integrations/mcp_server/',
          'summary': 'Your home.',
        };
        expect(mcpProposalProblem(args('none')), isNull);
        expect(mcpProposalProblem(args('bearer')), contains('https://'));
      },
    );

    // AGT-59 line 5: the helper is told one address rule everywhere, as its
    // Add MCP servers skill and the proposal check have it since LAN-HTTP C.
    test('the helper\'s instructions, its propose tool and its skill name '
        'one address rule', () {
      final propose = BuddyAgentsServer(
        library: () => AgentLibrary.empty,
        onPropose: (d) => d.id,
      ).tools.firstWhere((t) => t.name == 'mcp_server_propose');
      final skill = WorkshopHelperSkills.addMcpServers();
      expect(
        WorkshopHelper.instructions(),
        contains(
          'MCP servers only as remote servers over HTTPS (http:// only for '
          'localhost, and for a key-less server on the local network).',
        ),
      );
      expect(
        propose.description,
        contains(
          'Only remote Streamable HTTP servers, over HTTPS (http:// only '
          'for localhost, and for a local network address when auth is '
          'none)',
        ),
      );
      expect(
        skill,
        contains(
          '(http:// only for localhost, and for a local '
          'network address',
        ),
      );
      expect(
        skill,
        contains(
          'note it must be https:// unless it is on the local network and '
          'takes no key.',
        ),
      );
      expect(skill, isNot(contains('note it must be https://.')));
    });
  });

  group('search engines', () {
    late AppDatabase db;
    late SearchConfigRepo config;
    late _Keys keys;
    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      keys = _Keys();
      config = SearchConfigRepo(SettingsRepo(db), keys);
      await config.setEngineOrder(['exa']);
      await config.setBaseUrl('exa', 'http://192.168.1.30:8080/search');
      await config.setOverrideEnabled('exa', true);
    });
    tearDown(() => db.close());

    test('a key-less engine uses its plain-HTTP local override', () async {
      expect(
        await config.baseUrlFor('exa', withKey: false),
        'http://192.168.1.30:8080/search',
      );
      final exa = _Backend('exa', requiresKey: false);
      final outcome = await SearchService(
        config: config,
        backends: {'exa': exa},
      ).run('query');
      expect(outcome.ok, isTrue);
      expect(exa.overrides, ['http://192.168.1.30:8080/search']);
    });

    test('with a key, the engine is refused there and never called', () async {
      await config.addKey('exa', 'exa-key');
      final exa = _Backend('exa', requiresKey: false);
      final outcome = await SearchService(
        config: config,
        backends: {'exa': exa},
      ).run('query');
      expect(outcome.ok, isFalse);
      expect(exa.overrides, isEmpty);
      await expectLater(
        config.baseUrlFor('exa', withKey: true),
        throwsA(isA<EndpointSecurityException>()),
      );
    });
  });

  group('backups', () {
    late Directory root;
    late PathProviderPlatform previous;
    late AppDatabase source;
    late AppDatabase target;
    late _Keys sourceKeys;
    late _Keys targetKeys;

    ConfigService config(AppDatabase db, _Keys keys) => ConfigService(
      ProviderRepo(db),
      SessionRepo(db),
      DrawingsRepo(db),
      AttachmentStore(db),
      SearchConfigRepo(SettingsRepo(db), keys),
      SettingsRepo(db),
      SavedWordsRepo(db),
      CallRepo(db),
      keys,
      AgentRepo(db),
      McpServerRepo(db),
    );

    Future<File> backup() async {
      final plan = await config(
        source,
        sourceKeys,
      ).prepareBackup(const BackupSelection(secrets: true));
      final file = File('${root.path}/lan.bbk');
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: plan.header,
        entries: Stream.fromIterable(plan.entries),
        secrets: plan.secrets,
        iterations: 100000,
      );
      return file;
    }

    setUp(() async {
      root = await Directory.systemTemp.createTemp('lan-http-backup-');
      previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
      source = AppDatabase(NativeDatabase.memory());
      target = AppDatabase(NativeDatabase.memory());
      sourceKeys = _Keys();
      targetKeys = _Keys();
    });
    tearDown(() async {
      await source.close();
      await target.close();
      PathProviderPlatform.instance = previous;
      await root.delete(recursive: true);
    });

    test('key-less local servers come back as they were', () async {
      await ProviderRepo(source).upsertProvider(
        const ent.Provider(
          id: 'lan',
          name: 'Ollama',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'http://192.168.1.10:11434/v1',
          keyRef: '',
        ),
      );
      await McpServerRepo(source).upsert(
        McpServerConfig(
          id: 'home',
          title: 'Home',
          url: 'http://homeassistant.local:8123/mcp',
          createdAt: DateTime(2026),
        ),
      );
      final file = await backup();
      await config(target, targetKeys).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: approveBackupDestinations,
      );
      final provider = (await ProviderRepo(
        target,
      ).allProviders()).firstWhere((p) => p.id == 'lan');
      expect(provider.baseUrl, 'http://192.168.1.10:11434/v1');
      expect(provider.keyless, isTrue);
      expect(targetKeys.readsOfAbsent, isEmpty);
      expect(
        (await McpServerRepo(target).byId('home'))!.url,
        'http://homeassistant.local:8123/mcp',
      );
    });

    // REG-321 line 2, the provider half (owner, 2026-11-30, REG-321.2 B): a
    // restore keeps this device's key (LAN-HTTP C), so a provider that keeps
    // one keeps its own address too when the backup's is one a key may not go
    // to, as MCP servers do (c92f6aa5): it keeps working, and its key never
    // pairs with plain HTTP. One with no key here takes the approved address.
    for (final mode in ImportMode.values) {
      test('${mode.name} keeps a provider holding a key here off a key-less '
          "backup's plain-HTTP address; one with no key takes it", () async {
        for (final id in ['lan', 'quiet', 'open', 'slot', 'moved', 'carried']) {
          await ProviderRepo(source).upsertProvider(
            ent.Provider(
              id: id,
              name: id,
              kind: ProviderKind.openAiCompatible,
              baseUrl: id == 'moved'
                  ? 'https://new.example.com/v1'
                  : 'http://192.168.1.10:11434/v1',
              // 'carried' brings a key of its own (no Buddy saves one with
              // such an address; a hand-made file might).
              keyRef: id == 'carried' ? 'carried.key' : '',
            ),
          );
          await ProviderRepo(target).upsertProvider(
            ent.Provider(
              id: id,
              name: id,
              kind: ProviderKind.openAiCompatible,
              baseUrl: 'https://$id.example.com/v1',
              // 'open' was saved without a key; 'slot' has a slot a restore
              // left empty; 'quiet' holds a key its row shows no preview of.
              keyRef: id == 'open' ? '' : '$id.key',
              keyPreview: const {'lan', 'moved', 'carried'}.contains(id)
                  ? '••••'
                  : '',
            ),
          );
        }
        await targetKeys.write('lan.key', 'sk-device');
        await targetKeys.write('quiet.key', 'sk-quiet');
        await targetKeys.write('moved.key', 'sk-moved');
        await targetKeys.write('carried.key', 'sk-old');
        await sourceKeys.write('carried.key', 'sk-backup');
        await config(target, targetKeys).importBackup(
          await backup(),
          'Tr0ubad0ur&3',
          target,
          mode: mode,
          resolveDestinations: approveBackupDestinations,
        );
        final merged = {
          for (final p in await ProviderRepo(target).allProviders()) p.id: p,
        };
        expect(merged['lan']!.baseUrl, 'https://lan.example.com/v1');
        expect(merged['lan']!.keyRef, 'lan.key');
        expect(targetKeys.values['lan.key'], 'sk-device');
        // It keeps working: its key goes over HTTPS, as before the restore.
        final (:dio, :requests) = _recordingDio();
        await OpenAiAdapter(
          dio: dio,
          kind: ProviderKind.openAiCompatible,
        ).probe(
          ProviderCredentials(
            apiKey: 'sk-device',
            baseUrl: merged['lan']!.baseUrl,
          ),
        );
        expect(
          requests.single.uri.toString(),
          startsWith('https://lan.example.com/v1/'),
        );
        expect(merged['quiet']!.baseUrl, 'https://quiet.example.com/v1');
        expect(targetKeys.values['quiet.key'], 'sk-quiet');
        // No key on this device: the approved address, as before.
        expect(merged['open']!.baseUrl, 'http://192.168.1.10:11434/v1');
        expect(merged['slot']!.baseUrl, 'http://192.168.1.10:11434/v1');
        // With a key, an HTTPS address is taken as approved.
        expect(merged['moved']!.baseUrl, 'https://new.example.com/v1');
        expect(targetKeys.values['moved.key'], 'sk-moved');
        // The backup's own key comes with the address it was made for, as
        // an MCP server's sign-in does; a key is refused over HTTP when used.
        expect(merged['carried']!.baseUrl, 'http://192.168.1.10:11434/v1');
        expect(targetKeys.values['carried.key'], 'sk-backup');
        expect(targetKeys.readsOfAbsent, isEmpty);
      });
    }

    test('a server with a key at such an address is not restored', () async {
      await McpServerRepo(source).upsert(
        McpServerConfig(
          id: 'home',
          title: 'Home',
          url: 'http://homeassistant.local:8123/mcp',
          authKind: McpAuthKind.bearer,
          createdAt: DateTime(2026),
        ),
      );
      await sourceKeys.write(McpServerConfig.keyRefFor('home'), 'token');
      final file = await backup();
      await expectLater(
        config(target, targetKeys).importBackup(
          file,
          'Tr0ubad0ur&3',
          target,
          resolveDestinations: approveBackupDestinations,
        ),
        throwsA(anything),
      );
      expect(await McpServerRepo(target).byId('home'), isNull);
      expect(targetKeys.values, isEmpty);
    });

    // REG-321 line 2: a merge keeps this device's sign-in (REG-256), so a
    // server signed in here with a key keeps its HTTPS address too.
    test('a merge keeps a server signed in with a key off a key-less '
        "backup's plain-HTTP address; its next backup restores", () async {
      for (final id in ['srv', 'open', 'moved']) {
        await McpServerRepo(source).upsert(
          McpServerConfig(
            id: id,
            title: id,
            url: id == 'moved'
                ? 'https://new.example.com/$id'
                : 'http://192.168.1.5:8123/$id',
            createdAt: DateTime(2026),
          ),
        );
        await McpServerRepo(target).upsert(
          McpServerConfig(
            id: id,
            title: id,
            url: 'https://mcp.example.com/$id',
            authKind: id == 'open' ? McpAuthKind.none : McpAuthKind.bearer,
            createdAt: DateTime(2026),
          ),
        );
      }
      await targetKeys.write(McpServerConfig.keyRefFor('srv'), 'tok-123');
      await targetKeys.write(McpServerConfig.keyRefFor('moved'), 'tok-456');
      await config(target, targetKeys).importBackup(
        await backup(),
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: approveBackupDestinations,
      );
      final merged = (await McpServerRepo(target).byId('srv'))!;
      expect(merged.url, 'https://mcp.example.com/srv');
      expect(merged.authKind, McpAuthKind.bearer);
      expect(targetKeys.values[McpServerConfig.keyRefFor('srv')], 'tok-123');
      // One with no key here takes the address, as approved, and one with a
      // key takes an HTTPS one.
      expect(
        (await McpServerRepo(target).byId('open'))!.url,
        'http://192.168.1.5:8123/open',
      );
      expect(
        (await McpServerRepo(target).byId('moved'))!.url,
        'https://new.example.com/moved',
      );

      // This device's own backup, keys and all, restores on a fresh one.
      final plan = await config(
        target,
        targetKeys,
      ).prepareBackup(const BackupSelection(secrets: true));
      final next = File('${root.path}/lan-next.bbk');
      await BackupV3.write(
        next,
        passphrase: 'Tr0ubad0ur&3',
        header: plan.header,
        entries: Stream.fromIterable(plan.entries),
        secrets: plan.secrets,
        iterations: 100000,
      );
      final fresh = AppDatabase(NativeDatabase.memory());
      addTearDown(fresh.close);
      final freshKeys = _Keys();
      await config(fresh, freshKeys).importBackup(
        next,
        'Tr0ubad0ur&3',
        fresh,
        resolveDestinations: approveBackupDestinations,
      );
      expect(
        (await McpServerRepo(fresh).byId('srv'))!.url,
        'https://mcp.example.com/srv',
      );
      expect(freshKeys.values[McpServerConfig.keyRefFor('srv')], 'tok-123');
    });
  });

  test('platforms: Apple declares local networking only; Android allows no '
      'cleartext host at all', () {
    // Buddy's requests go through dart:io sockets, which neither ATS nor
    // Android's cleartext policy governs; the declaration states the intent
    // on Apple, and nothing may widen either to every internet host.
    for (final path in ['ios/Runner/Info.plist', 'macos/Runner/Info.plist']) {
      final plist = File(
        path,
      ).readAsStringSync().replaceAll(RegExp(r'\s+'), '');
      expect(
        plist,
        contains(
          '<key>NSAppTransportSecurity</key><dict>'
          '<key>NSAllowsLocalNetworking</key><true/></dict>',
        ),
        reason: path,
      );
      expect(plist, isNot(contains('NSAllowsArbitraryLoads')), reason: path);
      expect(plist, isNot(contains('NSExceptionDomains')), reason: path);
    }
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();
    expect(manifest, isNot(contains('usesCleartextTraffic')));
    expect(manifest, isNot(contains('networkSecurityConfig')));
  });
}
