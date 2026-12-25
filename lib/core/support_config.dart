/// The build-time endpoints: the privacy policy, user guide and support contact.
///
/// WHY BUILD-TIME AND NOT A SETTING: these are properties of who SHIPPED this
/// binary, not of who runs it. A fork, an enterprise rebuild and the public
/// release each answer to a different address, and none of them should be able
/// to have that answer edited from inside the app.
///
/// WHY COMPILED-IN DEFAULTS: the three public values (support email, privacy
/// policy and user guide) are published endpoints, not secrets, so a build
/// carries them by default ([defaultSupportEmail], [defaultPrivacyPolicyUrl],
/// [defaultHelpUrl]) and no release step has to remember to pass them. A fork
/// points at its own desk with `--dart-define`, which wins over the default.
/// An EXPLICIT EMPTY define (`--dart-define=HELP_URL=`) still hides that row,
/// because `String.fromEnvironment` falls back to its default only when the
/// define is absent; a value that is not a valid address or `https` URL is
/// refused into null the same way. That is why the getters stay nullable: a
/// surface that depends on a value is HIDDEN when it resolves to null, rather
/// than shown-and-broken, and a placeholder string would render.
///
/// The distribution channel (`DIST_CHANNEL`, [DistChannel]) and a Microsoft
/// Store build's product id (`MS_STORE_PRODUCT_ID`) are read here too, for
/// the same two reasons: they are who shipped the binary. They have NO
/// default: a build without them (a developer's) has no Check for updates
/// row.
///
/// Override at build time (a Microsoft Store build also passes
/// `--dart-define=MS_STORE_PRODUCT_ID=<id>`):
/// ```
/// flutter build apk \
///   --dart-define=SUPPORT_EMAIL=support@example.com \
///   --dart-define=PRIVACY_POLICY_URL=https://example.com/privacy \
///   --dart-define=HELP_URL=https://example.com/docs/ \
///   --dart-define=DIST_CHANNEL=apk
/// ```
library;

import 'dart:io' show File, Platform;

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'dist_channel.dart';

export 'dist_channel.dart' show DistChannel, UpdateSource;

/// A Microsoft Store product id, such as `9NBLGGH4NNS1`: twelve letters and
/// digits, which the Store's page addresses are built from.
extension type const MsStoreProductId._(String value) {
  /// Parses [raw] (case-insensitive) into an id, or returns null.
  static MsStoreProductId? tryParse(String? raw) {
    final trimmed = raw?.trim().toUpperCase() ?? '';
    if (!_shape.hasMatch(trimmed)) return null;
    return MsStoreProductId._(trimmed);
  }

  static final RegExp _shape = RegExp(r'^[0-9A-Z]{12}$');
}

/// A validated support-desk email address.
///
/// A newtype rather than a bare `String` so the launcher cannot be handed an
/// arbitrary string: the only way to obtain one is [SupportEmail.tryParse],
/// which rejects anything that is not a plain, single, header-safe address.
extension type const SupportEmail._(String value) {
  /// Parses [raw] into an address, or returns null when it is not one.
  ///
  /// STRICTER THAN RFC 5322 ON PURPOSE. This value is interpolated into a
  /// `mailto:` URI, so the risk to defend against is not an exotic-but-legal
  /// address being refused — it is a control character, a comma or a newline
  /// smuggling a second recipient, a CC or a header into the composed mail.
  /// The shape below (one `@`, no whitespace, no separators, a dotted domain)
  /// admits every address a support desk actually publishes.
  static SupportEmail? tryParse(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    if (!_shape.hasMatch(trimmed)) return null;
    return SupportEmail._(trimmed);
  }

  static final RegExp _shape = RegExp(
    r'^[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(\.[A-Za-z0-9\-]+)+$',
  );
}

/// A validated `https` policy URL.
///
/// `https` only: the app hands this to the platform browser, and an
/// attacker-supplied `javascript:` or `intent:` scheme in a build definition
/// would otherwise become a launch primitive. A policy served over plain
/// `http` is also refused — a privacy policy read over a channel anyone can
/// rewrite is worse than no link at all.
extension type const PolicyUrl._(Uri value) {
  /// Parses [raw] into an `https` URL with a host and no userinfo, or returns
  /// null.
  static PolicyUrl? tryParse(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return null;
    if (uri.scheme != 'https') return null;
    if (uri.host.isEmpty) return null;
    // Reject userinfo, as provider endpoint security does too.
    // `https://user:pass@host` hands the platform browser a
    // credential embedded in the URL, and `https://accounts.google.com@evil
    // .test` is the classic userinfo trick: a host name that reads as the
    // real one but a browser resolves against `evil.test`, the part after
    // the `@`. A build define is not code review, so this build-time value
    // gets the same treatment as any other untrusted URL.
    if (uri.userInfo.isNotEmpty) return null;
    return PolicyUrl._(uri);
  }
}

