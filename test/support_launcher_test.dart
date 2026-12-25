import 'package:buddy/core/support_config.dart';
import 'package:buddy/core/support_launcher.dart';
import 'package:flutter_test/flutter_test.dart';

/// Support requests contain no prefilled personal data and launch safely.
void main() {
  final email = SupportEmail.tryParse('support@example.com')!;
  group('buildSupportMailto', () {
    test(
      'Given a plain support request, When composed, Then it carries a subject '
      'and no body for the user to fill in themselves',
      () {
        final uri = buildSupportMailto(email: email);
        expect(uri.scheme, 'mailto');
        expect(uri.path, 'support@example.com');
        final params = Uri.splitQueryString(uri.query);
        expect(params.containsKey('subject'), isTrue);
        expect(
          params.containsKey('body'),
          isFalse,
          reason: 'nothing about the user is pre-filled into a support mail',
        );
      },
    );
  });

  group('launchSupportUri', () {
    tearDown(() => supportUriLauncher = null);

    test(
      'Given a platform with no mail client, When launching, Then it reports '
      'failure instead of throwing',
      () async {
        supportUriLauncher = (_) => throw Exception('no handler');
        expect(await launchSupportUri(Uri.parse('mailto:a@b.com')), isFalse);
      },
    );

    test(
      'Given a handler that succeeds, When launching, Then the exact composed '
      'URI is what gets opened',
      () async {
        Uri? seen;
        supportUriLauncher = (uri) async {
          seen = uri;
          return true;
        };
        final uri = buildSupportMailto(email: email);
        expect(await launchSupportUri(uri), isTrue);
        expect(seen, uri);
      },
    );
  });
}
