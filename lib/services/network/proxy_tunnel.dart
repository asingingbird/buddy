import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'proxy_settings.dart';

/// Why a connection through the user's proxy failed.
enum ProxyFailureKind {
  /// The proxy itself could not be reached: refused, unresolvable, or no
  /// connection made in time.
  unreachable,

  /// The proxy wants a username and password, and none was set.
  authRequired,

  /// The proxy refused the username or password.
  authFailed,

  /// The proxy answered but would not connect to the destination.
  refused,

  /// Whatever answered at the proxy's address isn't that kind of proxy.
  protocol,

  /// The proxy accepted the connection, then said nothing to the
  /// handshake: most often the wrong type or port (an HTTP proxy that reads
  /// a whole request first never answers SOCKS5's greeting), or a stuck
  /// proxy (owner, 2026-11-27, SET-51.8 B).
  noAnswer,
}

/// A connection the user's proxy could not make. A [SocketException], so
/// every layer that treats a socket error as a connection failure (dio's
/// connectionError, the error presenter) does so for it too; the error
/// presenter names the proxy (`describeError`).
class ProxyException extends SocketException {
  ProxyException(this.kind, this.proxy, {this.target, this.detail})
    : super(_message(kind, proxy, target, detail));

  final ProxyFailureKind kind;

  /// The proxy's `host:port`.
  final String proxy;

  /// The `host:port` the proxy was asked to reach, when it got that far.
  final String? target;

  /// The proxy's own answer: a SOCKS reply code or an HTTP status line.
  final String? detail;

  static String _message(
    ProxyFailureKind kind,
    String proxy,
    String? target,
    String? detail,
  ) {
    final why = detail == null ? '' : ' ($detail)';
    return switch (kind) {
      ProxyFailureKind.unreachable => "Can't reach the proxy at $proxy$why.",
      ProxyFailureKind.authRequired =>
        'The proxy at $proxy needs a username and password$why.',
      ProxyFailureKind.authFailed =>
        'The proxy at $proxy refused the username or password$why.',
      ProxyFailureKind.refused =>
        "The proxy at $proxy couldn't connect to ${target ?? 'the site'}$why.",
      ProxyFailureKind.protocol =>
        "The proxy at $proxy didn't answer as that kind of proxy$why.",
      ProxyFailureKind.noAnswer =>
        "The proxy at $proxy accepted the connection but didn't answer$why.",
    };
  }

  /// What failed, in fixed words naming neither the proxy's address (the
  /// user typed it into Settings, not the model) nor anything the proxy
  /// answered: for text a model reads, such as a web_fetch or web search
  /// result (DATA-61). The user's own notices keep [message].
  String get messageWithoutAddress => switch (kind) {
    ProxyFailureKind.unreachable => "Can't reach the network's proxy.",
    ProxyFailureKind.authRequired =>
      "The network's proxy needs a username and password.",
    ProxyFailureKind.authFailed =>
      "The network's proxy refused the username or password.",
    ProxyFailureKind.refused =>
      "The network's proxy couldn't connect to the site.",
    ProxyFailureKind.protocol =>
      "The network's proxy didn't answer as a proxy.",
    ProxyFailureKind.noAnswer =>
      "The network's proxy accepted the connection but didn't answer.",
  };
}

/// The [ProxyException] behind [error], looking through the wrappers
/// network errors arrive in (dio's, web_socket_channel's), or null.
ProxyException? proxyExceptionIn(Object? error) {
  for (var e = error, depth = 0; e != null && depth < 6; depth++) {
    e = switch (e) {
      ProxyException() => e,
      DioException(:final error) => error,
      WebSocketChannelException(:final inner) => inner,
      _ => null,
    };
    if (e is ProxyException) return e;
  }
  return null;
}

/// Test proxy's failure when the proxy reached the site but the certificate
/// that came back through it isn't one this device trusts: what a proxy that
/// inspects https sends, presenting its own certificate for every site
/// (owner, 2026-11-28, SET-54.8 A).
class ProxyUntrustedCertificateException implements Exception {
  const ProxyUntrustedCertificateException(this.cause);

  /// The TLS handshake's own error.
  final Object cause;

  @override
  String toString() => 'ProxyUntrustedCertificateException: $cause';
}

/// Opens a TCP connection to [host]:[port]; injectable so tests reach local
/// fakes without touching the network.
typedef SocketOpener =
    Future<ConnectionTask<Socket>> Function(String host, int port);

Future<ConnectionTask<Socket>> openSocket(String host, int port) =>
    Socket.startConnect(host, port);

/// One proxied connection being made: [cancel] stops it at any step.
class TunnelAttempt {
  final _cancels = <void Function()>[];
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void onCancel(void Function() f) {
    if (_cancelled) {
      f();
    } else {
      _cancels.add(f);
    }
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final f in List.of(_cancels)) {
      f();
    }
    _cancels.clear();
  }
}

