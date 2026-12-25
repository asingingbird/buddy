// What the model is told when the user's proxy can't make a page read or a
// web search (DATA-61): what failed, in fixed words, never the proxy's
// address, which the user typed into Settings, not into the chat. Only local
// fakes are contacted: the proxy is FakeProxy on 127.0.0.1, reached under a
// company-style name through an injected opener; the model is a fake
// adapter; the hosts are reserved `.test` names.
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/llm/tools/web_fetch_tool.dart';
import 'package:buddy/services/network/network_proxy.dart';
import 'package:buddy/services/network/proxy_settings.dart';
import 'package:buddy/services/network/proxy_tunnel.dart';
import 'package:buddy/services/search/search_backend.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:buddy/services/search/search_service.dart';
import 'package:buddy/services/web/web_fetcher.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'proxy_fakes.dart';

const _proxyHost = 'proxy.megacorp.example';
const _proxyPort = 3128;

/// Calls web_fetch and web_search on its first turn and answers on the
/// second, keeping every request it was sent: the model's view.
class _ToolAdapter extends APIClient {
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
      yield const ToolCallStart('fetch', 'web_fetch');
      yield const ToolCallArgsDelta(
        'fetch',
        '{"url":"https://blocked.example.test/page"}',
      );
      yield const ToolCallEnd('fetch');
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeProxy fake;
  late NetworkProxy proxy;
  final direct = <String>[];

  Future<void> start(
    ProxyKind kind, {
    String? username,
    String? password,
    List<String> challenges = const ['Basic realm="fake"'],
  }) async {
    direct.clear();
    // No routes: the proxy refuses every destination (HTTP 502, SOCKS 4).
    fake = await FakeProxy.start(
      kind,
      username: username,
      password: password,
      challenges: challenges,
    );
    proxy = NetworkProxy(
      opener: (host, port) =>
          Socket.startConnect(InternetAddress.loopbackIPv4, fake.port),
      directOpener: (host, port) {
        direct.add('$host:$port');
        throw const SocketException('no direct connection in this test');
      },
    );
    proxy.apply(
      ProxySettings(
        enabled: true,
        kind: kind,
        host: _proxyHost,
        port: _proxyPort,
      ),
    );
    // As main installs it (the test binding's own mock answers 400).
    HttpOverrides.global = BuddyHttpOverrides(proxy);
  }

  tearDown(() async {
    HttpOverrides.global = null;
    proxy.closeOpenConnections();
    await fake.close();
  });

  Matcher namesNoProxy() => allOf(
    isNot(contains(_proxyHost)),
    isNot(contains('$_proxyPort')),
    isNot(contains('megacorp')),
  );

  for (final kind in ProxyKind.values) {
    test('${kind.name}: a page the proxy refuses tells the model so, not '
        'where the proxy is', () async {
      await start(kind);
      final result = await WebFetchTool(
        WebFetcher(proxy: proxy),
      ).run({'url': 'https://blocked.example.test/page'}, const ToolContext());
      expect(result.ok, isFalse);
      expect(
        result.text,
        "web_fetch failed: The network's proxy couldn't connect to the site.",
      );
      expect(fake.requested, ['blocked.example.test:443']);
      expect(direct, isEmpty);
    });
  }

  test('an http page the proxy wants a password for (407 in absolute form) '
      'tells the model so, not where the proxy is', () async {
    await start(ProxyKind.http, username: 'u', password: 'p');
    final result = await WebFetchTool(
      WebFetcher(proxy: proxy),
    ).run({'url': 'http://page.example.test:8080/'}, const ToolContext());
    expect(result.ok, isFalse);
    expect(
      result.text,
      "web_fetch failed: The network's proxy needs a username and password.",
    );
    expect(fake.methods, ['GET']);
    expect(direct, isEmpty);
  });

