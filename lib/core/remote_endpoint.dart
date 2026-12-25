import 'host_address.dart';

enum EndpointSecurityReason { embeddedCredentials, insecureTransport }

/// A credential-policy refusal, distinct from a draft's URL syntax.
class EndpointSecurityException extends FormatException {
  const EndpointSecurityException(this.reason)
    : super(
        reason == EndpointSecurityReason.embeddedCredentials
            ? 'Credentials must not be embedded in an endpoint.'
            : 'Use HTTPS. HTTP works only for localhost, and, with no API '
                  'key, for a local network IP address or a name ending in '
                  '.local.',
      );

  final EndpointSecurityReason reason;
}

final _authoritySlashes = RegExp(r'^/+');

/// Applies endpoint security policy without validating URL syntax.
///
/// Plain `http://` and `ws://` go to this device (localhost, 127.0.0.1,
/// ::1) and, while no key goes with the request, to a local network address
/// ([isLocalNetworkHost]); every other address needs HTTPS. [withKey] says
/// whether a key does: the provider's, MCP server's or search engine's API
/// key, token or header value, or a key in the address. A key never
/// crosses the network unencrypted; what a key-less server on the local
/// network is sent may (owner, 2026-11-29, LAN-HTTP C). Callers check
/// where the address is saved and again where it is used, each with the
/// key it has then.
///
/// Preserve drafts verbatim (apart from surrounding whitespace). Parsing and
/// connectivity errors belong to the transport when the endpoint is used.
String requireSafeRemoteEndpoint(String raw, {required bool withKey}) {
  final text = raw.trim();
  final parsed = Uri.tryParse(text);
  if (parsed == null) return text;
  // Dio normalizes extra authority slashes when combining a base URL with a
  // request path. Inspect that possible destination too, without rewriting the
  // saved draft or turning this security check into a syntax validator.
  final uri = parsed.hasAuthority && parsed.host.isEmpty
      ? Uri.tryParse(
              '${parsed.scheme}://${text.substring(text.indexOf(':') + 1).replaceFirst(_authoritySlashes, '')}',
            ) ??
            parsed
      : parsed;
  if (uri.userInfo.isNotEmpty) {
    throw const EndpointSecurityException(
      EndpointSecurityReason.embeddedCredentials,
    );
  }
  if ((uri.scheme == 'http' || uri.scheme == 'ws') &&
      uri.host.isNotEmpty &&
      !_isLoopback(uri.host) &&
      (withKey || !isLocalNetworkHost(uri.host))) {
    throw const EndpointSecurityException(
      EndpointSecurityReason.insecureTransport,
    );
  }
  return text;
}

/// Requires a saved destination when using credentials; never substitutes a
/// different service for an explicitly cleared address. This is not syntax
/// validation and must not be used by URL draft/save controls.
String requireConfiguredRemoteEndpoint(String raw, {required bool withKey}) {
  if (raw.trim().isEmpty) {
    throw const FormatException('No Base URL configured.');
  }
  return requireSafeRemoteEndpoint(raw, withKey: withKey);
}

bool _isLoopback(String host) {
  final normalized = host.toLowerCase();
  return normalized == 'localhost' ||
      normalized == '127.0.0.1' ||
      normalized == '::1' ||
      normalized == '[::1]';
}
