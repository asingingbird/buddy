import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/host_address.dart';

/// The proxy protocols Settings › Network offers.
enum ProxyKind {
  /// An HTTP proxy: a plain `http://` request goes to it in absolute form,
  /// `https://` and WebSockets tunnel with `CONNECT` (see `NetworkProxy`).
  http,

  /// A SOCKS5 proxy (RFC 1928), host names resolved by the proxy.
  socks5,
}

/// What is wrong with a proxy draft, field by field.
enum ProxyFieldError {
  hostMissing,
  hostInvalid,
  portMissing,
  portInvalid,

  /// A SOCKS5 user name or password over 255 bytes (RFC 1929), or an HTTP
  /// user name with a colon (RFC 7617: Basic credentials split at the first).
  credentialsInvalid,

  /// An HTTP proxy's password, with a username set, that is empty, holds a
  /// `;` or starts or ends with a space: dart:io's proxy string, which
  /// carries a plain http request's credentials to an HTTP proxy, can't
  /// hold it (owner, 2026-11-27, CH-9 B).
  passwordInvalid,
  bypassInvalid,
}

/// The user's proxy (Settings › Network): off by default. When [enabled],
/// every connection Buddy makes goes through it, except to this device's own
/// addresses and the local network's ([alwaysGoesDirect]) and to the hosts
/// [bypass] lists; one that can't reach it fails, never going around it
/// (owner, 2026-11-26).
@immutable
class ProxySettings {
  const ProxySettings({
    this.enabled = false,
    this.kind = ProxyKind.http,
    this.host = '',
    this.port,
    this.username = '',
    this.password = '',
    this.bypass = '',
  });

  static const off = ProxySettings();

  final bool enabled;
  final ProxyKind kind;

  /// A host name or an IP address, without brackets.
  final String host;
  final int? port;

  /// Optional; with an empty user name no credentials are sent.
  final String username;
  final String password;

  /// The "Connect directly" list as typed: entries separated by commas,
  /// semicolons, spaces or lines ([ProxyBypass.parse]).
  final String bypass;

  bool get hasCredentials => username.isNotEmpty;

  /// `host:port`, an IPv6 host in brackets: how errors name the proxy.
  String get address => formatHostPort(host, port ?? 0);

  /// Whether [validate] finds nothing wrong.
  bool get isValid => validate().isEmpty;

  /// The fields a draft can't be saved with, in the page's order. A
  /// backup's proxy comes without its password, so a restore checks it
  /// with [password] false; Settings › Network, where it is typed, checks
  /// it too.
  Set<ProxyFieldError> validate({bool password = true}) {
    final errors = <ProxyFieldError>{};
    if (host.isEmpty) {
      errors.add(ProxyFieldError.hostMissing);
    } else if (!isValidProxyHost(host)) {
      errors.add(ProxyFieldError.hostInvalid);
    }
    final p = port;
    if (p == null) {
      errors.add(ProxyFieldError.portMissing);
    } else if (p < 1 || p > 65535) {
      errors.add(ProxyFieldError.portInvalid);
    }
    if (!_credentialsFit) errors.add(ProxyFieldError.credentialsInvalid);
    if (password && !_passwordFits) {
      errors.add(ProxyFieldError.passwordInvalid);
    }
    if (ProxyBypass.of(bypass).invalid.isNotEmpty) {
      errors.add(ProxyFieldError.bypassInvalid);
    }
    return errors;
  }

  bool get _credentialsFit {
    if (!hasCredentials) return true;
    return switch (kind) {
      ProxyKind.http => !username.contains(':'),
      ProxyKind.socks5 =>
        utf8.encode(username).length <= 255 &&
            utf8.encode(password).length <= 255,
    };
  }

  /// See [ProxyFieldError.passwordInvalid]; SOCKS5's own handshake carries
  /// any password.
  bool get _passwordFits =>
      kind != ProxyKind.http ||
      !hasCredentials ||
      (password.isNotEmpty &&
          !password.contains(';') &&
          password.trim() == password);

  /// Whether a connection to [host] skips the proxy: always for this device's
  /// own addresses and the local network's ([alwaysGoesDirect]), and for the
  /// hosts the bypass list names.
  bool goesDirect(String host) =>
      alwaysGoesDirect(host) || ProxyBypass.of(bypass).matches(host);

