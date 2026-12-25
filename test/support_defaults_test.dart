import 'dart:io';

import 'package:buddy/core/support_config.dart';
import 'package:flutter_test/flutter_test.dart';

/// The public endpoints are compiled in as defaults; `--dart-define` overrides
/// them and an empty define hides a row. In the public repo the support email
/// is dropped (`''`) so users are directed to GitHub Issues instead.
void main() {
  group('the compiled defaults', () {
    test('drop the support email and parse two https URLs', () {
      final compiled = SupportConfig.compiled;
      expect(defaultSupportEmail, isEmpty);
      expect(SupportEmail.tryParse(defaultSupportEmail), isNull);
      expect(compiled.email, isNull);
      expect(PolicyUrl.tryParse(defaultPrivacyPolicyUrl), isNotNull);
      expect(PolicyUrl.tryParse(defaultHelpUrl), isNotNull);
      expect(compiled.privacyPolicy?.value.toString(), defaultPrivacyPolicyUrl);
      expect(compiled.helpCenter?.value.toString(), defaultHelpUrl);
      expect(compiled.helpCenter?.value.scheme, 'https');
      expect(compiled.privacyPolicy?.value.scheme, 'https');
    });

    test('equal the values in docs/RELEASE.md §5.1\'s table', () {
      final text = File('docs/RELEASE.md').readAsStringSync();
      String cell(String name) {
        final m = RegExp(
          '^\\| `$name` \\| `([^`]*)` \\|\$',
          multiLine: true,
        ).firstMatch(text);
        expect(m, isNotNull, reason: '$name row of §5.1');
        return m![1]!;
      }

      expect(cell('SUPPORT_EMAIL'), defaultSupportEmail);
      expect(cell('PRIVACY_POLICY_URL'), defaultPrivacyPolicyUrl);
      expect(cell('HELP_URL'), defaultHelpUrl);
    });
  });

  group('the test baseline', () {
    test(
      'is unconfigured: no email, policy or help, as before the defaults',
      () {
        final current = SupportConfig.current;
        expect(current.email, isNull);
        expect(current.privacyPolicy, isNull);
        expect(current.helpCenter, isNull);
        expect(current.channel, SupportConfig.compiled.channel);
        expect(
          current.msStoreProductId,
          SupportConfig.compiled.msStoreProductId,
        );
      },
    );

    test('debugRunAs overrides it and debugReset restores the baseline', () {
      SupportConfig.debugRunAs(
        SupportConfig(
          email: SupportEmail.tryParse('support@example.com'),
          privacyPolicy: SupportConfig.compiled.privacyPolicy,
          helpCenter: SupportConfig.compiled.helpCenter,
        ),
      );
      expect(SupportConfig.current.email?.value, 'support@example.com');
      SupportConfig.debugReset();
      expect(SupportConfig.current.email, isNull);
      expect(SupportConfig.current.helpCenter, isNull);
    });
  });
}