/// A plain connection to the proxy [settings] name, for a request the
/// client then sends it in absolute form (`GET http://host/path`) or for a
/// tunnel ([openProxyTunnel]). A proxy that can't be reached is a
/// [ProxyException]; nothing connects anywhere else.
Future<Socket> openProxyConnection(
  ProxySettings settings, {
  SocketOpener opener = openSocket,
  Duration connectTimeout = const Duration(seconds: 30),
  TunnelAttempt? attempt,
}) async {
  final proxy = settings.address;
  attempt ??= TunnelAttempt();
  // Settings › Network saves no proxy without a port it can use, but one
  // kept from elsewhere (a damaged backup restored before such files were
  // refused) still fails as the proxy's, named, not as a null check.
  final port = settings.port;
  if (port == null || port < 1 || port > 65535) {
    throw ProxyException(
      ProxyFailureKind.unreachable,
      proxy,
      detail: 'no usable port',
    );
  }
  try {
    final task = await opener(settings.host, port).timeout(connectTimeout);
    attempt.onCancel(task.cancel);
    return await task.socket.timeout(
      connectTimeout,
      onTimeout: () {
        task.cancel();
        throw TimeoutException(null);
      },
    );
  } on TimeoutException {
    throw ProxyException(
      ProxyFailureKind.unreachable,
      proxy,
      detail: 'no answer in ${connectTimeout.inSeconds} s',
    );
  } on SocketException catch (e) {
    if (attempt.isCancelled) rethrow;
    throw ProxyException(
      ProxyFailureKind.unreachable,
      proxy,
      detail: e.osError?.message.isNotEmpty == true ? e.osError!.message : null,
    );
  }
}

/// Connects to [targetHost]:[targetPort] through the proxy [settings] name:
/// opens a connection to the proxy, asks it for a tunnel (HTTP `CONNECT` or
/// SOCKS5 `CONNECT`, host names sent as names so the proxy resolves them),
/// and returns the tunnel: a TLS socket when [tls] (certificate checked
/// against [targetHost]; [onBadCertificate], when given, is told of one
/// that fails the check, as `SecureSocket.secure`'s), else a plain one.
/// Every failure is a [ProxyException] or the TLS handshake's own error;
/// nothing here ever connects anywhere but the proxy.
Future<Socket> openProxyTunnel(
  ProxySettings settings,
  String targetHost,
  int targetPort, {
  required bool tls,
  SecurityContext? context,
  bool Function(X509Certificate certificate)? onBadCertificate,
  SocketOpener opener = openSocket,
  Duration connectTimeout = const Duration(seconds: 30),
  TunnelAttempt? attempt,
}) async {
  final proxy = settings.address;
  final target = formatHostPort(targetHost, targetPort);
  attempt ??= TunnelAttempt();
  final socket = await openProxyConnection(
    settings,
    opener: opener,
    connectTimeout: connectTimeout,
    attempt: attempt,
  );
  attempt.onCancel(socket.destroy);
  final reader = _HandshakeReader(socket);
  try {
    final handshake = switch (settings.kind) {
      ProxyKind.http => _httpConnect(
        socket,
        reader,
        settings,
        targetHost,
        targetPort,
      ),
      ProxyKind.socks5 => _socks5Connect(
        socket,
        reader,
        settings,
        targetHost,
        targetPort,
      ),
    };
    await handshake.timeout(connectTimeout);
  } on TimeoutException {
    // The connection was made: the proxy took it and said nothing.
    reader.close();
    throw ProxyException(
      ProxyFailureKind.noAnswer,
      proxy,
      target: target,
      detail: 'no answer in ${connectTimeout.inSeconds} s',
    );
  } on ProxyException {
    reader.close();
    rethrow;
  } on Object catch (e) {
    reader.close();
    if (attempt.isCancelled) rethrow;
    throw ProxyException(
      ProxyFailureKind.protocol,
      proxy,
      target: target,
      detail: e is SocketException ? e.message : null,
    );
  }
  if (!tls) return reader.handOver();
  if (reader.hasLeftover) {
    // A TLS server speaks only after the client's hello: bytes already here
    // didn't come from the destination.
    reader.close();
    throw ProxyException(ProxyFailureKind.protocol, proxy, target: target);
  }
  // The handshake's subscription pauses; secure() takes the raw socket over
  // from under it (SecureSocket.secureServer documents the pattern). Only
  // then is it cancelled: before, a cancel would shut the receiving side.
  reader.pause();
  try {
    return await SecureSocket.secure(
      socket,
      host: targetHost,
      context: context,
      onBadCertificate: onBadCertificate,
    );
  } finally {
    reader.cancel();
  }
}

