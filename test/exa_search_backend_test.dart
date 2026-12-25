import 'package:buddy/domain/search/search.dart';
import 'package:buddy/services/search/search_backend.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

/// Exa is the FIRST engine tried, and it is keyless — so its parsing has to be
/// robust and its failures have to be classified, or every search starts with a
/// broken step.
///
/// Unlike Parallel it returns PLAIN TEXT (`Title:` / `URL:` blocks) inside an
/// SSE frame rather than a structured payload, so the response is parsed.
void main() {
  late Dio dio;
  late ExaSearchBackend backend;
  late List<Map<String, dynamic>> sent;

  setUp(() {
    sent = [];
    dio = Dio();
    dio.httpClientAdapter = _StubAdapter(sent);
    backend = ExaSearchBackend(dio: dio);
  });

  test('parses an SSE frame of Title/URL blocks', () async {
    _StubAdapter.body = _sse(
      _okResult(
        'Title: Announcing Dart 3.13 | The Dart Blog\n'
        'URL: https://dart.dev/blog/announcing-dart-3-13\n'
        'Published: N/A\n'
        'Highlights:\n'
        'Dart 3.13 brings primary constructors.\n'
        'Title: Dart changelog\n'
        'URL: https://dart.dev/changelog\n'
        'Released 2026-08-12.',
      ),
    );

    final r = await backend.search(
      const SearchQuery('dart', maxResults: 5),
      apiKey: '',
    );

    expect(r.results, hasLength(2));
    expect(r.results.first.title, 'Announcing Dart 3.13 | The Dart Blog');
    expect(r.results.first.url, 'https://dart.dev/blog/announcing-dart-3-13');
    expect(r.results.first.snippet, contains('primary constructors'));
    // The header lines are metadata, not content the model should read as prose.
    expect(r.results.first.snippet, isNot(contains('URL:')));
    expect(r.results.first.snippet, isNot(contains('Published:')));
  });

  test('asks the server for the caller\'s result count', () async {
    // Parallel has no such argument and ignores the limit, which is how an
    // on-device model ended up with more search text than its whole context.
    _StubAdapter.body = _sse(_okResult('Title: a\nURL: u\nbody'));

    await backend.search(const SearchQuery('q', maxResults: 3), apiKey: '');

    final args = sent.single['params']['arguments'] as Map;
    expect(args['numResults'], 3);
    expect(args['query'], 'q');
  });

  test('honours the count even if the server over-delivers', () async {
    _StubAdapter.body = _sse(
      _okResult(
        [
          for (var i = 0; i < 8; i++) 'Title: t$i\nURL: u$i\nbody $i',
        ].join('\n'),
      ),
    );

    final r = await backend.search(
      const SearchQuery('q', maxResults: 3),
      apiKey: '',
    );

    expect(r.results, hasLength(3));
  });

  test('a rate limit is classified so the chain falls through', () async {
    // Exa's keyless plan is rate limited with no published quota; the whole
    // point of the engine chain is that this costs one round trip, not a
    // failed search.
    _StubAdapter.body = _sse(
      '{"jsonrpc":"2.0","id":1,"error":'
      '{"code":-32000,"message":"Rate limit exceeded for free plan"}}',
    );

    await expectLater(
      backend.search(const SearchQuery('q'), apiKey: ''),
      throwsA(
        isA<SearchException>().having(
          (e) => e.kind,
          'kind',
          SearchErrorKind.rateLimited,
        ),
      ),
    );
  });

  test('a long page is trimmed rather than sent whole', () async {
    // Exa returns thousands of characters per result; three full pages do not
    // fit an 8k on-device context alongside the conversation.
    _StubAdapter.body = _sse(_okResult('Title: t\nURL: u\n${'x' * 5000}'));

    final r = await backend.search(const SearchQuery('q'), apiKey: '');

    expect(r.results.single.snippet.length, lessThan(1300));
  });

  test('needs no API key', () {
    expect(backend.requiresKey, isFalse);
  });

  test('only advertises the tool it uses', () {
    // The endpoint also offers web_fetch_exa; ?tools= filters it out.
    expect(backend.defaultEndpoint, contains('tools=web_search_exa'));
  });
}

String _okResult(String text) =>
    '{"jsonrpc":"2.0","id":1,"result":'
    '{"content":[{"type":"text","text":${_json(text)}}]}}';

String _json(String s) =>
    '"${s.replaceAll(r'\', r'\\').replaceAll('"', r'\"').replaceAll('\n', r'\n')}"';

String _sse(String json) => 'event: message\ndata: $json\n\n';

class _StubAdapter implements HttpClientAdapter {
  _StubAdapter(this.sent);
  final List<Map<String, dynamic>> sent;
  static String body = '';

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? stream,
    Future<void>? cancel,
  ) async {
    sent.add(Map<String, dynamic>.from(options.data as Map));
    return ResponseBody.fromString(
      body,
      200,
      headers: {
        Headers.contentTypeHeader: ['text/event-stream'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
