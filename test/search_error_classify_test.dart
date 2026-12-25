import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/domain/search/search.dart';
import 'package:buddy/services/search/search_backend.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/self_signed_cert.dart';

// Verifies classifySearchError against the ACTUAL status codes + bodies the
// live providers return (captured via tool/live_search_probe.dart). Providers
// diverge from the HTTP spec, so classification must be body-aware.
DioException _err(int status, Object body) {
  final req = RequestOptions(path: '/search');
  return DioException(
    requestOptions: req,
    response: Response(requestOptions: req, statusCode: status, data: body),
    type: DioExceptionType.badResponse,
  );
}

void main() {
  group('classifySearchError', () {
    test('standard 429 → rateLimited', () {
      expect(
        classifySearchError(_err(429, {'error': 'slow down'})).kind,
        SearchErrorKind.rateLimited,
      );
    });

    test('standard 401/403 → authInvalid', () {
      expect(
        classifySearchError(_err(401, {'error': 'nope'})).kind,
        SearchErrorKind.authInvalid,
      );
      expect(
        classifySearchError(_err(403, {'error': 'nope'})).kind,
        SearchErrorKind.authInvalid,
      );
    });

    test('Tavily HTTP 432 usage cap → rateLimited (live-observed)', () {
      final e = _err(432, {
        'detail': {
          'error':
              "This request exceeds this API key's set usage limit. "
              'You can increase its limit on the Tavily dashboard.',
        },
      });
      expect(classifySearchError(e).kind, SearchErrorKind.rateLimited);
    });

    test('Tavily HTTP 401 unauthorized → authInvalid (live-observed)', () {
      final e = _err(401, {
        'detail': {'error': 'Unauthorized: missing or invalid API key.'},
      });
      expect(classifySearchError(e).kind, SearchErrorKind.authInvalid);
    });

    test(
      'Brave HTTP 422 SUBSCRIPTION_TOKEN_INVALID → authInvalid (live-observed)',
      () {
        final e = _err(422, {
          'error': {
            'code': 'SUBSCRIPTION_TOKEN_INVALID',
            'detail': 'The provided subscription token is invalid.',
            'meta': {'component': 'authentication'},
            'status': 422,
          },
          'type': 'ErrorResponse',
        });
        expect(classifySearchError(e).kind, SearchErrorKind.authInvalid);
      },
    );

    test(
      'Brave HTTP 402 USAGE_LIMIT_EXCEEDED → rateLimited (live-observed)',
      () {
        final e = _err(402, {
          'type': 'ErrorResponse',
          'error': {
            'id': '44f6e271-907b-4ffa-8109-69644340fffe',
            'status': 402,
            'detail': 'Usage limit exceeded.',
            'meta': {
              'plan': 'Search',
              'current_requests': 1,
              'request_limit': 1,
              'usage_limit_type': 'monthly_requests',
              'component': 'api',
            },
            'code': 'USAGE_LIMIT_EXCEEDED',
          },
          'time': 1783050084,
        });
        expect(classifySearchError(e).kind, SearchErrorKind.rateLimited);
      },
    );

    test('genuine 5xx → transient (retryable)', () {
      expect(
        classifySearchError(_err(500, {'error': 'boom'})).kind,
        SearchErrorKind.transient,
      );
      expect(
        classifySearchError(_err(503, {'error': 'unavailable'})).kind,
        SearchErrorKind.transient,
      );
    });

    test('network timeout / connection error → transient', () {
      for (final t in [
        DioExceptionType.connectionTimeout,
        DioExceptionType.receiveTimeout,
        DioExceptionType.sendTimeout,
        DioExceptionType.connectionError,
      ]) {
        final e = DioException(
          requestOptions: RequestOptions(path: '/search'),
          type: t,
        );
        expect(
          classifySearchError(e).kind,
          SearchErrorKind.transient,
          reason: '$t should be transient',
        );
      }
    });

    test('4xx client error with no keywords → other (non-retryable)', () {
      expect(
        classifySearchError(_err(400, {'error': 'bad query'})).kind,
        SearchErrorKind.other,
      );
    });

    test(
      'wrapped socket/TLS failure under DioExceptionType.unknown → transient',
      () {
        // Dio buckets DNS/socket/handshake failures as `unknown`, wrapping the
        // dart:io exception (live-observed: HandshakeException on a dead host).
        for (final wrapped in <Object>[
          const SocketException('No route to host'),
          const HandshakeException('Connection terminated during handshake'),
          const HttpException('reset'),
        ]) {
          final e = DioException(
            requestOptions: RequestOptions(path: '/search'),
            type: DioExceptionType.unknown,
            error: wrapped,
          );
          expect(
            classifySearchError(e).kind,
            SearchErrorKind.transient,
            reason: '${wrapped.runtimeType} should be transient',
          );
        }
      },
    );

    test('unknown wrapping a non-network error → other', () {
      final e = DioException(
        requestOptions: RequestOptions(path: '/search'),
        type: DioExceptionType.unknown,
        error: const FormatException('bad json'),
      );
      expect(classifySearchError(e).kind, SearchErrorKind.other);
    });

    // The message goes to the model ('Web search failed: …'): the operating
    // system's words, its error number, the address asked for and the
    // exception's type never do (LLM-54 line 2).
    const osError = OSError('Connection reset by peer', 104);
    const socket = SocketException(
      'Connection failed',
      osError: osError,
      address: null,
      port: 45203,
    );
    test('a transport failure is told in fixed words', () {
      for (final (type, words) in [
        (
          DioExceptionType.connectionTimeout,
          'Network connectionTimeout: the connection was not made in time.',
        ),
        (
          DioExceptionType.sendTimeout,
          'Network sendTimeout: the request was not sent in time.',
        ),
        (
          DioExceptionType.receiveTimeout,
          'Network receiveTimeout: the answer did not come in time.',
        ),
        (
          DioExceptionType.connectionError,
          'Network connectionError: the connection failed.',
        ),
      ]) {
        final e = DioException(
          requestOptions: RequestOptions(path: 'http://127.0.0.1:45203/search'),
          type: type,
          error: socket,
          message:
              'The connection errored: Connection reset by peer (OS Error: '
              'Connection reset by peer, errno = 104), uri = '
              'http://127.0.0.1:45203/search',
        );
        expect(classifySearchError(e).message, words, reason: '$type');
      }
      for (final wrapped in <Object>[
        socket,
        HttpException(
          'Connection reset by peer',
          uri: Uri.parse('http://127.0.0.1:45203/search'),
        ),
        const HandshakeException('Handshake error', osError),
        const TlsException('Bad certificate', osError),
      ]) {
        final e = DioException(
          requestOptions: RequestOptions(path: '/search'),
          type: DioExceptionType.unknown,
          error: wrapped,
        );
        expect(
          classifySearchError(e).message,
          'Network error: the connection failed.',
          reason: '$wrapped',
        );
      }
    });
  });

  // A certificate this device doesn't trust is named to the model, as
  // LLM-58.1 A names it in Chat, not called a network error (the owner's
  // BD-LLM-MAPPING B, 2026-12-01). Any other TLS failure keeps the
  // network's words.
  group('an untrusted certificate', () {
    const named = "The server's certificate isn't trusted on this device.";
    const verifyFailed = OSError(
      'CERTIFICATE_VERIFY_FAILED: self signed certificate(handshake.cc:297)',
      1,
    );

    test('is named in every form dio gives it, and not retried', () {
      for (final e in [
        DioException(
          requestOptions: RequestOptions(path: '/search'),
          type: DioExceptionType.unknown,
          error: const HandshakeException('Handshake error', verifyFailed),
        ),
        DioException(
          requestOptions: RequestOptions(path: '/search'),
          type: DioExceptionType.connectionError,
          error: const TlsException('Handshake error', verifyFailed),
        ),
        DioException(
          requestOptions: RequestOptions(path: '/search'),
          type: DioExceptionType.badCertificate,
          message: 'The certificate of the response is not approved.',
        ),
      ]) {
        final classified = classifySearchError(e);
        expect(classified.message, named, reason: '${e.type}');
        // Trying the same key again can't change the certificate.
        expect(classified.kind, SearchErrorKind.other, reason: '${e.type}');
      }
    });

    test('a TLS failure that is no certificate\'s keeps the network\'s '
        'words', () {
      final e = DioException(
        requestOptions: RequestOptions(path: '/search'),
        type: DioExceptionType.unknown,
        error: const HandshakeException(
          'Handshake error',
          OSError('WRONG_VERSION_NUMBER(tls_record.cc:231)', 1),
        ),
      );
      expect(
        classifySearchError(e).message,
        'Network error: the connection failed.',
      );
      expect(classifySearchError(e).kind, SearchErrorKind.transient);
    });

    group('from a real handshake', () {
      late HttpServer tls;
      late HttpServer plain;
      setUpAll(() async {
        final untrusted = selfSignedCertificate();
        tls = await HttpServer.bindSecure(
          InternetAddress.loopbackIPv4,
          0,
          SecurityContext()
            ..useCertificateChainBytes(utf8.encode(untrusted.certificate))
            ..usePrivateKeyBytes(utf8.encode(untrusted.privateKey)),
        );
        plain = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        for (final server in [tls, plain]) {
          server.listen((request) async {
            await request.drain<void>();
            request.response.headers.contentType = ContentType.json;
            request.response.write('{}');
            await request.response.close();
          });
        }
      });
      tearDownAll(() async {
        await tls.close(force: true);
        await plain.close(force: true);
      });

      Future<SearchException> failure(SearchBackend backend, String url) =>
          backend
              .search(
                const SearchQuery('news'),
                apiKey: 'k',
                baseUrlOverride: url,
              )
              .then<SearchException>(
                (_) => throw StateError('${backend.id} answered'),
                onError: (Object e) => e as SearchException,
              );

      List<SearchBackend> backends() => [
        TavilySearchBackend(),
        BraveSearchBackend(),
        PerplexitySearchBackend(),
        ExaSearchBackend(),
        ParallelSearchBackend(),
      ];

      test('every engine names it', () async {
        for (final backend in backends()) {
          final e = await failure(
            backend,
            'https://127.0.0.1:${tls.port}/search',
          );
          expect(e.message, named, reason: backend.id);
        }
      });

      test('https to a plain-HTTP server is no certificate\'s', () async {
        for (final backend in backends()) {
          final e = await failure(
            backend,
            'https://127.0.0.1:${plain.port}/search',
          );
          expect(e.message, isNot(named), reason: backend.id);
        }
      });
    });
  });

  // LLM-51 line 2: a connect nobody answers (a firewall that drops packets)
  // fails at the engines' connect timeout, as a transient failure, instead
  // of waiting for the system's own timeout (about two minutes).
  test('every engine gives up a connection that never completes at its '
      'connect timeout', () async {
    final hole = _BlackHole();
    await HttpOverrides.runWithHttpOverrides(() async {
      final backends = <SearchBackend>[
        TavilySearchBackend(),
        BraveSearchBackend(),
        PerplexitySearchBackend(),
        ExaSearchBackend(),
        ParallelSearchBackend(),
      ];
      final clock = Stopwatch()..start();
      final errors = await Future.wait([
        for (final backend in backends)
          backend
              .search(
                const SearchQuery('news'),
                apiKey: 'k',
                baseUrlOverride: 'https://search.example.test/search',
              )
              .then<Object>((_) => 'answered', onError: (Object e) => e)
              .timeout(
                searchConnectTimeout * 2,
                onTimeout: () => 'still waiting',
              ),
      ]);
      expect(clock.elapsed, lessThan(searchConnectTimeout * 2));
      for (final (i, error) in errors.indexed) {
        expect(
          error,
          isA<SearchException>().having(
            (e) => e.kind,
            'kind',
            SearchErrorKind.transient,
          ),
          reason: backends[i].id,
        );
      }
    }, hole);
    expect(hole.connects, greaterThanOrEqualTo(5));
    expect(hole.clients.map((c) => c.connectionTimeout).toSet(), {
      searchConnectTimeout,
    });
  }, timeout: const Timeout(Duration(seconds: 60)));
}

/// Connections that never complete, as a SYN nobody answers.
class _BlackHole extends HttpOverrides {
  final clients = <HttpClient>[];
  var connects = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context)
      ..connectionFactory = (uri, host, port) async {
        connects++;
        return ConnectionTask.fromSocket(Completer<Socket>().future, () {});
      };
    clients.add(client);
    return client;
  }
}
