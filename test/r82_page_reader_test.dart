import 'dart:convert';
import 'dart:io';

import 'package:buddy/services/web/web_fetcher.dart';
import 'package:flutter_test/flutter_test.dart';

/// Round 82, REG-276 line 15: a page's only `<main>`, inside a wrapper
/// hidden until its script runs (`<div id="app" hidden>`), is its content,
/// as with a hidden `<body>`; it was skipped, and the whole body read,
/// cookie banner and all. Read through [WebFetcher.fetch] from a loopback
/// server, as r73_web_fetch_test reads LLM-38's cases.
void main() {
  late HttpServer server;
  late WebFetcher fetcher;
  final pages = <String, String>{};

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final res = req.response;
      res.headers.set('content-type', 'text/html; charset=utf-8');
      res.add(utf8.encode(pages[req.uri.path]!));
      await res.close();
    });
    fetcher = WebFetcher(
      resolve: (_) async => [InternetAddress('93.184.216.34')],
      connect: (_, port, _) {
        if (port == 443) throw const SocketException('no https here');
        return Socket.startConnect(InternetAddress.loopbackIPv4, server.port);
      },
    );
  });

  tearDown(() async => server.close(force: true));

  Future<String> read(String body) async {
    final path = '/news/p${pages.length}';
    pages[path] =
        '<!doctype html><html><head><title>t</title></head>'
        '<body>$body</body></html>';
    final page = await fetcher.fetch('http://example.test$path') as WebPage;
    return page.markdown;
  }

  for (final (html, markdown) in [
    // The review's case.
    (
      '<div id="app" hidden><main><p>Article</p></main></div>'
          '<div><p>Cookie banner text</p></div>',
      'Article',
    ),
    // An article inside that main is still the main's, not one outside it.
    (
      '<div id="app" hidden><main><article><p>Article text</p></article>'
          '</main></div><div><p>Cookie banner text</p></div>',
      'Article text',
    ),
    // Hidden two wrappers deep.
    (
      '<div hidden><section><main><p>Article</p></main></section></div>'
          '<div><p>Sign up now</p></div>',
      'Article',
    ),
    // As before: a main hidden itself is an old view, so the body.
    (
      '<div><p>Body text</p></div><main hidden><p>Old</p></main>',
      'Body text\n\nOld',
    ),
    // As before: two mains, neither shown, say nothing of which is the
    // content: the body.
    (
      '<div hidden><main><p>A</p></main></div>'
          '<div hidden><main><p>B</p></main></div><p>Shown</p>',
      'A\n\nB\n\nShown',
    ),
    // As before: a shown main wins over one in a hidden wrapper.
    (
      '<div hidden><main><p>Old view</p></main></div>'
          '<main><p>Real content</p></main>',
      'Real content',
    ),
    // As before: a page's one article holding most of it wins over a main
    // in a hidden wrapper (LLM-36).
    (
      '<div hidden><main><p>Loading</p></main></div>'
          '<article><p>${'Real article text. ' * 20}</p></article>'
          '<div>x</div>',
      ('Real article text. ' * 20).trim(),
    ),
    // As before: articles outside the main are the page's content (LLM-36),
    // a comment beside a long post, or a blog index: the body.
    (
      '<div hidden><main><p>Loading</p></main></div>'
          '<div><p>${'Post text. ' * 30}</p></div>'
          '<article><p>Nice post</p></article>',
      'Loading\n\n${('Post text. ' * 30).trim()}\n\nNice post',
    ),
    (
      '<div hidden><main><p>Loading</p></main></div>'
          '<article><p>First post</p></article>'
          '<article><p>Second post</p></article>',
      'Loading\n\nFirst post\n\nSecond post',
    ),
  ]) {
    test(html, () async => expect(await read(html), markdown));
  }
}
