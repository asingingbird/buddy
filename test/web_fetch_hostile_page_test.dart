import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/llm/tools/web_fetch_tool.dart';
import 'package:buddy/services/web/page_encoding.dart';
import 'package:buddy/services/web/web_fetcher.dart';
import 'package:charset/charset.dart';
import 'package:flutter_test/flutter_test.dart';

/// The Markdown of `<blockquote>a` [depth] deep: each level's text in the
/// quotes it sits in, no more than 17, after a line of the level above's
/// quotes (16 at most: the deeper ones are written flat).
String nestedQuotes(int depth) => [
  for (var level = 1; level <= depth; level++) ...[
    if (level > 1) '> ' * min(level - 1, 16),
    '${'> ' * min(level, 17)}a',
  ],
].join('\n');

/// LLM-27: a page of nested tags, a few hundred bytes gzipped, takes package:html
/// minutes to parse. The page is read in an isolate of its own, so Buddy keeps
/// drawing and answering taps meanwhile (a timer on this isolate stands in for
/// both), and Stop and the fetch's 30-second limit end it.
void main() {
  late HttpServer server;
  late WebFetcher fetcher;
  late WebFetcher Function(Duration timeout) fetcherWith;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final res = req.response;
      final query = req.uri.queryParameters;
      final html = switch (query['shape']) {
        final String shape =>
          '<html><body>${query['prefix'] ?? ''}'
              '${shape * int.parse(query['depth']!)}x',
        // 40,000 nested <div>: 200 KB, 356 bytes gzipped.
        null => '<html><body>${'<div>' * 40000}x</body></html>',
      };
      res.headers.set('content-type', 'text/html; charset=utf-8');
      res.headers.set('content-encoding', 'gzip');
      res.add(gzip.encode(utf8.encode(html)));
      await res.close();
    });
    fetcherWith = (timeout) => WebFetcher(
      resolve: (_) async => [InternetAddress('93.184.216.34')],
      connect: (_, port, _) {
        if (port == 443) throw const SocketException('no https here');
        return Socket.startConnect(InternetAddress.loopbackIPv4, server.port);
      },
      timeout: timeout,
    );
    fetcher = fetcherWith(WebFetcher.defaultTimeout);
  });

  tearDown(() async => server.close(force: true));

  // The page's isolate has a smaller stack than the UI isolate's, so the
  // conversion keeps its own stack: a page nested thousands deep reads as it
  // did on the UI isolate.
  // A page with no <main> is searched for its only one without recursing
  // too: 20,000 deep overflowed the page's stack there (REG-309 line 2).
  for (final (shape, depth, markdown) in [
    ('<span>', 6000, 'x'),
    ('<b>', 6000, '**x**'),
    ('<span>', 20000, 'x'),
    ('<b>', 20000, '**x**'),
    ('<blockquote>', 2000, '${'> ' * 2000}x'),
    ('<ul><li>', 3000, '${'- ' * 3000}x'),
  ]) {
    test('LLM-27 a page nested $depth deep in $shape still reads', () async {
      final url = Uri.http('example.test', '/', {
        'shape': shape,
        'depth': '$depth',
      });
      final page =
          await fetcher.fetch(url.toString(), chunkChars: 1 << 20) as WebPage;
      expect(page.markdown, markdown);
    }, timeout: const Timeout(Duration(minutes: 5)));
  }

  test('a page whose only <main> sits in a hidden wrapper, nested 20,000 '
      'deep, reads its main', () async {
    final url = Uri.http('example.test', '/', {
      'prefix': '<p>Menu</p><div hidden><main><p>Intro</p>',
      'shape': '<span>',
      'depth': '20000',
    });
    final page =
        await fetcher.fetch(url.toString(), chunkChars: 1 << 20) as WebPage;
    expect(page.markdown, 'Intro\n\nx');
  }, timeout: const Timeout(Duration(minutes: 2)));

  // REG-309 line 3: whether a reading gets brackets was asked of its
  // parent's children for every reading, so a ruby of 30,000 readings took
  // longer than the 30-second limit; it reads in about a second.
  test(
    'a ruby of 30,000 readings reads at once, each reading in brackets',
    () async {
      final url = Uri.http('example.test', '/', {
        'prefix': '<main><p>Intro</p><ruby>',
        'shape': '漢<rt>かん</rt>',
        'depth': '30000',
      });
      final clock = Stopwatch()..start();
      final page =
          await fetcher.fetch(url.toString(), chunkChars: 1 << 20) as WebPage;
      expect(page.markdown, 'Intro\n\n${'漢(かん)' * 30000}x');
      expect(clock.elapsed, lessThan(const Duration(seconds: 10)));
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  // LLM-29.1: a nested list is indented once, by the item it sits in, so a
  // line k lists deep starts k markers' widths in; and a data table takes
  // only its own rows, a table in one of its cells coming after it, once,
  // its cell's text leaving it out (REG-250), while a layout table's cells
  // are written as blocks, a table in one in its place (LLM-34). Before, a
  // line k deep got about k² spaces (300 deep ran into the 30-second limit)
  // and each table repeated its nested tables' rows (1000 deep: 505,507
  // characters). Past 16 levels of lists and quotes, the deeper ones are
  // written flat, so a page thousands deep reads as Markdown linear in its
  // size: before, 3000 deep, each line's indent still grew with its depth
  // (about 9 million spaces) and the fetch ran into the 30-second limit.
  for (final (shape, depth, markdown) in [
    for (final depth in [300, 3000])
      (
        '<ul><li>a',
        depth,
        '${[for (var k = 0; k < depth; k++) '${'  ' * min(k, 16)}- a'].join('\n')}x',
      ),
    ('<blockquote>a', 3000, '${nestedQuotes(3000)}x'),
    ('<ol><li>a', 3, '1. a\n   1. a\n      1. ax'),
    // Text and lists put straight in a list, not in an item, are written as
    // an item's text without a marker: indented once a level, 16 at most.
    (
      '<ul>a',
      3000,
      '${[for (var k = 0; k < 3000; k++) '${'  ' * min(k + 1, 16)}a'].join('\n')}x',
    ),
    (
      '<ul><li>a<ul><li>b</li><li>c<br>d</li></ul></li><li>e</li></ul>',
      1,
      '- a\n  - b\n  - c\n    d\n- e\n\nx',
    ),
    (
      '<table><tr><th>a',
      1000,
      '${List.filled(999, '| a |\n| --- |\n\n').join()}| ax |\n| --- |',
    ),
    ('<table><tr><td>a', 1000, '${List.filled(999, 'a\n\n').join()}ax'),
    (
      '<table><tr><th>A</th><th><table><tr><th>B</th></tr></table></th></tr>'
          '<tr><td>C</td><td>D</td></tr></table>',
      1,
      '| A |  |\n| --- | --- |\n| C | D |\n\n| B |\n| --- |\n\nx',
    ),
    (
      '<table><tr><td>A</td><td><table><tr><td>B</td></tr></table></td></tr>'
          '<tr><td>C</td><td>D</td></tr></table>',
      1,
      'A\n\nB\n\nC\n\nD\n\nx',
    ),
  ]) {
    test('LLM-29.1 $shape nested $depth deep reads as Markdown nests it, '
        'each level once', () async {
      final url = Uri.http('example.test', '/', {
        'shape': shape,
        'depth': '$depth',
      });
      final page =
          await fetcher.fetch(url.toString(), chunkChars: 1 << 22) as WebPage;
      expect(page.markdown, markdown);
    }, timeout: const Timeout(Duration(minutes: 5)));
  }

  test('LLM-27 Stop ends web_fetch on a page of nested tags, and Buddy '
      'keeps running meanwhile', () async {
    final watch = Stopwatch()..start();
    final ticks = <int>[];
    final ui = Timer.periodic(
      const Duration(milliseconds: 50),
      (_) => ticks.add(watch.elapsedMilliseconds),
    );
    addTearDown(ui.cancel);
    var stopped = false;
    Timer(const Duration(milliseconds: 500), () => stopped = true);
    final result = await WebFetchTool(fetcher).run({
      'url': 'http://example.test/nested',
    }, ToolContext(isCancelled: () => stopped));
    final took = watch.elapsedMilliseconds;
    expect(result.ok, isFalse);
    expect(result.text, 'web_fetch failed: Cancelled.');
    // Stop is polled every 200 ms; the page's isolate is killed at once.
    expect(took, lessThan(3000));
    expect(ticks.where((t) => t < 500), isNotEmpty);
    expect(ticks.where((t) => t >= 500 && t < took), isNotEmpty);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('LLM-27 the 30-second limit ends the fetch of a page of nested tags, '
      'and Buddy keeps running meanwhile', () async {
    // The production limit; the fetch below runs under a 3-second one, so
    // the limit is hit in seconds, not half a minute.
    expect(WebFetcher().timeout, const Duration(seconds: 30));
    const limit = Duration(seconds: 3);
    final watch = Stopwatch()..start();
    var lastTick = 0;
    var ticks = 0;
    final ui = Timer.periodic(const Duration(milliseconds: 100), (_) {
      ticks++;
      lastTick = watch.elapsedMilliseconds;
    });
    addTearDown(ui.cancel);
    Object? outcome;
    try {
      outcome = await fetcherWith(limit).fetch('http://example.test/nested');
    } on WebFetchException catch (error) {
      outcome = error;
    }
    final took = watch.elapsedMilliseconds;
    expect(
      outcome,
      isA<WebFetchException>()
          .having((e) => e.kind, 'kind', WebFetchFailure.limit)
          .having(
            (e) => e.message,
            'message',
            'The page took longer than 3 seconds to read.',
          ),
    );
    expect(took, inInclusiveRange(2000, 6000));
    // A frame every 100 ms all along, not one at the end.
    expect(ticks, greaterThan(20));
    expect(lastTick, greaterThan(took - 1000));
  }, timeout: const Timeout(Duration(minutes: 5)));

  test("LLM-27 Scribe's Stop ends the read of a page of nested tags", () async {
    final cancel = WebFetchCancel();
    Timer(const Duration(milliseconds: 300), cancel.cancel);
    final watch = Stopwatch()..start();
    await expectLater(
      fetcher.fetchPage('http://example.test/nested', cancel: cancel),
      throwsA(
        isA<WebFetchException>().having(
          (e) => e.kind,
          'kind',
          WebFetchFailure.cancelled,
        ),
      ),
    );
    expect(watch.elapsedMilliseconds, lessThan(3000));
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('LLM-27 5 MiB of unassigned EUC-JP codes decode no slower than valid '
      'EUC-JP', () {
    const size = 5 * 1024 * 1024 ~/ 3;
    final hostile = [
      for (var i = 0; i < size; i++) ...[0x8f, 0xa1, 0xa1],
    ];
    // JIS X 0212 丂 and JIS X 0208 日, the two kinds of code the page holds.
    final valid = [
      for (var i = 0; i < size; i++)
        ...(i.isEven ? [0x8f, 0xb0, 0xa1] : [0xc6, 0xfc, 0x41]),
    ];
    decodePageBytes(valid.sublist(0, 3000), 'euc-jp');
    final validWatch = Stopwatch()..start();
    final validText = decodePageBytes(valid, 'euc-jp');
    final validMs = validWatch.elapsedMilliseconds;
    final hostileWatch = Stopwatch()..start();
    final hostileText = decodePageBytes(hostile, 'euc-jp');
    final hostileMs = hostileWatch.elapsedMilliseconds;
    expect(hostileText, '\uFFFD' * size);
    expect(validText.substring(0, 4), '丂日A丂');
    expect(hostileMs, lessThan(validMs * 1.5 + 200));
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('LLM-27 every JIS X 0212 code reads as before', () {
    // The package's table, one code at a time, as the decoder read it before
    // the table was built once; 0x8FA2B7 is index-jis0212's ～ (LLM-26.4).
    for (var second = 0xa1; second <= 0xfe; second++) {
      for (var third = 0xa1; third <= 0xfe; third++) {
        final code = [0x8f, second, third];
        String expected;
        if (second == 0xa2 && third == 0xb7) {
          expected = '～';
        } else {
          try {
            expected = eucJp.decode(code);
          } on FormatException {
            expected = '\uFFFD';
          }
        }
        expect(
          decodePageBytes([0x41, ...code, 0x42], 'euc-jp'),
          'A${expected}B',
          reason: code.map((b) => b.toRadixString(16)).join(' '),
        );
      }
    }
  });
}
