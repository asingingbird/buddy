import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/private_notes.dart';

// An obfuscated release build still names the folder it was built in: the
// Dart snapshot imports the generated plugin registrant by its file URI. CI's
// folder is the runner's; the owner builds the Apple packages and the Store
// MSIX on their own Mac and Windows PC (DOC-AB34, 2026-11-30).

String _read(String path) => File(path).readAsStringSync();

/// [text] with line breaks folded, so a sentence is found however it wraps.
String _fold(String text) => text.replaceAll(RegExp(r'\s+'), ' ');

/// [text] from [start] up to (not including) [end].
String _between(String text, String start, String end) {
  final from = text.indexOf(start);
  expect(from, greaterThanOrEqualTo(0), reason: 'no "$start"');
  final to = text.indexOf(end, from + start.length);
  expect(to, greaterThan(from), reason: 'no "$end" after "$start"');
  return text.substring(from, to);
}

void main() {
  final runbook = _read('docs/RELEASE.md');
  const todoPath = 'docs/OWNER_PRIVACY_TODO.md';

  test('DOC-AB34 the runbook builds the owner-built packages outside the '
      'home folder', () {
    final local = _fold(_between(runbook, '### 4.2 Locally', '## 5. Signing'));
    expect(
      local,
      contains(
        'Build these three from a clone of the release tag in a folder '
        'outside your home folder (for example `/tmp/buddy-release` on the '
        'Mac, `C:\\b\\buddy` on the Windows PC): an obfuscated build still '
        'names the folder it was built in',
      ),
    );
    for (final (start, end) in [
      ('### 5.2 iOS', '### 5.3 macOS'),
      ('### 5.3 macOS', '### 5.4 Windows'),
      ('### 5.4 Windows', '### 5.5 Linux'),
    ]) {
      expect(
        _fold(_between(runbook, start, end)),
        contains('cloned outside your home folder (§4.2)'),
        reason: start,
      );
    }
  });

  // The checks themselves are the runbook's (§4.2), so they hold in any
  // checkout; the private checklist repeats them where it is here.
  test('DOC-AB34 §4.2 looks for a home folder in the Apple and Store '
      'packages', () {
    final local = _between(runbook, '### 4.2 Locally', '## 5. Signing');
    expect(
      local,
      contains(
        'grep -rlaE "/Users/[^/]+/" \\\n'
        '  build/ios/archive/Runner.xcarchive/Products/Applications/'
        'Runner.app "\$APP"',
      ),
    );
    expect(
      local,
      contains(
        r'grep -rlaE "[A-Za-z]:[/\\]Users[/\\]" build/windows/msix/layout',
      ),
    );
    expect(_fold(local), contains('the Developer ID export (\$APP, §5.3)'));
    expect(
      runbook,
      contains('APP="/absolute/path/to/developer-id-export/Buddy.app"'),
    );
    // Where the packages land: the MSIX layout pack_msix.dart writes.
    expect(
      _read('tool/release/pack_msix.dart'),
      contains('build/windows/msix/layout'),
    );
  });

  test(
    'DOC-AB34 the owner-privacy list says obfuscation keeps the build '
    'folder, and its checks look in the Apple and Store packages',
    skip: skipWithoutPrivateNote(todoPath),
    () {
      final todo = _read(todoPath);
      final paths = _fold(
        _between(todo, '## 5. Local paths in release binaries', '## 6. '),
      );
      expect(
        paths,
        contains(
          'Obfuscation doesn\'t remove the one in `libapp.so`: the Dart '
          'snapshot names the generated plugin registrant by its file URI',
        ),
      );
      expect(
        paths,
        contains(
          '- [ ] Build the iOS archive, the Developer ID Mac app and the '
          'Microsoft Store MSIX from a clone of the release tag outside your '
          'home folder',
        ),
      );
      final checks = _between(todo, '## Checks', 'The real name may appear');
      expect(
        checks,
        contains(
          'grep -rlaE "/Users/[^/]+/" \\\n'
          '  build/ios/archive/Runner.xcarchive/Products/Applications/'
          'Runner.app "\$APP"',
        ),
      );
      expect(
        checks,
        contains(
          r'grep -rlaE "[A-Za-z]:[/\\]Users[/\\]" build/windows/msix/layout',
        ),
      );
      // Where the packages land: the MSIX layout pack_msix.dart writes.
      expect(
        _read('tool/release/pack_msix.dart'),
        contains('build/windows/msix/layout'),
      );
    },
  );
}