  // SET-54 line 6: dart:io hands a 407 to authenticateProxy only when it
  // carries exactly one Proxy-Authenticate header, and returned any other
  // as the site's answer ("The site answered HTTP 407."). A proxy may offer
  // none, or several (Negotiate and Basic): the refusal is the proxy's all
  // the same, for a page and for a reply's picture.
  for (final (label, challenges) in [
    ('no challenge', <String>[]),
    ('one challenge', ['Basic realm="fake"']),
    ('two challenges', ['Negotiate', 'Basic realm="fake"']),
  ]) {
    for (final refusedCredentials in [false, true]) {
      final kind = refusedCredentials
          ? ProxyFailureKind.authFailed
          : ProxyFailureKind.authRequired;
      test('an http page and picture the proxy answers 407 with $label '
          '(absolute form) fail at the proxy (${kind.name})', () async {
        await start(
          ProxyKind.http,
          username: 'u',
          password: 'p',
          challenges: challenges,
        );
        if (refusedCredentials) {
          proxy.apply(
            const ProxySettings(
              enabled: true,
              kind: ProxyKind.http,
              host: _proxyHost,
              port: _proxyPort,
              username: 'u',
              password: 'wrong',
            ),
          );
        }
        final fetcher = WebFetcher(proxy: proxy);
        Matcher proxyFailure() => isA<WebFetchException>()
            .having((e) => e.kind, 'kind', WebFetchFailure.proxy)
            .having((e) => e.proxy?.kind, 'proxy', kind)
            .having((e) => e.message, 'message', namesNoProxy());
        await expectLater(
          fetcher.fetch('http://page.example.test:8080/'),
          throwsA(proxyFailure()),
        );
        await expectLater(
          fetcher.fetchImage('http://pictures.example.test/p.png'),
          throwsA(proxyFailure()),
        );
        final result = await WebFetchTool(
          fetcher,
        ).run({'url': 'http://page.example.test:8080/'}, const ToolContext());
        expect(
          result.text,
          refusedCredentials
              ? "web_fetch failed: The network's proxy refused the username "
                    'or password.'
              : "web_fetch failed: The network's proxy needs a username and "
                    'password.',
        );
        expect(fake.methods, ['GET', 'GET', 'GET']);
        expect(direct, isEmpty);
      });
    }
  }

