import 'dart:convert';
import 'dart:io';

import 'package:buddy/services/web/web_fetcher.dart';
import 'package:flutter_test/flutter_test.dart';

/// How links, images and code inside table cells, headings and emphasis
/// reach the model (web_fetch, Scribe's Summarize): read through
/// [WebFetcher.fetch] from a loopback server.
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
    pages[path] = '<html><body>$body</body></html>';
    final page = await fetcher.fetch('http://example.test$path') as WebPage;
    return page.markdown;
  }

  // LLM-32: a cell, a heading and bold or italic text kept only their text,
  // so the model got a link's words but not its address.
  test('LLM-32 a Hacker News row keeps its story\'s and comments\' '
      'addresses', () async {
    expect(
      await read(
        '<table><tr><td>1.</td><td><a href="vote?id=1">▲</a></td>'
        '<td><span><a href="https://example.org/thing">Show HN: A thing</a>'
        ' (<a href="from?site=example.org">example.org</a>)</span></td></tr>'
        '<tr><td colspan=2></td><td>100 points by <a href="user?id=bob">bob'
        '</a> | <a href="item?id=1">42 comments</a></td></tr></table>',
      ),
      '| 1. | [▲](http://example.test/news/vote?id=1) | '
      '[Show HN: A thing](https://example.org/thing) '
      '([example.org](http://example.test/news/from?site=example.org)) |\n'
      '| --- | --- | --- |\n'
      '|  |  | 100 points by [bob](http://example.test/news/user?id=bob) \\| '
      '[42 comments](http://example.test/news/item?id=1) |',
    );
  });

  test('LLM-32 a linked heading and bold and italic links keep their '
      'addresses', () async {
    expect(
      await read(
        '<h2><a href="/docs/install">Install</a></h2>'
        '<p><strong><a href="/download">Download now</a></strong> or '
        '<em>read <a href="notes.html">the notes</a></em>.</p>',
      ),
      '## [Install](http://example.test/docs/install)\n\n'
      '**[Download now](http://example.test/download)** or '
      '*read [the notes](http://example.test/news/notes.html)*.',
    );
  });

  test('LLM-32 an image and code in a cell keep their marks', () async {
    expect(
      await read(
        '<table><tr><th>Flag</th><th>Note</th></tr>'
        '<tr><td><code>--force</code></td><td><img alt=Warning> Hot | '
        '<img src=x.png> <a href="#top">top</a></td></tr></table>',
      ),
      '| Flag | Note |\n'
      '| --- | --- |\n'
      '| `--force` | [image: Warning] Hot \\| top |',
    );
  });

  test('LLM-32 a directory listing keeps its files\' addresses', () async {
    expect(
      await read(
        '<table><tr><th><a href="/debian/?C=N;O=D">Name</a></th><th>Size</th>'
        '</tr>'
        '<tr><td><a href="README">README</a></td><td>1.2K</td></tr>'
        '<tr><td><a href="dists/">dists/</a></td><td>-</td></tr></table>',
      ),
      '| [Name](http://example.test/debian/?C=N;O=D) | Size |\n'
      '| --- | --- |\n'
      '| [README](http://example.test/news/README) | 1.2K |\n'
      '| [dists/](http://example.test/news/dists/) | - |',
    );
  });

  test(
    'LLM-32 a table without links, images or code reads as before',
    () async {
      expect(
        await read(
          '<table><tr><th>Plan</th><th>Price</th></tr>'
          '<tr><td><b>Basic</b> <i>plan</i></td><td>5 EUR</td></tr></table>',
        ),
        '| Plan | Price |\n| --- | --- |\n| Basic plan | 5 EUR |',
      );
    },
  );

  // A link holding only an image read as its bare address, its alt text
  // dropped: gtk-doc's Home, Up, Prev and Next read as four addresses.
  test('a link holding only an image reads as the image\'s alt text and '
      'the address, in text and in a cell', () async {
    expect(
      await read(
        '<p><a href="index.html"><img src=home.png alt="Home"></a> '
        '<a href="#top"><img alt=Top></a> <a href="x.html"><img src=x.png>'
        '</a></p>'
        '<table><tr><td><a href="up.html"><img alt=Up></a></td>'
        '<td><a href="next.html"><img alt="Next"><img alt="page"></a></td>'
        '</tr></table>',
      ),
      '[image: Home](http://example.test/news/index.html) [image: Top] '
      'http://example.test/news/x.html\n\n'
      '| [image: Up](http://example.test/news/up.html) | '
      '[image: Next image: page](http://example.test/news/next.html) |\n'
      '| --- | --- |',
    );
  });
}
