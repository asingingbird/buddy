import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Operational health of a single web-search API key.
///
/// Identity is the key's **fingerprint** (a short sha256 of the secret), NOT
/// its position in the engine's key list — so a key keeps its health across
/// reorders/deletes of other keys, and editing a key's value naturally yields
/// a fresh fingerprint (auto-reset). See [keyFingerprint].
enum KeyHealthStatus {
  /// Usable. The default for any key with no recorded problem.
  healthy,

  /// Hit a usage/rate limit (HTTP 429 / Tavily 432 / Brave 402). Transient by
  /// nature — refreshable via a probe, and auto-expires after a TTL. Skipped
  /// while blocked. In-memory only (resets on app restart).
  rateLimited,

  /// Invalid/expired key (HTTP 401/403 / Brave 422). Will NOT self-heal — only
  /// editing the key fixes it. Sticky + persisted; a probe won't clear it.
  authInvalid,

  /// A probe (test request) is currently in flight for this key.
  checking,
}

/// Health record for one key, keyed by [KeyHealth.fingerprint].
class KeyHealth {
  const KeyHealth({
    required this.fingerprint,
    required this.status,
    required this.since,
    this.message,
  });

  final String fingerprint;
  final KeyHealthStatus status;

  /// When this status was recorded (drives rate-limit TTL expiry).
  final DateTime since;

  /// Optional human-readable reason (shown in the settings tooltip).
  final String? message;

  bool get isBlocked =>
      status == KeyHealthStatus.rateLimited ||
      status == KeyHealthStatus.authInvalid;

  KeyHealth copyWith({
    KeyHealthStatus? status,
    DateTime? since,
    String? message,
  }) => KeyHealth(
    fingerprint: fingerprint,
    status: status ?? this.status,
    since: since ?? this.since,
    message: message ?? this.message,
  );
}

/// A stable, non-reversible fingerprint of a secret key value. Same key →
/// same fingerprint (so health survives reorders); different value → different
/// fingerprint (so editing a key resets its health). Leaks nothing: it's a
/// one-way hash, and the secret already lives in the OS keychain.
String keyFingerprint(String secret) =>
    sha256.convert(utf8.encode(secret)).toString().substring(0, 16);

/// Marks a health entry that belongs to a KEYLESS engine.
///
/// Health is tracked per key, and a keyless engine has none — but it can still
/// be rate limited, and without an entry it was re-probed on every search
/// instead of backing off. A synthetic `engine:<id>` stands in; the prefix
/// cannot collide with [keyFingerprint], which is hex.
///
/// It also marks the entries that must NOT raise a notification: the warning
/// tells the user to refresh a key in settings, which is meaningless when
/// there is no key, nothing they did, and nothing to do.
const kKeylessFingerprintPrefix = 'engine:';

/// The health-tracking id for a keyless engine.
String keylessFingerprint(String engineId) =>
    '$kKeylessFingerprintPrefix$engineId';