  /// Whether a connection made under [other] would take the same way as one
  /// made under these settings: the same proxy, credentials and exceptions.
  bool sameRoute(ProxySettings other) {
    if (enabled != other.enabled) return false;
    if (!enabled) return true;
    return kind == other.kind &&
        host == other.host &&
        port == other.port &&
        username == other.username &&
        password == other.password &&
        bypass == other.bypass;
  }

  ProxySettings copyWith({
    bool? enabled,
    ProxyKind? kind,
    String? host,
    int? Function()? port,
    String? username,
    String? password,
    String? bypass,
  }) => ProxySettings(
    enabled: enabled ?? this.enabled,
    kind: kind ?? this.kind,
    host: host ?? this.host,
    port: port == null ? this.port : port(),
    username: username ?? this.username,
    password: password ?? this.password,
    bypass: bypass ?? this.bypass,
  );

  @override
  bool operator ==(Object other) =>
      other is ProxySettings &&
      other.enabled == enabled &&
      other.kind == kind &&
      other.host == host &&
      other.port == port &&
      other.username == username &&
      other.password == password &&
      other.bypass == bypass;

  @override
  int get hashCode =>
      Object.hash(enabled, kind, host, port, username, password, bypass);

  /// Never the password.
  @override
  String toString() =>
      'ProxySettings(${enabled ? 'on' : 'off'}, ${kind.name}, $address'
      '${hasCredentials ? ', with credentials' : ''})';
}

/// A host as the proxy fields take it: brackets and a final dot dropped,
/// lower case, surrounding space trimmed.
String normalizeProxyHost(String raw) {
  var host = raw.trim().toLowerCase();
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  if (host.endsWith('.') && host.length > 1) {
    host = host.substring(0, host.length - 1);
  }
  return host;
}

/// `host:port`, an IPv6 address in brackets.
String formatHostPort(String host, int port) =>
    host.contains(':') ? '[$host]:$port' : '$host:$port';

final _hostLabel = RegExp(r'^[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?$');

/// An IP address, or a host name of letters, digits, hyphens and dots (or
/// non-ASCII letters, accepted as typed).
bool isValidProxyHost(String host) {
  if (host.isEmpty || host.length > 253) return false;
  if (InternetAddress.tryParse(host) != null) return true;
  for (final label in host.split('.')) {
    if (label.isEmpty) return false;
    final ascii = label.codeUnits.every((c) => c < 0x80);
    if (ascii ? !_hostLabel.hasMatch(label) : label.contains(RegExp(r'\s|/'))) {
      return false;
    }
  }
  return !host.contains(RegExp(r'[\s/@:?#]'));
}

/// Whether [rawHost] names this device: `localhost` (and `*.localhost`),
/// 127.0.0.0/8, `::1`, and `::ffff:127.x.x.x`. Such a connection never leaves
/// the device, and the local model servers it reaches can't be behind a
/// proxy, so it always goes direct.
bool isLoopbackHost(String rawHost) {
  final host = normalizeProxyHost(rawHost);
  if (host == 'localhost' || host.endsWith('.localhost')) return true;
  final address = InternetAddress.tryParse(host);
  if (address == null) return false;
  if (address.isLoopback) return true;
  final raw = address.rawAddress;
  // An IPv4-mapped IPv6 address (::ffff:127.0.0.1).
  if (address.type == InternetAddressType.IPv6) {
    final mapped =
        raw.sublist(0, 10).every((b) => b == 0) &&
        raw[10] == 0xff &&
        raw[11] == 0xff;
    return mapped && raw[12] == 127;
  }
  return false;
}

/// Whether a connection to [host] goes direct whatever proxy is set, Buddy's
/// own or, with it off, one a computer's `http_proxy` / `https_proxy` name:
/// this device's own addresses ([isLoopbackHost]) and the local network's
/// ([isLocalNetworkHost]: private, link-local and unique-local addresses,
/// `.local` names). A server there answers only on the user's own network,
/// which a proxy elsewhere can't reach: handing it the request only showed
/// the proxy what was sent (a key-less server's chat over plain HTTP, a local
/// server's key) before failing. The local network's are the owner's
/// 2026-11-30 DATA-67 A, the environment's proxy their SET-57.7 A.
bool alwaysGoesDirect(String host) =>
    isLoopbackHost(host) || isLocalNetworkHost(host);

