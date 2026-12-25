import 'dart:async';
import 'dart:io';

import 'network/network_proxy.dart';

/// WebSocket.connect uses openUrl on its custom client. Disable redirects
/// before the SDK applies upgrade headers, including gateway credentials.
/// Callers close this client after the handshake; successful upgrades have
/// detached their socket, so closing the HTTP pool does not end the session.
final class NoRedirectHttpClient implements HttpClient {
  /// Through an HTTP proxy, its `ws://` handshakes tunnel with CONNECT
  /// (RFC 6455 §4.1) rather than going as an absolute-form GET.
  ///
  /// [connectionTimeout] is the socket's own: the user's proxy then gets its
  /// share of it ([NetworkProxy.proxyTimeout]), so a proxy that never
  /// answers fails naming the proxy before the socket times out (owner,
  /// 2026-11-27, SET-51.7 A).
  NoRedirectHttpClient({Duration? connectionTimeout}) {
    NetworkProxy.tunnelPlainHttp(_client);
    _client.connectionTimeout = connectionTimeout;
  }

  final _client = HttpClient();

  /// The `Location` of the last refused redirect, so the caller can name the
  /// destination it did not follow. dart:io's WebSocketException omits it.
  String? redirectLocation;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final request = await _client.openUrl(method, url);
    request.followRedirects = false;
    // Only the headers are read; the SDK's handshake still owns the response.
    unawaited(
      request.done.then<void>((response) {
        if (response.statusCode >= 300 && response.statusCode < 400) {
          redirectLocation = response.headers.value(HttpHeaders.locationHeader);
        }
      }, onError: (Object _) {}),
    );
    return request;
  }

  @override
  void close({bool force = false}) => _client.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
