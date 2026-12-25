import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// The choices the owner kept as built on 2026-11-30 (the twenty-third
// review's second choices page): DESIGN.md states each as the owner's.

String _prose(String path) =>
    File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');

void main() {
  final design = _prose('DESIGN.md');

  const credits = <String, String>{
    'LAN-LOCAL-DEFAULTS A':
        "and Android's support for it varies; owner, 2026-11-30, "
        'LAN-LOCAL-DEFAULTS A)',
    'LAN-LOCAL-DEFAULTS A (Android declares nothing)':
        'would allow every internet host (owner, 2026-11-30, '
        'LAN-LOCAL-DEFAULTS A)',
    'LAN-OVERRIDE-CHECK A':
        'in the engine\'s health check and on restore (owner, 2026-11-30, '
        'LAN-OVERRIDE-CHECK A)',
    'AGENT-MARK-HINT A':
        'does not hear them (owner, 2026-11-30, AGENT-MARK-HINT A)',
    'DRAW-RETRY-FOLLOWUPS A':
        'holds an image (owner, 2026-11-30, DRAW-RETRY-FOLLOWUPS A)',
    'IPAD-CMDV A':
        'iOS may ask its question for ⌘V (owner, 2026-11-30, IPAD-CMDV A)',
    'REMEDY-BALANCE A':
        'the short “to start.” (owner, 2026-11-30, REMEDY-BALANCE A)',
    'XC723-CLAUSE A': 'the two guards, 2026-11-30, XC723-CLAUSE A)',
    'TR01-LANGUAGE A':
        'as a failure\'s line does (owner, 2026-11-30, TR01-LANGUAGE A)',
    'SET53-STOP A':
        'keeps its request to the end (owner, 2026-11-30, SET53-STOP A; '
        'SET-52.5 A)',
  };

  for (final e in credits.entries) {
    test('${e.key}: DESIGN.md states it as the owner\'s', () {
      expect(design, contains(e.value));
    });
  }

  test('the details the owner kept are stated', () {
    expect(design, contains('an iPad\'s hardware ⌘V'));
    expect(design, contains('Stop on Refresh tools stops the request'));
    expect(design, contains('keeps the language it appeared in'));
    expect(design, contains('refused nowhere while it is typed'));
    expect(design, contains('a VoiceOver user who turned Speak Hints off'));
    expect(design, isNot(contains("builder's default")));
    expect(design, isNot(contains("builders' defaults")));
    expect(design, isNot(contains('has not confirmed')));
  });
}