/// The "Connect directly" list: host names (that host only), `*.suffix` (its
/// subdomains), IP addresses and CIDR ranges. Ranges match addresses written
/// as numbers; a name is never looked up to compare it with one, so the
/// list costs no DNS query.
class ProxyBypass {
  ProxyBypass._(this._names, this._suffixes, this._ranges, this.invalid);

  /// [raw] as [ProxyBypass.parse] reads it, read once: the lists of the last
  /// few texts asked about are kept. Every connection asks
  /// [ProxySettings.goesDirect] and Settings › Network checks the field on
  /// every build, while a list of thousands of entries takes tens of
  /// milliseconds or more to read (SET-57 line 8).
  factory ProxyBypass.of(String raw) {
    final list = _recent.remove(raw) ?? ProxyBypass.parse(raw);
    _recent[raw] = list;
    if (_recent.length > _kept) _recent.remove(_recent.keys.first);
    return list;
  }

  /// How many texts [ProxyBypass.of] keeps, the latest last: enough for the
  /// saved list, the one typed on Settings › Network and a backup's.
  static const _kept = 4;
  static final _recent = <String, ProxyBypass>{};

  /// How many lists [ProxyBypass.parse] has read, for tests.
  @visibleForTesting
  static var parses = 0;

  /// Splits [raw] on commas, semicolons and white space.
  factory ProxyBypass.parse(String raw) {
    parses++;
    final names = <String>{};
    final suffixes = <String>{};
    final ranges = <_Cidr>[];
    final invalid = <String>[];
    for (final token in raw.split(RegExp(r'[\s,;]+'))) {
      if (token.isEmpty) continue;
      final entry = token.toLowerCase();
      if (entry.startsWith('*.')) {
        final suffix = normalizeProxyHost(entry.substring(2));
        if (suffix.isNotEmpty &&
            InternetAddress.tryParse(suffix) == null &&
            isValidProxyHost(suffix)) {
          suffixes.add(suffix);
        } else {
          invalid.add(token);
        }
        continue;
      }
      if (entry.contains('/')) {
        final cidr = _Cidr.tryParse(entry);
        if (cidr == null) {
          invalid.add(token);
        } else {
          ranges.add(cidr);
        }
        continue;
      }
      final host = normalizeProxyHost(entry);
      if (InternetAddress.tryParse(host) case final address?) {
        ranges.add(_Cidr(address, address.rawAddress.length * 8));
      } else if (isValidProxyHost(host)) {
        names.add(host);
      } else {
        invalid.add(token);
      }
    }
    return ProxyBypass._(names, suffixes, ranges, List.unmodifiable(invalid));
  }

  final Set<String> _names;
  final Set<String> _suffixes;
  final List<_Cidr> _ranges;

  /// The entries [parse] could not read, as typed.
  final List<String> invalid;

  /// Whether [rawHost] is on the list. A name is looked up once for each of
  /// its labels, however long the list.
  bool matches(String rawHost) {
    final host = normalizeProxyHost(rawHost);
    if (InternetAddress.tryParse(host) case final address?) {
      final raw = address.rawAddress;
      return _ranges.any((r) => r.contains(raw));
    }
    if (_names.contains(host)) return true;
    // `*.suffix` matches the names that end in `.suffix`.
    for (
      var dot = host.indexOf('.');
      dot >= 0;
      dot = host.indexOf('.', dot + 1)
    ) {
      if (_suffixes.contains(host.substring(dot + 1))) return true;
    }
    return false;
  }
}

class _Cidr {
  _Cidr(InternetAddress network, this.prefix) : _network = network.rawAddress;

  static _Cidr? tryParse(String entry) {
    final slash = entry.indexOf('/');
    final address = InternetAddress.tryParse(
      normalizeProxyHost(entry.substring(0, slash)),
    );
    final prefix = int.tryParse(entry.substring(slash + 1));
    if (address == null || prefix == null) return null;
    if (prefix < 0 || prefix > address.rawAddress.length * 8) return null;
    return _Cidr(address, prefix);
  }

  /// The range's address, as bytes.
  final Uint8List _network;
  final int prefix;

  /// Whether the address [a] (as bytes) is in the range.
  bool contains(Uint8List a) {
    final n = _network;
    if (a.length != n.length) return false;
    var bits = prefix;
    for (var i = 0; i < a.length && bits > 0; i++, bits -= 8) {
      final mask = bits >= 8 ? 0xff : (0xff << (8 - bits)) & 0xff;
      if ((a[i] & mask) != (n[i] & mask)) return false;
    }
    return true;
  }
}
