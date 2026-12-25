import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import '../../core/host_address.dart';
import '../../core/log.dart';
import '../../core/user_agent.dart';
import '../network/network_proxy.dart';
import '../network/proxy_tunnel.dart';
import 'page_encoding.dart';

/// What kind of failure a fetch hit. Only [unreachable] may be retried over
/// plain http; a certificate problem or anything unexpected fails closed.
enum WebFetchFailure {
  /// The address is refused (local network, bad scheme, credentials, …).
  refused,

  /// Nothing answered: DNS failed or the TCP connection could not be made.
  unreachable,

  /// The TLS certificate was rejected.
  certificate,

  /// The site answered, but not with something readable.
  response,

  /// The fetch ran past its deadline or download cap.
  limit,

  /// The fetch was cancelled.
  cancelled,

  /// The user's proxy (Settings › Network) couldn't make the connection;
  /// nothing then tries around it.
  proxy,
}

/// Why a fetch did not produce a page. The message is written for the model
/// (and Scribe's log), never for the user directly, so it never names the
/// user's proxy; [kind] is what code acts on.
class WebFetchException implements Exception {
  const WebFetchException(
    this.message, [
    this.kind = WebFetchFailure.response,
    this.proxy,
  ]);
  final String message;
  final WebFetchFailure kind;

  /// The user's proxy, when it is what failed: for the user's own notice
  /// (Scribe's Summarize names it, owner, 2026-11-27, SET-51.7 A), never
  /// for the model, which gets [message] alone (DATA-61).
  final ProxyException? proxy;

  @override
  String toString() => message;
}

/// Cancels an in-flight fetch: the connection is torn down at once, whether
/// it is resolving, connecting or streaming the body.
class WebFetchCancel {
  bool _cancelled = false;
  final _listeners = <void Function()>[];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final l in List.of(_listeners)) {
      l();
    }
    _listeners.clear();
  }

  void _onCancel(void Function() f) {
    if (_cancelled) {
      f();
    } else {
      _listeners.add(f);
    }
  }
}

/// A page as Markdown, possibly one chunk of a longer page.
class WebPage {
  const WebPage({
    required this.url,
    required this.title,
    required this.markdown,
    required this.totalChars,
    this.offset = 0,
  });

  /// The final URL after same-host redirects.
  final String url;
  final String title;

  /// This chunk of the page's Markdown.
  final String markdown;

  /// The whole page's length, so a caller can say "showing x–y of N".
  final int totalChars;
  final int offset;

  int get end => offset + markdown.length;
  bool get hasMore => end < totalChars;
}

/// A redirect to another host, handed back rather than followed, so every
/// site the model reaches is a visible tool call (design §6.1).
class WebRedirect {
  const WebRedirect(this.location);
  final String location;
}

/// Resolves a host to its addresses. Injected so tests run without DNS.
typedef HostResolver = Future<List<InternetAddress>> Function(String host);

/// Opens a TCP connection to an already-validated [address] for [host]. The
/// default is a real socket; tests substitute a local server.
typedef PinnedConnector =
    Future<ConnectionTask<Socket>> Function(
      InternetAddress address,
      int port,
      String host,
    );

/// Fetches a web page straight from its own site and converts it to Markdown,
/// the way coding agents' fetch tools do (design §6.1). Shared by the
/// `web_fetch` tool and Scribe's Summarize.
///
/// No third-party reader, proxy or cache is ever used. A page that needs
/// JavaScript to render returns whatever its HTML holds.
///
/// Every connection goes to an address that was resolved and checked for
/// THAT connection ([_connect]): the host is never resolved a second time by
/// the HTTP stack, so a DNS answer that changes between check and connect
/// (DNS rebinding) cannot steer a request onto the user's own network. Proxy
/// discovery is disabled for the same reason.
///
/// With the user's proxy on (Settings › Network), a host it doesn't bypass is
/// reached through it instead, by name: the proxy resolves it, so the page's
/// name never goes to this device's DNS (owner, 2026-11-26). Names that can
/// only mean the user's own network, and private addresses written as
/// numbers, are still refused first ([_checkName]).
class WebFetcher {
  /// [timeout] is the whole fetch's limit, [defaultTimeout] unless a test
  /// passes a shorter one (whole seconds: the failure messages name it).
  WebFetcher({
    HostResolver? resolve,
    PinnedConnector? connect,
    NetworkProxy? proxy,
    this.timeout = defaultTimeout,
  }) : _resolve = resolve ?? InternetAddress.lookup,
       _connector = connect ?? _socketConnect,
       _proxy = proxy ?? NetworkProxy.instance;

  final Duration timeout;

  final HostResolver _resolve;
  final PinnedConnector _connector;
  final NetworkProxy _proxy;

  static Future<ConnectionTask<Socket>> _socketConnect(
    InternetAddress address,
    int port,
    String host,
  ) => Socket.startConnect(address, port);

  /// A fresh client per fetch: its connections are pinned to this fetch's
  /// checked addresses, and closing it tears down every socket it opened.
  /// [onConnected] is told each time an https connection is made.
  HttpClient _client({void Function()? onConnected}) {
    final client = HttpClient()
      // An http page through the user's HTTP proxy goes in absolute form;
      // everything else is this fetcher's own connection ([_connect]).
      ..findProxy = ((uri) => _proxy.absoluteFormRoute(uri) ?? 'DIRECT')
      ..authenticateProxy = _proxy.authenticateProxy
      ..connectionTimeout = timeout
      ..autoUncompress = true
      ..userAgent = userAgent;
    client.connectionFactory = (uri, proxyHost, proxyPort) =>
        NetworkProxy.isRouteToken(proxyHost)
        ? _connectToProxy(uri, proxyHost!, proxyPort)
        : _connect(uri, onConnected: onConnected);
    return client;
  }

  /// A connection the user's proxy couldn't make, told without the proxy's
  /// address or anything it answered: the message goes to the model
  /// (DATA-61).
  static WebFetchException _proxyFailure(
    ProxyException e,
    WebFetchFailure kind,
  ) => WebFetchException(e.messageWithoutAddress, kind, e);

  /// A 407 to a request sent to the user's proxy in absolute form
  /// ([viaProxy]) is the proxy's refusal, whatever Proxy-Authenticate
  /// headers it carries: dart:io asks [NetworkProxy.authenticateProxy] only
  /// for a 407 with exactly one, and returns one with none or several as
  /// the response, which would read as the site's answer.
  void _checkProxyRefusal(int status, {required bool viaProxy}) {
    if (viaProxy && status == HttpStatus.proxyAuthenticationRequired) {
      throw _proxyFailure(_proxy.credentialsRefusal(), WebFetchFailure.proxy);
    }
  }

  /// The user's HTTP proxy, for an http page sent to it in absolute form:
  /// the name-level refusals first, as for a tunnel.
  Future<ConnectionTask<Socket>> _connectToProxy(
    Uri uri,
    String proxyHost,
    int? proxyPort,
  ) async {
    _checkName(uri);
    final task = await _proxy.connect(
      uri,
      proxyHost,
      proxyPort,
      timeout: timeout,
    );
    return ConnectionTask.fromSocket(
      task.socket.catchError(
        (Object e) =>
            throw _proxyFailure(e as ProxyException, WebFetchFailure.proxy),
        test: (e) => e is ProxyException,
      ),
      task.cancel,
    );
  }

  /// Resolves [uri]'s host, refuses any private address, and connects to the
  /// first allowed one. For https the TLS handshake (certificate checked
  /// against the host name, not the IP) is done by the client on top, and
  /// [onConnected] told once it is made.
  Future<ConnectionTask<Socket>> _connect(
    Uri uri, {
    void Function()? onConnected,
  }) async {
    final port = uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
    await _proxy.ready;
    final generation = _proxy.generation;
    final proxy = _proxy.settings;
    if (proxy.enabled && !proxy.goesDirect(uri.host)) {
      _checkName(uri);
      final attempt = TunnelAttempt();
      final tls = uri.scheme == 'https';
      final socket = _proxy
          .tunnel(
            proxy,
            uri.host,
            port,
            tls: tls,
            timeout: timeout,
            attempt: attempt,
          )
          .then((s) {
            if (tls) onConnected?.call();
            return s;
          })
          .catchError(
            (Object e) => throw _proxyFailure(
              e as ProxyException,
              // The proxy answered but couldn't reach the site (an http-only
              // site asked for https, say): as unreachable as a refused
              // connection, so plain http is tried, through the proxy too.
              e.kind == ProxyFailureKind.refused
                  ? WebFetchFailure.unreachable
                  : WebFetchFailure.proxy,
            ),
            test: (e) => e is ProxyException,
          );
      return ConnectionTask.fromSocket(socket, attempt.cancel);
    }
    final address = await _checkHost(uri);
    try {
      final task = await _connector(address, port, uri.host);
      final tls = uri.scheme == 'https';
      return ConnectionTask.fromSocket(
        task.socket.then((s) async {
          final socket = tls ? await SecureSocket.secure(s, host: uri.host) : s;
          // A change of route ends it as it ends the proxy's own
          // connections; one made under settings since changed fails.
          final tracked = _proxy.trackDirect(socket, generation);
          if (tls) onConnected?.call();
          return tracked;
        }),
        task.cancel,
      );
    } on SocketException {
      throw const WebFetchException(
        'Could not connect to the site.',
        WebFetchFailure.unreachable,
      );
    }
  }