Future<void> _httpConnect(
  Socket socket,
  _HandshakeReader reader,
  ProxySettings settings,
  String host,
  int port,
) async {
  final authority = formatHostPort(host, port);
  final request = StringBuffer()
    ..write('CONNECT $authority HTTP/1.1\r\n')
    ..write('Host: $authority\r\n');
  if (settings.hasCredentials) {
    final token = base64.encode(
      utf8.encode('${settings.username}:${settings.password}'),
    );
    request.write('Proxy-Authorization: Basic $token\r\n');
  }
  request.write('\r\n');
  socket.add(utf8.encode(request.toString()));
  final head = await reader.readUntil(_crlfcrlf, limit: 16 * 1024);
  final text = latin1.decode(head);
  final statusLine = text.split('\r\n').first;
  final match = RegExp(
    r'^HTTP/1\.[01] (\d{3})(?: (.*))?$',
  ).firstMatch(statusLine);
  if (match == null) {
    throw ProxyException(
      ProxyFailureKind.protocol,
      settings.address,
      target: authority,
    );
  }
  final status = int.parse(match.group(1)!);
  if (status >= 200 && status < 300) return;
  final detail =
      'HTTP $status${match.group(2) == null ? '' : ' ${match.group(2)}'}';
  throw ProxyException(
    status != 407
        ? ProxyFailureKind.refused
        : settings.hasCredentials
        ? ProxyFailureKind.authFailed
        : ProxyFailureKind.authRequired,
    settings.address,
    target: authority,
    detail: detail,
  );
}

final _crlfcrlf = Uint8List.fromList(const [13, 10, 13, 10]);

Future<void> _socks5Connect(
  Socket socket,
  _HandshakeReader reader,
  ProxySettings settings,
  String host,
  int port,
) async {
  final proxy = settings.address;
  final target = formatHostPort(host, port);
  // Greeting: no authentication, and user/password when the user gave one.
  socket.add(settings.hasCredentials ? const [5, 2, 0, 2] : const [5, 1, 0]);
  final choice = await reader.read(2);
  if (choice[0] != 5) {
    throw ProxyException(ProxyFailureKind.protocol, proxy, target: target);
  }
  switch (choice[1]) {
    case 0:
      break;
    case 2 when settings.hasCredentials:
      final user = utf8.encode(settings.username);
      final pass = utf8.encode(settings.password);
      socket.add([1, user.length, ...user, pass.length, ...pass]);
      final status = await reader.read(2);
      if (status[1] != 0) {
        throw ProxyException(ProxyFailureKind.authFailed, proxy);
      }
    case 0xff || 2:
      throw ProxyException(
        settings.hasCredentials
            ? ProxyFailureKind.authFailed
            : ProxyFailureKind.authRequired,
        proxy,
      );
    default:
      throw ProxyException(ProxyFailureKind.protocol, proxy, target: target);
  }
  final address = InternetAddress.tryParse(host);
  final List<int> destination;
  if (address == null) {
    final name = utf8.encode(host);
    if (name.length > 255) {
      throw ProxyException(ProxyFailureKind.refused, proxy, target: target);
    }
    destination = [3, name.length, ...name];
  } else {
    destination = [
      address.type == InternetAddressType.IPv4 ? 1 : 4,
      ...address.rawAddress,
    ];
  }
  socket.add([5, 1, 0, ...destination, port >> 8, port & 0xff]);
  final reply = await reader.read(4);
  if (reply[0] != 5) {
    throw ProxyException(ProxyFailureKind.protocol, proxy, target: target);
  }
  if (reply[1] != 0) {
    throw ProxyException(
      ProxyFailureKind.refused,
      proxy,
      target: target,
      detail: _socksReply(reply[1]),
    );
  }
  final boundLength = switch (reply[3]) {
    1 => 4,
    4 => 16,
    3 => (await reader.read(1))[0],
    _ => throw ProxyException(ProxyFailureKind.protocol, proxy, target: target),
  };
  await reader.read(boundLength + 2);
}

String _socksReply(int code) => switch (code) {
  1 => 'SOCKS: general failure',
  2 => 'SOCKS: not allowed by its rules',
  3 => 'SOCKS: network unreachable',
  4 => 'SOCKS: host unreachable',
  5 => 'SOCKS: connection refused',
  6 => 'SOCKS: timed out reaching it',
  7 => 'SOCKS: command not supported',
  8 => 'SOCKS: address type not supported',
  _ => 'SOCKS reply $code',
};

/// Reads a handshake's bytes off a socket's one subscription, then either
/// hands the rest of the stream on ([handOver]) or leaves the subscription
/// paused for `SecureSocket.secure` to take the raw socket over ([pause]).
class _HandshakeReader {
  _HandshakeReader(this._socket) {
    _subscription = _socket.listen(_onData, onError: _onError, onDone: _onDone);
  }

