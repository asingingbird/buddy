// The connections that don't come from a plain `HttpClient()` request also
// take the user's proxy (owner, 2026-11-26): the page reader, which pins its
// own sockets; a word's pronunciation clip, which the platform player used
// to fetch itself; a model mirror's probe. Only local fakes are contacted.
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/core/buddy_temp_dir.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/models/mirror/mirror_probe.dart';
import 'package:buddy/services/models/mirror/mirror_source.dart';
import 'package:buddy/services/network/network_proxy.dart';
import 'package:buddy/services/network/proxy_settings.dart';
import 'package:buddy/services/network/proxy_tunnel.dart';
import 'package:buddy/services/weather/tool_service_failure.dart';
import 'package:buddy/services/web/web_fetcher.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'proxy_fakes.dart';

/// Buddy's temp folder comes from path_provider; recordings are written there.
class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationCachePath() async => dir;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late HttpServer site;
  final clip = Uint8List.fromList([0x49, 0x44, 0x33, 4, 0, 0, 1, 2, 3]);
  final mirrorFile = Uint8List(70000);
  final served = <String>[];

  late Directory cache;
  late PathProviderPlatform previousPaths;
  setUpAll(() async {
    cache = await Directory.systemTemp.createTemp('proxy-word-audio');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(cache.path);
    site = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    site.listen((r) async {
      served.add(r.uri.path);
      switch (r.uri.path) {
        case '/slow':
          r.response.headers.contentType = ContentType.html;
          r.response.write('<html><head><title>Slow</title></head><body><p>');
          await r.response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 1500));
          r.response.write('Finished directly.</p></body></html>');
        case '/page':
          r.response.headers.contentType = ContentType.html;
          r.response.write(
            '<html><head><title>Via proxy</title></head>'
            '<body><p>Read through the proxy.</p></body></html>',
          );
        case '/dictvoice':
          r.response.headers.contentType = ContentType('audio', 'mpeg');
          r.response.add(clip);
        case '/model.onnx':
          r.response.statusCode = HttpStatus.partialContent;
          r.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes 0-65535/${mirrorFile.length}',
          );
          r.response.add(mirrorFile.sublist(0, 65536));
        default:
          r.response.statusCode = 404;
      }
      await r.response.close();
    });
  });
  tearDownAll(() async {
    await site.close(force: true);
    // The Buddy temp folder the word audio cache made in it (its lock
    // released first), then the folder itself.
    await deleteBuddyTempDir();
    PathProviderPlatform.instance = previousPaths;
    await cache.delete(recursive: true);
  });

  late NetworkProxy proxy;
  final direct = <String>[];
  setUp(() {
    direct.clear();
    proxy = NetworkProxy(
      directOpener: (host, port) {
        direct.add(formatHostPort(host, port));
        return Socket.startConnect(host, port);
      },
    );
    HttpOverrides.global = BuddyHttpOverrides(proxy);
  });
  tearDown(() {
    HttpOverrides.global = null;
    proxy.closeOpenConnections();
  });

  for (final kind in ProxyKind.values) {
    group('${kind.name} proxy', () {
      late FakeProxy fake;
      setUp(() async {
        fake = await FakeProxy.start(
          kind,
          // page.example.test has no https: the proxy can't reach :443.
          routes: {
            'page.example.test:80': site.port,
            'dict.example.test': site.port,
            'mirror.example.test': site.port,
          },
          // An HTTP proxy that tunnels only 443, as Squid's default does:
          // plain http reaches it in absolute form (owner, 2026-11-26, B).
          connectPorts: kind == ProxyKind.http ? {443} : null,
        );
        proxy.apply(fake.settings());
      });
      tearDown(() => fake.close());

      test('the page reader reaches a site by name, never resolving it '
          'here, and tries http when the site has no https', () async {
        final resolved = <String>[];
        final pinned = <String>[];
        final fetcher = WebFetcher(
          proxy: proxy,
          resolve: (host) async {
            resolved.add(host);
            return [InternetAddress.loopbackIPv4];
          },
          connect: (address, port, host) {
            pinned.add(host);
            return Socket.startConnect(address, port);
          },
        );
        final page = await fetcher.fetch('http://page.example.test/page');
        expect(page, isA<WebPage>());
        expect((page as WebPage).markdown, contains('Read through the proxy.'));
        expect(fake.requested, [
          'page.example.test:443',
          'page.example.test:80',
        ]);
        if (kind == ProxyKind.http) {
          expect(fake.methods, ['CONNECT', 'GET']);
          expect(fake.absoluteRequests, [
            'GET http://page.example.test/page HTTP/1.1',
          ]);
        }
        expect(resolved, isEmpty);
        expect(pinned, isEmpty);
        expect(direct, isEmpty);
      });

      test('the page reader still refuses names and numbers that mean the '
          "user's own network, asking the proxy nothing", () async {
        final fetcher = WebFetcher(proxy: proxy);
        for (final url in [
          'http://192.168.1.1/',
          'http://[fd00::1]/',
          'http://router/',
          'http://printer.local/',
          'http://db.internal/',
          'http://nas.home.arpa/',
          'http://localhost:8080/',
        ]) {
          await expectLater(
            fetcher.fetch(url),
            throwsA(
              isA<WebFetchException>().having(
                (e) => e.kind,
                'kind',
                WebFetchFailure.refused,
              ),
            ),
            reason: url,
          );
        }
        expect(fake.requested, isEmpty);
        expect(direct, isEmpty);
      });

      test('the page reader reads a host ending in a number as the address '
          'it writes, as the C resolver does, and refuses a private one '
          'before the proxy (LLM-53)', () async {
        final fetcher = WebFetcher(proxy: proxy);
        for (final url in [
          // 127.0.0.1, 10.0.0.1, 192.168.1.1 and 169.254.169.254 (the cloud
          // metadata address) written short, octal, hex or zero-padded.
          'http://127.1:8080/',
          'http://127.0.1/',
          'http://127.0.0.01/',
          'http://0177.0.0.1/',
          'http://0x7f.0.0.1/',
          'http://0X7F.1/',
          'https://0x7f000001/',
          'http://127.0.0.1./',
          'http://10.1/',
          'http://192.168.001.001/',
          'http://0300.0250.1.1/',
          'http://0xa9.0xfe.0xa9.0xfe/latest/meta-data/',
          // Ends in a number but writes no address: no name either.
          'http://1.2.3.256/',
          'http://1.16777216/',
          'http://08.1/',
          'http://0x.1/',
          'http://0x7g.1/',
          'http://1..1/',
          'http://site.1/',
          'http://1.2.3.4.5/',
        ]) {
          await expectLater(
            fetcher.fetch(url),
            throwsA(
              isA<WebFetchException>().having(
                (e) => e.kind,
                'kind',
                WebFetchFailure.refused,
              ),
            ),
            reason: url,
          );
        }
        expect(fake.requested, isEmpty);
        expect(direct, isEmpty);
      });

      test('a public address written as numbers reaches the proxy as that '
          'address, in its usual form (LLM-53)', () async {
        fake.routes['93.184.216.34:80'] = site.port;
        final fetcher = WebFetcher(proxy: proxy);
        for (final url in [
          'http://0x5d.0xb8.0xd8.0x22/page',
          'http://0135.0270.0330.042/page',
          'http://93.12113954/page',
        ]) {
          final page = await fetcher.fetch(url);
          expect(
            (page as WebPage).markdown,
            contains('Read through the proxy.'),
            reason: url,
          );
        }
        expect(fake.requested, [
          for (var i = 0; i < 3; i++) ...[
            '93.184.216.34:443',
            '93.184.216.34:80',
          ],
        ]);
        if (kind == ProxyKind.http) {
          expect(
            fake.absoluteRequests,
            List.filled(3, 'GET http://93.184.216.34/page HTTP/1.1'),
          );
        } else {
          // Sent as an IPv4 address, never as a name for the proxy to read.
          expect(fake.socksAddressTypes, List.filled(6, 1));
        }
        expect(direct, isEmpty);
      });

      test('a name written with a final dot is refused as it is without one, '
          'and one with an empty label is no name (LLM-53)', () async {
        final fetcher = WebFetcher(proxy: proxy);
        for (final url in [
          'http://router./',
          'http://printer.local./',
          'http://db.internal./',
          'http://nas.home.arpa./',
          'http://localhost./',
          'http://app.localhost.:8080/',
          'http://192.168.1.1./',
          'http://.router/',
          'http://printer.local../',
          'http://nas..home.arpa/',
        ]) {
          await expectLater(
            fetcher.fetch(url),
            throwsA(
              isA<WebFetchException>().having(
                (e) => e.kind,
                'kind',
                WebFetchFailure.refused,
              ),
            ),
            reason: url,
          );
        }
        expect(fake.requested, isEmpty);
        expect(direct, isEmpty);
      });

      test('a public name written with a final dot reaches the proxy as the '
          'name that was checked (LLM-53)', () async {
        final page = await WebFetcher(
          proxy: proxy,
        ).fetch('http://page.example.test./page');
        expect((page as WebPage).markdown, contains('Read through the proxy.'));
        expect(fake.requested, [
          'page.example.test:443',
          'page.example.test:80',
        ]);
        if (kind == ProxyKind.http) {
          expect(fake.absoluteRequests, [
            'GET http://page.example.test/page HTTP/1.1',
          ]);
        }
        expect(direct, isEmpty);
      });

      test('a word\'s pronunciation is fetched through the proxy', () async {
        final file = await YoudaoDictionaryService(
          Dio(toolBaseOptions()),
        ).downloadAudio('http://dict.example.test/dictvoice?audio=hello');
        addTearDown(() => file.delete());
        expect(await file.readAsBytes(), clip);
        expect(fake.requested, ['dict.example.test:80']);
        if (kind == ProxyKind.http) expect(fake.methods, ['GET']);
        expect(direct, isEmpty);
      });

      test('a model mirror is probed through the proxy', () async {
        final probe = await probeMirror(
          const MirrorSource(
            host: MirrorHost.modelScopeCn,
            url: 'http://mirror.example.test/model.onnx',
          ),
          mirrorFile.length,
        );
        expect(probe.reachable, isTrue);
        expect(fake.requested, ['mirror.example.test:80']);
        if (kind == ProxyKind.http) expect(fake.methods, ['GET']);
        expect(direct, isEmpty);
      });
    });
  }

  // LLM-51 line 3: the page reader's direct sockets are its own, not made
  // through NetworkProxy.connect; a change of route ends them too (owner,
  // 2026-11-26, "Proxy change" A: nothing keeps talking directly).
  group('turning the proxy on', () {
    late FakeProxy fake;
    setUp(() async {
      served.clear();
      fake = await FakeProxy.start(ProxyKind.socks5);
    });
    tearDown(() => fake.close());

    WebFetcher directFetcher({void Function()? onConnect}) => WebFetcher(
      proxy: proxy,
      resolve: (host) async => [InternetAddress('93.184.216.34')],
      connect: (address, port, host) async {
        if (port == 443) throw const SocketException('no https here');
        onConnect?.call();
        return Socket.startConnect(InternetAddress.loopbackIPv4, site.port);
      },
    );

    test('ends a page read that started directly', () async {
      final read = directFetcher()
          .fetch('http://page.example.test/slow')
          .then<Object>((page) => page, onError: (Object e) => e);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(served, ['/slow']);
      expect(proxy.openConnectionCount, 1);
      proxy.apply(fake.settings());
      expect(proxy.openConnectionCount, 0);
      expect(await read, isA<WebFetchException>());
      expect(fake.requested, isEmpty);
    });

    test(
      'a direct connection made as the route changes is never used',
      () async {
        final error =
            await directFetcher(onConnect: () => proxy.apply(fake.settings()))
                .fetch('http://page.example.test/page')
                .then<Object?>((_) => null, onError: (Object e) => e);
        expect(
          error,
          isA<WebFetchException>().having(
            (e) => e.kind,
            'kind',
            WebFetchFailure.unreachable,
          ),
        );
        expect(served, isEmpty);
        expect(proxy.openConnectionCount, 0);
      },
    );
  });

  group('with the proxy unreachable', () {
    late int port;
    setUp(() async {
      port = await closedPort();
      proxy.apply(ProxySettings(enabled: true, host: '127.0.0.1', port: port));
    });

    test('the page reader fails at the proxy, never naming its address to the '
        'model (DATA-61), and never goes direct', () async {
      final pinned = <String>[];
      final fetcher = WebFetcher(
        proxy: proxy,
        connect: (address, p, host) {
          pinned.add(host);
          return Socket.startConnect(address, p);
        },
      );
      await expectLater(
        fetcher.fetch('https://page.example.test/page'),
        throwsA(
          isA<WebFetchException>()
              .having((e) => e.kind, 'kind', WebFetchFailure.proxy)
              .having(
                (e) => e.message,
                'message',
                "Can't reach the network's proxy.",
              ),
        ),
      );
      // http:// isn't tried around a proxy that can't be reached.
      await expectLater(
        fetcher.fetch('http://page.example.test/page'),
        throwsA(
          isA<WebFetchException>().having(
            (e) => e.kind,
            'kind',
            WebFetchFailure.proxy,
          ),
        ),
      );
      expect(pinned, isEmpty);
      expect(direct, isEmpty);
    });

    test('a pronunciation clip fails rather than going direct', () async {
      final error = await YoudaoDictionaryService(Dio(toolBaseOptions()))
          .downloadAudio('http://dict.example.test/dictvoice?audio=hi')
          .then<Object?>((_) => null, onError: (Object e) => e);
      expect(error, isA<DioException>());
      expect(proxyExceptionIn(error)?.kind, ProxyFailureKind.unreachable);
      expect(direct, isEmpty);
    });

    test(
      'a mirror probe counts the mirror unreachable, going nowhere else',
      () async {
        final probe = await probeMirror(
          const MirrorSource(
            host: MirrorHost.modelScopeAi,
            url: 'http://mirror.example.test/model.onnx',
          ),
          mirrorFile.length,
        );
        expect(probe.reachable, isFalse);
        expect(direct, isEmpty);
      },
    );
  });
}
