import 'dart:async';
import 'dart:io';

import 'proxy_settings.dart';
import 'proxy_tunnel.dart';

/// The one place Buddy's connections are made (owner, 2026-11-26: "all
/// connections should go through user's proxy").
///
/// [BuddyHttpOverrides], installed as `HttpOverrides.global` before the app
/// starts, gives every `HttpClient` the app or a package creates — dio's
/// adapter, `Image.network`, `WebSocket.connect` and the Deepgram socket's
/// client, model-mirror probes — this proxy's [findProxy] and connection
/// factory ([connect]). A client with a factory of its own (`WebFetcher`,
/// which pins each connection to the address it checked) asks [tunnel], and
/// hands the connections it makes directly to [trackDirect].
///
/// With the proxy on, a connection goes through it or fails with a
/// [ProxyException]: it never falls back to a direct one. This device's own
/// addresses, the local network's and the bypass list's hosts go direct
/// ([ProxySettings.goesDirect]). Off, connections are made as dart:io makes
/// them: direct, or through the proxy the environment's
/// `http_proxy`/`https_proxy` name on a desktop, but never for this device's
/// own addresses or the local network's ([alwaysGoesDirect]), whatever
/// `no_proxy` lists; `WebFetcher` always connects directly then, as it
/// resolves and checks each address itself.
///
/// Through an HTTP proxy a plain `http://` request is sent to the proxy in
/// absolute form (`GET http://host/path`, with its Proxy-Authorization), as
/// HTTP proxies expect; `https://` and WebSockets ([tunnelPlainHttp]) tunnel
/// with `CONNECT`; SOCKS5 tunnels everything (owner, 2026-11-26, plain http
/// B).
class NetworkProxy {
  NetworkProxy({
    SocketOpener? opener,
    SocketOpener? directOpener,
    this.environment,
  }) : _opener = opener ?? openSocket,
       _directOpener = directOpener ?? openSocket;

  /// The app's: [BuddyHttpOverrides] routes through it, and Settings ›
  /// Network applies the saved settings to it.
  static final instance = NetworkProxy();

  /// The host the Test button reaches through a draft proxy: IANA's reserved
  /// example domain, which belongs to no company and logs no one in. Only a
  /// tap on Test contacts it.
  static final testTarget = Uri.parse('https://example.com/');

  final SocketOpener _opener;
  final SocketOpener _directOpener;

  /// Stands in for the process's environment variables, which name a
  /// computer's proxy while Buddy's is off (tests); null reads the process's.
  final Map<String, String>? environment;

  ProxySettings _settings = ProxySettings.off;
  Completer<void>? _held;
  int _generation = 0;
  final _open = <Socket>{};

  ProxySettings get settings => _settings;

  /// Completes once connections may be made: at once, unless [hold] is
  /// waiting for the first [apply].
  Future<void> get ready => _held?.future ?? Future<void>.value();

  /// Makes connections wait for the first [apply], so none is made before
  /// the saved settings are known: `main` holds, and the settings' load
  /// applies them.
  void hold() => _held ??= Completer<void>();

  /// Routes every connection made from now on by [next]. When the route
  /// changes, the connections already open close too, so nothing keeps going
  /// around a proxy just turned on (or through one just turned off).
  void apply(ProxySettings next) {
    final changed = !_settings.sameRoute(next);
    _settings = next;
    if (changed) {
      _generation++;
      closeOpenConnections();
    }
    final held = _held;
    _held = null;
    held?.complete();
  }

  /// Ends every connection made through [connect] or [tunnel], or handed to
  /// [trackDirect], that is still open: a request still running fails as
  /// though the network dropped.
  void closeOpenConnections() {
    final open = List.of(_open);
    _open.clear();
    for (final socket in open) {
      socket.destroy();
    }
  }

  /// The number of connections still open, for tests.
  int get openConnectionCount => _open.length;

