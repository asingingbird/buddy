import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The three public support values (SUPPORT_EMAIL, PRIVACY_POLICY_URL,
/// HELP_URL) are compiled-in defaults (owner, 2026-11-30: "do A"), so the
/// release workflow passes none of them. This replaces PLAT-33 line 9's
/// "Validate public support configuration" step: an EMPTY Actions variable
/// would now become an empty define, which hides its row, so the workflow
/// must not read the variables at all. The defaults' own validity is pinned
/// by test/support_defaults_test.dart.
void main() {
  final workflow = File('.github/workflows/release.yml').readAsStringSync();

  for (final name in ['SUPPORT_EMAIL', 'PRIVACY_POLICY_URL', 'HELP_URL']) {
    test('release.yml never mentions $name', () {
      expect(workflow, isNot(contains(name)));
    });
  }

  test('release.yml reads no Actions variable into a dart-define', () {
    for (final line in workflow.split('\n')) {
      if (line.contains('--dart-define')) {
        expect(line, isNot(contains(r'${{')), reason: line);
        expect(line, isNot(matches(r'--dart-define=\w+=\s*"?$')), reason: line);
      }
    }
  });

  test('release.yml has no support-configuration validation step', () {
    expect(workflow, isNot(contains('Validate public support configuration')));
  });
}
