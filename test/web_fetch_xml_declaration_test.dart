import 'dart:convert';
import 'dart:io';

import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/llm/tools/web_fetch_tool.dart';
import 'package:buddy/services/web/web_fetcher.dart';
import 'package:charset/charset.dart';
import 'package:flutter_test/flutter_test.dart';

/// LLM-29.2: with no charset in the header, a page's leading XML declaration
/// says its encoding, as the HTML Standard's prescan reads it ("get an XML
/// encoding", and the UTF-16 `<?x` check before the metas), through the real
/// [WebFetchTool]. Before, an ISO-8859-1 or GBK page that said so only in its
/// declaration reached the model as "Caf� cr�me" or "���", reported as read.
void main() {
  late HttpServer server;
  late WebFetcher fetcher;
  final pages = <String, (String, List<int>)>{};

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final (type, body) = pages[req.uri.path]!;
      req.response.headers.set('content-type', type);
      req.response.add(body);
      await req.response.close();
    });
    fetcher = WebFetcher(
      resolve: (_) async => [InternetAddress('93.184.216.34')],
      connect: (_, port, _) {
        if (port == 443) throw const SocketException('no https here');
        return Socket.startConnect(InternetAddress.loopbackIPv4, server.port);
      },
    );
  });

  tearDown(() async {
    pages.clear();
    await server.close(force: true);
  });

  Future<ToolResult> read(String type, List<int> body) {
    pages['/page'] = (type, body);
    return WebFetchTool(
      fetcher,
    ).run({'url': 'http://example.test/page'}, const ToolContext());
  }

  const latinDeclaration = '<?xml version="1.0" encoding="ISO-8859-1"?>\n';
  final xhtml = latin1.encode(
    '$latinDeclaration<!DOCTYPE html><html '
    'xmlns="http://www.w3.org/1999/xhtml"><head><title>Café</title></head>'
    '<body><p>Café crème brûlée</p></body></html>',
  );
  final rss = latin1.encode(
    '$latinDeclaration<rss version="2.0"><channel><title>Café news</title>'
    '<item><title>Crème brûlée</title></item></channel></rss>',
  );

  for (final type in ['text/html', 'application/xhtml+xml']) {
    test('LLM-29.2 an ISO-8859-1 XHTML page served as $type reads by its '
        'declaration', () async {
      final result = await read(type, xhtml);
      expect(result.ok, isTrue);
      expect(result.text, contains('title="Café"'));
      expect(result.text, contains('Café crème brûlée'));
      expect(result.text, isNot(contains('\uFFFD')));
    });
  }

  for (final type in ['application/rss+xml', 'text/xml']) {
    test('LLM-29.2 an ISO-8859-1 feed served as $type reads by its '
        'declaration', () async {
      final result = await read(type, rss);
      expect(result.ok, isTrue);
      expect(result.text, contains('Café news'));
      expect(result.text, contains('Crème brûlée'));
      expect(result.text, isNot(contains('\uFFFD')));
    });
  }

  test(
    'LLM-29.2 a GBK page that says so only in its declaration reads',
    () async {
      final result = await read('text/html', [
        ...ascii.encode(
          '<?xml version="1.0" encoding=\'GBK\'?>\n<html><body><p>',
        ),
        ...Charset.getByName('gbk')!.encode('你好'),
        ...ascii.encode('</p></body></html>'),
      ]);
      expect(result.ok, isTrue);
      expect(result.text, contains('你好'));
      expect(result.text, isNot(contains('\uFFFD')));
    },
  );

  // 0xC0 is À in ISO-8859-1 and А (Cyrillic) in windows-1251.
  final both = [
    ...ascii.encode(
      '$latinDeclaration<html xmlns="http://www.w3.org/1999/xhtml"><head>'
      '<meta charset="windows-1251"/></head><body><p>',
    ),
    0xc0,
    ...ascii.encode('</p></body></html>'),
  ];

  test(
    'LLM-29.2 on an HTML page a meta still outranks the declaration',
    () async {
      final result = await read('text/html', both);
      expect(result.ok, isTrue);
      expect(result.text, contains('А'));
    },
  );

  test('LLM-29.2 on an XML page the declaration outranks a meta', () async {
    final result = await read('application/xhtml+xml', both);
    expect(result.ok, isTrue);
    expect(result.text, contains('À'));
  });

  test('LLM-29.2 a header charset still outranks the declaration', () async {
    final result = await read(
      'text/html; charset=utf-8',
      utf8.encode('$latinDeclaration<html><body><p>Café</p></body></html>'),
    );
    expect(result.ok, isTrue);
    expect(result.text, contains('Café'));
  });

  test(
    'LLM-29.2 a declaration that says UTF-16 in ASCII bytes means UTF-8',
    () async {
      final result = await read(
        'text/xml',
        utf8.encode('<?xml version="1.0" encoding="UTF-16"?><a>Café 日本語</a>'),
      );
      expect(result.ok, isTrue);
      expect(result.text, contains('Café 日本語'));
    },
  );

  for (final bigEndian in [false, true]) {
    final name = bigEndian ? 'UTF-16BE' : 'UTF-16LE';
    test(
      'LLM-29.2 a $name page with no byte order mark reads by its <?x',
      () async {
        const page =
            '<?xml version="1.0"?><html><body><p>Café 日本語</p>'
            '</body></html>';
        final body = [
          for (final unit in page.codeUnits)
            ...bigEndian ? [unit >> 8, unit & 0xff] : [unit & 0xff, unit >> 8],
        ];
        final result = await read('text/html', body);
        expect(result.ok, isTrue);
        expect(result.text, contains('Café 日本語'));
      },
    );
  }

  test('LLM-29.2 a declaration that names no encoding still refuses a page '
      'that is not UTF-8', () async {
    final result = await read(
      'text/xml',
      latin1.encode('<?xml version="1.0" encoding="foo"?><a>Café</a>'),
    );
    expect(result.ok, isFalse);
    expect(result.text, 'web_fetch failed: Unsupported page charset: foo');
  });
}
