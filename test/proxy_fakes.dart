// Local stand-ins for a user's proxy and the hosts behind it. Everything
// binds to 127.0.0.1: no test reaches a real proxy or service. The proxies
// map the reserved `.test` names a test asks for onto local servers, so a
// request that arrives proves its name was resolved by the proxy (`.test`
// never resolves anywhere else).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/services/network/proxy_settings.dart';

/// A fake HTTP (`CONNECT`) or SOCKS5 proxy on 127.0.0.1.
class FakeProxy {
  FakeProxy._(
    this.kind,
    this._server,
    this.routes,
    this.username,
    this.password,
  );

  /// [connectPorts], when given, are the only ports an HTTP proxy tunnels
  /// to with CONNECT, as Squid's default `SSL_ports` (443) is: CONNECT to any
  /// other is refused with 403, while absolute-form requests still go.
  /// [challenges] are the Proxy-Authenticate headers of an HTTP proxy's 407.
  static Future<FakeProxy> start(
    ProxyKind kind, {
    Map<String, int> routes = const {},
    String? username,
    String? password,
    Set<int>? connectPorts,
    List<String> challenges = const ['Basic realm="fake"'],
  }) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final proxy = FakeProxy._(kind, server, {...routes}, username, password)
      ..connectPorts = connectPorts
      ..challenges = challenges;
    server.listen(proxy._serve);
    return proxy;
  }

  Set<int>? connectPorts;

  /// The Proxy-Authenticate headers an HTTP proxy's 407 carries: one by
  /// default; a proxy may send none, or several (Negotiate and Basic, as
  /// company proxies often do).
  List<String> challenges = const ['Basic realm="fake"'];

  /// Each HTTP request's method: CONNECT for a tunnel, else the method of a
  /// request sent in absolute form (`GET http://host/path`).
  final methods = <String>[];

  /// The request line of each absolute-form request, as it arrived.
  final absoluteRequests = <String>[];

  final ProxyKind kind;
  final ServerSocket _server;

  /// Destination `host:port`, or host for any port → the local port the
  /// proxy connects it to.
  final Map<String, int> routes;
  final String? username;
  final String? password;

  /// Each destination asked for, as `host:port`.
  final requested = <String>[];

  /// Each SOCKS5 request's address type (1 IPv4, 3 name, 4 IPv6).
  final socksAddressTypes = <int>[];

  /// The Proxy-Authorization header of each HTTP CONNECT, or null.
  final authorizations = <String?>[];

  final _clients = <Socket>{};

  int get port => _server.port;

  ProxySettings settings({String bypass = ''}) => ProxySettings(
    enabled: true,
    kind: kind,
    host: '127.0.0.1',
    port: port,
    username: username ?? '',
    password: password ?? '',
    bypass: bypass,
  );

  Future<void> close() async {
    await _server.close();
    for (final c in List.of(_clients)) {
      c.destroy();
    }
  }

  /// Connections the proxy accepted, whatever was asked on them.
  var accepted = 0;

  void _serve(Socket client) {
    accepted++;
    _clients.add(client);
    final buffer = BytesBuilder(copy: false);
    Socket? upstream;
    var stage = 0; // SOCKS: 0 greeting, 1 auth, 2 request; HTTP: 0 head.
    var busy = false;

    Future<void> step() async {
      if (busy || upstream != null) return;
      busy = true;
      try {
        while (upstream == null) {
          final bytes = buffer.toBytes();
          final used = kind == ProxyKind.http
              ? await _httpStep(client, bytes, (s) => upstream = s)
              : await _socksStep(
                  client,
                  bytes,
                  stage,
                  (s) => upstream = s,
                  (n) => stage = n,
                );
          if (used == null) return; // needs more bytes
          if (used < 0) {
            // After what was written (a 407, 403 or 502) has gone out.
            unawaited(client.close());
            return;
          }
          final rest = Uint8List.sublistView(bytes, used);
          buffer.clear();
          buffer.add(rest);
          if (upstream case final up?) {
            if (rest.isNotEmpty) up.add(rest);
            buffer.clear();
            up.listen(
              client.add,
              onDone: client.destroy,
              onError: (Object _) => client.destroy(),
            );
            return;
          }
        }
      } finally {
        busy = false;
      }
    }

    client.listen(
      (data) {
        if (upstream case final up?) {
          up.add(data);
          return;
        }
        buffer.add(data);
        unawaited(step());
      },
      onDone: () {
        upstream?.destroy();
        _clients.remove(client);
      },
      onError: (Object _) => upstream?.destroy(),
    );
  }

  Future<Socket?> _route(String host, int port) async {
    requested.add(formatHostPort(host, port));
    final local = routes[formatHostPort(host, port)] ?? routes[host];
    if (local == null) return null;
    return Socket.connect(InternetAddress.loopbackIPv4, local);
  }

  /// Returns bytes used, null for "need more", -1 to drop the client.
  Future<int?> _httpStep(
    Socket client,
    Uint8List bytes,
    void Function(Socket) connected,
  ) async {
    final text = latin1.decode(bytes);
    final end = text.indexOf('\r\n\r\n');
    if (end < 0) return null;
    final lines = text.substring(0, end).split('\r\n');
    final tunnel = RegExp(
      r'^CONNECT (\S+):(\d+) HTTP/1\.1$',
    ).firstMatch(lines.first);
    final absolute = RegExp(
      r'^([A-Z]+) http://([^/\s]+)(\S*) HTTP/1\.1$',
    ).firstMatch(lines.first);
    if (tunnel == null && absolute == null) {
      client.add(utf8.encode('HTTP/1.1 400 Bad Request\r\n\r\n'));
      return -1;
    }
    String? auth;
    final headers = <String>[];
    for (final line in lines.skip(1)) {
      final colon = line.indexOf(':');
      final name = colon > 0 ? line.substring(0, colon).toLowerCase() : '';
      if (name == 'proxy-authorization') {
        auth = line.substring(colon + 1).trim();
      } else if (name != 'connection' && name != 'proxy-connection') {
        headers.add(line);
      }
    }
    methods.add(tunnel != null ? 'CONNECT' : absolute!.group(1)!);
    authorizations.add(auth);
    if (username != null) {
      final expected =
          'Basic ${base64.encode(utf8.encode('$username:$password'))}';
      if (auth != expected) {
        final offered = [
          for (final c in challenges) 'Proxy-Authenticate: $c\r\n',
        ].join();
        client.add(
          utf8.encode(
            'HTTP/1.1 407 Proxy Authentication Required\r\n'
            '$offered'
            'Content-Length: 0\r\n\r\n',
          ),
        );
        return -1;
      }
    }
    if (tunnel != null) {
      var host = tunnel.group(1)!;
      if (host.startsWith('[') && host.endsWith(']')) {
        host = host.substring(1, host.length - 1);
      }
      final port = int.parse(tunnel.group(2)!);
      if (connectPorts != null && !connectPorts!.contains(port)) {
        requested.add(formatHostPort(host, port));
        client.add(utf8.encode('HTTP/1.1 403 Forbidden\r\n\r\n'));
        return -1;
      }
      final up = await _route(host, port);
      if (up == null) {
        client.add(utf8.encode('HTTP/1.1 502 Bad Gateway\r\n\r\n'));
        return -1;
      }
      client.add(utf8.encode('HTTP/1.1 200 Connection established\r\n\r\n'));
      connected(up);
      return end + 4;
    }
    // Absolute form: forward it to the host in origin form, one request per
    // connection.
    absoluteRequests.add(lines.first);
    final authority = Uri.parse('http://${absolute!.group(2)}');
    final up = await _route(authority.host, authority.port);
    if (up == null) {
      client.add(
        utf8.encode('HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n'),
      );
      return -1;
    }
    final path = absolute.group(3)!.isEmpty ? '/' : absolute.group(3)!;
    up.add(
      latin1.encode(
        '${absolute.group(1)} $path HTTP/1.1\r\n'
        '${headers.map((h) => '$h\r\n').join()}'
        'Connection: close\r\n\r\n',
      ),
    );
    connected(up);
    return end + 4;
  }

  Future<int?> _socksStep(
    Socket client,
    Uint8List b,
    int stage,
    void Function(Socket) connected,
    void Function(int) next,
  ) async {
    switch (stage) {
      case 0:
        if (b.length < 2 || b.length < 2 + b[1]) return null;
        if (b[0] != 5) return -1;
        final methods = b.sublist(2, 2 + b[1]);
        if (username != null) {
          if (!methods.contains(2)) {
            client.add(const [5, 0xff]);
            return -1;
          }
          client.add(const [5, 2]);
          next(1);
        } else {
          client.add(const [5, 0]);
          next(2);
        }
        return 2 + b[1];
      case 1:
        if (b.length < 2) return null;
        final ulen = b[1];
        if (b.length < 3 + ulen) return null;
        final plen = b[2 + ulen];
        if (b.length < 3 + ulen + plen) return null;
        final user = utf8.decode(b.sublist(2, 2 + ulen));
        final pass = utf8.decode(b.sublist(3 + ulen, 3 + ulen + plen));
        final ok = user == username && pass == password;
        client.add([1, ok ? 0 : 1]);
        if (!ok) return -1;
        next(2);
        return 3 + ulen + plen;
      default:
        if (b.length < 5) return null;
        final type = b[3];
        final String host;
        int at;
        switch (type) {
          case 1:
            if (b.length < 10) return null;
            host = InternetAddress.fromRawAddress(b.sublist(4, 8)).address;
            at = 8;
          case 4:
            if (b.length < 22) return null;
            host = InternetAddress.fromRawAddress(b.sublist(4, 20)).address;
            at = 20;
          case 3:
            final len = b[4];
            if (b.length < 5 + len + 2) return null;
            host = utf8.decode(b.sublist(5, 5 + len));
            at = 5 + len;
          default:
            return -1;
        }
        socksAddressTypes.add(type);
        final port = (b[at] << 8) | b[at + 1];
        final up = await _route(host, port);
        if (up == null) {
          client.add(const [5, 4, 0, 1, 0, 0, 0, 0, 0, 0]);
          return -1;
        }
        client.add(const [5, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
        connected(up);
        return at + 2;
    }
  }
}

/// A port nothing listens on: bound, then closed.
Future<int> closedPort() async {
  final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = s.port;
  await s.close();
  return port;
}

/// A self-signed certificate for the `.test` names the tests use, made with
/// openssl in [dir], and a client context that trusts only it.
Future<({SecurityContext server, SecurityContext client})> testCertificates(
  Directory dir,
) async {
  final cert = '${dir.path}/cert.pem';
  final key = '${dir.path}/key.pem';
  final result = await Process.run('openssl', [
    'req',
    '-x509',
    '-newkey',
    'rsa:2048',
    '-nodes',
    '-keyout',
    key,
    '-out',
    cert,
    '-days',
    '1',
    '-subj',
    '/CN=llm.example.test',
    '-addext',
    'subjectAltName=DNS:llm.example.test,DNS:direct.example.test,'
        'DNS:img.example.test,DNS:ws.example.test,DNS:page.example.test,'
        'DNS:localhost',
  ]);
  if (result.exitCode != 0) {
    throw StateError('openssl failed: ${result.stderr}');
  }
  final server = SecurityContext()
    ..useCertificateChain(cert)
    ..usePrivateKey(key);
  final client = SecurityContext(withTrustedRoots: false)
    ..setTrustedCertificates(cert);
  return (server: server, client: client);
}
