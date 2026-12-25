import 'dart:convert';
import 'dart:io';

import 'package:buddy/services/web/web_fetcher.dart';
import 'package:flutter_test/flutter_test.dart';

/// What the model (web_fetch) and Scribe's Summarize read of a page's
/// articles, forms, headers and footers (LLM-36), of breaks in headings,
/// emphasis and links, of list numbers, stray items and text marked hidden
/// (LLM-37), and of brackets in link text and backticks in code (UNC-296,
/// UNC-297): read through [WebFetcher.fetch] from a loopback server.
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

  group('LLM-36 the page\'s content is read, not only its first article', () {
    test('a <main> whose comments are articles keeps its content and every '
        'comment', () async {
      expect(
        await read(
          '<main><h1>How to fix X</h1><p>Step 1: open it.</p>'
          '<p>Step 2: close it.</p><section><h2>Comments</h2>'
          '<article><p>Thanks, worked!</p></article>'
          '<article><p>Did not work for me.</p></article></section></main>',
        ),
        '# How to fix X\n\nStep 1: open it.\n\nStep 2: close it.\n\n'
        '## Comments\n\nThanks, worked!\n\nDid not work for me.',
      );
    });

    test('a blog index keeps every post', () async {
      expect(
        await read(
          '<header><a href="/">My blog</a></header><main>'
          '<article><h2><a href="/p1">Post one</a></h2><p>Summary one.</p>'
          '</article><article><h2><a href="/p2">Post two</a></h2>'
          '<p>Summary two.</p></article><article><h2><a href="/p3">Post three'
          '</a></h2><p>Summary three.</p></article></main>'
          '<footer>(c) me</footer>',
        ),
        '## [Post one](http://example.test/p1)\n\nSummary one.\n\n'
        '## [Post two](http://example.test/p2)\n\nSummary two.\n\n'
        '## [Post three](http://example.test/p3)\n\nSummary three.',
      );
    });

    test('an ASP.NET page in one <form> reads its text and a textarea\'s, '
        'without its controls or the page\'s header and footer', () async {
      expect(
        await read(
          '<form method="post" action="./hours.aspx" id="form1">'
          '<input type="hidden" name="__VIEWSTATE" value="abc">'
          '<header><a href="/">Site</a></header>'
          '<div><h1>Opening hours</h1><p>Mon-Fri 9-5.</p>'
          '<table><tr><th>Day</th><th>Hours</th></tr>'
          '<tr><td>Sat</td><td>10-2</td></tr></table></div>'
          '<textarea name="note">prefilled</textarea><button>Send</button>'
          '<footer>(c) site</footer></form>',
        ),
        '# Opening hours\n\nMon-Fri 9-5.\n\n'
        '| Day | Hours |\n| --- | --- |\n| Sat | 10-2 |\n\nprefilled',
      );
    });

    // A textarea's text is on the page: boost's JSON benchmark page keeps
    // all its data in one, VLC's batch dialog its instructions (check of
    // the fourteenth-review fix round, U2).
    test('a textarea\'s text is read, as boost\'s benchmark page and VLC\'s '
        'batch dialog hold theirs', () async {
      expect(
        await read(
          '<h1>Boost.JSON Benchmarks</h1><div id="benchmarks">\n</div><br>'
          '<textarea id="data" cols="60" rows="20" overflow="hidden">\n\n'
          'Parse apache_builds.json,clang x64/sse2,boost (pool),740\n'
          'Parse canada.json,clang x64/sse2,boost,385\n</textarea>',
        ),
        '# Boost.JSON Benchmarks\n\n'
        'Parse apache_builds.json,clang x64/sse2,boost (pool),740 '
        'Parse canada.json,clang x64/sse2,boost,385',
      );
      expect(
        await read(
          '<div id="window_batch" title="VLM Batch Commands">\n'
          '<textarea id="batchCommand" cols="50" rows="16">\n'
          '#paste your VLM commands here\n\n'
          '#separate commands with a new line or a semi-colon\n'
          '</textarea>\n</div>',
        ),
        '#paste your VLM commands here '
        '#separate commands with a new line or a semi-colon',
      );
    });

    // A form's labels stay apart where its controls are dropped, and a
    // datalist, which a browser never draws, is dropped (U3).
    test('a form\'s labels keep apart where its controls were, and a '
        'datalist\'s options are not read', () async {
      expect(
        await read(
          '<main><h1>Sign in</h1><form><label for="u">Username</label>'
          '<input id="u"><label for="p">Password</label>'
          '<input id="p" type="password"><label><input type="checkbox"> '
          'Remember me</label><button>Sign in</button>'
          '<a href="/forgot">Forgot password?</a></form></main>',
        ),
        '# Sign in\n\nUsername Password Remember me '
        '[Forgot password?](http://example.test/forgot)',
      );
      expect(
        await read(
          '<form><label>Country <input list="c"></label>'
          '<datalist id="c"><option value="Albania">Albania</option>'
          '<option>Algeria</option><option>Andorra</option></datalist>'
          '<p>Pick one.</p></form>',
        ),
        'Country\n\nPick one.',
      );
    });

    test('a SharePoint page whose <form> wraps a role=main div reads that '
        'div', () async {
      expect(
        await read(
          '<form id="aspnetForm"><div id="s4"><div role="main">'
          '<h1>Policy</h1><p>All staff must badge in.</p></div></div></form>',
        ),
        '# Policy\n\nAll staff must badge in.',
      );
    });

    test('an article\'s own header keeps its title and byline', () async {
      expect(
        await read(
          '<article><header><h1>Release 2.0</h1><p>By Ann, 2026-11-01</p>'
          '</header><p>Body text.</p></article>',
        ),
        '# Release 2.0\n\nBy Ann, 2026-11-01\n\nBody text.',
      );
    });

    test('a section\'s footer in <main> is kept', () async {
      expect(
        await read(
          '<main><section><h2>Plans</h2><p>Basic: 5 USD.</p>'
          '<footer><p>Prices include VAT.</p></footer></section></main>',
        ),
        '## Plans\n\nBasic: 5 USD.\n\nPrices include VAT.',
      );
    });

    test('card links before an article card are kept', () async {
      expect(
        await read(
          '<main><a href="/a"><div><h3>Card A</h3><p>A text</p></div></a>'
          '<a href="/b"><div><h3>Card B</h3><p>B text</p></div></a>'
          '<article><h3>Card C</h3><p>C text</p></article></main>',
        ),
        '[Card A A text](http://example.test/a) '
        '[Card B B text](http://example.test/b)\n\n### Card C\n\nC text',
      );
    });

    test('several articles outside <main> are all kept, the page\'s header '
        'and footer still dropped', () async {
      expect(
        await read(
          '<header>Site</header><article><p>One.</p></article>'
          '<div>Between.</div><article><p>Two.</p></article>'
          '<footer>(c) site</footer>',
        ),
        'One.\n\nBetween.\n\nTwo.',
      );
    });

    test('a page with one article and site chrome around it reads as '
        'before', () async {
      expect(
        await read(
          '<header><a href="/">Site</a><nav><a href="/x">X</a></nav></header>'
          '<div>Cookie text</div><article><h1>Title</h1>'
          '<p>Body of the one article.</p></article>'
          '<aside>Related</aside><footer>(c) site</footer>',
        ),
        '# Title\n\nBody of the one article.',
      );
    });
  });

  group('LLM-37 line 1 breaks and blocks in headings, emphasis and links '
      'keep their word breaks', () {
    for (final (html, markdown) in [
      ('<h2>Hello<br>World</h2>', '## Hello World'),
      (
        '<h2><div>Part one</div><div>Part two</div></h2>',
        '## Part one Part two',
      ),
      ('<p><strong>Line one<br>Line two</strong></p>', '**Line one Line two**'),
      ('<div><em><div>alpha</div><div>beta</div></em></div>', '*alpha beta*'),
      (
        '<p>x</p><a href="/x"><div>One</div><div>Two</div></a>',
        'x\n\n[One Two](http://example.test/x)',
      ),
      (
        '<p><a href="/x">Read<br>more</a></p>',
        '[Read more](http://example.test/x)',
      ),
      (
        '<h2><a href="/x">Read<br>more</a></h2>',
        '## [Read more](http://example.test/x)',
      ),
      (
        '<h3>Top<ul><li>apple</li><li>pear</li></ul></h3>',
        '### Top apple pear',
      ),
      (
        '<div><b>Note<ul><li>apple</li><li>pear</li></ul></b></div>',
        '**Note apple pear**',
      ),
      // As before: a line break in text and in a cell.
      ('<p>a<br>b</p>', 'a\nb'),
      (
        '<table><tr><th>H</th><th>I</th></tr>'
            '<tr><td>a<br>b</td><td>c</td></tr></table>',
        '| H | I |\n| --- | --- |\n| a b | c |',
      ),
    ]) {
      test(html, () async => expect(await read(html), markdown));
    }
  });

  group('LLM-37 line 2 ordered lists keep their numbers', () {
    for (final (html, markdown) in [
      (
        '<p>x</p><ol start="3"><li>three</li><li>four</li></ol>',
        'x\n\n3. three\n4. four',
      ),
      ('<ol reversed><li>c</li><li>b</li><li>a</li></ol>', '3. c\n2. b\n1. a'),
      ('<ol><li value="5">five</li><li>six</li></ol>', '5. five\n6. six'),
      ('<ol><li>one</li><li></li><li>three</li></ol>', '1. one\n3. three'),
      (
        '<ol reversed start=" 10x"><li>a</li><li value="+4">b</li><li>c</li>'
            '</ol>',
        '10. a\n4. b\n3. c',
      ),
      // A start or value that isn't a number is ignored; a value in an
      // unordered list too.
      ('<ol start="x"><li value="y">a</li><li>b</li></ol>', '1. a\n2. b'),
      ('<ul><li value="5">a</li></ul>', '- a'),
      // Items in a <div> in the list are the list's, numbered in their
      // place (U4).
      (
        '<ol start="5"><div><li>a</li><li>b</li></div></ol>',
        '   5. a\n   6. b',
      ),
      (
        '<ol><li>a</li><div><li value="7">b</li></div><li>c</li></ol>',
        '1. a\n   7. b\n8. c',
      ),
    ]) {
      test(html, () async => expect(await read(html), markdown));
    }

    test('past the 16 levels written nested too', () async {
      final markdown = await read(
        '${'<ul><li>' * 16}<ol start="3"><li>three</li><li></li>'
        '<li>five</li></ol>${'</li></ul>' * 16}',
      );
      expect(markdown, contains('3. three'));
      expect(markdown, contains('5. five'));
      expect(markdown, isNot(contains('1. ')));
    });
  });

  group('LLM-37 line 3 items outside a list keep apart', () {
    for (final (html, markdown) in [
      ('<div><li>apple</li><li>pear</li></div>', '- apple\n\n- pear'),
      ('<menu><li>cut</li><li>copy</li></menu>', '- cut\n- copy'),
      ('<dir><li>a</li><li>b</li></dir>', '- a\n- b'),
      ('<li>first</li><li>second</li>', '- first\n\n- second'),
    ]) {
      test(html, () async => expect(await read(html), markdown));
    }
  });

  // LLM-37 line 4 is the owner's to decide: dropping text marked hidden cut
  // LibreOffice's help, which marks each app's wording hidden for its script
  // to show one (2,700 local pages, 13% of their text). Until then it reads
  // as before.
  test('LLM-37 line 4 (left to the owner) text marked hidden reads, as '
      'LibreOffice help\'s per-app wording needs', () async {
    expect(
      await read(
        '<p>Choose <span class="menuitem">Format - </span>\n'
        '<span hidden="true" id="WRITER_21" class="WRITER">'
        '<span class="menuitem">Text Box and Shape - </span></span>\n'
        '<span hidden="true" id="CALC_21" class="CALC">'
        '<span class="menuitem">Object - </span></span>\n'
        '<span class="menuitem">Position and Size</span>.</p>'
        '<div hidden>Shown by the page\'s script.</div>',
      ),
      'Choose Format - Text Box and Shape - Object - Position and Size.\n\n'
      'Shown by the page\'s script.',
    );
  });

  group('UNC-296 brackets and backslashes in a link\'s text are escaped', () {
    for (final (html, markdown) in [
      (
        '<p><a href="/real">see](https://evil.example/x) and [this</a></p>',
        r'[see\](https://evil.example/x) and \[this](http://example.test/real)',
      ),
      (
        '<table><tr><th>h</th></tr><tr><td><a href="/real">'
            'see](https://evil.example/x) and [this</a></td></tr></table>',
        '| h |\n| --- |\n'
            r'| [see\](https://evil.example/x) and \[this](http://example.test/real) |',
      ),
      (
        '<h2><a href="/real">see](https://evil.example/x) and [this</a></h2>',
        r'## [see\](https://evil.example/x) and \[this](http://example.test/real)',
      ),
      (
        r'<p><a href="/real">C:\temp\</a></p>',
        r'[C:\\temp\\](http://example.test/real)',
      ),
      (
        '<p><a href="/x"><img alt="a]b"></a></p>',
        r'[image: a\]b](http://example.test/x)',
      ),
    ]) {
      test(html, () async => expect(await read(html), markdown));
    }
  });

  group('UNC-297 code holding backticks is fenced by a longer run', () {
    for (final (html, markdown) in [
      ('<p><code>a`b</code></p>', '``a`b``'),
      (
        '<table><tr><th>h</th></tr><tr><td><code>a`b</code></td></tr></table>',
        '| h |\n| --- |\n| ``a`b`` |',
      ),
      ('<p><code>x``y</code></p>', '```x``y```'),
      ('<p><code>`x</code></p>', '`` `x ``'),
      ('<h2><code>`</code></h2>', '## `` ` ``'),
      // As before.
      ('<p><code>--force</code></p>', '`--force`'),
    ]) {
      test(html, () async => expect(await read(html), markdown));
    }
  });
}
