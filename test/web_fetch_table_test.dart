import 'dart:io';

import 'package:buddy/services/web/web_fetcher.dart';
import 'package:flutter_test/flutter_test.dart';

/// How a page's tables reach the model (web_fetch, Scribe's Summarize):
/// read through [WebFetcher.fetch] from a loopback server.
void main() {
  late HttpServer server;
  late WebFetcher fetcher;
  final pages = <String, String>{};

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final res = req.response;
      res.headers.set('content-type', 'text/html; charset=utf-8');
      res.headers.set('content-encoding', 'gzip');
      res.add(gzip.encode(pages[req.uri.path]!.codeUnits));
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

  Future<WebPage> read(String body) async {
    final path = '/p${pages.length}';
    pages[path] = '<html><body>$body</body></html>';
    return await fetcher.fetch('http://example.test$path', chunkChars: 1 << 22)
        as WebPage;
  }

  // LLM-30: every row was padded to the widest row, so a table's Markdown
  // grew with rows × columns: this page of 224 KB (469 bytes gzipped) ran
  // into the 30-second limit, growing the process by about 1.6 GB.
  test('LLM-30 a table of one row of 16,000 cells and 16,000 one-cell rows '
      'reads as about its own size, in a few seconds', () async {
    const k = 16000;
    final watch = Stopwatch()..start();
    final page = await read('<table><tr>${'<td>a' * k}${'<tr><td>b' * k}');
    expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
    expect(
      page.markdown,
      '| ${List.filled(k, 'a').join(' | ')} |\n'
      '| ${List.filled(k, '---').join(' | ')} |\n'
      '${List.filled(k, '| b |').join('\n')}',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('LLM-30 a ragged table pads its header and --- rows to its widest '
      'row, not its shorter rows, which Markdown fills', () async {
    final page = await read(
      '<table><tr><th>Name</th><th>Size</th></tr>'
      '<tr><td>a.txt</td><td>2 KB</td><td>new</td></tr>'
      '<tr><td>b.txt</td></tr></table>',
    );
    expect(
      page.markdown,
      '| Name | Size |  |\n'
      '| --- | --- | --- |\n'
      '| a.txt | 2 KB | new |\n'
      '| b.txt |',
    );
  });

  // LLM-31: a cell's text nodes were joined with nothing between them. A
  // link in a cell keeps its address (LLM-32).
  test('LLM-31 a cell\'s lines, paragraphs and items are spaced, its inline '
      'text is not', () async {
    final page = await read(
      '<table><tr><th>Name</th><th>Address</th></tr>'
      '<tr><td>Ann</td><td>12 High St<br>Leeds<br>LS1 4AP</td></tr>'
      '<tr><td>1</td><td><p>Unplug it.</p><p>Wait ten seconds.</p></td></tr>'
      '<tr><td><ul><li>red</li><li>blue</li></ul></td>'
      '<td><div>Total:</div><b>12</b>kg, <a href="/w">see</a>here</td></tr>'
      '</table>',
    );
    expect(
      page.markdown,
      '| Name | Address |\n'
      '| --- | --- |\n'
      '| Ann | 12 High St Leeds LS1 4AP |\n'
      '| 1 | Unplug it. Wait ten seconds. |\n'
      '| red blue | Total: 12kg, [see](http://example.test/w)here |',
    );
  });

  // REG-250 line 4: since a table took only its own rows (LLM-29.1), a data
  // table in a layout table's cell reached the model only as that cell's
  // run-on text; its rows and columns were gone. Since LLM-34 a layout
  // table's cells are written as blocks, so the data table comes in its
  // place, under its heading.
  const data =
      '<table border=1>\n<tr><th>Option</th><th>Meaning</th></tr>\n'
      '<tr><td>-E</td><td>Regular expression</td></tr>\n'
      '<tr><td>-i</td><td>Ignore case</td></tr>\n</table>';
  const dataMarkdown =
      '| Option | Meaning |\n'
      '| --- | --- |\n'
      '| -E | Regular expression |\n'
      '| -i | Ignore case |';
  for (final (shape, body) in [
    (
      'pretty',
      '<table width=100%><tr><td>Menu<br>Home</td><td>\n<h2>Options</h2>\n'
          '$data\n<p>See also grep(1).</p></td></tr></table>',
    ),
    (
      'minified',
      '<table width=100%><tr><td>Menu<br>Home</td><td><h2>Options</h2>'
          '${data.replaceAll('\n', '')}<p>See also grep(1).</p></td></tr>'
          '</table>',
    ),
  ]) {
    test('REG-250 a data table in a $shape layout table keeps its rows, '
        'under its heading (LLM-34)', () async {
      final page = await read(body);
      expect(
        page.markdown,
        'Menu\nHome\n\n## Options\n\n$dataMarkdown\n\nSee also grep(1).',
      );
    });
  }

  test('REG-250 tables nested in a data table\'s cells follow the table they '
      'sit in, in the page\'s order, each once', () async {
    final page = await read(
      '<table><tr><th>A<table><tr><th>A1<table><tr><th>A11</th></tr>'
      '</table></th></tr></table></th><th>B<table><tr><th>B1</th></tr>'
      '</table></th></tr></table><p>after</p>',
    );
    expect(
      page.markdown,
      '| A | B |\n| --- | --- |\n\n'
      '| A1 |\n| --- |\n\n'
      '| A11 |\n| --- |\n\n'
      '| B1 |\n| --- |\n\n'
      'after',
    );
  });

  // An item's blocks were joined with no blank line between them, so a
  // table in a list item took the block after it as rows, and since
  // REG-250's fix a nested table's header and --- line too. (Header cells
  // keep these tables data tables rather than layout ones, LLM-34.)
  const nest =
      '<table><tr><th>A<table><tr><th>B</th></tr></table></th><th>C</th>'
      '</tr><tr><td>D</td></tr></table>';
  test('a table in a list item stands alone, its nested table after it, '
      'each its own table', () async {
    final page = await read('<ul><li>item$nest</li><li>next</li></ul>');
    expect(
      page.markdown,
      '- item\n'
      '\n'
      '  | A | C |\n'
      '  | --- | --- |\n'
      '  | D |\n'
      '\n'
      '  | B |\n'
      '  | --- |\n'
      '- next',
    );
  });

  test(
    'tables in a list item end before the next table or paragraph',
    () async {
      final page = await read(
        '<ol><li><table><tr><th>T1</th></tr></table>'
        '<table><tr><th>T2</th></tr></table><p>para</p></li></ol>',
      );
      expect(
        page.markdown,
        '1. | T1 |\n'
        '   | --- |\n'
        '\n'
        '   | T2 |\n'
        '   | --- |\n'
        '\n'
        '   para',
      );
    },
  );

  test('a table in a list 18 deep, past the 16 levels written nested, '
      'stands alone too', () async {
    final page = await read('${'<ul><li>x' * 18}$nest');
    final at = '  ' * 16;
    expect(
      page.markdown,
      [
        for (var k = 0; k < 16; k++) '${'  ' * k}- x',
        '$at- x',
        '$at- x',
        '',
        '$at| A | C |',
        '$at| --- | --- |',
        '$at| D |',
        '',
        '$at| B |',
        '$at| --- |',
      ].join('\n'),
    );
  });

  test('a list item without a table reads as before', () async {
    final page = await read(
      '<ul><li><p>a</p><p>b|c</p><ul><li>d</li></ul></li><li>e</li></ul>',
    );
    expect(page.markdown, '- a\n  b|c\n  - d\n- e');
  });

  test('an ordinary table reads as before', () async {
    final page = await read(
      '<table><thead><tr><th>Plan</th><th>Price | month</th></tr></thead>'
      '<tbody><tr><td><b>Basic</b></td><td>\n  5 EUR\n</td></tr>'
      '<tr><td>Pro</td><td></td></tr></tbody></table>',
    );
    expect(
      page.markdown,
      '| Plan | Price \\| month |\n'
      '| --- | --- |\n'
      '| Basic | 5 EUR |\n'
      '| Pro |  |',
    );
  });

  // LLM-33: a cell's colspan and rowspan were ignored, so every cell after a
  // merged one moved left, under the wrong heading, and a caption was
  // dropped.
  test('LLM-33 cells after a merged cell stay under their headings', () async {
    expect(
      (await read(
        '<table><tr><th colspan=2>Name</th><th>Age</th></tr>'
        '<tr><td>Ann</td><td>Lee</td><td>30</td></tr></table>',
      )).markdown,
      '| Name |  | Age |\n| --- | --- | --- |\n| Ann | Lee | 30 |',
    );
    expect(
      (await read(
        '<table><tr><th>Day</th><th>Slot</th><th>Room</th></tr>'
        '<tr><td rowspan=2>Mon</td><td>9:00</td><td>A</td></tr>'
        '<tr><td>10:00</td><td>B</td></tr></table>',
      )).markdown,
      '| Day | Slot | Room |\n'
      '| --- | --- | --- |\n'
      '| Mon | 9:00 | A |\n'
      '| Mon | 10:00 | B |',
    );
    expect(
      (await read(
        '<table><tr><th>Mon</th><th>Tue</th><th>Wed</th></tr>'
        '<tr><td colspan=2>Closed</td><td>9-5</td></tr></table>',
      )).markdown,
      '| Mon | Tue | Wed |\n| --- | --- | --- |\n| Closed |  | 9-5 |',
    );
  });

  test('LLM-33 a rowspan ends with its row group, 0 spans the rest of it, '
      'and one past a shorter row keeps its column', () async {
    expect(
      (await read(
        '<table><thead><tr><th rowspan=3>H</th><th>K</th></tr></thead>'
        '<tbody><tr><td>a</td><td rowspan=0>z</td></tr><tr><td>b</td></tr>'
        '<tr><td>c</td></tr></tbody>'
        '<tbody><tr><td>x</td><td>y</td><td rowspan=2>v</td></tr>'
        '<tr><td>w</td></tr></tbody></table>',
      )).markdown,
      '| H | K |  |\n'
      '| --- | --- | --- |\n'
      '| a | z |\n'
      '| b | z |\n'
      '| c | z |\n'
      '| x | y | v |\n'
      '| w |  | v |',
    );
  });

  test('LLM-33 a caption is written before its table', () async {
    expect(
      (await read(
        '<p>Prices:</p><table><caption>Table 1: Prices in '
        '<a href="/y/2026">2026</a></caption><tr><th>Item</th><th>Price</th>'
        '</tr><tr><td>Tea</td><td>2</td></tr></table>',
      )).markdown,
      'Prices:\n\n'
      'Table 1: Prices in [2026](http://example.test/y/2026)\n\n'
      '| Item | Price |\n'
      '| --- | --- |\n'
      '| Tea | 2 |',
    );
  });

  test('LLM-33 20,000 rows of colspan=1000 rowspan=65534 cells read as less '
      'than the page, in a few seconds', () async {
    final body =
        '<table>'
        '${'<tr><td colspan=1000 rowspan=65534>a</td><td>b</td></tr>' * 20000}'
        '</table>';
    final watch = Stopwatch()..start();
    final page = await read(body);
    expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
    expect(page.markdown.length, lessThan(body.length));
    expect(page.markdown, endsWith('| a | b |'));
  }, timeout: const Timeout(Duration(minutes: 2)));

  // LLM-34: a layout table's cell was one Markdown cell, its headings,
  // paragraphs, lists and code run together, and its data tables came after
  // all of it, away from their headings.
  test('LLM-34 a page laid out in a table reads as its blocks, each data '
      'table under its own heading', () async {
    final page = await read(
      '<table><tr><td><h2>Section 1</h2><p>Intro one.</p>'
      '<table><tr><th>Opt</th><th>Meaning</th></tr><tr><td>-v</td>'
      '<td>verbose</td></tr></table><h2>Section 2</h2><p>Intro two.</p>'
      '<ul><li>first</li><li>second</li></ul><pre>cmd --a\ncmd --b</pre>'
      '<table><tr><th>Code</th><th>Exit</th></tr><tr><td>0</td><td>ok</td>'
      '</tr></table></td></tr></table>',
    );
    expect(
      page.markdown,
      '## Section 1\n\n'
      'Intro one.\n\n'
      '| Opt | Meaning |\n| --- | --- |\n| -v | verbose |\n\n'
      '## Section 2\n\n'
      'Intro two.\n\n'
      '- first\n- second\n\n'
      '```\ncmd --a\ncmd --b\n```\n\n'
      '| Code | Exit |\n| --- | --- |\n| 0 | ok |',
    );
  });

  test('LLM-34 a data table stays a table: with header cells, or several '
      'columns of plain cells; a presentational one reads as blocks', () async {
    expect(
      (await read(
        '<table><tr><td>-v</td><td>verbose</td></tr>'
        '<tr><td>-q</td><td>quiet</td></tr></table>',
      )).markdown,
      '| -v | verbose |\n| --- | --- |\n| -q | quiet |',
    );
    expect(
      (await read(
        '<table><tr><th>Plan</th><th>Includes</th></tr>'
        '<tr><td>Pro</td><td><ul><li>sync</li><li>backup</li></ul></td></tr>'
        '</table>',
      )).markdown,
      '| Plan | Includes |\n| --- | --- |\n| Pro | sync backup |',
    );
    expect(
      (await read(
        '<table role=presentation><tr><th>Menu</th><td>Body text</td></tr>'
        '</table>',
      )).markdown,
      'Menu\n\nBody text',
    );
  });

  // LLM-35 line 2: a list item's lines lost their blank lines except beside
  // a table, so its code lost its blank lines too.
  test('LLM-35 code in a list item keeps its blank lines', () async {
    final page = await read(
      '<ul><li><p>Send:</p><pre>POST / HTTP/1.1\nHost: a\n\n{"x": 1}\n  \n'
      'end</pre></li><li>next</li></ul>',
    );
    expect(
      page.markdown,
      '- Send:\n'
      '  ```\n'
      '  POST / HTTP/1.1\n'
      '  Host: a\n'
      '\n'
      '  {"x": 1}\n'
      '    \n'
      '  end\n'
      '  ```\n'
      '- next',
    );
  });

  // The check of the fix round: a list's writer took only its <li>
  // children, so a <pre>, table or text put straight in a <ul> or <ol>
  // (HTML keeps it there) was dropped, and since LLM-34 in a layout table's
  // cells too: Armadillo's docs lost 235 of 241 code examples and 61 tables.
  const armadillo =
      '<b>Classes</b><ul><table><tr><th>Matlab</th><th>Armadillo</th></tr>'
      '<tr><td>A(1, 1)</td><td>A(0, 0)</td></tr></table></ul>'
      '<ul><li>Examples:<ul><pre>mat A;\nA.zeros(5, 10);</pre></ul></li></ul>';
  const armadilloMarkdown =
      '**Classes**\n\n'
      '  | Matlab | Armadillo |\n'
      '  | --- | --- |\n'
      '  | A(1, 1) | A(0, 0) |\n\n'
      '- Examples:\n'
      '    ```\n'
      '    mat A;\n'
      '    A.zeros(5, 10);\n'
      '    ```';
  for (final (where, body) in [
    ('on a page', armadillo),
    ('in a layout table', '<table><tr><td>$armadillo</td></tr></table>'),
  ]) {
    test('code and tables put straight in a list, not in an item, are kept '
        'in place, indented as an item\'s text ($where)', () async {
      expect((await read(body)).markdown, armadilloMarkdown);
    });
  }

  test('text and a list put straight in a list keep their place', () async {
    expect(
      (await read(
        '<ol><li>a</li>note<li>b</li><ul><li>c</li></ul></ol>',
      )).markdown,
      '1. a\n   note\n2. b\n   - c',
    );
  });

  // The check of the fix round: when such a run came first on the page or
  // in a quote, its first line lost its indent, so a table's header and ---
  // rows were indented differently and a quote's code got 2 extra spaces.
  test('a run put straight in a list keeps its first line\'s indent when '
      'it comes first on a page or in a quote', () async {
    expect(
      (await read(
        '<ul><table><tr><th>a</th></tr><tr><td>b</td></tr></table></ul>',
      )).markdown,
      '  | a |\n  | --- |\n  | b |',
    );
    expect(
      (await read(
        '<blockquote><ul><pre>x\n  y</pre></ul></blockquote>',
      )).markdown,
      '>   ```\n>   x\n>     y\n>   ```',
    );
  });

  for (final (where, body) in [
    (
      'on a page',
      '<dl><dt>-v</dt><dd>verbose</dd><dt>-q</dt><dd>quiet</dd></dl>',
    ),
    (
      'in a layout table',
      '<table><tr><td><h2>Opts</h2><dl><dt>-v</dt><dd>verbose</dd><dt>-q</dt>'
          '<dd>quiet</dd></dl></td></tr></table>',
    ),
  ]) {
    test(
      'a definition list\'s terms and definitions read apart ($where)',
      () async {
        expect(
          (await read(body)).markdown,
          endsWith('-v\n\nverbose\n\n-q\n\nquiet'),
        );
      },
    );
  }
}