  /// The most text one `web_fetch` call returns (Claude Code's figure),
  /// whatever the model's context window. A longer page comes in parts; a part
  /// too big for the model's window ends the reply with the context-limit error.
  static const maxChunkChars = 100000;
  static const maxDownloadBytes = 5 * 1024 * 1024;
  static const defaultTimeout = Duration(seconds: 30);

  /// How long an http address's https connection may take before the address
  /// is tried over http as well, the https attempt going on: a firewall that
  /// drops packets never refuses a connection, so a site with no https would
  /// otherwise fail at the deadline (LLM-47 line 1).
  static const httpsConnectBudget = Duration(seconds: 5);
  static const maxRedirects = 5;

  /// The shared agent that names no app ([neutralUserAgent]).
  static const userAgent = neutralUserAgent;

  static const _textTypes = [
    'text/html',
    'application/xhtml+xml',
    'text/plain',
    'text/markdown',
    'text/x-markdown',
    'application/json',
    'application/xml',
    'text/xml',
    'application/rss+xml',
    'application/atom+xml',
  ];

  /// Fetches [rawUrl] and returns [offset]..[offset]+[chunkChars] of its
  /// Markdown, or a [WebRedirect] when the site sends the request to another
  /// host. Throws [WebFetchException] for anything it refuses or cannot read.
  ///
  /// The whole fetch — resolution, connection, redirects, body, and decoding
  /// and converting the page ([_readPage]) — runs under one [timeout]
  /// deadline, and [cancel] stops it at any point.
  ///
  /// An http address is tried as https first ([_httpsFirst]) unless it names
  /// a port of its own (`http://host:8080/`): that port was chosen for the
  /// server's plain http, where an https handshake only fails, so the
  /// address is fetched as given (LLM-50). Port 80 written out is no port of
  /// its own: [Uri] drops it.
  Future<Object> fetch(
    String rawUrl, {
    int offset = 0,
    int chunkChars = 24000,
    WebFetchCancel? cancel,
  }) async {
    final requested = _parse(rawUrl);
    final deadline = DateTime.now().add(timeout);
    if (requested.scheme == 'http' && !requested.hasPort) {
      return _httpsFirst(
        requested,
        offset: offset,
        chunkChars: chunkChars,
        deadline: deadline,
        cancel: cancel,
      );
    }
    return _fetch(
      requested,
      offset: offset,
      chunkChars: chunkChars,
      deadline: deadline,
      cancel: cancel,
    );
  }

  /// Fetches the http address [uri] as https first; only a site that cannot
  /// be REACHED there (no listener, connection refused) is fetched over plain
  /// http, so http-only sites still work. A certificate failure or anything
  /// unexpected fails closed: that is not "https is unavailable".
  ///
  /// An https connection not made in [httpsConnectBudget] (a firewall that
  /// drops packets) has http tried as well, the https attempt going on: the
  /// first to read the page is taken. Then the fetch fails once both have
  /// failed, with http's failure when https was never reached, or at the
  /// deadline (LLM-47 line 1).
  Future<Object> _httpsFirst(
    Uri uri, {
    required int offset,
    required int chunkChars,
    required DateTime deadline,
    WebFetchCancel? cancel,
  }) async {
    _Attempt attempt(
      Uri uri,
      WebFetchCancel own, {
      void Function()? onConnected,
    }) {
      cancel?._onCancel(own.cancel);
      return _Attempt(
        _fetch(
          uri,
          offset: offset,
          chunkChars: chunkChars,
          deadline: deadline,
          cancel: own,
          onConnected: onConnected,
        ),
      );
    }

    final connected = Completer<void>();
    final httpsCancel = WebFetchCancel();
    final https = attempt(
      uri.replace(scheme: 'https'),
      httpsCancel,
      onConnected: () {
        if (!connected.isCompleted) connected.complete();
      },
    );
    final budget = Completer<void>();
    final timer = Timer(httpsConnectBudget, budget.complete);
    try {
      await Future.any([https.done, connected.future, budget.future]);
    } finally {
      timer.cancel();
    }
    if (!https.ended && !connected.isCompleted) {
      final httpCancel = WebFetchCancel();
      final http = attempt(uri, httpCancel);
      try {
        while (true) {
          if (https.result case final page?) return page;
          if (https.ended && !https.unavailable(connected.isCompleted)) {
            https.rethrowError();
          }
          if (http.result case final page?) return page;
          if (https.ended && http.ended) http.rethrowError();
          await Future.any([
            if (!https.ended) https.done,
            if (!http.ended) http.done,
          ]);
        }
      } finally {
        // The other attempt's sockets are torn down.
        httpsCancel.cancel();
        httpCancel.cancel();
      }
    }
    await https.done;
    if (https.result case final page?) return page;
    if (https.error case WebFetchException(kind: WebFetchFailure.unreachable)) {
      return _fetch(
        uri,
        offset: offset,
        chunkChars: chunkChars,
        deadline: deadline,
        cancel: cancel,
      );
    }
    https.rethrowError();
  }

  /// Fetches a page and returns its whole text (title + Markdown), for
  /// Scribe. Redirects to another host are followed here, since the user
  /// asked for that page, but each hop still passes the address rules.
  Future<WebPage> fetchPage(
    String rawUrl, {
    int maxChars = maxChunkChars,
    WebFetchCancel? cancel,
  }) async {
    var url = rawUrl;
    for (var hop = 0; hop <= maxRedirects; hop++) {
      final result = await fetch(url, chunkChars: maxChars, cancel: cancel);
      if (result is WebPage) return result;
      url = (result as WebRedirect).location;
    }
    throw const WebFetchException('Too many redirects.');
  }

