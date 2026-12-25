import 'dart:convert';
import 'dart:io';

import 'package:buddy/services/web/web_fetcher.dart';
import 'package:flutter_test/flutter_test.dart';

/// What the model (web_fetch) and Scribe's Summarize read of a page with
/// one small article and no `<main>` (LLM-36), with several `<main>`s
/// (LLM-38), and of emphasis's end spaces, blocks beside text, a `)` in a
/// link's address and line breaks in inline code (LLM-39 lines 1 to 4),
/// and of a `<br>` in a `<pre>`: read through [WebFetcher.fetch] from a
/// loopback server.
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

  Future<String> read(String body, {String bodyTag = '<body>'}) async {
    final path = '/news/p${pages.length}';
    pages[path] =
        '<!doctype html><html><head><title>t</title></head>'
        '$bodyTag$body</body></html>';
    final page = await fetcher.fetch('http://example.test$path') as WebPage;
    return page.markdown;
  }

  group('LLM-36 a page\'s one article is read alone only when it holds most '
      'of the page', () {
    test('a small related card beside the content keeps the content', () async {
      expect(
        await read(
          '<div><h1>Big doc</h1><p>Long body here.</p></div>'
          '<article><p>Small related card</p></article>',
        ),
        '# Big doc\n\nLong body here.\n\nSmall related card',
      );
    });

    test('a post with one comment article keeps the post', () async {
      expect(
        await read(
          '<div class="post"><h1>How to fix X</h1>'
          '<p>Step 1: open the panel and pick the second tab.</p>'
          '<p>Step 2: close it again.</p></div>'
          '<div class="comments"><article><p>Thanks!</p></article></div>',
        ),
        '# How to fix X\n\nStep 1: open the panel and pick the second tab.\n\n'
        'Step 2: close it again.\n\nThanks!',
      );
    });

    test('an article holding most of the page still reads alone', () async {
      expect(
        await read(
          '<div>Cookie text</div><article><h1>Title</h1>'
          '<p>Body of the one article, longer than the rest.</p></article>',
        ),
        '# Title\n\nBody of the one article, longer than the rest.',
      );
    });
  });

  group('LLM-38 every shown <main> is read, not a hidden one', () {
    for (final (html, markdown) in [
      (
        '<main hidden><p>Old page</p></main><main><p>Real content</p></main>',
        'Real content',
      ),
      (
        '<div hidden><main><p>Old view</p></main></div>'
            '<main><p>Real content</p></main>',
        'Real content',
      ),
      (
        '<main><p>First main</p></main><p>Between</p>'
            '<main><p>Second main</p></main>',
        'First main\n\nSecond main',
      ),
      (
        '<div role="main" hidden><p>Old</p></div>'
            '<div role="main"><p>Real</p></div>',
        'Real',
      ),
      // A main shown on find stays; the hidden text inside a shown main still
      // reads (LLM-37 line 4, the owner's B).
      (
        '<main hidden="until-found"><p>Found</p></main>'
            '<main><p>Shown</p><p hidden>Hidden note</p></main>',
        'Found\n\nShown\n\nHidden note',
      ),
      // Only hidden mains: the body, as without a main.
      (
        '<div><p>Body text</p></div><main hidden><p>Old</p></main>',
        'Body text\n\nOld',
      ),
    ]) {
      test(html, () async => expect(await read(html), markdown));
    }

    test('a page whose whole body is hidden until its script runs still '
        'reads only its <main>', () async {
      expect(
        await read(
          '<main><p>Article</p></main><div>Cookie banner text</div>',
          bodyTag: '<body hidden>',
        ),
        'Article',
      );
    });
  });

  group('LLM-39 line 1 emphasis keeps its end spaces outside its marks', () {
    for (final (html, markdown) in [
      ('<p><strong>Note: </strong>Do this</p>', '**Note:** Do this'),
      ('<p>Read<em> carefully</em> now</p>', 'Read *carefully* now'),
      ('<p>a<b> </b>b</p>', 'a b'),
      ('<p><b>Bold</b>text</p>', '**Bold**text'),
    ]) {
      test(html, () async => expect(await read(html), markdown));
    }
  });

  group('LLM-39 line 2 legends, text boxes, questions, captions and kept '
      'headers and footers keep apart from the next text', () {
    for (final (html, markdown) in [
      (
        '<form><fieldset><legend>Sign in</legend><label>User name</label>'
            '<input name="u"></fieldset></form>',
        'Sign in\n\nUser name',
      ),
      (
        '<form><label>Comment</label><textarea>Hello</textarea></form>',
        'Comment\n\nHello',
      ),
      (
        '<details><summary>What is X?</summary>X is a tool.</details>',
        'What is X?\n\nX is a tool.',
      ),
      (
        '<figure><img alt="cat"><figcaption>A cat</figcaption></figure>Next',
        '[image: cat]\n\nA cat\n\nNext',
      ),
      (
        '<article><header>Title</header>Body<footer>Foot</footer></article>',
        'Title\n\nBody\n\nFoot',
      ),
      ('<address>1 Main St</address>Call us', '1 Main St\n\nCall us'),
      // In a cell too.
      (
        '<table><tr><th>H</th><th>I</th></tr><tr><td><fieldset><legend>Sign '
            'in</legend>User</fieldset></td><td><label>Note</label><textarea>'
            'Hi</textarea></td></tr></table>',
        '| H | I |\n| --- | --- |\n| Sign in User | Note Hi |',
      ),
    ]) {
      test(html, () async => expect(await read(html), markdown));
    }
  });

  group('LLM-39 line 3 a parenthesis in a link\'s address can\'t end the '
      'link early', () {
    for (final (html, markdown) in [
      ('<p><a href="/x)evil">y</a></p>', '[y](http://example.test/x%29evil)'),
      ('<p><a href="/x(y">z</a></p>', '[z](http://example.test/x%28y)'),
      // Paired ones, which Markdown reads as part of the address, as before.
      (
        '<p><a href="/wiki/Foo_(bar)">Foo</a></p>',
        '[Foo](http://example.test/wiki/Foo_(bar))',
      ),
      (
        '<table><tr><th>H</th></tr><tr><td><a href="/x)evil">y</a></td></tr>'
            '</table>',
        '| H |\n| --- |\n| [y](http://example.test/x%29evil) |',
      ),
    ]) {
      test(html, () async => expect(await read(html), markdown));
    }
  });

  group('LLM-39 line 4 inline code collapses its whitespace', () {
    for (final (html, markdown) in [
      ('<ul><li>Use <code>a\n\n\nb</code></li></ul>', '- Use `a b`'),
      ('<p>Use <code>a\n  b</code> now</p>', 'Use `a b` now'),
      // A <pre>'s code keeps its lines, as before.
      ('<pre><code>a\n\n  b</code></pre>', '```\na\n\n  b\n```'),
      // Code holding a <pre>, as linuxdoc writes its examples: the <pre>'s
      // lines kept.
      (
        '<blockquote><code><pre>  Num Hex\n|   0  00 |</pre></code>'
            '</blockquote>',
        '> ```\n>   Num Hex\n> |   0  00 |\n> ```',
      ),
      // Its <br>s, which a browser shows, keep their lines, a span each.
      (
        '<blockquote><code>\ncd brltty-<em>release</em><br>\n./configure<br>'
            '\nmake install\n</code></blockquote>',
        '> `cd brltty-release`\n> `./configure`\n> `make install`',
      ),
      // Code or bold holding a <pre>: the <pre>'s lines kept.
      (
        '<p>Run:</p><code><b><pre>src\$    make a\nsrc\$    make b</pre></b>'
            '</code>',
        'Run:\n\n```\nsrc\$    make a\nsrc\$    make b\n```',
      ),
    ]) {
      test(html, () async => expect(await read(html), markdown));
    }
  });

  group('a <br> in a <pre> is a line break', () {
    for (final (html, markdown) in [
      ('<pre>a<br>b</pre>', '```\na\nb\n```'),
      (
        '<pre><code>x = 1<br/>y = 2<br><br>z</code></pre>',
        '```\nx = 1\ny = 2\n\nz\n```',
      ),
      // Its own line breaks as before.
      ('<pre>a\nb</pre>', '```\na\nb\n```'),
    ]) {
      test(html, () async => expect(await read(html), markdown));
    }
  });
}