/// The published support mailbox, the default of `SUPPORT_EMAIL`.
/// Dropped for the public repo; users are directed to GitHub Issues instead.
/// Forks can pass `--dart-define=SUPPORT_EMAIL=...` to show an email row.
const String defaultSupportEmail = '';

/// The published privacy policy, the default of `PRIVACY_POLICY_URL`.
const String defaultPrivacyPolicyUrl =
    'https://asingingbird.github.io/buddy/legal/privacy-policy/';

/// The published user guide, the default of `HELP_URL`.
const String defaultHelpUrl = 'https://asingingbird.github.io/buddy/';

/// The build's support endpoints, read once from `--dart-define`, with the
/// published values as defaults.
///
/// Every About endpoint uses [current] rather than re-reading the environment.
class SupportConfig {
  const SupportConfig({
    this.email,
    this.privacyPolicy,
    this.helpCenter,
    this.channel,
    this.msStoreProductId,
  });

  /// Where a support request is sent, or null when this build has no desk.
  final SupportEmail? email;

  /// Where the privacy policy is published, or null when unset.
  final PolicyUrl? privacyPolicy;

  /// Where the user guide is published, or null when unset.
  ///
  /// Same https-only rule as [privacyPolicy]: both are handed to the platform
  /// browser from a build define.
  final PolicyUrl? helpCenter;

  /// Where this binary is distributed, or null when unset: About's Check for
  /// updates is hidden without it.
  final DistChannel? channel;

  /// A Microsoft Store build's product id, which its Check for updates row
  /// opens the Store at; that row is hidden without it.
  final MsStoreProductId? msStoreProductId;

  /// The values compiled into THIS binary.
  ///
  /// `const` reads so the defines are folded at compile time; an absent define
  /// takes the published default, an empty one is rejected by both parsers
  /// into null (the row is hidden).
  static final SupportConfig _build = SupportConfig(
    email: SupportEmail.tryParse(
      const String.fromEnvironment(
        'SUPPORT_EMAIL',
        defaultValue: defaultSupportEmail,
      ),
    ),
    privacyPolicy: PolicyUrl.tryParse(
      const String.fromEnvironment(
        'PRIVACY_POLICY_URL',
        defaultValue: defaultPrivacyPolicyUrl,
      ),
    ),
    helpCenter: PolicyUrl.tryParse(
      const String.fromEnvironment('HELP_URL', defaultValue: defaultHelpUrl),
    ),
    // A Linux build tells the .deb from the Flatpak at run time.
    channel: resolveDistChannel(
      const String.fromEnvironment('DIST_CHANNEL'),
      linux: Platform.isLinux,
      environment: Platform.environment,
      fileExists: (path) => File(path).existsSync(),
    ),
    msStoreProductId: MsStoreProductId.tryParse(
      const String.fromEnvironment('MS_STORE_PRODUCT_ID'),
    ),
  );

  static SupportConfig? _override;
  static SupportConfig? _baseline;

  /// The configuration in force: a [debugRunAs] override, else the test
  /// baseline of [debugUseUnpublishedEndpoints], else [_build].
  static SupportConfig get current => _override ?? _baseline ?? _build;

  /// The values compiled into this binary, defaults included, for a test that
  /// asserts what a build ships.
  @visibleForTesting
  static SupportConfig get compiled => _build;

  /// Makes the baseline a build WITHOUT the three published endpoints (email,
  /// privacy policy and help centre null), with this build's channel and
  /// Store product id. `test/flutter_test_config.dart` calls it before every
  /// test file, so tests keep the unconfigured world they were written for
  /// even though [compiled] now carries the published defaults.
  @visibleForTesting
  static void debugUseUnpublishedEndpoints() {
    _baseline = SupportConfig(
      channel: _build.channel,
      msStoreProductId: _build.msStoreProductId,
    );
  }

  /// Runs the app as though it had been built with [as].
  ///
  /// This is what lets a widget test assert the CONFIGURED surface: `flutter
  /// test` passes no `--dart-define`, so without an override the only provable
  /// state would be "everything hidden" — precisely the case that is not in
  /// question. Always pair with [debugReset] via `addTearDown`.
  @visibleForTesting
  static void debugRunAs(SupportConfig as) => _override = as;

  /// Drops any [debugRunAs] override, restoring the baseline: the compiled-in
  /// configuration, or the one [debugUseUnpublishedEndpoints] set.
  @visibleForTesting
  static void debugReset() => _override = null;

  /// True when this build can show the privacy policy.
  bool get canShowPrivacyPolicy => privacyPolicy != null;
}