  test('a site\'s own 407, reached directly with the proxy on, stays the '
      'site\'s answer', () async {
    await start(ProxyKind.http);
    proxy.apply(
      const ProxySettings(
        enabled: true,
        kind: ProxyKind.http,
        host: _proxyHost,
        port: _proxyPort,
        bypass: 'site.example.test',
      ),
    );
    final site = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => site.close(force: true));
    site.listen((request) {
      request.response.statusCode = HttpStatus.proxyAuthenticationRequired;
      request.response.close();
    });
    final fetcher = WebFetcher(
      proxy: proxy,
      resolve: (_) async => [InternetAddress('93.184.216.34')],
      connect: (_, _, _) =>
          Socket.startConnect(InternetAddress.loopbackIPv4, site.port),
    );
    final siteAnswer = isA<WebFetchException>()
        .having((e) => e.kind, 'kind', WebFetchFailure.response)
        .having((e) => e.message, 'message', 'The site answered HTTP 407.')
        .having((e) => e.proxy, 'proxy', isNull);
    await expectLater(
      fetcher.fetch('http://site.example.test:8080/'),
      throwsA(siteAnswer),
    );
    await expectLater(
      fetcher.fetchImage('http://site.example.test/p.png'),
      throwsA(siteAnswer),
    );
    expect(fake.methods, isEmpty);
  });

  test('an http page through an HTTP proxy that can\'t be reached (absolute '
      'form) tells the model so, not where the proxy is', () async {
    await start(ProxyKind.http);
    final closed = await closedPort();
    proxy = NetworkProxy(
      opener: (host, port) =>
          Socket.startConnect(InternetAddress.loopbackIPv4, closed),
      directOpener: (host, port) {
        direct.add('$host:$port');
        throw const SocketException('no direct connection in this test');
      },
    );
    proxy.apply(
      const ProxySettings(
        enabled: true,
        kind: ProxyKind.http,
        host: _proxyHost,
        port: _proxyPort,
      ),
    );
    final result = await WebFetchTool(
      WebFetcher(proxy: proxy),
    ).run({'url': 'http://page.example.test:8080/'}, const ToolContext());
    expect(result.ok, isFalse);
    expect(result.text, "web_fetch failed: Can't reach the network's proxy.");
    expect(direct, isEmpty);
  });

  test('a web search the proxy refuses fails in words that name no proxy, '
      'while the user-facing cause still names it', () async {
    await start(ProxyKind.http);
    Object? error;
    try {
      await TavilySearchBackend().search(
        const SearchQuery('weather'),
        apiKey: 'k',
        baseUrlOverride: 'https://search.example.test/search',
      );
    } on SearchException catch (e) {
      error = e;
    }
    expect(
      error,
      isA<SearchException>()
          .having((e) => e.kind, 'kind', SearchErrorKind.transient)
          .having(
            (e) => e.message,
            'message',
            "Network connectionError: The network's proxy couldn't connect "
                'to the site.',
          ),
    );
    final wrapped = DioException.connectionError(
      requestOptions: RequestOptions(path: '/search'),
      reason: 'x',
      error: ProxyException(
        ProxyFailureKind.unreachable,
        '$_proxyHost:$_proxyPort',
      ),
    );
    expect(proxyExceptionIn(wrapped)!.message, contains(_proxyHost));
    expect(
      classifySearchError(wrapped).message,
      "Network connectionError: Can't reach the network's proxy.",
    );
  });

  group('the model\'s next request', () {
    late AppDatabase db;
    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      db = AppDatabase(NativeDatabase.memory());
    });
    tearDown(() => db.close());

    for (final kind in ProxyKind.values) {
      test('${kind.name}: holds no proxy address after a page read and a '
          'search the proxy refused', () async {
        await start(kind);
        final keys = KeyringSecureKeyStore();
        final providers = ProviderRepo(db);
        await providers.upsertProvider(
          const Provider(
            id: 'p1',
            name: 'GW',
            kind: ProviderKind.openAiCompatible,
            baseUrl: 'https://x/v1',
            keyRef: 'p1.key',
          ),
        );
        await providers.upsertModel(
          const Model(
            id: 'm1',
            providerId: 'p1',
            apiName: 'model-x',
            displayName: 'X',
            caps: ModelCapabilities(tools: true),
          ),
        );
        await keys.write('p1.key', 'sk-x');
        final config = SearchConfigRepo(SettingsRepo(db), keys);
        await config.addKey('tavily', 'k');
        await config.setBaseUrl('tavily', 'https://search.example.test/search');
        await config.setOverrideEnabled('tavily', true);
        final adapter = _ToolAdapter();
        final llm = LlmService(
          adapters: {ProviderKind.openAiCompatible: adapter},
          providers: providers,
          keys: keys,
          attachments: AttachmentStore(db),
          webFetch: WebFetchTool(WebFetcher(proxy: proxy)),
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
                webFetch: true,
                webSearch: true,
                messages: [
                  Message(role: Role.user, parts: [TextPart('look it up')]),
                ],
              ),
            )
            .toList();
        expect(events.whereType<StreamError>(), isEmpty);
        expect(adapter.requests, hasLength(2));
        final results = adapter.requests.last.messages
            .where((m) => m.role == Role.tool)
            .expand((m) => m.parts)
            .whereType<ToolResultPart>()
            .map((p) => p.result)
            .toList();
        expect(results, hasLength(2));
        expect(results.first, startsWith("web_fetch failed: The network's"));
        expect(results.last, startsWith('Web search failed: Network'));
        for (final result in results) {
          expect(result, contains("The network's proxy"));
          expect(result, namesNoProxy());
        }
        expect(direct, isEmpty);
      });
    }
  });
}
