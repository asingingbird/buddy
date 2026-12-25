import 'dart:convert';
import 'dart:io';

import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/llm/tools/web_fetch_tool.dart';
import 'package:buddy/services/web/web_fetcher.dart';
import 'package:charset/charset.dart';
import 'package:flutter_test/flutter_test.dart';

/// LLM-28: a page's `<meta>` is read as the HTML Standard's prescan reads it,
/// through the real [WebFetchTool]. The server sends `head` (as ASCII), then
/// `text` in `encoding`, under `header` as the content type's charset, if any.
void main() {
  late HttpServer server;
  late WebFetcher fetcher;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final query = req.uri.queryParameters;
      final res = req.response;
      final header = query['header'];
      res.headers.set(
        'content-type',
        header == null ? 'text/html' : 'text/html; charset=$header',
      );
      res.add(ascii.encode(query['head'] ?? ''));
      final encoding = Charset.getByName(query['encoding'] ?? 'utf-8')!;
      res.add(encoding.encode('<p>${query['text']}</p>'));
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

  Future<ToolResult> read(Map<String, String> query) =>
      WebFetchTool(fetcher).run({
        'url': Uri.http('example.test', '/', query).toString(),
      }, const ToolContext());

  const text = 'Café — 日本語';

  for (final label in const [
    'utf16',
    'csUTF16LE',
    'utf_16',
    'csutf16be',
    'utf-32',
    'UTF-32LE',
    'utf32',
    'csutf32',
  ]) {
    test('LLM-28.1 a <meta charset="$label"> page reads as UTF-8', () async {
      final result = await read({
        'head': '<meta charset="$label">',
        'text': text,
      });
      expect(result.ok, isTrue);
      expect(result.text, contains(text));
    });
  }

  test('LLM-28.1 a UTF-32 header still reads the page as UTF-32', () async {
    final result = await read({
      'header': 'utf-32',
      'encoding': 'utf-32',
      'text': text,
    });
    expect(result.ok, isTrue);
    expect(result.text, contains(text));
  });

  test('LLM-28.2 a commented-out meta does not decide', () async {
    final result = await read({
      'head': '<!--<meta charset=gb2312>--><meta charset="utf-8">',
      'text': '你好世界，欢迎访问',
    });
    expect(result.ok, isTrue);
    expect(result.text, contains('你好世界，欢迎访问'));
  });

  test(
    'LLM-28.2 a meta content charset without http-equiv does not decide',
    () async {
      final result = await read({
        'head': '<meta name=x content="text/html; charset=iso-8859-1">',
        'text': text,
      });
      expect(result.ok, isTrue);
      expect(result.text, contains(text));
    },
  );

  for (final head in const [
    '<meta http-equiv="Content-Type" content="text/html; charset=windows-1252">',
    "<meta content='text/html;charset=\"windows-1252\"' http-equiv=content-type>",
    '<meta charset=foo><meta charset=windows-1252>',
    '<meta http-equiv=refresh content="0; charset=gbk"><meta charset=cp1252>',
    '<title>x</title><META CHARSET=WINDOWS-1252>',
  ]) {
    test('LLM-28.2 $head decides the encoding', () async {
      final result = await read({
        'head': head,
        'encoding': 'windows-1252',
        'text': '“café”',
      });
      expect(result.ok, isTrue);
      expect(result.text, contains('“café”'));
    });
  }

  test('LLM-28.2 a lone meta that names nothing still refuses a page that '
      'is not UTF-8', () async {
    final result = await read({
      'head': '<meta charset=foo>',
      'encoding': 'windows-1252',
      'text': '“café”',
    });
    expect(result.ok, isFalse);
    expect(result.text, 'web_fetch failed: Unsupported page charset: foo');
  });
}