  final Socket _socket;
  late final StreamSubscription<Uint8List> _subscription;
  final _buffer = BytesBuilder(copy: false);
  Completer<void>? _waiting;
  Object? _error;
  bool _done = false;
  _TunnelSocket? _handedTo;

  bool get hasLeftover => _buffer.isNotEmpty;

  void _onData(Uint8List data) {
    if (_handedTo case final tunnel?) {
      tunnel._controller.add(data);
      return;
    }
    _buffer.add(data);
    _wake();
  }

  void _onError(Object error, StackTrace stack) {
    if (_handedTo case final tunnel?) {
      tunnel._controller.addError(error, stack);
      return;
    }
    _error = error;
    _wake();
  }

  void _onDone() {
    if (_handedTo case final tunnel?) {
      unawaited(tunnel._controller.close());
      return;
    }
    _done = true;
    _wake();
  }

  void _wake() {
    final waiting = _waiting;
    _waiting = null;
    waiting?.complete();
  }

  Future<void> _more() async {
    if (_error case final error?) throw error;
    if (_done) {
      throw const SocketException('The proxy closed the connection.');
    }
    final waiting = _waiting = Completer<void>();
    await waiting.future;
  }

  Future<Uint8List> read(int count) async {
    while (_buffer.length < count) {
      await _more();
    }
    final all = _buffer.takeBytes();
    _buffer.add(Uint8List.sublistView(all, count));
    return Uint8List.sublistView(all, 0, count);
  }

  Future<Uint8List> readUntil(Uint8List marker, {required int limit}) async {
    while (true) {
      final bytes = _buffer.toBytes();
      final at = _indexOf(bytes, marker);
      if (at >= 0) return read(at + marker.length);
      if (bytes.length > limit) {
        throw const SocketException('The proxy sent too long an answer.');
      }
      await _more();
    }
  }

  static int _indexOf(Uint8List bytes, Uint8List marker) {
    outer:
    for (var i = 0; i + marker.length <= bytes.length; i++) {
      for (var j = 0; j < marker.length; j++) {
        if (bytes[i + j] != marker[j]) continue outer;
      }
      return i;
    }
    return -1;
  }

  /// The plain tunnel: the stream from here on, leftover bytes first.
  Socket handOver() {
    final tunnel = _TunnelSocket(_socket, _subscription);
    _handedTo = tunnel;
    if (_buffer.isNotEmpty) tunnel._controller.add(_buffer.takeBytes());
    if (_done) unawaited(tunnel._controller.close());
    return tunnel;
  }

  /// Stops delivering data: the raw socket is about to be taken over.
  void pause() => _subscription.pause();

  /// Ends the subscription. Harmless once `SecureSocket.secure` has detached
  /// the raw socket, or once [close] has destroyed it.
  void cancel() => unawaited(_subscription.cancel());

  /// A failed handshake: the connection goes.
  void close() {
    _socket.destroy();
    cancel();
  }
}

/// A socket whose first bytes went to a proxy handshake: the same socket,
/// its incoming stream picked up where the handshake stopped reading.
class _TunnelSocket extends Stream<Uint8List> implements Socket {
  _TunnelSocket(this._socket, this._source) {
    _controller = StreamController<Uint8List>(
      onPause: _source.pause,
      onResume: _source.resume,
      onCancel: _source.cancel,
      sync: true,
    );
    _source.pause();
    _controller.onListen = _source.resume;
  }

  final Socket _socket;
  final StreamSubscription<Uint8List> _source;
  late final StreamController<Uint8List> _controller;

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _controller.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  Encoding get encoding => _socket.encoding;

  @override
  set encoding(Encoding value) => _socket.encoding = value;

  @override
  void add(List<int> data) => _socket.add(data);

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _socket.addError(error, stackTrace);

  @override
  Future<void> addStream(Stream<List<int>> stream) => _socket.addStream(stream);

  @override
  Future<void> close() => _socket.close();

  @override
  Future<void> get done => _socket.done;

  @override
  Future<void> flush() => _socket.flush();

  @override
  void write(Object? object) => _socket.write(object);

  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) =>
      _socket.writeAll(objects, separator);

  @override
  void writeCharCode(int charCode) => _socket.writeCharCode(charCode);

  @override
  void writeln([Object? object = '']) => _socket.writeln(object);

  @override
  InternetAddress get address => _socket.address;

  @override
  InternetAddress get remoteAddress => _socket.remoteAddress;

  @override
  int get port => _socket.port;

  @override
  int get remotePort => _socket.remotePort;

  @override
  void destroy() => _socket.destroy();

  @override
  bool setOption(SocketOption option, bool enabled) =>
      _socket.setOption(option, enabled);

  @override
  Uint8List getRawOption(RawSocketOption option) =>
      _socket.getRawOption(option);

  @override
  void setRawOption(RawSocketOption option) => _socket.setRawOption(option);
}