  /// Explicitly approved markdown images use the same pinned public-address
  /// transport as pages, including every redirect, but never the text decoder.
  Future<Uint8List> fetchImage(String rawUrl) async {
    var current = _parse(rawUrl);
    final deadline = DateTime.now().add(timeout);
    final client = _client();
    try {
      for (var hop = 0; hop <= maxRedirects; hop++) {
        final viaProxy = _proxy.absoluteFormRoute(current) != null;
        final HttpClientResponse response;
        try {
          final request = await client
              .getUrl(current)
              .timeout(_remaining(deadline));
          request.followRedirects = false;
          response = await request.close().timeout(_remaining(deadline));
        } on ProxyException catch (e) {
          // The proxy refused the request's credentials (a 407).
          throw _proxyFailure(e, WebFetchFailure.proxy);
        }
        _checkProxyRefusal(response.statusCode, viaProxy: viaProxy);
        if (response.statusCode >= 300 && response.statusCode < 400) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          if (location == null) {
            throw const WebFetchException('Missing redirect.');
          }
          final next = _checkUri(_resolveSafely(current, location));
          if (current.scheme == 'https' && next.scheme != 'https') {
            throw const WebFetchException(
              'Insecure redirect.',
              WebFetchFailure.refused,
            );
          }
          current = next;
          continue;
        }
        if (response.statusCode != 200) {
          throw WebFetchException(
            'The site answered HTTP ${response.statusCode}.',
          );
        }
        if (!(response.headers.contentType?.mimeType.startsWith('image/') ??
            false)) {
          throw const WebFetchException('This is not an image.');
        }
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response.timeout(_remaining(deadline))) {
          if (bytes.length + chunk.length > maxDownloadBytes) {
            throw const WebFetchException(
              'Image too large.',
              WebFetchFailure.limit,
            );
          }
          bytes.add(chunk);
          _remaining(deadline);
        }
        return bytes.takeBytes();
      }
      throw const WebFetchException('Too many redirects.');
    } finally {
      client.close(force: true);
    }
  }

  /// Every URL a fetch will connect to, the first and each redirect target,
  /// passes this: web scheme, a host, and no credentials (the HTTP stack
  /// turns `user:pass@` into an Authorization header).
  Uri _checkUri(Uri? uri) {
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw _invalidAddress;
    }
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      throw const WebFetchException(
        'Only http and https addresses can be read.',
        WebFetchFailure.refused,
      );
    }
    if (uri.userInfo.isNotEmpty) {
      throw const WebFetchException(
        'Addresses with a username cannot be read.',
        WebFetchFailure.refused,
      );
    }
    // From here on the address rules, the connection and the user's proxy
    // all see one host, so a proxy can't read the text as a host Buddy never
    // checked (LLM-53): a name without its final dot (`router.` is
    // `router`, `printer.local.` is `printer.local`), and a host written as
    // numbers in another form (`127.1`, `0x7f.0.0.1`) as the address it
    // writes, in its usual form. A name with an empty label (`.router`,
    // `printer.local..`) names nothing.
    var host = uri.host;
    if (!host.contains(':')) {
      if (host.endsWith('.')) host = host.substring(0, host.length - 1);
      if (host.split('.').any((label) => label.isEmpty)) {
        throw _invalidAddress;
      }
    }
    final InternetAddress? numbers;
    try {
      numbers = addressWrittenAsNumbers(host);
    } on FormatException {
      throw _invalidAddress;
    }
    final checked = numbers?.address ?? host;
    return checked == uri.host ? uri : uri.replace(host: checked);
  }

  static const _invalidAddress = WebFetchException(
    'Not a valid web address.',
    WebFetchFailure.refused,
  );

  /// The IPv4 address a host whose last label is a number writes, as the
  /// resolver reads it ([ipv4WrittenAsNumbers]); null for a name or an IPv6
  /// address, a [FormatException] for a number that writes no address.
  static InternetAddress? addressWrittenAsNumbers(String host) =>
      ipv4WrittenAsNumbers(host);

  Uri _parse(String raw) => _checkUri(Uri.tryParse(raw.trim()));

  /// Time left before [deadline]; throws once it has passed.
  Duration _remaining(DateTime deadline) {
    final left = deadline.difference(DateTime.now());
    if (left <= Duration.zero) {
      throw _noAnswer;
    }
    return left;
  }

  Future<Object> _fetch(
    Uri uri, {
    required int offset,
    required int chunkChars,
    required DateTime deadline,
    WebFetchCancel? cancel,
    void Function()? onConnected,
  }) async {
    final client = _client(onConnected: onConnected);
    // Cancelling, or leaving this fetch for any reason, closes every socket
    // the client opened: a refused, oversized or abandoned response is cut
    // off rather than read to the end.
    cancel?._onCancel(() => client.close(force: true));
    try {
      var current = uri;
      for (var hop = 0; hop <= maxRedirects; hop++) {
        if (cancel?.isCancelled ?? false) throw _cancelled;
        final viaProxy = _proxy.absoluteFormRoute(current) != null;
        final HttpClientResponse resp;
        try {
          final req = await client
              .getUrl(current)
              .timeout(_remaining(deadline));
          req
            ..followRedirects = false
            ..headers.set(
              HttpHeaders.acceptHeader,
              'text/html,application/xhtml+xml,text/plain,text/markdown;'
              'q=0.9,*/*;q=0.5',
            );
          resp = await req.close().timeout(_remaining(deadline));
        } on WebFetchException {
          rethrow;
        } on ProxyException catch (e) {
          // The proxy refused the request's credentials (a 407).
          throw _proxyFailure(e, WebFetchFailure.proxy);
        } on HandshakeException {
          throw const WebFetchException(
            "The site's security certificate was rejected.",
            WebFetchFailure.certificate,
          );
        } on TimeoutException {
          throw _noAnswer;
        } on SocketException {
          if (cancel?.isCancelled ?? false) throw _cancelled;
          throw const WebFetchException(
            'Could not connect to the site.',
            WebFetchFailure.unreachable,
          );
        } on HttpException {
          if (cancel?.isCancelled ?? false) throw _cancelled;
          throw const WebFetchException(
            'The site sent an invalid response.',
            WebFetchFailure.response,
          );
        }
        final status = resp.statusCode;
        _checkProxyRefusal(status, viaProxy: viaProxy);
        if (status >= 300 && status < 400) {
          final location = resp.headers.value(HttpHeaders.locationHeader);
          if (location == null || location.isEmpty) {
            throw WebFetchException('Redirect ($status) without a location.');
          }
          final next = _checkUri(_resolveSafely(current, location));
          // Never from https down to plain http, even on the same host.
          if (current.scheme == 'https' && next.scheme == 'http') {
            throw const WebFetchException(
              'The site redirected to an insecure (http) address.',
              WebFetchFailure.refused,
            );
          }
          if (next.host.toLowerCase() != current.host.toLowerCase()) {
            return WebRedirect(next.toString());
          }
          current = next;
          continue;
        }
        if (status >= 400) {
          throw WebFetchException('The site answered HTTP $status.');
        }
        final mime = (resp.headers.contentType?.mimeType ?? '').toLowerCase();
        if (mime.isNotEmpty && !_textTypes.contains(mime)) {
          throw WebFetchException(
            'This is not a text page ($mime); only web pages and text can be '
            'read.',
          );
        }
        final page = await _readPage(
          await _readCapped(resp, deadline, cancel),
          charset: resp.headers.contentType?.charset,
          mime: mime,
          url: current,
          deadline: deadline,
          cancel: cancel,
        );
        return _chunk(current, page.title, page.markdown, offset, chunkChars);
      }
      throw const WebFetchException('Too many redirects.');
    } finally {
      client.close(force: true);
    }
  }

  static const _cancelled = WebFetchException(
    'Cancelled.',
    WebFetchFailure.cancelled,
  );

  WebFetchException get _tooSlow => WebFetchException(
    'The page took longer than ${timeout.inSeconds} seconds to read.',
    WebFetchFailure.limit,
  );

  WebFetchException get _noAnswer => WebFetchException(
    'The site did not answer in ${timeout.inSeconds} seconds.',
    WebFetchFailure.limit,
  );

  /// Decodes the body and converts it to Markdown in an isolate of its own,
  /// under the fetch's [deadline] and [cancel], whichever comes first killing
  /// it. package:html takes time that grows with the square of a page's
  /// nesting: a few hundred bytes gzipped can take it minutes (LLM-27), and
  /// on this isolate no frame would be drawn and no Stop seen until it ended.
  /// `Isolate.run`'s isolate could not be killed, and would go on using a
  /// core for as long.
  Future<({String title, String markdown})> _readPage(
    Uint8List bytes, {
    required String? charset,
    required String mime,
    required Uri url,
    required DateTime deadline,
    WebFetchCancel? cancel,
  }) async {
    if (cancel?.isCancelled ?? false) throw _cancelled;
    final left = deadline.difference(DateTime.now());
    if (left <= Duration.zero) throw _tooSlow;
    final done = Completer<Object?>();
    final port = RawReceivePort((Object? message) {
      if (!done.isCompleted) done.complete(message);
    });
    Isolate? isolate;
    void stop(WebFetchException reason) {
      isolate?.kill(priority: Isolate.immediate);
      if (!done.isCompleted) done.complete(reason);
    }

    final timer = Timer(left, () => stop(_tooSlow));
    cancel?._onCancel(() => stop(_cancelled));
    try {
      isolate = await Isolate.spawn(
        _readPageInIsolate,
        (
          reply: port.sendPort,
          bytes: bytes,
          charset: charset,
          mime: mime,
          url: url,
        ),
        // An isolate that ends without an answer (out of memory) sends null.
        onExit: port.sendPort,
        debugName: 'web page',
      );
      // Stopped while it started.
      if (done.isCompleted) isolate.kill(priority: Isolate.immediate);
      final result = await done.future;
      if (result is ({String title, String markdown})) return result;
      if (result is WebFetchException) throw result;
      if (result is _PageFailure) {
        final error = RemoteError(result.error, result.stack);
        if (!result.decoding) {
          Error.throwWithStackTrace(error, error.stackTrace);
        }
        AppLog.error(
          'web_fetch',
          'page decoding failed',
          error,
          error.stackTrace,
        );
        throw const WebFetchException(
          'Could not decode the page.',
          WebFetchFailure.response,
        );
      }
      throw const WebFetchException(
        'Could not read the page.',
        WebFetchFailure.response,
      );
    } finally {
      timer.cancel();
      port.close();
    }
  }

  /// A redirect target relative to [base]; a malformed one is refused rather
  /// than thrown as a raw parsing error.
  Uri? _resolveSafely(Uri base, String location) {
    try {
      return base.resolve(location);
    } on FormatException {
      return null;
    }
  }

  WebPage _chunk(
    Uri url,
    String title,
    String markdown,
    int offset,
    int chunkChars,
  ) {
    final total = markdown.length;
    var start = offset.clamp(0, total);
    bool splitsPair(int index) =>
        index > 0 &&
        index < total &&
        markdown.codeUnitAt(index - 1) >= 0xd800 &&
        markdown.codeUnitAt(index - 1) <= 0xdbff &&
        markdown.codeUnitAt(index) >= 0xdc00 &&
        markdown.codeUnitAt(index) <= 0xdfff;
    if (splitsPair(start)) start--;
    var end = (start + chunkChars).clamp(start, total);
    if (splitsPair(end)) {
      end--;
      if (end == start && chunkChars > 0) end += 2;
    }
    return WebPage(
      url: url.toString(),
      title: title,
      markdown: markdown.substring(start, end),
      totalChars: total,
      offset: start,
    );
  }

  /// Reads the body under the size cap and the fetch's deadline. A chunk that
  /// would cross the cap stops the read before it is kept; the caller's
  /// `finally` then closes the connection, so the rest is never downloaded.
  Future<Uint8List> _readCapped(
    HttpClientResponse resp,
    DateTime deadline,
    WebFetchCancel? cancel,
  ) async {
    final bytes = BytesBuilder(copy: false);
    try {
      await for (final chunk in resp.timeout(_remaining(deadline))) {
        if (cancel?.isCancelled ?? false) throw _cancelled;
        if (bytes.length + chunk.length > maxDownloadBytes) {
          throw const WebFetchException(
            'The page is larger than 5 MB.',
            WebFetchFailure.limit,
          );
        }
        bytes.add(chunk);
        _remaining(deadline);
      }
    } on TimeoutException {
      throw _noAnswer;
    } on HttpException {
      if (cancel?.isCancelled ?? false) throw _cancelled;
      throw const WebFetchException(
        'The site sent an invalid response.',
        WebFetchFailure.response,
      );
    } on SocketException {
      if (cancel?.isCancelled ?? false) throw _cancelled;
      throw const WebFetchException(
        'The connection to the site dropped.',
        WebFetchFailure.response,
      );
    }
    return bytes.takeBytes();
  }

  /// Resolves [uri]'s host and returns an address to connect to, refusing
  /// hosts that point back at the user's own machine or network. Called for
  /// EVERY connection (the first and each redirect), and the connection is
  /// then made to exactly the address returned: there is no second lookup.
  Future<InternetAddress> _checkHost(Uri uri) async {
    final literal = _checkName(uri);
    final host = uri.host.toLowerCase();
    final List<InternetAddress> addresses;
    if (literal != null) {
      addresses = [literal];
    } else {
      try {
        addresses = await _resolve(host).timeout(timeout);
      } on SocketException {
        throw const WebFetchException(
          'Could not find the site.',
          WebFetchFailure.unreachable,
        );
      } on TimeoutException {
        throw const WebFetchException(
          'Could not find the site in time.',
          WebFetchFailure.limit,
        );
      }
    }
    if (addresses.isEmpty) {
      throw const WebFetchException(
        'Could not find the site.',
        WebFetchFailure.unreachable,
      );
    }
    // Refuse if ANY answer is private: a host that resolves to both a public
    // and a private address is not one to trust with either.
    for (final a in addresses) {
      if (isPrivateAddress(a)) {
        throw const WebFetchException(
          'Addresses on the local network cannot be read.',
          WebFetchFailure.refused,
        );
      }
    }
    return addresses.first;
  }

  /// The refusals a host's name or number allows without a DNS lookup:
  /// `localhost`, a single-label name, the names reserved for private
  /// networks (`.local`, `.internal`, `.home.arpa`) and a private address
  /// written as one (in its usual form and without a final dot: [_checkUri]
  /// has rewritten any other). Returns the address when the host is one.
  InternetAddress? _checkName(Uri uri) {
    final host = uri.host.toLowerCase();
    if (host == 'localhost' || host.endsWith('.localhost')) {
      throw const WebFetchException(
        'Local addresses cannot be read.',
        WebFetchFailure.refused,
      );
    }
    final literal = InternetAddress.tryParse(
      host.replaceAll(RegExp(r'[\[\]]'), ''),
    );
    if (literal == null &&
        (!host.contains('.') ||
            host.endsWith('.local') ||
            host.endsWith('.internal') ||
            host.endsWith('.home.arpa'))) {
      throw const WebFetchException(
        'Addresses on the local network cannot be read.',
        WebFetchFailure.refused,
      );
    }
    if (literal != null && isPrivateAddress(literal)) {
      throw const WebFetchException(
        'Addresses on the local network cannot be read.',
        WebFetchFailure.refused,
      );
    }
    return literal;
  }

  /// Loopback, private, link-local, unique-local, unspecified and
  /// carrier-grade NAT ranges, in both IP versions.
  static bool isPrivateAddress(InternetAddress a) {
    if (a.isLoopback || a.isLinkLocal || a.isMulticast) return true;
    final b = a.rawAddress;
    if (a.type == InternetAddressType.IPv4) {
      return b[0] == 0 ||
          b[0] == 10 ||
          (b[0] == 100 && b[1] >= 64 && b[1] <= 127) ||
          (b[0] == 169 && b[1] == 254) ||
          (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
          (b[0] == 192 && b[1] == 168);
    }
    // IPv6: unspecified, unique-local fc00::/7, link-local fe80::/10, and
    // IPv4-mapped addresses checked as IPv4.
    if (b.every((x) => x == 0)) return true;
    if ((b[0] & 0xfe) == 0xfc) return true;
    if (b[0] == 0xfe && (b[1] & 0xc0) == 0x80) return true;
    final mapped =
        b.sublist(0, 10).every((x) => x == 0) && b[10] == 0xff && b[11] == 0xff;
    if (mapped) {
      return isPrivateAddress(
        InternetAddress.fromRawAddress(b.sublist(12, 16)),
      );
    }
    return false;
  }
}