  /// `HttpClient.findProxy`: with Buddy's proxy on, a plain `http://`
  /// request through an HTTP proxy goes to it in absolute form
  /// ([absoluteFormRoute]); every other request asks [connect] for its
  /// connection ("DIRECT"), which tunnels it or goes direct. Until the saved
  /// settings are known, "DIRECT" too: [connect] waits for them, then
  /// tunnels. Off, the environment's proxy as dart:io reads it by default,
  /// except for this device's own addresses and the local network's, which
  /// go direct whatever `no_proxy` lists ([alwaysGoesDirect]; owner,
  /// 2026-11-30, SET-57.7 A).
  String findProxy(Uri uri) => _route(uri, tunnelHttp: false);

  String _route(Uri uri, {required bool tunnelHttp}) {
    if (_held != null) return 'DIRECT';
    if (!_settings.enabled) {
      return alwaysGoesDirect(uri.host)
          ? 'DIRECT'
          : HttpClient.findProxyFromEnvironment(uri, environment: environment);
    }
    return (tunnelHttp ? null : absoluteFormRoute(uri)) ?? 'DIRECT';
  }

  /// The `PROXY` route for [uri] when it goes to the user's HTTP proxy in
  /// absolute form, or null: off, SOCKS5, https, a host that goes direct,
  /// credentials dart:io's proxy string can't carry (a `;`, surrounding
  /// space or an empty password: those requests tunnel with CONNECT, through
  /// the proxy all the same), or no port it can use (a damaged backup's:
  /// the tunnel then fails naming the proxy, [openProxyConnection]).
  /// Settings › Network refuses such a password (owner, 2026-11-27, CH-9
  /// B); one saved before, or restored from a backup made then, still
  /// tunnels, as does such a username.
  ///
  /// The route names the proxy by a token for this generation of the
  /// settings ([connect] maps it to the proxy), so a client's pooled proxy
  /// connections and its idea of the credentials never outlive a change.
  String? absoluteFormRoute(Uri uri) {
    final s = _settings;
    if (_held != null || !s.enabled || s.kind != ProxyKind.http) return null;
    if (uri.scheme != 'http' || s.goesDirect(uri.host)) return null;
    final port = s.port;
    if (port == null || port < 1 || port > 65535) return null;
    var userInfo = '';
    if (s.hasCredentials) {
      final p = s.password;
      if (p.isEmpty || p.contains(';') || p.trim() != p) return null;
      final u = s.username;
      if (u.contains(';') || u.trim() != u) return null;
      userInfo = '$u:$p@';
    }
    return 'PROXY $userInfo$_tokenPrefix$_generation:$port';
  }

  static const _tokenPrefix = 'buddy-proxy-';

  /// Whether [proxyHost] (from a client's `connectionFactory`) is the token
  /// [absoluteFormRoute] gave: the connection is to the proxy itself.
  static bool isRouteToken(String? proxyHost) =>
      proxyHost != null && proxyHost.startsWith(_tokenPrefix);

  /// Clients whose plain-http requests tunnel too: WebSockets, which an HTTP
  /// proxy carries with CONNECT (RFC 6455 §4.1), not as an absolute-form GET.
  static final _tunnelHttp = Expando<bool>('tunnelPlainHttp');

  /// Marks [client] as a WebSocket's, its `ws://` tunnelled with CONNECT.
  static void tunnelPlainHttp(HttpClient client) => _tunnelHttp[client] = true;

  /// `HttpClient.authenticateProxy`: the user's proxy answered 407 to an
  /// absolute-form request. dart:io would hand the 407 back as the response;
  /// this makes it the [ProxyException] the error presenter names.
  ///
  /// dart:io asks this only for a 407 with exactly one Proxy-Authenticate
  /// header: one with none, or with several (Negotiate and Basic, as company
  /// proxies offer), comes back as the response. The page reader
  /// (`WebFetcher`), which sends plain http to sites, makes such a 407
  /// [credentialsRefusal] itself.
  Future<bool> authenticateProxy(
    String host,
    int port,
    String scheme,
    String? realm,
  ) async {
    if (!isRouteToken(host)) return false;
    throw credentialsRefusal();
  }

  /// The user's proxy refusing an absolute-form request with a 407: its
  /// credentials missing, or refused.
  ProxyException credentialsRefusal() {
    final s = _settings;
    return ProxyException(
      s.hasCredentials
          ? ProxyFailureKind.authFailed
          : ProxyFailureKind.authRequired,
      s.address,
      detail: 'HTTP 407',
    );
  }

