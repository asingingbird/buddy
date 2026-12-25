// This device's own addresses and the local network's always connect
// directly, whatever proxy is set: Buddy's own (owner, 2026-11-30, DATA-67 A)
// or, with it off, the one a computer's http_proxy names (owner, 2026-11-30,
// SET-57.7 A). A server at such an address answers only on the user's own
// network, which a proxy elsewhere can't reach: handing it a key-less LAN
// server's plain-HTTP chat, or a local server's key, only showed the proxy
// what was sent before failing. Only local fakes are contacted: the direct
// opener maps the private addresses asked for onto a local server and never
// dials them.
import 'dart:convert';
import 'dart:io';

import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/services/mcp/mcp_client.dart';
import 'package:buddy/services/network/network_proxy.dart';
import 'package:buddy/services/network/proxy_settings.dart';
import 'package:buddy/services/search/search_backend.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'proxy_fakes.dart';

const _secret = 'My bank PIN is 4321 and I am planning to leave my job.';

void main() {
  group('the rule', () {
    const on = ProxySettings(enabled: true, host: '127.0.0.1', port: 7890);

    test('this device\'s and the local network\'s addresses always go '
        'direct, whatever the bypass list says', () {
      for (final host in [
        'localhost',
        '127.0.0.1',
        '::1',
        '[::1]',
        '10.0.0.5',
        '172.16.0.2',
        '172.31.255.1',
        '192.168.1.10',
        '192.168.1',
        '169.254.1.1',
        'fe80::1',
        'fd12::1',
        '[fd00::1]',
        '::ffff:192.168.1.10',
        'studio.local',
        'STUDIO.LOCAL.',
      ]) {
        expect(alwaysGoesDirect(host), isTrue, reason: host);
        expect(on.goesDirect(host), isTrue, reason: host);
      }
      for (final host in [
        '8.8.8.8',
        '172.32.0.1',
        '192.169.1.1',
        '100.64.0.1',
        '2001:db8::1',
        'example.com',
        'nas',
        'local',
        'printer.localdomain',
      ]) {
        expect(alwaysGoesDirect(host), isFalse, reason: host);
        expect(on.goesDirect(host), isFalse, reason: host);
      }
    });
  });

  // Requests, recorded where they arrive.
  late HttpServer upstream;
  final arrived = <({String line, String body, String? auth})>[];
  setUpAll(() async {
    upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    upstream.listen((r) async {
      final body = await utf8.decoder.bind(r).join();
      arrived.add((
        line: '${r.method} ${r.uri}',
        body: body,
        auth: r.headers.value(HttpHeaders.authorizationHeader),
      ));
      if (r.uri.path.endsWith('/chat/completions')) {
        r.response.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        r.response.write(
          'data: {"choices":[{"index":0,"delta":{"content":"ok"}}]}\n\n'
          'data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}'
          '\n\ndata: [DONE]\n\n',
        );
      } else if (r.uri.path == '/mcp') {
        r.response.headers.contentType = ContentType.json;
        r.response.write(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': 1,
            'result': {'tools': <Object>[]},
          }),
        );
      } else {
        r.response.headers.contentType = ContentType.json;
        r.response.write(jsonEncode({'results': <Object>[], 'ok': true}));
      }
      await r.response.close();
    });
  });
  tearDownAll(() => upstream.close(force: true));

  late NetworkProxy proxy;
  final direct = <String>[];
  Future<ConnectionTask<Socket>> directOpener(String host, int port) {
    direct.add(formatHostPort(host, port));
    // Only this machine is ever dialled: every host a test names here maps
    // onto the local server; anything else is the fake proxy itself.
    final mapped = alwaysGoesDirect(host) && host != '127.0.0.1';
    return Socket.startConnect(
      InternetAddress.loopbackIPv4,
      mapped ? upstream.port : port,
    );
  }

  NetworkProxy build({Map<String, String>? environment}) =>
      NetworkProxy(directOpener: directOpener, environment: environment);

  setUp(() {
    arrived.clear();
    direct.clear();
    proxy = build();
  });
  tearDown(() {
    HttpOverrides.global = null;
    proxy.closeOpenConnections();
  });

  for (final kind in ProxyKind.values) {
    group('Buddy\'s ${kind.name} proxy on (DATA-67 A)', () {
      late FakeProxy fake;
      setUp(() async {
        // Were the proxy asked, it would carry them on: what it is asked for
        // is the point.
        fake = await FakeProxy.start(
          kind,
          routes: {
            '192.168.1.10': upstream.port,
            '192.168.1.20': upstream.port,
            'studio.local': upstream.port,
            'public.example.test': upstream.port,
          },
        );
        proxy = build()..apply(fake.settings());
        HttpOverrides.global = BuddyHttpOverrides(proxy);
      });
      tearDown(() => fake.close());

      test('a chat with a key-less server on the local network goes to it '
          'directly, never through the proxy', () async {
        final events = await OpenAiAdapter(kind: ProviderKind.openAiCompatible)
            .streamChat(
              const LlmRequest(
                modelApiName: 'llama3',
                messages: [
                  Message(role: Role.user, parts: [TextPart(_secret)]),
                ],
              ),
              const ProviderCredentials(
                apiKey: '',
                baseUrl: 'http://192.168.1.10:11434/v1',
              ),
              cancelToken: CancelToken(),
            )
            .toList();
        expect(events.whereType<TextDelta>().map((e) => e.text).join(), 'ok');
        expect(fake.requested, isEmpty);
        expect(fake.accepted, 0);
        expect(direct, ['192.168.1.10:11434']);
        expect(arrived.single.line, 'POST /v1/chat/completions');
        expect(arrived.single.body, contains(_secret));
      });

      test('so do a key-less MCP server and a search engine\'s Endpoint '
          'override there, a .local name too', () async {
        final client = McpClient('http://192.168.1.20:8123/mcp');
        try {
          await client.listTools();
        } on Object {
          // The fake answers too simply for the handshake; where the
          // request went is the point.
        } finally {
          client.close();
        }
        try {
          await ExaSearchBackend().search(
            const SearchQuery('symptoms of early pregnancy', maxResults: 3),
            apiKey: '',
            baseUrlOverride: 'http://studio.local:8080/search',
          );
        } on Object {
          // As above.
        }
        expect(fake.requested, isEmpty);
        expect(fake.accepted, 0);
        expect(direct, containsAll(['192.168.1.20:8123', 'studio.local:8080']));
        expect(
          arrived.map((a) => a.body),
          containsAll([
            contains('tools/list'),
            contains('symptoms of early pregnancy'),
          ]),
        );
      });

      test('a public address still goes through the proxy', () async {
        final dio = buildLlmDio();
        addTearDown(dio.close);
        final r = await dio.get<Map<String, dynamic>>(
          'http://public.example.test/models',
        );
        expect(r.data?['ok'], isTrue);
        expect(fake.requested, ['public.example.test:80']);
        expect(direct, isEmpty);
      });
    });
  }

  group('Buddy\'s proxy off, an environment proxy set (SET-57.7 A)', () {
    late FakeProxy envProxy;
    setUp(() async {
      envProxy = await FakeProxy.start(
        ProxyKind.http,
        routes: {'public.example.test': upstream.port},
      );
      final at = 'http://127.0.0.1:${envProxy.port}';
      proxy = build(environment: {'http_proxy': at, 'https_proxy': at})
        ..apply(ProxySettings.off);
      HttpOverrides.global = BuddyHttpOverrides(proxy);
    });
    tearDown(() => envProxy.close());

    test('this device\'s and the local network\'s addresses are never '
        'handed to it', () {
      for (final url in [
        'http://localhost:4000/v1/models',
        'http://127.0.0.1:4000/v1',
        'http://[::1]:4000/v1',
        'https://localhost:8443/v1',
        'http://192.168.1.10:11434/v1',
        'http://10.0.0.5/v1',
        'http://studio.local:1234/v1',
        'http://[fd12::1]:8080/mcp',
      ]) {
        expect(proxy.findProxy(Uri.parse(url)), 'DIRECT', reason: url);
      }
      for (final url in [
        'http://public.example.test/v1',
        'https://api.example.com/v1',
      ]) {
        expect(
          proxy.findProxy(Uri.parse(url)),
          'PROXY 127.0.0.1:${envProxy.port}',
          reason: url,
        );
      }
    });

    test('a key for a server on this device goes to it, never to the '
        'environment\'s proxy in clear', () async {
      final dio = buildLlmDio();
      addTearDown(dio.close);
      for (final host in ['localhost', '127.0.0.2', '[::1]']) {
        await dio.get<Object>(
          'http://$host:4000/v1/models',
          options: Options(headers: {'Authorization': 'Bearer sk-local'}),
        );
      }
      expect(envProxy.accepted, 0);
      expect(envProxy.absoluteRequests, isEmpty);
      expect(direct, ['localhost:4000', '127.0.0.2:4000', '[::1]:4000']);
      expect(arrived.map((a) => a.auth), List.filled(3, 'Bearer sk-local'));
      // Every other address still takes the environment's proxy.
      await dio.get<Object>('http://public.example.test/v1/models');
      expect(envProxy.absoluteRequests, [
        'GET http://public.example.test/v1/models HTTP/1.1',
      ]);
    });
  });
}