/// What a fetch hands the isolate that reads its page ([WebFetcher._readPage]):
/// the body as downloaded, the content type's charset and MIME type, and the
/// page's address.
typedef _PageJob = ({
  SendPort reply,
  Uint8List bytes,
  String? charset,
  String mime,
  Uri url,
});

/// An error the page's isolate caught, as text: in [decoding] the page, or in
/// converting it.
class _PageFailure {
  const _PageFailure(this.error, this.stack, {required this.decoding});
  final String error;
  final String stack;
  final bool decoding;
}

/// The page's isolate: decodes and converts [job]'s body and sends back the
/// page's title and Markdown, the [WebFetchException] it fails with, or a
/// [_PageFailure].
void _readPageInIsolate(_PageJob job) {
  Isolate.exit(job.reply, _pageResult(job));
}

Object _pageResult(_PageJob job) {
  final String body;
  try {
    body = _decodePage(job.bytes, job.charset, job.mime);
  } on FormatException catch (error) {
    return WebFetchException(error.message, WebFetchFailure.response);
  } catch (error, stack) {
    return _PageFailure('$error', '$stack', decoding: true);
  }
  try {
    final mime = job.mime;
    if (mime.isNotEmpty && !mime.contains('html')) {
      return (title: job.url.toString(), markdown: body.trim());
    }
    return _fromHtml(body, job.url);
  } catch (error, stack) {
    return _PageFailure('$error', '$stack', decoding: false);
  }
}

/// The body as text. As in the HTML Standard, a header label that names no
/// encoding is ignored for what the page's first bytes say
/// (prescanPageEncoding): a meta, or an XML declaration (which for an XML
/// [mime] outranks a meta), where UTF-16 or UTF-32 means UTF-8, and a meta's
/// x-user-defined windows-1252. Without either it is still refused unless the
/// bytes are UTF-8. A byte order mark outranks them all (decodePageBytes).
String _decodePage(Uint8List bytes, String? charset, String mime) {
  final header = charset != null && namesPageEncoding(charset) ? charset : null;
  final xml =
      mime == 'text/xml' || mime == 'application/xml' || mime.endsWith('+xml');
  final declared =
      header ?? prescanPageEncoding(bytes, xml: xml) ?? charset ?? 'utf-8';
  return decodePageBytes(bytes, declared);
}

// ---- HTML → Markdown ---------------------------------------------------------
//
// Nothing here recurses over the page: a page can nest elements thousands
// deep, past what the stack of the isolate that reads it holds, which is
// smaller than the UI isolate's (LLM-27). Where package:html recurses
// (querySelector, Element.text, clone), its iterative equivalents below walk
// the same nodes in the same order.

/// The tags dropped before conversion, with everything inside them. A form
/// keeps its other content, as ASP.NET and SharePoint pages wrap their whole
/// body in one (LLM-36): its controls go, a datalist (never drawn) too, but
/// a textarea's text, which the page shows, stays. A `<header>` or
/// `<footer>` goes only when it is the page's ([_fromHtml]).
const _droppedTags = {
  'script',
  'style',
  'noscript',
  'template',
  'svg',
  'nav',
  'aside',
  'button',
  'iframe',
  'select',
  'input',
  'datalist',
};

/// The dropped controls that leave a space in their place, so the labels
/// beside them don't run together.
const _spacedControls = {'button', 'input', 'select'};

/// Elements whose `<header>` and `<footer>` are their own, not the page's
/// (as HTML-AAM maps them: no banner or contentinfo in one), so they are
/// kept: an article's title and byline, a section's notes (LLM-36).
const _sectioningTags = {'article', 'aside', 'main', 'nav', 'section'};
const _sectioningRoles = {
  'article',
  'complementary',
  'main',
  'navigation',
  'region',
};

/// Drops [_droppedTags] and the page's own header and footer, then converts
/// the page's content: its `<main>` elements (else its `role=main` ones)
/// that aren't hidden ([_mains]), else its one article when it has only one
/// (not counting articles inside it, a post's comments) and that article
/// holds over half the body's text ([_onlyArticle]), else its only `<main>`
/// when only a wrapper around it is hidden and no article lies outside it
/// (REG-276 line 15), else the body.
/// Several articles, as a blog's index or a thread's comments, are all the
/// page's content (LLM-36).
({String title, String markdown}) _fromHtml(String html, Uri base) {
  final doc = html_parser.parse(html);
  final title = _title(doc, base.toString());
  // Each element with whether a sectioning element holds it; a dropped
  // element's own are not visited.
  final dropped = <dom.Element>[];
  final pending = [for (final el in doc.children.reversed) (el, false)];
  while (pending.isNotEmpty) {
    final (el, inSection) = pending.removeLast();
    final tag = el.localName;
    if (_droppedTags.contains(tag) ||
        (!inSection && (tag == 'header' || tag == 'footer'))) {
      dropped.add(el);
      continue;
    }
    final section =
        inSection ||
        _sectioningTags.contains(tag) ||
        _sectioningRoles.contains(el.attributes['role']);
    for (final c in el.children.reversed) {
      pending.add((c, section));
    }
  }
  for (final el in dropped) {
    if (_spacedControls.contains(el.localName)) {
      el.replaceWith(dom.Text(' '));
    } else {
      el.remove();
    }
  }
  final body = doc.body;
  final mains = _mains(doc, (el) => el.localName == 'main');
  final roots = mains.isNotEmpty
      ? mains
      : _mains(doc, (el) => el.attributes['role'] == 'main');
  if (roots.isEmpty) {
    final article = body == null ? null : _onlyArticle(body);
    if (article != null) roots.add(article);
  }
  // None shown, and no one article holds the page: its only <main>, not
  // hidden itself, is its content all the same. A wrapper hidden until the
  // page's script runs (a single page app's root) says no more than a
  // hidden <body> does about which main is the content (REG-276 line 15).
  // Articles outside it (a comment beside a post, a blog's index) are the
  // page's content, as LLM-36 reads them: the body.
  // Found by walking the page, as everything here is: package:html's
  // getElementsByTagName recurses once a level (REG-309 line 2).
  if (roots.isEmpty) {
    final only = [
      for (final el in _descendants(doc))
        if (el.localName == 'main') el,
    ];
    if (only.length == 1 &&
        !_markedHidden(only.single) &&
        !_descendants(
          doc,
        ).any((a) => a.localName == 'article' && !_within(a, only.single))) {
      roots.add(only.single);
    }
  }
  if (roots.isEmpty && body != null) roots.add(body);
  if (roots.isEmpty) return (title: title, markdown: '');
  return (title: title, markdown: _MarkdownWriter.convert(roots, base));
}