  /// Puts [client] under this proxy: [BuddyHttpOverrides] does it to every
  /// client it creates.
  void adopt(HttpClient client, SecurityContext? context) {
    client
      ..findProxy = ((uri) =>
          _route(uri, tunnelHttp: _tunnelHttp[client] ?? false))
      ..authenticateProxy = authenticateProxy
      ..connectionFactory = (uri, proxyHost, proxyPort) => connect(
        uri,
        proxyHost,
        proxyPort,
        context: context,
        timeout: client.connectionTimeout,
      );
  }

  /// `HttpClient.connectionFactory`: the connection for a request to [uri].
  /// [proxyHost] and [proxyPort] are set for a route to a proxy the client
  /// then speaks to itself: the user's HTTP proxy for an absolute-form
  /// request ([absoluteFormRoute]'s token), or an environment proxy
  /// ([findProxy] with Buddy's off). For https without one, the socket
  /// returned is already TLS.
  Future<ConnectionTask<Socket>> connect(
    Uri uri,
    String? proxyHost,
    int? proxyPort, {
    SecurityContext? context,
    Duration? timeout,
  }) async {
    final attempt = TunnelAttempt();
    final socket = _connect(
      uri,
      proxyHost,
      proxyPort,
      context: context,
      timeout: timeout,
      attempt: attempt,
    );
    // An error can come before the client listens (a route from settings
    // since changed fails at once): it still reaches the client, but is not
    // reported as unhandled meanwhile.
    socket.ignore();
    return ConnectionTask.fromSocket(socket, attempt.cancel);
  }

  Future<Socket> _connect(
    Uri uri,
    String? proxyHost,
    int? proxyPort, {
    SecurityContext? context,
    Duration? timeout,
    required TunnelAttempt attempt,
  }) async {
    await ready;
    if (isRouteToken(proxyHost)) {
      // The user's HTTP proxy itself, for an absolute-form request; a token
      // from settings since changed fails rather than going anywhere.
      final settings = _settings;
      final generation = int.tryParse(
        proxyHost!.substring(_tokenPrefix.length),
      );
      if (generation != _generation || !settings.enabled) {
        throw const SocketException('The network settings changed.');
      }
      final socket = await openProxyConnection(
        settings,
        opener: _opener,
        connectTimeout: proxyTimeout(timeout),
        attempt: attempt,
      );
      return _track(socket, generation!);
    }
    final host = proxyHost ?? uri.host;
    final port = proxyPort ?? portOf(uri);
    final tls = proxyHost == null && uri.scheme == 'https';
    final settings = _settings;
    if (settings.enabled && !settings.goesDirect(host)) {
      return tunnel(
        settings,
        host,
        port,
        tls: tls,
        context: context,
        timeout: timeout,
        attempt: attempt,
      );
    }
    final generation = _generation;
    final task = await _directOpener(host, port);
    attempt.onCancel(task.cancel);
    final plain = await task.socket;
    final socket = tls
        ? await SecureSocket.secure(plain, host: host, context: context)
        : plain;
    return _track(socket, generation);
  }

  /// A connection to [host]:[port] through [settings]' proxy, tracked like
  /// every other: TLS when [tls], its certificate checked against [host].
  Future<Socket> tunnel(
    ProxySettings settings,
    String host,
    int port, {
    required bool tls,
    SecurityContext? context,
    Duration? timeout,
    TunnelAttempt? attempt,
  }) async {
    final generation = _generation;
    final socket = await openProxyTunnel(
      settings,
      host,
      port,
      tls: tls,
      context: context,
      opener: _opener,
      connectTimeout: proxyTimeout(timeout),
      attempt: attempt,
    );
    return _track(socket, generation);
  }

  /// [uri]'s port, its scheme's default when it has none: dart:io's
  /// WebSocket passes a `ws://` address on as `http://` with port 0, which
  /// HttpClient itself reads as the default.
  static int portOf(Uri uri) {
    final port = uri.port;
    if (port != 0) return port;
    return uri.scheme == 'https' || uri.scheme == 'wss' ? 443 : 80;
  }

