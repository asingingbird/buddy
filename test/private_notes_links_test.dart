import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The maintainer's private notes (support/private_notes.dart) aren't part of
/// the public repository, so nothing else in it may point into them: a link
/// or path there leads nowhere for a reader of the public copy. Tests may
/// name them, to skip where they are missing.
void main() {
  test('no public file points into the private notes', () {
    final listed = Process.runSync('git', ['ls-files', '-z']);
    expect(listed.exitCode, 0);
    final files = (listed.stdout as String)
        .split('\x00')
        .where((path) => path.isNotEmpty)
        .where(
          (path) =>
              !path.startsWith('docs/review/') &&
              path != 'docs/OWNER_PRIVACY_TODO.md' &&
              path != 'docs/CODE_REVIEW_2026-10.md' &&
              !path.startsWith('test/'),
        );
    final pointer = RegExp(
      r'docs/review|\breview/[a-z0-9-]+\.md|OWNER_PRIVACY_TODO',
    );
    final found = <String>[];
    for (final path in files) {
      final file = File(path);
      if (!file.existsSync()) continue;
      final String text;
      try {
        text = file.readAsStringSync();
      } on FileSystemException {
        continue; // Not UTF-8 text: an image, a model or a font.
      }
      final lines = text.split('\n');
      for (var i = 0; i < lines.length; i++) {
        if (pointer.hasMatch(lines[i])) found.add('$path:${i + 1}');
      }
    }
    expect(found, isEmpty);
  });
}