/// The elements inside [doc] that [isMain] accepts, in document order,
/// leaving out those marked `hidden` (not `until-found`) or inside such an
/// element, and those inside another one taken. HTML lets a page hold
/// several `<main>`s when all but one are hidden, as a single-page app's
/// other views, and pages hold several shown ones: a hidden one first read
/// alone dropped the page's content, a second shown one was lost (LLM-38).
/// The text marked hidden inside a taken one still reads (LLM-37 line 4).
/// `hidden` on `<html>` or `<body>` is not counted: pages hide their whole
/// body until their script has run, which says nothing about which main
/// is the content.
List<dom.Element> _mains(dom.Document doc, bool Function(dom.Element) isMain) {
  final found = <dom.Element>[];
  final pending = doc.children.reversed.toList();
  while (pending.isNotEmpty) {
    final el = pending.removeLast();
    if (_hidden(el)) continue;
    if (isMain(el)) {
      found.add(el);
    } else {
      pending.addAll(el.children.reversed);
    }
  }
  return found;
}

/// Whether [el] is marked `hidden` (not `until-found`, which a search
/// shows), so neither it nor what it holds is the page's content to pick
/// ([_mains], [_onlyArticle]); `hidden` on `<html>` or `<body>` is not
/// counted.
bool _hidden(dom.Element el) =>
    _markedHidden(el) && el.localName != 'html' && el.localName != 'body';

/// Whether [el] is [root] or inside it.
bool _within(dom.Element el, dom.Element root) {
  for (dom.Node? n = el; n != null; n = n.parentNode) {
    if (identical(n, root)) return true;
  }
  return false;
}

/// Whether [el] is marked `hidden` (not `until-found`, which a find shows).
bool _markedHidden(dom.Element el) {
  final hidden = el.attributes['hidden'];
  return hidden != null && hidden.toLowerCase() != 'until-found';
}

/// The article inside [body] when it holds just one, not counting the
/// articles inside it or hidden ones (LLM-40 line 1), and that one holds
/// over half the body's text (as counted by [_letters]); null otherwise. A
/// page's one article that holds little of it is a related card or a comment
/// beside the content, which read alone dropped the content (LLM-36).
dom.Element? _onlyArticle(dom.Element body) {
  dom.Element? found;
  final pending = body.children.toList();
  while (pending.isNotEmpty) {
    final el = pending.removeLast();
    if (_hidden(el)) continue;
    if (el.localName == 'article') {
      if (found != null) return null;
      found = el;
    } else {
      pending.addAll(el.children);
    }
  }
  if (found == null) return null;
  return 2 * _letters(found) > _letters(body) ? found : null;
}

/// The characters of [node]'s text other than whitespace.
int _letters(dom.Node node) =>
    _textOf(node).replaceAll(RegExp(r'\s+'), '').length;

String _title(dom.Document doc, String fallback) {
  final og = _first(
    doc,
    (el) => el.localName == 'meta' && el.attributes['property'] == 'og:title',
  )?.attributes['content']?.trim();
  if (og != null && og.isNotEmpty) return og;
  final title = _first(doc, (el) => el.localName == 'title');
  final t = title == null ? null : _textOf(title).trim();
  return t != null && t.isNotEmpty ? t : fallback;
}

/// The elements inside [root], in document order, as `querySelectorAll`
/// visits them.
Iterable<dom.Element> _descendants(dom.Node root) sync* {
  final pending = root.children.reversed.toList();
  while (pending.isNotEmpty) {
    final el = pending.removeLast();
    yield el;
    pending.addAll(el.children.reversed);
  }
}

/// The first element inside [root] that [test] accepts, as `querySelector`
/// finds it.
dom.Element? _first(dom.Node root, bool Function(dom.Element) test) {
  for (final el in _descendants(root)) {
    if (test(el)) return el;
  }
  return null;
}

/// [node]'s text, its Text nodes' data in document order, as
/// `Element.text` gives it; with [breaks], a line break for each `<br>`, as
/// a browser shows it in a `<pre>`.
String _textOf(dom.Node node, {bool breaks = false}) {
  final out = StringBuffer();
  final pending = <dom.Node>[node];
  while (pending.isNotEmpty) {
    final n = pending.removeLast();
    if (n is dom.Text) {
      out.write(n.data);
    } else if (breaks && n is dom.Element && n.localName == 'br') {
      out.write('\n');
    } else {
      pending.addAll(n.nodes.reversed);
    }
  }
  return out.toString();
}

/// A small HTML-to-Markdown converter: headings, paragraphs, lists, links,
/// images, emphasis, code and tables. Enough for a model to read a page's
/// structure; anything unknown contributes its text.
///
/// The walk keeps its own stack of steps rather than recursing: [_node] does
/// what comes before an element's children at once, and leaves the children
/// and what comes after them as steps, run last in first out, so they run in
/// the order a recursive walk would run them. A blockquote and each list item
/// are written by a writer of their own, whose steps share the stack, up to
/// [_maxDepth] levels; deeper ones are written flat, so the Markdown stays
/// linear in the page (LLM-29.1).
class _MarkdownWriter {
  _MarkdownWriter(this.base, this._steps, [this._depth = 0]);
  final Uri base;
  final List<void Function()> _steps;

  /// The list items and blockquotes this writer sits in.
  final int _depth;
  final _blocks = <String>[];
  final _inline = StringBuffer();

  /// Past this many levels, a list or blockquote is written into the writer
  /// it sits in: no further indent or `>`, its items' markers and quotes'
  /// `>` before their first text. Each level indents every line under it
  /// once, so without a cap a page n levels deep reads as about n² spaces.
  static const _maxDepth = 16;

  /// Markers of flat items and quotes ([_maxDepth]) not yet written: they
  /// lead the next block.
  final _pending = <String Function()>[];

  /// [roots] as Markdown, one after another.
  static String convert(List<dom.Node> roots, Uri base) {
    _markPres(roots);
    final steps = <void Function()>[];
    final out = _MarkdownWriter(base, steps).._nodes(roots);
    while (steps.isNotEmpty) {
      steps.removeLast()();
    }
    return out.result();
  }

  /// The elements a `<pre>` sits in, set by [_markPres] before the page is
  /// written.
  static final _holdsPre = Expando<bool>('holds a pre');

  /// Marks each element in [roots] that a `<pre>` sits in ([_holdsPre]).
  /// Each climb stops at an element already marked, as all those it sits in
  /// are, so each element is marked once and it stays linear.
  static void _markPres(List<dom.Node> roots) {
    for (final root in roots) {
      for (final el in _descendants(root)) {
        if (el.localName != 'pre') continue;
        for (
          var p = el.parent;
          p != null && _holdsPre[p] == null;
          p = p.parent
        ) {
          _holdsPre[p] = true;
        }
      }
    }
  }