  /// How long the proxy may take to accept and answer: within the client's
  /// own connection timeout, so its failure says the proxy, not "timed out".
  static Duration proxyTimeout(Duration? clientTimeout) {
    if (clientTimeout == null || clientTimeout <= Duration.zero) {
      return const Duration(seconds: 30);
    }
    final share = clientTimeout * 0.75;
    return share < const Duration(seconds: 1)
        ? const Duration(seconds: 1)
        : share;
  }

  /// Which settings a connection is decided under: read it with [settings]
  /// and hand it to [trackDirect] with the connection made.
  int get generation => _generation;

  /// Tracks [socket], a direct connection a client made with a connector of
  /// its own (`WebFetcher`'s, pinned to the address it checked) under the
  /// settings of [generation], as the connections made here are: a change of
  /// route ends it, so nothing keeps talking directly once the proxy is on
  /// (owner, 2026-11-26, "Proxy change" A; LLM-51 line 3). One made under
  /// settings that have since changed is ended at once and fails.
  Socket trackDirect(Socket socket, int generation) =>
      _track(socket, generation);

  Socket _track(Socket socket, int generation) {
    if (generation != _generation) {
      // Made under settings that have since changed: never used.
      socket.destroy();
      throw const SocketException('The network settings changed.');
    }
    _open.add(socket);
    socket.done
        .then<void>((_) {}, onError: (Object _) {})
        .whenComplete(() => _open.remove(socket));
    return socket;
  }

  /// The Test button: one HEAD request to [target] through [draft]'s proxy,
  /// whatever its bypass list or on/off switch say. Returns how long the
  /// answer took; throws what failed ([ProxyException] for the proxy,
  /// [ProxyUntrustedCertificateException] for a certificate this device
  /// doesn't trust coming back through it). [cancel] ends it at any step,
  /// its connection to the proxy closed: the page's Stop, an edit and
  /// leaving the page (SET-54 line 7).
  Future<Duration> test(
    ProxySettings draft, {
    Uri? target,
    SecurityContext? context,
    Duration timeout = const Duration(seconds: 15),
    TunnelAttempt? cancel,
  }) async {
    final to = target ?? testTarget;
    final proxy = draft.copyWith(enabled: true, bypass: '');
    final client = HttpClient(context: context)
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = timeout;
    // Set when the site's certificate, as it came through the proxy, isn't
    // one this device trusts: what a proxy that inspects https sends.
    var untrusted = false;
    client.connectionFactory = (uri, _, _) async {
      final attempt = TunnelAttempt();
      return ConnectionTask.fromSocket(
        openProxyTunnel(
          proxy,
          uri.host,
          portOf(uri),
          tls: uri.scheme == 'https',
          context: context,
          onBadCertificate: (_) {
            untrusted = true;
            return false;
          },
          opener: _opener,
          connectTimeout: proxyTimeout(timeout),
          attempt: attempt,
        ),
        attempt.cancel,
      );
    };
    // Closing the client ends the request at any step: a connection still
    // being made through the proxy is cancelled, one made is closed.
    cancel?.onCancel(() => client.close(force: true));
    final watch = Stopwatch()..start();
    try {
      final request = await client.openUrl('HEAD', to).timeout(timeout);
      request.followRedirects = false;
      final response = await request.close().timeout(timeout);
      await response.drain<void>().timeout(timeout);
      return watch.elapsed;
    } on Object catch (e) {
      if (untrusted) throw ProxyUntrustedCertificateException(e);
      rethrow;
    } finally {
      client.close(force: true);
    }
  }
}

/// Gives every `HttpClient` created in the app's isolate [NetworkProxy]'s
/// routing. `main` installs it as `HttpOverrides.global`.
class BuddyHttpOverrides extends HttpOverrides {
  BuddyHttpOverrides([NetworkProxy? proxy])
    : _proxy = proxy ?? NetworkProxy.instance;

  final NetworkProxy _proxy;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    _proxy.adopt(client, context);
    return client;
  }
}
