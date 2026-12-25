import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The Apple team a signed build uses is the builder's own, so the projects
/// carry none: every iOS and macOS configuration reads it from the untracked
/// apple-signing.xcconfig at the repository root (README, "Signing on your
/// own Mac"), which git ignores.
void main() {
  for (final platform in ['ios', 'macos']) {
    test('$platform: the project names no Apple team', () {
      final project = File(
        '$platform/Runner.xcodeproj/project.pbxproj',
      ).readAsStringSync();
      expect(project, isNot(contains('DEVELOPMENT_TEAM')));
      expect(project, isNot(contains('DevelopmentTeam')));
    });
  }

  test(
    'every Runner configuration reads apple-signing.xcconfig if present',
    () {
      for (final (config, include) in [
        ('ios/Flutter/Debug.xcconfig', '../../apple-signing.xcconfig'),
        ('ios/Flutter/Release.xcconfig', '../../apple-signing.xcconfig'),
        (
          'macos/Runner/Configs/AppInfo.xcconfig',
          '../../../apple-signing.xcconfig',
        ),
      ]) {
        final text = File(config).readAsStringSync();
        expect(text, contains('#include? "$include"\n'), reason: config);
        // Each include names the same file at the repository root.
        final resolved = File(config).parent.uri.resolve(include).toFilePath();
        expect(
          File(resolved).absolute.path,
          File('apple-signing.xcconfig').absolute.path,
          reason: config,
        );
      }
    },
  );

  test('git ignores apple-signing.xcconfig', () {
    final ignored = Process.runSync('git', [
      'check-ignore',
      '-q',
      '--no-index',
      'apple-signing.xcconfig',
    ]);
    expect(ignored.exitCode, 0);
  });
}