  /// This writer's Markdown. Leading blank lines go but not the first line's
  /// indent: a list's markerless run may come first, its lines all indented
  /// alike.
  String result() => _done()
      .join('\n\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trimRight()
      .replaceFirst(RegExp(r'^(?:[ \t]*\n)+'), '');

  /// This writer's blocks, its text so far ended.
  List<String> _done() {
    _flush();
    return _blocks;
  }

  void _flush() {
    final text = _inline.toString().replaceAll(RegExp(r'[ \t]+'), ' ').trim();
    if (text.isNotEmpty) _add(text);
    _inline.clear();
  }

  void _add(String block) {
    if (_pending.isEmpty) {
      _blocks.add(block);
    } else {
      _blocks.add('${_pending.map((marker) => marker()).join()}$block');
      _pending.clear();
    }
  }

  /// Leaves the steps that write [n]'s children flat into this writer, led
  /// by [marker] ([_maxDepth]). A marker left unused, as for an empty item,
  /// is dropped.
  void _flat(dom.Element n, String Function() marker) {
    late int at;
    _steps.add(() {
      _flush();
      if (_pending.length > at) _pending.length = at;
    });
    _children(n);
    _steps.add(() {
      _flush();
      at = _pending.length;
      _pending.add(marker);
    });
  }

  /// Leaves [n]'s child nodes as steps of [writer], to run before any step
  /// left until now.
  void _children(dom.Node n, [_MarkdownWriter? writer]) =>
      _nodes(n.nodes, writer);

  /// Leaves [nodes] as steps of [writer], to run in order before any step
  /// left until now.
  void _nodes(List<dom.Node> nodes, [_MarkdownWriter? writer]) {
    final to = writer ?? this;
    for (final c in nodes.reversed) {
      _steps.add(() => to._node(c));
    }
  }

  void _node(dom.Node n) {
    if (n is dom.Text) {
      _inline.write(n.data.replaceAll(RegExp(r'\s+'), ' '));
      return;
    }
    if (n is! dom.Element) return;
    final tag = n.localName ?? '';
    switch (tag) {
      case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
        _flush();
        final level = int.parse(tag.substring(1));
        final text = _inlineText(n, base);
        if (text.isNotEmpty) _add('${'#' * level} $text');
      // A cell is reached here only in a layout table, whose cells are
      // blocks of the page (LLM-34). A definition list's terms and
      // definitions are blocks too, so they don't run together, and so are
      // a legend, a caption, a question's summary and a kept header or
      // footer, as [_inlineBlocks] spaces them (LLM-39 line 2); a textarea,
      // whose text a kept form shows (LLM-36), keeps apart from its label.
      case 'p' ||
          'div' ||
          'section' ||
          'article' ||
          'main' ||
          'figure' ||
          'figcaption' ||
          'dl' ||
          'dt' ||
          'dd' ||
          'td' ||
          'th' ||
          'caption' ||
          'address' ||
          'center' ||
          'details' ||
          'summary' ||
          'dialog' ||
          'fieldset' ||
          'legend' ||
          'form' ||
          'header' ||
          'footer' ||
          'hgroup' ||
          'textarea':
        _flush();
        _steps.add(_flush);
        _children(n);
      case 'br':
        _inline.write('\n');
      case 'hr':
        _flush();
        _add('---');
      // A browser shows `<menu>` and `<dir>` as `<ul>` (LLM-37).
      case 'ul' || 'ol' || 'menu' || 'dir':
        _flush();
        _list(n.nodes, ordered: tag == 'ol', list: n);
      // An item outside a list, which a browser shows as one, is written as
      // a list of one item (LLM-37), numbered when it sits in an ordered
      // list's run of other nodes ([_list]); one in a list is written by
      // [_list].
      case 'li':
        _flush();
        _list([n]);
      // A `<br>` in it is a line break, as a browser shows it.
      case 'pre':
        _flush();
        _add('```\n${_textOf(n, breaks: true).trimRight()}\n```');
      // Outside a `<pre>`, code's whitespace collapses as a browser shows
      // it, so a line break in it can't cut its span (LLM-39 line 4); its
      // `<br>`s, which a browser shows, break it into a span per line
      // ([_codeLines]). Code or emphasis holding a `<pre>` (as linuxdoc and
      // others write examples) is written as its parts, the `<pre>` keeping
      // its lines.
      case 'code' || 'strong' || 'b' || 'em' || 'i' when _holdsPre[n] ?? false:
        _children(n);
      case 'code':
        _inline.write(_codeLines(n));
      case 'blockquote':
        _flush();
        if (_depth >= _maxDepth) {
          _flat(n, () => '> ');
          return;
        }
        final inner = _MarkdownWriter(base, _steps, _depth + 1);
        _steps.add(() {
          final text = inner.result();
          if (text.isNotEmpty) {
            _add(text.split('\n').map((l) => '> $l').join('\n'));
          }
        });
        _children(n, inner);
      // A ruby's reading, in brackets after its base, as a browser without
      // ruby shows it; with `<rp>`, those are the brackets (LLM-40 line 3).
      case 'rt' when _bracketed(n):
        _inline.write('(');
        _steps.add(() => _inline.write(')'));
        _children(n);
      case 'strong' || 'b':
        _inline.write(_emphasis(n, '**'));
      case 'em' || 'i':
        _inline.write(_emphasis(n, '*'));
      case 'a':
        _inline.write(_inlineLink(n, base));
      case 'img':
        _inline.write(_image(n));
      case 'table':
        _flush();
        if (_isLayout(n)) {
          _steps.add(_flush);
          _children(n);
          return;
        }
        for (final t in _tables(n, base)) {
          _add(t);
        }
      default:
        _children(n);
    }
  }

  /// Writes a list holding [nodes] ([list]'s, or a stray item alone) at its
  /// writer's left edge, each item's further lines indented to the item's
  /// text. A nested list is written by its item's writer, so it is indented
  /// once, by each item it sits in, and a line n lists deep starts after n
  /// markers' widths (LLM-29.1); past [_maxDepth] its items are written
  /// flat, each at this writer's left edge. An item's blocks are written
  /// without the blank line between them, except beside a table, which
  /// would otherwise take the next block as its rows; the lines inside a
  /// block, as a `<pre>`'s blank lines, are kept (LLM-35).
  ///
  /// An ordered list's items are numbered as HTML numbers them (LLM-37):
  /// from its `start`, else 1 or, `reversed`, its item count, counting down
  /// then; an item's `value` sets its number and the next ones' from it; an
  /// empty item, though not written, takes its number. The items in its
  /// runs of other nodes (a `<div>` of items in the list) are its items too,
  /// numbered in their place ([_numbers]), not those in a list or item in
  /// such a run.
  ///
  /// HTML keeps a `<pre>`, table, list or text put straight in a list, not
  /// in an item, and a browser shows it indented as an item's text: each
  /// run of such nodes is written in its place, as an item without a
  /// marker, so none of it is lost.
  void _list(List<dom.Node> nodes, {bool ordered = false, dom.Element? list}) {
    if (ordered) _number(nodes, list);
    final parts =
        <({dom.Element? item, List<dom.Node> nodes, String marker})>[];
    for (final c in nodes) {
      if (c is dom.Element && c.localName == 'li') {
        final number = _numbers[c];
        parts.add((
          item: c,
          nodes: const [],
          marker: number == null ? '-' : '$number.',
        ));
      } else if (parts.isNotEmpty && parts.last.item == null) {
        parts.last.nodes.add(c);
      } else {
        parts.add((item: null, nodes: [c], marker: ''));
      }
    }
    if (_depth >= _maxDepth) {
      for (final part in parts.reversed) {
        if (part.item case final li?) {
          _flat(li, () => '${part.marker} ');
        } else {
          _steps.add(_flush);
          _nodes(part.nodes);
          _steps.add(_flush);
        }
      }
      return;
    }
    final lines = <String>[];
    _steps.add(() {
      if (lines.isNotEmpty) _add(lines.join('\n'));
    });
    for (final part in parts.reversed) {
      final inner = _MarkdownWriter(base, _steps, _depth + 1);
      _steps.add(() {
        final blocks = inner._done();
        if (blocks.isEmpty) return;
        final marker = part.item == null ? null : part.marker;
        final indent = ' ' * ((marker?.length ?? (ordered ? 2 : 1)) + 1);
        // The line before the next block: a markerless run's first block
        // follows the list's last line.
        String? last = marker == null && lines.isNotEmpty ? lines.last : null;
        var first = marker != null;
        for (final block in blocks) {
          final rows = block.split('\n');
          if (first) {
            lines.add('$marker ${rows.first}');
            first = false;
          } else {
            if (last != null &&
                (_isTableLine(last) || _isTableLine(rows.first))) {
              lines.add('');
            }
            lines.add('$indent${rows.first}');
          }
          for (var j = 1; j < rows.length; j++) {
            lines.add(rows[j].isEmpty ? '' : '$indent${rows[j]}');
          }
          last = rows.last;
        }
      });
      if (part.item case final li?) {
        _children(li, inner);
      } else {
        _nodes(part.nodes, inner);
      }
    }
  }

  /// The numbers of ordered lists' items, set by [_number] before the items
  /// are written.
  static final _numbers = Expando<int>('list item numbers');

  /// Numbers the items of the ordered [list] holding [nodes] ([_list]): its
  /// own and those in its runs of other nodes, in document order. The
  /// search of a run stops at a list or item in it, so each node is
  /// searched by one list at most and it stays linear.
  static void _number(List<dom.Node> nodes, dom.Element? list) {
    final items = <dom.Element>[];
    for (final c in nodes) {
      if (c is! dom.Element) continue;
      if (c.localName == 'li') {
        items.add(c);
        continue;
      }
      final pending = [c];
      while (pending.isNotEmpty) {
        final el = pending.removeLast();
        switch (el.localName) {
          case 'li':
            items.add(el);
          case 'ol' || 'ul' || 'menu' || 'dir':
            break;
          default:
            pending.addAll(el.children.reversed);
        }
      }
    }
    final reversed = list?.attributes.containsKey('reversed') ?? false;
    var next =
        _integer(list?.attributes['start']) ?? (reversed ? items.length : 1);
    for (final li in items) {
      final number = _integer(li.attributes['value']) ?? next;
      _numbers[li] = number;
      next = reversed ? number - 1 : number + 1;
    }
  }

  static bool _isTableLine(String line) => line.trimLeft().startsWith('|');

  /// Elements inline text puts a space around ([_inlineText],
  /// [_spacedText]), so the lines, paragraphs and items of a cell (LLM-31),
  /// a heading, emphasis or a link (LLM-37) don't run together, nor a
  /// legend or a textarea's text with the label beside it (LLM-39 line 2).
  /// A table in a cell's text is left out before its parts are reached.
  static const _inlineBlocks = {
    'address',
    'article',
    'aside',
    'blockquote',
    'caption',
    'center',
    'dd',
    'details',
    'dialog',
    'dir',
    'div',
    'dl',
    'dt',
    'fieldset',
    'figcaption',
    'figure',
    'footer',
    'form',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'header',
    'hgroup',
    'hr',
    'legend',
    'li',
    'main',
    'menu',
    'nav',
    'ol',
    'p',
    'pre',
    'section',
    'summary',
    'table',
    'td',
    'textarea',
    'th',
    'tr',
    'ul',
  };

  /// Stands for the space after a block in [_inlineText]'s walk.
  static final _afterBlock = dom.Text(' ');
  static final _closeBracket = dom.Text(')');

  /// Whether the reading [rt] is written in brackets after its base: it has
  /// text, and its ruby gives no brackets of its own (`<rp>`, which a
  /// browser without ruby shows) (LLM-40 line 3).
  static bool _bracketed(dom.Element rt) {
    if (_textOf(rt).trim().isEmpty) return false;
    final parent = rt.parent;
    if (parent == null) return true;
    // Asked once a parent: asking each reading walked its parent's children
    // again, so a ruby of n readings took n² (REG-309 line 3).
    return !(_holdsRp[parent] ??= parent.nodes.any(
      (c) => c is dom.Element && c.localName == 'rp',
    ));
  }

  /// Whether an element holds an `<rp>` among its children ([_bracketed]).
  static final _holdsRp = Expando<bool>('holds an rp');

  /// Elements whose presence in a cell of a table without header cells
  /// makes it a layout table ([_isLayout]).
  static const _layoutBlocks = {
    'blockquote',
    'dl',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'ol',
    'pre',
    'table',
    'ul',
  };

  /// Whether [table] lays the page out rather than holding data, so its
  /// cells are written as the page's blocks, each nested table in its place
  /// under the heading before it, rather than as one Markdown table
  /// (LLM-34): marked presentational, or without a header cell, `<thead>`
  /// or caption and either one column or a cell holding a heading, list,
  /// `<pre>`, quote or table ([_layoutBlocks]). A cell's search stops at a
  /// table in it, which a table further out never searches again, so the
  /// searches stay linear in the page.
  static bool _isLayout(dom.Element table) {
    final role = table.attributes['role'];
    if (role == 'presentation' || role == 'none') return true;
    if (table.children.any(
      (c) => c.localName == 'caption' || c.localName == 'thead',
    )) {
      return false;
    }
    final cells = <dom.Element>[];
    var oneColumn = true;
    for (final r in _rows(table)) {
      var count = 0;
      for (final c in r.children) {
        if (c.localName == 'th') return false;
        if (c.localName == 'td') {
          cells.add(c);
          count++;
        }
      }
      if (count > 1) oneColumn = false;
    }
    if (oneColumn) return true;
    for (final cell in cells) {
      final pending = cell.children.toList();
      while (pending.isNotEmpty) {
        final el = pending.removeLast();
        if (_layoutBlocks.contains(el.localName)) return true;
        pending.addAll(el.children);
      }
    }
    return false;
  }

  /// [table] and the tables in its cells, each written with only its own
  /// rows, in document order: a nested table follows the table it sits in
  /// (REG-250), and its cell's text leaves it out, so each cell's text
  /// comes once and the Markdown stays linear in the page (LLM-29.1).
  static List<String> _tables(dom.Element table, Uri base) {
    final out = <String>[];
    final pending = [table];
    while (pending.isNotEmpty) {
      final nested = <dom.Element>[];
      final t = _table(pending.removeLast(), base, nested);
      if (t.isNotEmpty) out.add(t);
      pending.addAll(nested.reversed);
    }
    return out;
  }

  /// [table]'s own rows, not those of a table in one of its cells, which
  /// [_tables] writes after it.
  static List<dom.Element> _rows(dom.Element table) {
    final rows = <dom.Element>[];
    final pending = table.children.reversed.toList();
    while (pending.isNotEmpty) {
      final el = pending.removeLast();
      if (el.localName == 'tr') {
        rows.add(el);
      } else if (el.localName != 'table') {
        pending.addAll(el.children.reversed);
      }
    }
    return rows;
  }

  /// [table] as a Markdown table after its caption's line, its cells' (and
  /// caption's) nested tables added to [nested].
  ///
  /// A cell spanning columns or rows takes each of its places in the grid,
  /// so the cells after it stay under their headings (LLM-33): its text in
  /// its first column, the columns after it left empty, and repeated in
  /// each row it spans, as each row is read alone; a rowspan ends with its
  /// row group, as in HTML. The places and repeats are bounded by the
  /// table's own cells and their text, so a page of `colspan=1000` cells
  /// can't make the Markdown outgrow the page; past that bound a span takes
  /// one place.
  /// Only the header and `---` rows are padded to the widest row, as
  /// Markdown needs (it fills a shorter row and drops cells past the
  /// header's): padding every row made a table's Markdown grow with rows ×
  /// columns, a few hundred bytes of page reading as hundreds of megabytes
  /// (LLM-30).
  static String _table(dom.Element table, Uri base, List<dom.Element> nested) {
    final caption = table.children
        .where((c) => c.localName == 'caption')
        .firstOrNull;
    final title = caption == null
        ? ''
        : _inlineText(caption, base, nested: nested);
    final rows = _rows(table);
    final cells = [
      for (final r in rows)
        [
          for (final c in r.children.where(
            (c) => c.localName == 'td' || c.localName == 'th',
          ))
            (
              text: _cell(c, base, nested),
              columns: _span(c, 'colspan'),
              rows: _span(c, 'rowspan'),
            ),
        ],
    ];
    // What spanning cells may still add: as many places as the table has
    // cells, and four times their text in repeats (a vendor's link down a
    // long list of its models).
    var slots = 0;
    var chars = 0;
    for (final r in cells) {
      slots += r.length;
      for (final c in r) {
        chars += 4 * c.text.length;
      }
    }
    String copy(String text) {
      if (text.length > chars) return '';
      chars -= text.length;
      return text;
    }

    // Each row's group (tbody, thead, …) ends at the row given here.
    final groupEnd = List.filled(rows.length, rows.length);
    for (var i = rows.length - 2; i >= 0; i--) {
      groupEnd[i] = rows[i].parent == rows[i + 1].parent
          ? groupEnd[i + 1]
          : i + 1;
    }
    // The spanning cells written down into later rows, by column: written
    // in each row before [until].
    final carried = <int, ({String text, int until})>{};
    final grid = <List<String>>[];
    for (var i = 0; i < rows.length; i++) {
      if (i > 0 && groupEnd[i - 1] == i) carried.clear();
      if (cells[i].isEmpty) continue;
      final line = <String>[];
      // Writes the cells carried down into the next columns.
      void fill() {
        for (
          var c = carried[line.length];
          c != null;
          c = carried[line.length]
        ) {
          if (c.until <= i || slots == 0) {
            if (slots == 0) carried.clear();
            carried.remove(line.length);
            return;
          }
          slots--;
          line.add(copy(c.text));
        }
      }

      for (final c in cells[i]) {
        fill();
        final column = line.length;
        final columns = c.columns - 1 > slots ? slots + 1 : c.columns;
        slots -= columns - 1;
        line.add(c.text);
        for (var k = 1; k < columns; k++) {
          line.add('');
        }
        final until = switch (c.rows) {
          0 => groupEnd[i],
          final n => i + n < groupEnd[i] ? i + n : groupEnd[i],
        };
        if (until > i + 1 && slots > 0) {
          for (var k = 0; k < columns; k++) {
            carried[column + k] = (text: k == 0 ? c.text : '', until: until);
          }
        }
      }
      fill();
      // Cells carried down past a gap the row leaves: the gap is written
      // empty, if the copies left allow.
      carried.removeWhere((_, c) => c.until <= i);
      var last = -1;
      for (final k in carried.keys) {
        if (k > last) last = k;
      }
      if (last >= line.length && last - line.length + 1 <= slots) {
        while (line.length <= last) {
          slots--;
          line.add(switch (carried[line.length]) {
            final c? => copy(c.text),
            null => '',
          });
        }
      } else if (last >= line.length) {
        carried.clear();
      }
      grid.add(line);
    }
    if (grid.isEmpty) return title;
    final width = grid.map((r) => r.length).reduce((a, b) => a > b ? a : b);
    String line(List<String> r) => '| ${r.join(' | ')} |';
    return [
      if (title.isNotEmpty) '$title\n',
      line([...grid.first, for (var i = grid.first.length; i < width; i++) '']),
      line(List.filled(width, '---')),
      for (final r in grid.skip(1)) line(r),
    ].join('\n');
  }

  /// [cell]'s colspan or rowspan ([name]) as HTML reads it: its leading
  /// digits, 1 if it has none, at most HTML's 1000 columns or 65534 rows. A
  /// colspan of 0 is 1; a rowspan of 0, to the end of its row group, is 0.
  static int _span(dom.Element cell, String name) {
    final max = name == 'colspan' ? 1000 : 65534;
    final digits = RegExp(
      r'^\s*\+?(\d+)',
    ).firstMatch(cell.attributes[name] ?? '')?[1];
    if (digits == null) return 1;
    final n = int.tryParse(digits) ?? max;
    if (n == 0) return name == 'colspan' ? 1 : 0;
    return n > max ? max : n;
  }

  /// [value] as HTML's rules for parsing integers read it (a list's `start`,
  /// an item's `value`): leading whitespace, a sign, then digits, anything
  /// after them ignored; null without digits or past an int.
  static int? _integer(String? value) {
    final m = RegExp(r'^[\t\n\f\r ]*([+-]?)(\d+)').firstMatch(value ?? '');
    final n = m == null ? null : int.tryParse(m[2]!);
    return n == null || m![1] != '-' ? n : -n;
  }

  /// [cell]'s text ([_inlineText], as a cell's) with `|` escaped. A table
  /// in it is left out, added to [nested].
  static String _cell(dom.Element cell, Uri base, List<dom.Element> nested) =>
      _inlineText(cell, base, nested: nested).replaceAll('|', r'\|');

  /// [el]'s text as one line of inline Markdown, whitespace collapsed: each
  /// link written as [_inlineLink], each image as [_image] and each `<code>`
  /// as [_code] (LLM-32); emphasis and other marks inside it add nothing. A
  /// space stands for each `<br>` and around each block ([_inlineBlocks]),
  /// so the lines, paragraphs and items of a cell (LLM-31), a heading or
  /// emphasis (LLM-37) don't run together. With [nested], as a table cell's
  /// or caption's text: a table in it left out, added to [nested]. Each
  /// node is visited once: a link's or code's text is taken whole.
  static String _inlineText(
    dom.Element el,
    Uri base, {
    List<dom.Element>? nested,
  }) => _inlineRun(el, base, nested: nested).trim();

  /// [el]'s text as [_inlineText] writes it, but with the space at each end
  /// kept.
  static String _inlineRun(
    dom.Element el,
    Uri base, {
    List<dom.Element>? nested,
  }) {
    final out = StringBuffer();
    final pending = el.nodes.reversed.toList();
    while (pending.isNotEmpty) {
      final n = pending.removeLast();
      if (n is dom.Text) {
        out.write(n.data);
        continue;
      }
      if (n is! dom.Element) continue;
      final tag = n.localName;
      if (tag == 'a') {
        out.write(_inlineLink(n, base));
      } else if (tag == 'img') {
        out.write(_image(n));
      } else if (tag == 'code') {
        out.write(_code(_codeRun(n)));
      } else if (tag == 'rt' && _bracketed(n)) {
        // A ruby's reading in brackets after its base (LLM-40 line 3).
        out.write('(');
        pending
          ..add(_closeBracket)
          ..addAll(n.nodes.reversed);
      } else if (nested != null && tag == 'table') {
        nested.add(n);
        out.write(' ');
      } else if (tag == 'br') {
        out.write(' ');
      } else if (_inlineBlocks.contains(tag)) {
        out.write(' ');
        pending
          ..add(_afterBlock)
          ..addAll(n.nodes.reversed);
      } else {
        pending.addAll(n.nodes.reversed);
      }
    }
    return out.toString().replaceAll(RegExp(r'\s+'), ' ');
  }

  /// [node]'s text with a space for each `<br>` and around each block
  /// ([_inlineBlocks]), as [_inlineText] spaces it, its whitespace
  /// collapsed but its ends kept.
  static String _spacedText(dom.Node node) {
    final out = StringBuffer();
    final pending = node.nodes.reversed.toList();
    while (pending.isNotEmpty) {
      final n = pending.removeLast();
      if (n is dom.Text) {
        out.write(n.data);
      } else if (n is dom.Element && n.localName == 'br') {
        out.write(' ');
      } else if (n is dom.Element && n.localName == 'rt' && _bracketed(n)) {
        // A ruby's reading in brackets after its base, in a link's text as
        // in a cell's (LLM-40 line 3).
        out.write('(');
        pending
          ..add(_closeBracket)
          ..addAll(n.nodes.reversed);
      } else if (n is dom.Element && _inlineBlocks.contains(n.localName)) {
        out.write(' ');
        pending
          ..add(_afterBlock)
          ..addAll(n.nodes.reversed);
      } else {
        pending.addAll(n.nodes.reversed);
      }
    }
    return out.toString().replaceAll(RegExp(r'\s+'), ' ');
  }

  /// [code]'s text for a one-line run ([_inlineRun]): a space for each
  /// `<br>` between its words, as for the rest of the run (LLM-40 line 2);
  /// one at either end adds nothing, as before.
  static String _codeRun(dom.Element code) {
    final out = StringBuffer();
    var broken = false;
    final pending = code.nodes.reversed.toList();
    while (pending.isNotEmpty) {
      final n = pending.removeLast();
      if (n is dom.Text) {
        if (n.data.isEmpty) continue;
        if (broken && out.isNotEmpty) out.write(' ');
        broken = false;
        out.write(n.data);
      } else if (n is dom.Element && n.localName == 'br') {
        broken = true;
      } else {
        pending.addAll(n.nodes.reversed);
      }
    }
    return out.toString();
  }

  /// [n]'s text ([_inlineText]) in [mark]s, the spaces at its ends kept
  /// outside them as [_inlineLink] keeps a link's (LLM-39 line 1), so
  /// `<b>Note: </b>Do` reads `**Note:** Do`; emphasis holding only spaces
  /// reads as a space.
  String _emphasis(dom.Element n, String mark) {
    final text = _inlineRun(n, base);
    final words = text.trim();
    if (words.isEmpty) return text;
    final before = text.startsWith(' ') ? ' ' : '';
    final after = text.endsWith(' ') ? ' ' : '';
    return '$before$mark$words$mark$after';
  }

  /// [a] as [_link] writes it, its text spaced ([_spacedText]) so its lines
  /// and blocks keep their word breaks (LLM-37). The spaces at the ends of
  /// its text stay outside the link, and a link without text, written as
  /// its address, is set apart.
  static String _inlineLink(dom.Element a, Uri base) {
    final text = _spacedText(a);
    final words = text.trim();
    final link = _link(a, base, words);
    final apart = words.isEmpty && link.isNotEmpty;
    final before = apart || text.startsWith(' ') ? ' ' : '';
    final after = apart || text.endsWith(' ') ? ' ' : '';
    return '$before$link$after';
  }

  /// [a], whose text is [text], as Markdown: `[text](address)`, its address
  /// resolved against [base]; its text alone for an in-page, script or
  /// malformed address (which keeps its text rather than failing the page).
  /// A link holding only images reads as `[image: alt](address)`, and
  /// without text or alt text as its address alone. In the brackets, `[`,
  /// `]` and `\` are escaped, so the text can't end the link early or make
  /// one of its own (UNC-296); the address is written as [_destination].
  static String _link(dom.Element a, Uri base, String text) {
    final label = text.isNotEmpty
        ? text
        : [
            for (final el in _descendants(a))
              if (el.localName == 'img' &&
                  (el.attributes['alt']?.trim() ?? '').isNotEmpty)
                'image: ${el.attributes['alt']!.trim()}',
          ].join(' ');
    final escaped = label.replaceAllMapped(
      RegExp(r'[\\\[\]]'),
      (m) => '\\${m[0]}',
    );
    final href = a.attributes['href'];
    String? abs;
    if (href != null &&
        !href.startsWith('#') &&
        !href.startsWith('javascript:')) {
      try {
        abs = base.resolve(href).toString();
      } on FormatException {
        abs = null;
      }
    }
    if (abs == null) {
      return text.isNotEmpty || label.isEmpty ? text : '[$escaped]';
    }
    return label.isEmpty ? abs : '[$escaped](${_destination(abs)})';
  }

  /// [address] as a Markdown link's destination: as it is when its
  /// parentheses pair up, which CommonMark reads as part of it (as in
  /// `/wiki/Mercury_(planet)`), else with each one percent-encoded (which
  /// sites read as the same address), so a `)` can't end the link early
  /// (LLM-39 line 3).
  static String _destination(String address) {
    var open = 0;
    for (final unit in address.codeUnits) {
      if (unit == 0x28) {
        open++;
      } else if (unit == 0x29 && --open < 0) {
        break;
      }
    }
    if (open == 0) return address;
    return address.replaceAll('(', '%28').replaceAll(')', '%29');
  }

  /// [img] as `[image: alt]`; nothing without alt text.
  static String _image(dom.Element img) {
    final alt = img.attributes['alt']?.trim() ?? '';
    return alt.isEmpty ? '' : '[image: $alt]';
  }

  /// [code]'s text as inline code ([_code]), its whitespace collapsed as a
  /// browser shows it outside a `<pre>` (LLM-39 line 4), and a span per
  /// line where it holds `<br>`s, the spans on lines of their own.
  static String _codeLines(dom.Element code) {
    final lines = <String>[];
    final line = StringBuffer();
    final pending = code.nodes.reversed.toList();
    void end() {
      lines.add(line.toString().replaceAll(RegExp(r'\s+'), ' '));
      line.clear();
    }

    while (pending.isNotEmpty) {
      final n = pending.removeLast();
      if (n is dom.Text) {
        line.write(n.data);
      } else if (n is dom.Element && n.localName == 'br') {
        end();
      } else {
        pending.addAll(n.nodes.reversed);
      }
    }
    end();
    if (lines.length == 1) return _code(lines.single);
    return [
      for (final l in lines)
        if (l.trim().isNotEmpty) _code(l.trim()),
    ].join('\n');
  }

  /// [text] as inline code, as CommonMark reads it: in a run of backticks
  /// one longer than the longest run in it, with a space inside each end
  /// when it starts or ends with a backtick (UNC-297).
  static String _code(String text) {
    var longest = 0;
    var run = 0;
    for (final unit in text.codeUnits) {
      run = unit == 0x60 ? run + 1 : 0;
      if (run > longest) longest = run;
    }
    final fence = '`' * (longest + 1);
    final pad = text.startsWith('`') || text.endsWith('`') ? ' ' : '';
    return '$fence$pad$text$pad$fence';
  }
}

/// One of [WebFetcher._httpsFirst]'s fetches, its outcome kept as it ends
/// rather than thrown into the race.
class _Attempt {
  _Attempt(Future<Object> fetch) {
    done = fetch.then<void>(
      (page) => result = page,
      onError: (Object e, StackTrace s) {
        error = e;
        stack = s;
      },
    );
  }

  late final Future<void> done;

  /// The page or redirect it read.
  Object? result;
  Object? error;
  StackTrace? stack;

  bool get ended => result != null || error != null;

  /// Failed for want of a connection: none could be made, or none answered
  /// by the deadline when [reached] is false.
  bool unavailable(bool reached) => switch (error) {
    WebFetchException(kind: WebFetchFailure.unreachable) => true,
    WebFetchException(kind: WebFetchFailure.limit) => !reached,
    _ => false,
  };

  Never rethrowError() => Error.throwWithStackTrace(error!, stack!);
}

final webFetcherProvider = Provider<WebFetcher>((ref) => WebFetcher());

/// Logs that a fetch failed. Never the URL or host: they are what the user or
/// model asked for, and logs stay free of user content.
void logFetchFailure(String where, Object error) {
  final kind = error is WebFetchException ? error.kind.name : '';
  AppLog.warn(where, 'page fetch failed (${error.runtimeType} $kind)');
}
