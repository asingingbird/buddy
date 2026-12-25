/// Composes plain support requests and opens support URLs in the user's app.
/// Nothing is sent by Buddy; the user reviews and sends their own email.
library;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:url_launcher/url_launcher.dart';

import 'support_config.dart';

/// Builds the `mailto:` for a plain support request — no report, no reference,
/// and no diagnostics: an empty message the user writes themselves.
Uri buildSupportMailto({required SupportEmail email}) =>
    _mailto(email: email, subject: 'Buddy support request', body: '');

/// Assembles a `mailto:` with a percent-encoded subject and body.
///
/// Every value goes through [Uri.encodeComponent], so a `&`, a `?` or a
/// newline in the body cannot terminate the query and start a `cc=`/`bcc=` of
/// someone else's choosing.
///
/// `encodeComponent`, NOT [Uri.queryParameters]: the latter is
/// `application/x-www-form-urlencoded`, which writes a space as `+`. RFC 6068
/// gives `+` no special meaning in a `mailto:` body, so a mail client shows it
/// literally rather than as a space.
Uri _mailto({
  required SupportEmail email,
  required String subject,
  required String body,
}) {
  final query = StringBuffer('subject=${Uri.encodeComponent(subject)}');
  if (body.isNotEmpty) query.write('&body=${Uri.encodeComponent(body)}');
  return Uri(scheme: 'mailto', path: email.value, query: query.toString());
}

/// Opens the platform mail client on [uri]. Returns false when no client
/// handled it, so the caller can say so rather than appearing to have sent
/// something.
Future<bool> launchSupportUri(Uri uri) async {
  try {
    final override = supportUriLauncher;
    if (override != null) return await override(uri);
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    // A missing mail client throws on some platforms and returns false on
    // others; both mean the same thing to the caller.
    return false;
  }
}

/// Seam for tests: when set, replaces the real launch so a test can observe the
/// composed URI without a platform channel. Nullable rather than pre-filled so
/// a test's `tearDown` restores the real behaviour by assigning null — there is
/// no stale function left installed for the next test to inherit.
@visibleForTesting
Future<bool> Function(Uri uri)? supportUriLauncher;
