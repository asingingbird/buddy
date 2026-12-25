import 'dart:convert';
import 'dart:io';

import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/llm/tools/web_fetch_tool.dart';
import 'package:buddy/services/web/page_encoding.dart';
import 'package:buddy/services/web/web_fetcher.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final fixture in [
    ('ks_c_5601-1987', [0xc7, 0xd1, 0xb1, 0xb9], '한국'),
    ('windows-949', [0xc7, 0xd1, 0xb1, 0xb9], '한국'),
    ('windows-31j', [0x93, 0xfa, 0x96, 0x7b], '日本'),
    ('x-sjis', [0x93, 0xfa, 0x96, 0x7b], '日本'),
    ('sjis', [0x93, 0xfa, 0x96, 0x7b], '日本'),
    ('x-gbk', [0xd6, 0xd0, 0xce, 0xc4], '中文'),
    ('chinese', [0xd6, 0xd0, 0xce, 0xc4], '中文'),
    ('x-euc-jp', [0xc6, 0xfc, 0xcb, 0xdc], '日本'),
    // WHATWG labels of decoders Buddy ships under other names.
    ('iso8859-5', [0xbf, 0xe0, 0xd8, 0xd2, 0xd5, 0xe2], 'Привет'),
    ('iso88595', [0xbf, 0xe0, 0xd8, 0xd2, 0xd5, 0xe2], 'Привет'),
    ('iso8859-2', [0xa3, 0xf3, 0x64, 0xbc], 'Łódź'),
    ('iso88592', [0xa3, 0xf3, 0x64, 0xbc], 'Łódź'),
    ('x-cp1251', [0xcf, 0xf0, 0xe8, 0xe2, 0xe5, 0xf2], 'Привет'),
    ('iso-8859-8-i', [0xf9, 0xec, 0xe5, 0xed], 'שלום'),
    ('csiso88598i', [0xf9, 0xec, 0xe5, 0xed], 'שלום'),
    ('logical', [0xf9, 0xec, 0xe5, 0xed], 'שלום'),
    // UTF-16 without a byte order mark follows the label's byte order; the
    // standard reads the bare `utf-16` label as little-endian.
    ('utf-16le', [0xe5, 0x65, 0x2c, 0x67], '日本'),
    ('utf-16', [0xe5, 0x65, 0x2c, 0x67], '日本'),
    ('utf-16be', [0x65, 0xe5, 0x67, 0x2c], '日本'),
  ]) {
    test('LLM19 ${fixture.$1} decodes standard independently encoded text', () {
      expect(decodePageBytes(fixture.$2, fixture.$1), fixture.$3);
      expect(
        decodePageBytes(fixture.$2, ' ${fixture.$1.toUpperCase()} '),
        fixture.$3,
      );
    });
  }
  test(
    'LLM17 unsupported Big5 and ISO2022 pages fail WebFetchTool explicitly',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        final charset = request.uri.path.contains('big5')
            ? 'big5'
            : 'iso-2022-jp';
        request.response.headers.set(
          'content-type',
          'text/plain; charset=$charset',
        );
        request.response.add([0xa4, 0x40]);
        await request.response.close();
      });
      final fetcher = WebFetcher(
        resolve: (_) async => [InternetAddress('93.184.216.34')],
        connect: (_, port, _) {
          if (port == 443) {
            throw const SocketException('fixture serves HTTP only');
          }
          return Socket.startConnect(InternetAddress.loopbackIPv4, server.port);
        },
      );
      for (final charset in ['big5', 'iso-2022-jp']) {
        final result = await WebFetchTool(
          fetcher,
        ).run({'url': 'http://example.test/$charset'}, const ToolContext());
        expect(result.ok, isFalse);
        expect(result.text, contains('Unsupported page charset: $charset'));
      }
    },
  );
  for (final charset in [
    'big5',
    'big5-hkscs',
    'iso-2022-jp',
    'koi8-r',
    'cskoi8r',
    'koi8-u',
    'macintosh',
    'x-mac-cyrillic',
    'koi8',
    'koi',
    'koi8_r',
    'koi8-ru',
    // The standard's "replacement" labels: never decodable as text.
    'iso-2022-kr',
    'hz-gb-2312',
    // A label no decoder knows, on bytes that are not UTF-8.
    'x-unknown',
  ]) {
    test(
      '$charset explicitly refuses unsupported text instead of mojibake',
      () {
        expect(
          () => decodePageBytes([0xa4, 0x40], charset),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains(charset),
            ),
          ),
        );
      },
    );
  }
  for (final fixture in [
    ('shift_jis', [0x41, 0x82, 0xa0, 0x82], 'Aあ'),
    ('shift_jis', [0x41, 0xfc, 0xfc, 0x42], 'A'),
    // A four-byte code broken by its last byte.
    ('gb18030', [0x41, 0x81, 0x30, 0x81, 0x42], 'A'),
    ('windows-1252', [0x41, 0x81, 0x42], 'A'),
    ('us-ascii', [0x41, 0x80, 0x42], 'A€B'),
  ]) {
    test('${fixture.$1} malformed bytes retain readable text', () {
      final text = decodePageBytes(fixture.$2, fixture.$1);
      expect(text, startsWith(fixture.$3));
      if (fixture.$1 != 'us-ascii') expect(text, contains('�'));
    });
  }
  test('EUC-KR decodes independently encoded standard bytes', () {
    final bytes = [0xbe, 0xc8, 0xb3, 0xe7, 0xc7, 0xcf, 0xbc, 0xbc, 0xbf, 0xe4];

    final decoded = decodePageBytes(bytes, 'euc-kr');

    expect(decoded, '안녕하세요');
  });

  test(
    'EUC-KR replaces incomplete bytes without swallowing following ASCII',
    () {
      final bytes = [0xbe, 0x20, 0x41, 0xff, 0xbe];

      final decoded = decodePageBytes(bytes, 'euc-kr');

      expect(decoded, '� A��');
    },
  );

  test('EUC-JP decodes independently encoded standard bytes', () {
    final bytes = [
      ...[0xc6, 0xfc, 0xcb, 0xdc, 0xa4, 0xa2], // JIS X 0208: 日本あ
      ...[0x8e, 0xb1], // half-width katakana: ｱ
      ...[0x8f, 0xb0, 0xa1], // JIS X 0212: 丂
    ];

    final decoded = decodePageBytes(bytes, 'euc-jp');

    expect(decoded, '日本あｱ丂');
  });

  test('EUC-JP keeps the NEC special characters of row 13', () {
    // index-jis0208, as browsers read them: ①, Ⅰ, ㈱ and ㍉.
    final bytes = [0xad, 0xa1, 0xad, 0xb5, 0xad, 0xea, 0xad, 0xc0];

    expect(decodePageBytes(bytes, 'euc-jp'), '①Ⅰ㈱㍉');
  });

  test('LLM-25.5 Shift_JIS and EUC-JP keep the IBM extensions', () {
    // index-jis0208, as browsers read them: both runs in Shift_JIS, the
    // NEC-selected one (rows 89–92) in EUC-JP, around other text.
    expect(
      decodePageBytes([
        ...[0x82, 0xa0, 0xed, 0x40, 0xee, 0xef, 0xee, 0xfc], // あ纊ⅰ＂
        ...[0xfa, 0x40, 0xfa, 0x58, 0xfa, 0x5c, 0xfc, 0x4b, 0x41], // ⅰ㈱纊黑A
      ], 'shift_jis'),
      'あ纊ⅰ＂ⅰ㈱纊黑A',
    );
    expect(decodePageBytes([0x41, 0xfa], 'shift_jis'), 'A\uFFFD');
    expect(
      decodePageBytes([
        ...[0xa4, 0xa2, 0xf9, 0xa1, 0xfc, 0xf1, 0xfc, 0xfe], // あ纊ⅰ＂
        ...[0xfc, 0xef, 0x41], // unassigned, then A
      ], 'euc-jp'),
      'あ纊ⅰ＂\uFFFDA',
    );
  });

  test('LLM-25.6 EUC-JP reads the JIS symbols as index-jis0208 does, as '
      'Shift_JIS does', () {
    const symbols = '\u2015\uFF5E\u2225\uFF0D\uFFE0\uFFE1\uFFE2'; // ―～∥－￠￡￢
    expect(
      decodePageBytes([
        ...[0xa1, 0xbd, 0xa1, 0xc1, 0xa1, 0xc2, 0xa1, 0xdd],
        ...[0xa1, 0xf1, 0xa1, 0xf2, 0xa2, 0xcc],
      ], 'euc-jp'),
      symbols,
    );
    expect(
      decodePageBytes([
        ...[0x81, 0x5c, 0x81, 0x60, 0x81, 0x61, 0x81, 0x7c],
        ...[0x81, 0x91, 0x81, 0x92, 0x81, 0xca],
      ], 'shift_jis'),
      symbols,
    );
  });

  test('LLM-25.7 Shift_JIS reads the user-defined codes as private use and '
      'a lead byte without a code as one character', () {
    // As the WHATWG decoder: 0xF040–0xF9FC are U+E000–U+E757 (EUDC), and a
    // pair without a code is one U+FFFD, its trail kept only when ASCII.
    expect(
      decodePageBytes([
        ...[0x41, 0xf0, 0x40, 0x82, 0xa0], // A, U+E000, あ
        ...[0xf9, 0xfc, 0x42], // U+E757, B
        ...[0xfc, 0xa1, 0x43], // unassigned, C
        ...[0xfc, 0x4c, 0x44], // unassigned, L, D
      ], 'shift_jis'),
      'A\uE000あ\uE757B\uFFFDC\uFFFDLD',
    );
  });

  test('LLM-25.8 Shift_JIS keeps an ASCII byte that makes no code with the '
      'lead byte before it', () {
    // As the WHATWG decoder and Buddy's EUC decoders: one U+FFFD, then the
    // ASCII byte. A pair whose ASCII trail makes a code (ア) still decodes.
    expect(
      decodePageBytes([
        ...[0x41, 0x82, 0x3c, 0x70, 0x3e], // A, no trail byte, <p>
        ...[0x83, 0x41, 0x82, 0x42, 0x43], // ア, unassigned, B, C
        ...[0xe0, 0x20, 0x44], // no trail byte, space, D
      ], 'shift_jis'),
      'A\uFFFD<p>ア\uFFFDBC\uFFFD D',
    );
  });

  test('LLM-25.8 Shift_JIS reads a lone 0x80 as U+0080', () {
    // As the WHATWG decoder; as a trail byte, 0x80 still makes a pair (÷).
    expect(
      decodePageBytes([0x41, 0x80, 0x42, 0x81, 0x80, 0x80], 'shift_jis'),
      'A\u0080B÷\u0080',
    );
  });

  test('LLM-26.1 EUC-KR keeps an ASCII byte that makes no code with the '
      'lead byte before it', () {
    // As the WHATWG decoder: one U+FFFD for the pair, the ASCII byte read on
    // its own, and a lead byte with 0xFF one U+FFFD.
    expect(decodePageBytes([0x41, 0xc7, 0x41, 0x42], 'euc-kr'), 'A\uFFFDAB');
    expect(decodePageBytes([0x41, 0x81, 0x5b, 0x42], 'euc-kr'), 'A\uFFFD[B');
    expect(decodePageBytes([0x41, 0x81, 0xff, 0x42], 'euc-kr'), 'A\uFFFDB');
  });

  for (final label in ['gbk', 'gb2312', 'gb18030']) {
    test('LLM-26.1 $label keeps the byte after a broken character and reads '
        '0x80 as €', () {
      // As the WHATWG decoder: one U+FFFD for a lead byte without a trail,
      // the ASCII byte after it read on its own (a digit included), 0x80 the
      // euro sign, and 0xFF one U+FFFD whatever comes before it.
      expect(
        decodePageBytes([0xd6, 0xd0, 0xd6, 0x3c, 0x70, 0x3e], label),
        '中\uFFFD<p>',
      );
      // 价格：€100
      const euro = [0xbc, 0xdb, 0xb8, 0xf1, 0xa3, 0xba, 0x80, 0x31, 0x30, 0x30];
      expect(decodePageBytes(euro, label), '价格：€100');
      expect(decodePageBytes([0xd6, 0x31, 0x30, 0x30], label), '\uFFFD100');
      expect(decodePageBytes([0x41, 0xff, 0x42], label), 'A\uFFFDB');
      expect(decodePageBytes([0x41, 0xfe, 0xff, 0x42], label), 'A\uFFFDB');
    });

    test('LLM-26.1 $label reads the four-byte codes', () {
      // index-gb18030-ranges, as browsers read them. A broken code is one
      // U+FFFD, the bytes after its lead byte read again unless the page ends
      // inside it.
      expect(
        decodePageBytes([
          ...[0x81, 0x30, 0x81, 0x30, 0x81, 0x30, 0x84, 0x36], // U+0080, ¥
          ...[0x94, 0x39, 0xfc, 0x36, 0x84, 0x31, 0xa5, 0x30], // 😀, none
        ], label),
        '\u0080¥😀\uFFFD',
      );
      expect(decodePageBytes([0x81, 0x30, 0x41], label), '\uFFFD0A');
      expect(decodePageBytes([0x41, 0x81, 0x30, 0x81], label), 'A\uFFFD');
    });
  }

  for (final label in ['windows-874', 'tis-620', 'iso-8859-11']) {
    test('LLM-26.3 $label reads its punctuation as index-windows-874 does', () {
      expect(
        decodePageBytes([
          ...[0x91, 0x6f, 0x6b, 0x92, 0x20, 0x93], // ‘ok’ “
          ...[0xca, 0xc7, 0xd1, 0xca, 0xb4, 0xd5], // สวัสดี
          ...[0x94, 0x20, 0x95, 0x20, 0x61, 0x20, 0x96], // ” • a –
          ...[0x20, 0x62, 0x20, 0x97, 0x20, 0x63], // b — c
        ], label),
        '‘ok’ “สวัสดี” • a – b — c',
      );
    });
  }

  test('LLM-26.3 ISO-8859-3 reads 0xA4 as the currency sign', () {
    // index-iso-8859-3: 0xA4 is ¤, 0xA5 has no character.
    expect(decodePageBytes([0xa4, 0x31, 0xa5], 'iso-8859-3'), '¤1\uFFFD');
    expect(decodePageBytes([0xa4, 0x31, 0xa5], 'latin3'), '¤1\uFFFD');
  });

  for (final label in ['gbk', 'gb2312', 'gb18030']) {
    test('LLM-26.4 $label reads the codes GB18030-2022 took off private '
        'use', () {
      // index-gb18030, as browsers read them: vertical punctuation, eight
      // ideographs, ḿ and the ideographic space.
      expect(
        decodePageBytes([
          ...[0xa6, 0xd9, 0xa6, 0xda, 0xa6, 0xdb, 0xa6, 0xdc, 0xa6, 0xdd],
          ...[0xa6, 0xde, 0xa6, 0xdf, 0xa6, 0xec, 0xa6, 0xed, 0xa6, 0xf3],
          ...[0xfe, 0x59, 0xfe, 0x61, 0xfe, 0x66, 0xfe, 0x67, 0xfe, 0x6d],
          ...[0xfe, 0x7e, 0xfe, 0x90, 0xfe, 0xa0, 0xa8, 0xbc, 0xa3, 0xa0],
        ], label),
        '︐︒︑︓︔︕︖︗︘︙龴龵龶龷龸龹龺龻ḿ\u3000',
      );
    });
  }

  test('LLM-26.4 EUC-JP reads JIS X 0212 0xA2B7 as index-jis0212 does', () {
    expect(
      decodePageBytes([0x41, 0x8f, 0xa2, 0xb7, 0x42], 'euc-jp'),
      'A\uFF5EB',
    );
  });

  test('LLM-26.5 the single-byte encodings keep 0x7F', () {
    // As the WHATWG decoder: an ASCII byte, DEL included, is itself.
    for (final label in [
      'ibm866',
      'iso-8859-2',
      'iso-8859-3',
      'iso-8859-4',
      'iso-8859-5',
      'iso-8859-6',
      'iso-8859-7',
      'iso-8859-8',
      'iso-8859-10',
      'iso-8859-13',
      'iso-8859-14',
      'iso-8859-15',
      'iso-8859-16',
      'windows-874',
      'windows-1250',
      'windows-1251',
      'windows-1252',
      'windows-1253',
      'windows-1254',
      'windows-1255',
      'windows-1256',
      'windows-1257',
      'windows-1258',
    ]) {
      expect(
        decodePageBytes([0x41, 0x7f, 0x42], label),
        'A\u007FB',
        reason: label,
      );
    }
  });

  for (final (label, bigEndian) in [('utf-16le', false), ('utf-16be', true)]) {
    test('LLM-26.6 $label reads a lone surrogate as one U+FFFD and keeps '
        'what follows', () {
      List<int> encode(List<int> units) => [
        for (final unit in units)
          ...bigEndian ? [unit >> 8, unit & 0xff] : [unit & 0xff, unit >> 8],
      ];
      // As the WHATWG decoder, whether the label or a byte order mark (under
      // another label) names the encoding.
      for (final bom in [
        <int>[],
        bigEndian ? [0xfe, 0xff] : [0xff, 0xfe],
      ]) {
        String decode(List<int> units, [List<int> odd = const []]) =>
            decodePageBytes([
              ...bom,
              ...encode(units),
              ...odd,
            ], bom.isEmpty ? label : 'windows-1252');
        expect(decode([0x41, 0xd800, 0x42]), 'A\uFFFDB');
        expect(decode([0x41, 0xdc00, 0x42]), 'A\uFFFDB');
        expect(decode([0xd800, 0xd83d, 0xde00]), '\uFFFD😀');
        expect(decode([0x41, 0xd800]), 'A\uFFFD');
        // An odd last byte is one U+FFFD, the same one as a high surrogate
        // before it.
        expect(decode([0x41], [0x42]), 'A\uFFFD');
        expect(decode([0x41, 0xd800], [0x42]), 'A\uFFFD');
      }
    });
  }

  test('EUC-JP replaces malformed bytes and keeps the text around them', () {
    // An invalid lead byte, an unassigned code, and a lead byte followed by
    // ASCII, which the WHATWG decoder keeps.
    expect(decodePageBytes([0x41, 0xc6, 0xfc, 0xff, 0x42], 'euc-jp'), 'A日�B');
    expect(decodePageBytes([0xa9, 0xa1, 0x41], 'euc-jp'), '�A');
    expect(decodePageBytes([0xc6, 0x41, 0x8f, 0xb0, 0x42], 'euc-jp'), '�A�B');
    // A lead byte cut off at the end of the page.
    expect(decodePageBytes([0x41, 0xc6, 0xfc, 0xc6], 'euc-jp'), 'A日�');
    expect(decodePageBytes([0x41, 0xc6, 0xfc, 0x8f, 0xb0], 'euc-jp'), 'A日�');
  });

  test('utf-8 replaces malformed UTF-8 while retaining valid text', () {
    final bytes = [...utf8.encode('你好'), 0xff];

    final decoded = decodePageBytes(bytes, 'utf-8');

    expect(decoded, '你好�');
  });

  test('an unknown label still reads valid UTF-8', () {
    expect(decodePageBytes(utf8.encode('你好'), 'x-unknown'), '你好');
  });
}
