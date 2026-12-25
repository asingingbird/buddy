// Settings › Network's proxy (owner, 2026-11-26): every connection goes
// through the user's proxy when it is on, failing closed; this device's own
// addresses and the bypass list go direct. Only local fakes are contacted
// (test/proxy_fakes.dart).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/network/network_proxy.dart';
import 'package:buddy/services/network/proxy_settings.dart';
import 'package:buddy/services/network/proxy_tunnel.dart';
import 'package:buddy/services/no_redirect_http_client.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_socket_channel/io.dart';

import 'proxy_fakes.dart';

void main() {
  group('ProxySettings', () {
    const base = ProxySettings(enabled: true, host: '127.0.0.1', port: 7890);

    test('a draft needs a host and a port in range', () {
      expect(base.validate(), isEmpty);
      expect(base.copyWith(host: '').validate(), {ProxyFieldError.hostMissing});
      expect(base.copyWith(host: 'http://proxy').validate(), {
        ProxyFieldError.hostInvalid,
      });
      expect(base.copyWith(host: 'proxy.example.com:80').validate(), {
        ProxyFieldError.hostInvalid,
      });
      expect(base.copyWith(port: () => null).validate(), {
        ProxyFieldError.portMissing,
      });
      expect(base.copyWith(port: () => 0).validate(), {
        ProxyFieldError.portInvalid,
      });
      expect(base.copyWith(port: () => 65536).validate(), {
        ProxyFieldError.portInvalid,
      });
      expect(base.copyWith(host: '::1').validate(), isEmpty);
      expect(base.copyWith(host: 'proxy.corp-net.example').validate(), isEmpty);
    });

    test('credentials must fit the protocol', () {
      expect(base.copyWith(username: 'a:b', password: 'x').validate(), {
        ProxyFieldError.credentialsInvalid,
      });
      final socks = base.copyWith(kind: ProxyKind.socks5);
      expect(
        socks.copyWith(username: 'a:b', password: 'x').validate(),
        isEmpty,
      );
      expect(socks.copyWith(username: 'u', password: 'p' * 256).validate(), {
        ProxyFieldError.credentialsInvalid,
      });
    });

    test('loopback always goes direct', () {
      for (final host in [
        'localhost',
        'LOCALHOST',
        'models.localhost',
        '127.0.0.1',
        '127.9.8.7',
        '::1',
        '[::1]',
        '::ffff:127.0.0.1',
      ]) {
        expect(base.goesDirect(host), isTrue, reason: host);
      }
      for (final host in ['8.8.8.8', 'example.com', '::2', 'localhost.com']) {
        expect(base.goesDirect(host), isFalse, reason: host);
      }
    });

    test('the bypass list takes names, subdomains, addresses and ranges', () {
      final s = base.copyWith(
        bypass:
            'intranet.example, *.corp.example;\n203.0.0.0/8 198.51.100.5 '
            '2001:db8::/32',
      );
      expect(s.validate(), isEmpty);
      expect(s.goesDirect('intranet.example'), isTrue);
      expect(s.goesDirect('INTRANET.example.'), isTrue);
      expect(s.goesDirect('www.intranet.example'), isFalse);
      expect(s.goesDirect('a.corp.example'), isTrue);
      expect(s.goesDirect('a.b.corp.example'), isTrue);
      expect(s.goesDirect('corp.example'), isFalse);
      expect(s.goesDirect('203.200.3.4'), isTrue);
      expect(s.goesDirect('204.0.0.1'), isFalse);
      expect(s.goesDirect('198.51.100.5'), isTrue);
      expect(s.goesDirect('198.51.100.6'), isFalse);
      expect(s.goesDirect('2001:db8::1'), isTrue);
      expect(s.goesDirect('2001:db9::1'), isFalse);
      // Prefixes inside a byte.
      final narrow = base.copyWith(bypass: '198.18.0.0/15, 100.64.0.0/10');
      expect(narrow.goesDirect('198.19.1.200'), isTrue);
      expect(narrow.goesDirect('198.20.0.1'), isFalse);
      expect(narrow.goesDirect('100.127.255.1'), isTrue);
      expect(narrow.goesDirect('100.128.0.1'), isFalse);
      // A name is never looked up to compare it with a range.
      expect(s.goesDirect('ten.example'), isFalse);
    });

    test('an unreadable bypass entry is named', () {
      final bypass = ProxyBypass.parse('ok.example, 10.0.0.0/33, *., a/b');
      expect(bypass.invalid, ['10.0.0.0/33', '*.', 'a/b']);
      expect(base.copyWith(bypass: '10.0.0.0/33').validate(), {
        ProxyFieldError.bypassInvalid,
      });
    });

    // SET-57 line 8: every connection asks goesDirect, and Settings ›
    // Network validates on every build; a list of thousands of entries
    // took tens of milliseconds to read each time.
    test('a long bypass list is read once, not for each connection or '
        'check', () {
      final list = [
        for (var i = 0; i < 5000; i++) ...[
          '*.zone$i.example.cn',
          'host$i.example.cn',
          '203.${i ~/ 256}.${i % 256}.0/24',
        ],
      ].join('\n');
      final s = base.copyWith(bypass: list);
      final draft = base.copyWith(bypass: '$list\nextra.example');
      final before = ProxyBypass.parses;
      for (var i = 0; i < 3; i++) {
        expect(s.goesDirect('a.b.zone4999.example.cn'), isTrue);
        expect(s.goesDirect('zone4999.example.cn'), isFalse);
        expect(s.goesDirect('xzone7.example.cn'), isFalse);
        expect(s.goesDirect('host17.example.cn'), isTrue);
        expect(s.goesDirect('www.host17.example.cn'), isFalse);
        expect(s.goesDirect('203.19.135.7'), isTrue);
        expect(s.goesDirect('203.20.0.1'), isFalse);
        expect(s.validate(), isEmpty);
        // Another settings with the same text (a copy, the saved one) reads
        // none of its own, and a draft beside it doesn't push it out.
        expect(base.copyWith(bypass: list, port: () => 80).isValid, isTrue);
        expect(draft.goesDirect('extra.example'), isTrue);
      }
      expect(ProxyBypass.parses - before, 2);
      expect(
        () => ProxyBypass.of(list).invalid.add('x'),
        throwsUnsupportedError,
      );
    });

    test('toString never shows the password', () {
      final s = base.copyWith(username: 'me', password: 'hunter2');
      expect(s.toString(), isNot(contains('hunter2')));
    });
  });

  late Directory temp;
  late ({SecurityContext server, SecurityContext client}) certs;
  late HttpServer plain;
  late HttpServer tls;
  late HttpServer ws;
  final seenHosts = <String?>[];

  setUpAll(() async {
    temp = await Directory.systemTemp.createTemp('buddy-proxy-test-');
    certs = await testCertificates(temp);
    Future<void> answer(HttpRequest r) async {
      seenHosts.add(r.headers.value(HttpHeaders.hostHeader));
      r.response.headers.contentType = ContentType.json;
      r.response.write(jsonEncode({'path': r.uri.path, 'ok': true}));
      await r.response.close();
    }

    plain = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    plain.listen(answer);
    tls = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      certs.server,
    );
    tls.listen(answer);
    ws = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    ws.listen((r) async {
      final socket = await WebSocketTransformer.upgrade(r);
      socket.listen((m) => socket.add('echo: $m'));
    });
  });

  tearDownAll(() async {
    await plain.close(force: true);
    await tls.close(force: true);
    await ws.close(force: true);
    await temp.delete(recursive: true);
  });

  /// Direct connections, recorded: a `.test` name maps to a local server,
  /// anything else is connected as given (only 127.0.0.1 in these tests).
  final direct = <String>[];
  late Map<String, int> directRoutes;
  Future<ConnectionTask<Socket>> directOpener(String host, int port) {
    direct.add(formatHostPort(host, port));
    final local = directRoutes[host];
    return Socket.startConnect(
      local == null ? host : InternetAddress.loopbackIPv4.address,
      local ?? port,
    );
  }

  late NetworkProxy proxy;
  setUp(() {
    direct.clear();
    seenHosts.clear();
    directRoutes = {
      'direct.example.test': tls.port,
      'plain-direct.example.test': plain.port,
    };
    proxy = NetworkProxy(directOpener: directOpener);
    HttpOverrides.global = BuddyHttpOverrides(proxy);
  });
  tearDown(() {
    HttpOverrides.global = null;
    proxy.closeOpenConnections();
  });

  Dio trustingDio() => buildLlmDio()
    ..httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () => HttpClient(context: certs.client),
    );

  for (final kind in ProxyKind.values) {
    group('through a ${kind.name} proxy', () {
      late FakeProxy fake;
      setUp(() async {
        fake = await FakeProxy.start(
          kind,
          routes: {
            'llm.example.test': tls.port,
            'plain.example.test': plain.port,
            'ws.example.test': ws.port,
          },
        );
      });
      tearDown(() => fake.close());

      test('dio (the default adapter) reaches a plain-http host', () async {
        proxy.apply(fake.settings());
        final dio = buildLlmDio();
        addTearDown(dio.close);
        final r = await dio.get<Map<String, dynamic>>(
          'http://plain.example.test/models',
        );
        expect(r.data, {'path': '/models', 'ok': true});
        expect(fake.requested, ['plain.example.test:80']);
        expect(seenHosts, ['plain.example.test']);
        expect(direct, isEmpty);
      });

      test('dio reaches an https host, TLS end to end', () async {
        proxy.apply(fake.settings());
        final dio = trustingDio();
        addTearDown(dio.close);
        final r = await dio.get<Map<String, dynamic>>(
          'https://llm.example.test/v1/chat',
        );
        expect(r.data, {'path': '/v1/chat', 'ok': true});
        expect(fake.requested, ['llm.example.test:443']);
        expect(direct, isEmpty);
      });

      test('a bare HttpClient goes through it too', () async {
        proxy.apply(fake.settings());
        final client = HttpClient(context: certs.client);
        addTearDown(client.close);
        final request = await client.getUrl(
          Uri.parse('https://llm.example.test/probe'),
        );
        final response = await request.close();
        expect(response.statusCode, 200);
        expect(await utf8.decodeStream(response), contains('/probe'));
        expect(fake.requested, ['llm.example.test:443']);
      });

      test('a WebSocket (the Deepgram client) goes through it', () async {
        proxy.apply(fake.settings());
        final channel = IOWebSocketChannel.connect(
          Uri.parse('ws://ws.example.test/listen'),
          customClient: NoRedirectHttpClient(),
        );
        await channel.ready;
        channel.sink.add('hello');
        expect(await channel.stream.first, 'echo: hello');
        await channel.sink.close();
        expect(fake.requested, ['ws.example.test:80']);
        // A WebSocket tunnels, whatever the proxy (RFC 6455 §4.1).
        if (kind == ProxyKind.http) expect(fake.methods, ['CONNECT']);
        expect(direct, isEmpty);
      });

      if (kind == ProxyKind.socks5) {
        test('host names go to the proxy as names (remote DNS)', () async {
          proxy.apply(fake.settings());
          final dio = buildLlmDio();
          addTearDown(dio.close);
          await dio.get<Object>('http://plain.example.test/');
          expect(fake.socksAddressTypes, [3]);
        });
      }

      test('with the proxy unreachable the request fails, naming it, and '
          'nothing goes direct', () async {
        final port = await closedPort();
        proxy.apply(fake.settings().copyWith(port: () => port));
        final dio = buildLlmDio();
        addTearDown(dio.close);
        final error = await dio
            .get<Object>('http://plain-direct.example.test/')
            .then<Object?>((_) => null, onError: (Object e) => e);
        expect(error, isA<DioException>());
        final cause = proxyExceptionIn(error);
        expect(cause, isNotNull);
        expect(cause!.kind, ProxyFailureKind.unreachable);
        expect(cause.proxy, '127.0.0.1:$port');
        expect(
          cause.message,
          contains("Can't reach the proxy at 127.0.0.1:$port"),
        );
        expect(direct, isEmpty);
        expect(fake.requested, isEmpty);
      });

      test(
        'a destination the proxy refuses fails; nothing goes direct',
        () async {
          proxy.apply(fake.settings());
          final dio = buildLlmDio();
          addTearDown(dio.close);
          if (kind == ProxyKind.http) {
            // Sent in absolute form, the proxy's 502 is an answer like any.
            final answer = await dio
                .get<Object>('http://plain-direct.example.test/')
                .then<Object?>((_) => null, onError: (Object e) => e);
            expect(
              (answer! as DioException).response?.statusCode,
              HttpStatus.badGateway,
            );
            expect(proxyExceptionIn(answer), isNull);
          }
          // A tunnel the proxy can't make is a ProxyException.
          final error = await trustingDio()
              .get<Object>(
                kind == ProxyKind.http
                    ? 'https://plain-direct.example.test/'
                    : 'http://plain-direct.example.test/',
              )
              .then<Object?>((_) => null, onError: (Object e) => e);
          expect(proxyExceptionIn(error)?.kind, ProxyFailureKind.refused);
          expect(fake.requested, [
            if (kind == ProxyKind.http) ...[
              'plain-direct.example.test:80',
              'plain-direct.example.test:443',
            ] else
              'plain-direct.example.test:80',
          ]);
          expect(direct, isEmpty);
        },
      );

      test('this device\'s own addresses go direct', () async {
        proxy.apply(fake.settings());
        final dio = buildLlmDio();
        addTearDown(dio.close);
        final r = await dio.get<Map<String, dynamic>>(
          'http://127.0.0.1:${plain.port}/local',
        );
        expect(r.data?['path'], '/local');
        expect(fake.requested, isEmpty);
        expect(direct, ['127.0.0.1:${plain.port}']);
      });

      test('a host on the bypass list goes direct', () async {
        proxy.apply(fake.settings(bypass: '*.example.test'));
        final dio = trustingDio();
        addTearDown(dio.close);
        final r = await dio.get<Map<String, dynamic>>(
          'https://direct.example.test/x',
        );
        expect(r.data?['path'], '/x');
        expect(fake.requested, isEmpty);
        expect(direct, ['direct.example.test:443']);
      });

      test('turning it off goes direct again, and the change closes what '
          'was open', () async {
        directRoutes['plain.example.test'] = plain.port;
        proxy.apply(fake.settings());
        final client = HttpClient();
        addTearDown(client.close);
        final response = await (await client.getUrl(
          Uri.parse('http://plain.example.test/held'),
        )).close();
        await response.drain<void>();
        expect(proxy.openConnectionCount, 1);
        proxy.apply(ProxySettings.off);
        expect(proxy.openConnectionCount, 0);
        // Let the client see its idle connection closed, as it would in the
        // app.
        await Future<void>.delayed(const Duration(milliseconds: 100));
        final again = await (await client.getUrl(
          Uri.parse('http://plain-direct.example.test/after'),
        )).close();
        expect(again.statusCode, 200);
        await again.drain<void>();
        // The same host as before: not through the connection the proxy
        // made.
        final same = await (await client.getUrl(
          Uri.parse('http://plain.example.test/same'),
        )).close();
        expect(same.statusCode, 200);
        await same.drain<void>();
        expect(direct, [
          'plain-direct.example.test:80',
          'plain.example.test:80',
        ]);
        expect(fake.requested, ['plain.example.test:80']);
      });

      // Owner, 2026-11-26, "Proxy change" A: every connection goes through
      // the proxy once it is on, the ones already open included.
      for (final scheme in ['http', 'https']) {
        test('a $scheme connection made before it was turned on is not used '
            'after', () async {
          final (host, port, server) = scheme == 'http'
              ? ('plain.example.test', 80, plain.port)
              : ('llm.example.test', 443, tls.port);
          directRoutes[host] = server;
          final client = HttpClient(context: certs.client);
          addTearDown(() => client.close(force: true));
          Future<void> get(String path) async {
            final r = await (await client.getUrl(
              Uri.parse('$scheme://$host$path'),
            )).close();
            expect(r.statusCode, 200);
            await r.drain<void>();
          }

          await get('/before');
          expect(direct, ['$host:$port'], reason: 'off: direct');
          proxy.apply(fake.settings());
          // Let the client see its idle connection closed, as it would in
          // the app.
          await Future<void>.delayed(const Duration(milliseconds: 100));
          await get('/after');
          expect(
            fake.requested,
            ['$host:$port'],
            reason: 'the request after the proxy was turned on goes through it',
          );
          expect(direct, ['$host:$port'], reason: 'nothing more direct');
        });
      }

      test(
        'the Test button\'s check succeeds through a working proxy',
        () async {
          final took = await proxy.test(
            fake.settings(bypass: '*.example.test'),
            target: Uri.parse('https://llm.example.test/'),
            context: certs.client,
          );
          expect(took, greaterThan(Duration.zero));
          // The bypass list doesn't apply to the check: it tests the proxy.
          expect(fake.requested, ['llm.example.test:443']);
          expect(direct, isEmpty);
        },
      );

      test('the Test button\'s check fails at an unreachable proxy', () async {
        final port = await closedPort();
        await expectLater(
          proxy.test(
            fake.settings().copyWith(port: () => port),
            target: Uri.parse('https://llm.example.test/'),
            context: certs.client,
          ),
          throwsA(
            isA<ProxyException>().having(
              (e) => e.kind,
              'kind',
              ProxyFailureKind.unreachable,
            ),
          ),
        );
        expect(direct, isEmpty);
      });
    });

    group('a ${kind.name} proxy with a user name and password', () {
      late FakeProxy fake;
      setUp(() async {
        fake = await FakeProxy.start(
          kind,
          routes: {'plain.example.test': plain.port},
          username: 'me',
          password: 'pässword:1',
        );
      });
      tearDown(() => fake.close());

      test('gets them, and lets the request through', () async {
        proxy.apply(fake.settings());
        final dio = buildLlmDio();
        addTearDown(dio.close);
        final r = await dio.get<Map<String, dynamic>>(
          'http://plain.example.test/auth',
        );
        expect(r.data?['path'], '/auth');
        if (kind == ProxyKind.http) {
          expect(fake.authorizations, [
            'Basic ${base64.encode(utf8.encode('me:pässword:1'))}',
          ]);
        }
      });

      test('a wrong password is refused, said so', () async {
        proxy.apply(fake.settings().copyWith(password: 'wrong'));
        final dio = buildLlmDio();
        addTearDown(dio.close);
        final error = await dio
            .get<Object>('http://plain.example.test/')
            .then<Object?>((_) => null, onError: (Object e) => e);
        expect(proxyExceptionIn(error)?.kind, ProxyFailureKind.authFailed);
        // Asked once: dart:io's own proxy credentials would retry a refused
        // password for ever.
        if (kind == ProxyKind.http) expect(fake.methods, ['GET']);
        expect(direct, isEmpty);
      });

      test('none given: the proxy needs them, said so', () async {
        proxy.apply(fake.settings().copyWith(username: '', password: ''));
        final dio = buildLlmDio();
        addTearDown(dio.close);
        final error = await dio
            .get<Object>('http://plain.example.test/')
            .then<Object?>((_) => null, onError: (Object e) => e);
        expect(proxyExceptionIn(error)?.kind, ProxyFailureKind.authRequired);
      });
    });
  }

  group('plain http through an HTTP proxy (owner, 2026-11-26, B)', () {
    late FakeProxy squid;
    setUp(() async {
      // CONNECT only to 443, as Squid's default SSL_ports allows.
      squid = await FakeProxy.start(
        ProxyKind.http,
        routes: {
          'plain.example.test': plain.port,
          'llm.example.test': tls.port,
        },
        connectPorts: {443},
      );
    });
    tearDown(() => squid.close());

    test('goes in absolute form, so a proxy that tunnels only 443 carries '
        'it; https keeps CONNECT', () async {
      proxy.apply(squid.settings());
      final dio = buildLlmDio();
      addTearDown(dio.close);
      final r = await dio.get<Map<String, dynamic>>(
        'http://plain.example.test/models?page=2',
      );
      expect(r.data?['path'], '/models');
      expect(squid.absoluteRequests, [
        'GET http://plain.example.test/models?page=2 HTTP/1.1',
      ]);
      expect(seenHosts, ['plain.example.test']);
      final secure = trustingDio();
      addTearDown(secure.close);
      await secure.get<Object>('https://llm.example.test/v1');
      expect(squid.methods, ['GET', 'CONNECT']);
      expect(squid.requested, [
        'plain.example.test:80',
        'llm.example.test:443',
      ]);
      expect(direct, isEmpty);
    });

    test(
      'carries the Proxy-Authorization of the user name and password',
      () async {
        final authed = await FakeProxy.start(
          ProxyKind.http,
          routes: {'plain.example.test': plain.port},
          username: 'me@home',
          password: 'p@ss:wörd',
          connectPorts: {443},
        );
        addTearDown(authed.close);
        proxy.apply(authed.settings());
        final dio = buildLlmDio();
        addTearDown(dio.close);
        await dio.get<Object>('http://plain.example.test/');
        expect(authed.methods, ['GET']);
        expect(authed.authorizations, [
          'Basic ${base64.encode(utf8.encode('me@home:p@ss:wörd'))}',
        ]);
      },
    );

    test('credentials dart:io can\'t carry in a proxy route tunnel instead, '
        'through the proxy all the same', () async {
      for (final password in ['semi;colon', ' spaced ']) {
        final odd = await FakeProxy.start(
          ProxyKind.http,
          routes: {'plain.example.test': plain.port},
          username: 'me',
          password: password,
        );
        proxy.apply(odd.settings());
        final dio = buildLlmDio();
        await dio.get<Object>('http://plain.example.test/');
        dio.close();
        expect(odd.methods, ['CONNECT'], reason: password);
        expect(odd.authorizations, [
          'Basic ${base64.encode(utf8.encode('me:$password'))}',
        ]);
        await odd.close();
      }
      expect(direct, isEmpty);
    });

    test('a route made before the settings changed connects nowhere', () async {
      proxy.apply(squid.settings());
      final uri = Uri.parse('http://plain.example.test/');
      final route = proxy.findProxy(uri);
      expect(route, startsWith('PROXY '));
      proxy.apply(squid.settings(bypass: 'other.example'));
      expect(proxy.findProxy(uri), isNot(route));
      final token = route.substring('PROXY '.length).split(':').first;
      final task = await proxy.connect(uri, token, squid.port);
      await expectLater(
        task.socket,
        throwsA(
          isA<SocketException>().having(
            (e) => e.message,
            'message',
            contains('settings changed'),
          ),
        ),
      );
      // Not even a connection to the proxy.
      expect(squid.accepted, 0);
      expect(direct, isEmpty);
    });

    test('this device\'s own addresses and the bypass list still go '
        'direct', () async {
      proxy.apply(squid.settings(bypass: 'plain-direct.example.test'));
      expect(
        proxy.findProxy(Uri.parse('http://127.0.0.1:${plain.port}/')),
        'DIRECT',
      );
      final dio = buildLlmDio();
      addTearDown(dio.close);
      await dio.get<Object>('http://plain-direct.example.test/');
      expect(direct, ['plain-direct.example.test:80']);
      expect(squid.requested, isEmpty);
    });
  });

  test('off, connections are made directly', () async {
    final fake = await FakeProxy.start(ProxyKind.http);
    addTearDown(fake.close);
    proxy.apply(fake.settings().copyWith(enabled: false));
    final dio = buildLlmDio();
    addTearDown(dio.close);
    final r = await dio.get<Map<String, dynamic>>(
      'http://plain-direct.example.test/off',
    );
    expect(r.data?['path'], '/off');
    expect(direct, ['plain-direct.example.test:80']);
    expect(fake.requested, isEmpty);
  });

  // DATA-62 line 9 (network-6): a proxy kept on with no port it can use (a
  // damaged backup restored before such files were refused) fails as the
  // proxy's, named, not as a null check; nothing goes direct.
  for (final port in [null, 65536]) {
    for (final url in [
      'http://plain-direct.example.test/',
      'https://direct.example.test/',
    ]) {
      test('a proxy on with ${port == null ? 'no port' : 'port $port'} fails '
          'naming the proxy ($url)', () async {
        proxy.apply(
          ProxySettings(enabled: true, host: '127.0.0.1', port: port),
        );
        final dio = buildLlmDio();
        addTearDown(dio.close);
        final error = await dio
            .get<Object>(url)
            .then<Object?>((_) => null, onError: (Object e) => e);
        final cause = proxyExceptionIn(error);
        expect(cause?.kind, ProxyFailureKind.unreachable);
        expect(cause!.proxy, '127.0.0.1:${port ?? 0}');
        expect(direct, isEmpty);
      });
    }
  }

  test('held, a connection waits for the saved settings, then takes their '
      'route', () async {
    final fake = await FakeProxy.start(
      ProxyKind.socks5,
      routes: {'plain.example.test': plain.port},
    );
    addTearDown(fake.close);
    proxy.hold();
    expect(proxy.findProxy(Uri.parse('http://plain.example.test/')), 'DIRECT');
    final dio = buildLlmDio();
    addTearDown(dio.close);
    final pending = dio.get<Map<String, dynamic>>(
      'http://plain.example.test/held',
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(fake.requested, isEmpty);
    expect(direct, isEmpty);
    proxy.apply(fake.settings());
    expect((await pending).data?['path'], '/held');
    expect(fake.requested, ['plain.example.test:80']);
    expect(direct, isEmpty);
  });

  test(
    'a client\'s own findProxy can\'t take a request around the proxy',
    () async {
      final fake = await FakeProxy.start(
        ProxyKind.http,
        routes: {'plain.example.test': plain.port},
      );
      addTearDown(fake.close);
      proxy.apply(fake.settings());
      final client = HttpClient()..findProxy = (_) => 'DIRECT';
      addTearDown(client.close);
      final response = await (await client.getUrl(
        Uri.parse('http://plain.example.test/'),
      )).close();
      await response.drain<void>();
      expect(fake.requested, ['plain.example.test:80']);
      expect(direct, isEmpty);
    },
  );

  test('the proxy timeout stays inside the client\'s', () {
    expect(
      NetworkProxy.proxyTimeout(const Duration(seconds: 8)),
      const Duration(seconds: 6),
    );
    expect(NetworkProxy.proxyTimeout(null), const Duration(seconds: 30));
    expect(
      NetworkProxy.proxyTimeout(const Duration(milliseconds: 200)),
      const Duration(seconds: 1),
    );
  });

  // An HTTP proxy that reads a whole request before it answers says nothing
  // to SOCKS5's greeting: the wrong type or port (v2rayN's 10808 SOCKS and
  // 10809 HTTP) then reads as a proxy that accepted the connection but
  // didn't answer, not as one that can't be reached (owner, 2026-11-27,
  // SET-51.8 B).
  group('SET-51.8 B: a proxy that accepts but never answers', () {
    late ServerSocket quiet;
    late List<Socket> held;

    /// Completes, per connection held, when the client closes it.
    late List<Future<void>> hungUp;
    setUp(() async {
      held = [];
      hungUp = [];
      // Like tinyproxy or V2Ray's HTTP inbound: it waits for a blank line.
      quiet = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      quiet.listen((socket) {
        held.add(socket);
        final closed = Completer<void>();
        hungUp.add(closed.future);
        void close([Object? _]) {
          if (!closed.isCompleted) closed.complete();
        }

        socket.listen((_) {}, onDone: close, onError: close);
      });
    });
    tearDown(() async {
      for (final s in held) {
        s.destroy();
      }
      await quiet.close();
    });

    for (final kind in ProxyKind.values) {
      test('${kind.name}: fails as noAnswer, naming the proxy', () async {
        final settings = ProxySettings(
          enabled: true,
          kind: kind,
          host: '127.0.0.1',
          port: quiet.port,
        );
        final watch = Stopwatch()..start();
        await expectLater(
          openProxyTunnel(
            settings,
            'llm.example.test',
            443,
            tls: false,
            connectTimeout: const Duration(milliseconds: 600),
          ),
          throwsA(
            isA<ProxyException>()
                .having((e) => e.kind, 'kind', ProxyFailureKind.noAnswer)
                .having((e) => e.proxy, 'proxy', '127.0.0.1:${quiet.port}')
                .having(
                  (e) => e.message,
                  'message',
                  startsWith(
                    'The proxy at 127.0.0.1:${quiet.port} accepted the '
                    "connection but didn't answer",
                  ),
                ),
          ),
        );
        expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
        expect(held, hasLength(1));
      });
    }

    // SET-54 line 7: Test proxy's Stop only hid the check, whose request
    // ran on to its time-outs (11.25 s for the proxy's handshake).
    for (final kind in ProxyKind.values) {
      test('${kind.name}: Test proxy\'s check, cancelled, closes its '
          'connection to the proxy at once', () async {
        final cancel = TunnelAttempt();
        final watch = Stopwatch()..start();
        final check = NetworkProxy()
            .test(
              ProxySettings(
                enabled: true,
                kind: kind,
                host: '127.0.0.1',
                port: quiet.port,
              ),
              target: Uri.parse('https://llm.example.test/'),
              cancel: cancel,
            )
            .then<Object?>((_) => null, onError: (Object e) => e);
        for (var i = 0; i < 200 && held.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(held, hasLength(1), reason: 'the check reached the proxy');
        cancel.cancel();
        await hungUp.single.timeout(const Duration(seconds: 2));
        expect(await check.timeout(const Duration(seconds: 2)), isNotNull);
        expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
      });
    }

    test('a closed port still can\'t be reached', () async {
      final port = await closedPort();
      await expectLater(
        openProxyTunnel(
          ProxySettings(
            enabled: true,
            kind: ProxyKind.socks5,
            host: '127.0.0.1',
            port: port,
          ),
          'llm.example.test',
          443,
          tls: false,
          connectTimeout: const Duration(milliseconds: 600),
        ),
        throwsA(
          isA<ProxyException>().having(
            (e) => e.kind,
            'kind',
            ProxyFailureKind.unreachable,
          ),
        ),
      );
    });

    test('the model is told what failed without the address', () {
      final e = ProxyException(ProxyFailureKind.noAnswer, '127.0.0.1:10809');
      expect(
        e.messageWithoutAddress,
        "The network's proxy accepted the connection but didn't answer.",
      );
    });
  });
}
