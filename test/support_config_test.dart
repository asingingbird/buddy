import 'package:buddy/core/support_config.dart';
import 'package:flutter_test/flutter_test.dart';

/// The gate between a build definition and two things the app will hand to the
/// operating system: a mail recipient and a URL to open.
///
/// WHAT THESE TESTS PROTECT: `--dart-define` values are not user input, but
/// they are not code review either — a fork, a CI job or a typo can put
/// anything in them. Parsing them into [SupportEmail]/[PolicyUrl] here is the
/// single place that decides whether a surface exists at all, so a value that
/// slips through does not merely render badly: it launches.
void main() {
  group('SupportEmail.tryParse', () {
    test(
      'Given a plain support address, When parsed, Then it is accepted verbatim',
      () {
        expect(
          SupportEmail.tryParse('support@example.com')?.value,
          'support@example.com',
        );
        expect(
          SupportEmail.tryParse('help.desk+reports@sub.example.co.uk')?.value,
          'help.desk+reports@sub.example.co.uk',
        );
      },
    );

    test('Given surrounding whitespace, When parsed, Then it is trimmed rather '
        'than rejected', () {
      expect(
        SupportEmail.tryParse('  support@example.com \n')?.value,
        'support@example.com',
      );
    });

    test('Given an unset or blank define, When parsed, Then it is null', () {
      expect(SupportEmail.tryParse(''), isNull);
      expect(SupportEmail.tryParse('   '), isNull);
      expect(SupportEmail.tryParse(null), isNull);
    });

    test(
      'Given a value that could smuggle a second recipient or a header, When '
      'parsed, Then it is refused',
      () {
        // Each of these would otherwise reach a mailto: path segment, where a
        // comma adds a recipient and a newline can start a header.
        for (final hostile in [
          'a@example.com,b@evil.test',
          'a@example.com;b@evil.test',
          'a@example.com\nbcc:b@evil.test',
          'a@example.com?cc=b@evil.test',
          'a@example.com b@evil.test',
          'Support <a@example.com>',
          'a@example.com%0Abcc:b@evil.test',
        ]) {
          expect(
            SupportEmail.tryParse(hostile),
            isNull,
            reason: '$hostile must not become a mailto recipient',
          );
        }
      },
    );

    test('Given a non-address shape, When parsed, Then it is refused', () {
      for (final bad in ['support', 'support@', '@example.com', 'a@b']) {
        expect(SupportEmail.tryParse(bad), isNull, reason: bad);
      }
    });
  });

  group('PolicyUrl.tryParse', () {
    test('Given an https policy URL, When parsed, Then it is accepted', () {
      final url = PolicyUrl.tryParse('https://example.com/privacy');
      expect(url?.value, Uri.parse('https://example.com/privacy'));
    });

    test('Given an unset define, When parsed, Then it is null', () {
      expect(PolicyUrl.tryParse(''), isNull);
      expect(PolicyUrl.tryParse(null), isNull);
    });

    test(
      'Given a scheme that is not https, When parsed, Then it is refused',
      () {
        // `javascript:`/`intent:` would be a launch primitive; plain http is a
        // policy anyone on the path can rewrite.
        for (final bad in [
          'http://example.com/privacy',
          'javascript:alert(1)',
          'intent://evil.test',
          'file:///etc/passwd',
          'https:///no-host',
        ]) {
          expect(PolicyUrl.tryParse(bad), isNull, reason: bad);
        }
      },
    );

    test('Given a URL carrying userinfo, When parsed, Then it is refused', () {
      // A build define is not code review: `https://user:pass@host` opens the
      // platform browser with credentials embedded in the URL, and
      // `https://accounts.google.com@evil.test` is the classic userinfo
      // trick — a host that reads as the real one but resolves to `evil.test`.
      // Neither is a policy URL this app should ever hand to `launchUrl`.
      for (final hostile in [
        'https://user:pass@example.com/privacy',
        'https://user@example.com/privacy',
        'https://accounts.google.com@evil.test/privacy',
        'https://support%40example.com@evil.test',
      ]) {
        expect(
          PolicyUrl.tryParse(hostile),
          isNull,
          reason: '$hostile must not carry credentials to the browser',
        );
      }
    });
  });

  group('SupportConfig', () {
    test('Given neither endpoint, When asked, Then both surfaces are off', () {
      const config = SupportConfig();
      expect(config.email, isNull);
      expect(config.canShowPrivacyPolicy, isFalse);
    });

    test('Given only an email, When asked, Then support is on and the policy '
        'link stays off', () {
      final config = SupportConfig(
        email: SupportEmail.tryParse('support@example.com'),
      );
      expect(config.email, isNotNull);
      expect(
        config.canShowPrivacyPolicy,
        isFalse,
        reason: 'the two endpoints are configured independently',
      );
    });

    test('Given only a policy URL, When asked, Then the policy link is on and '
        'contact support stays off', () {
      final config = SupportConfig(
        privacyPolicy: PolicyUrl.tryParse('https://example.com/privacy'),
      );
      expect(config.canShowPrivacyPolicy, isTrue);
      expect(config.email, isNull);
    });

    test('Given the test baseline, When reading the current config, Then both '
        'are unset', () {
      // The published values are compiled in (support_defaults_test.dart),
      // but test/flutter_test_config.dart starts every test file as an
      // unconfigured build: a test sees a support row only when it asks for
      // one with SupportConfig.debugRunAs.
      expect(SupportConfig.current.email, isNull);
      expect(SupportConfig.current.canShowPrivacyPolicy, isFalse);
    });
  });
}
