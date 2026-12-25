// Every connection Buddy makes goes through one place, so the user's proxy
// reaches it (owner, 2026-11-26). A new raw socket, a client with its own
// connection factory or a player fetching a URL itself would go around the
// proxy, so lib/ is held to the few files that route on purpose.
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:flutter_test/flutter_test.dart';

/// lib/ files outside which [pattern] must not appear.
const _allowed = <String, Set<String>>{
  // Raw connections: the tunnel (to the proxy), the hub (direct, when the
  // route says so) and the page reader (to the address it checked).
  r'\b(?:Raw)?(?:Secure)?Socket\.(?:start)?[cC]onnect\(': {
    'lib/services/network/proxy_tunnel.dart',
    'lib/services/web/web_fetcher.dart',
  },
  // A client's own connection factory or proxy choice replaces the hub's.
  r'\.connectionFactory\s*=|\bconnectionFactory\s*=': {
    'lib/services/network/network_proxy.dart',
    'lib/services/web/web_fetcher.dart',
  },
  r'\.findProxy\s*=|\bfindProxy\s*=': {
    'lib/services/network/network_proxy.dart',
    'lib/services/web/web_fetcher.dart',
  },
  // Installing or replacing the hook.
  r'\bHttpOverrides\.(?:global|runZoned|runWithHttpOverrides)\b': {
    'lib/main.dart',
  },
  // The platform players fetch a URL with the system's network stack.
  r'\bUrlSource\(|\bsetSourceUrl\(': {},
  r'\bdebugNetworkImageHttpClientProvider\b': {},
};

/// [source] with each comment blanked, as Dart's own scanner finds them: the
/// `//` of a URL in a string is no comment, so it hides nothing after it on
/// its line (PLAT-44 line 8: cutting each line at its first `//` let a raw
/// `Socket.connect` after `'https://…'` go around the proxy unseen).
String _withoutComments(String source) {
  final unit = parseString(content: source, throwIfDiagnostics: false).unit;
  final code = StringBuffer();
  var at = 0;
  for (Token? token = unit.beginToken; token != null; token = token.next) {
    for (
      Token? comment = token.precedingComments;
      comment != null;
      comment = comment.next
    ) {
      code
        ..write(source.substring(at, comment.offset))
        ..write(' ');
      at = comment.end;
    }
    if (token.isEof) break;
  }
  return (code..write(source.substring(at))).toString();
}

void main() {
  final files = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'))
      .toList();

  for (final MapEntry(key: pattern, value: allowed) in _allowed.entries) {
    test('only the routing files match $pattern', () {
      final found = <String>[];
      for (final file in files) {
        final path = file.path.replaceAll(r'\', '/');
        if (allowed.contains(path)) continue;
        if (RegExp(
          pattern,
        ).hasMatch(_withoutComments(file.readAsStringSync()))) {
          found.add(path);
        }
      }
      expect(found, isEmpty, reason: 'route these through NetworkProxy');
    });
  }

  test("a comment hides only itself: a URL's // hides nothing", () {
    const line =
        "  _at('https://api.open-meteo.com', (h) => io.Socket.connect(h, 443));";
    expect(_withoutComments(line), contains('io.Socket.connect(h, 443)'));
    expect(
      _withoutComments('''
// Socket.connect( in a line comment
/* Socket.connect( in /* a nested */ block comment */
/// Socket.connect( in a doc comment
final a = 'Socket.connect(';
'''),
      allOf(
        isNot(contains('comment')),
        contains("final a = 'Socket.connect(';"),
      ),
    );
  });

  test('main holds every connection and installs the hook before the app '
      'starts', () {
    final main = _withoutComments(File('lib/main.dart').readAsStringSync());
    final hold = main.indexOf('NetworkProxy.instance.hold()');
    final hook = main.indexOf('HttpOverrides.global = BuddyHttpOverrides()');
    final app = main.indexOf('runApp(');
    expect(hold, greaterThanOrEqualTo(0));
    expect(hook, greaterThanOrEqualTo(0));
    expect(hold, lessThan(app));
    expect(hook, lessThan(app));
  });

  test('the app loads the saved proxy, which releases held connections', () {
    final app = File('lib/app/app.dart').readAsStringSync();
    expect(app, contains('proxySettingsProvider'));
  });
}
