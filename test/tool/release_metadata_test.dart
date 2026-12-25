import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

import '../../tool/check_release_metadata.dart' as release;
import '../../tool/verify.dart' show verificationCommands;

void main() {
  late Directory root;
  setUp(() {
    root = Directory.systemTemp.createTempSync('release-metadata-');
    File('${root.path}/pubspec.yaml').writeAsStringSync(
      'description: A sufficiently descriptive fixture application\nversion: 1.2.3+4\n',
    );
    final info = File('${root.path}/lib/core/app_build_info.dart');
    info.parent.createSync(recursive: true);
    info.writeAsStringSync(
      "const String appVersionName = '1.2.3';\nconst int appBuildNumber = 4;\n",
    );
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('local and --release modes succeed on valid metadata', () async {
    expect(await release.checkReleaseMetadata(root: root), isEmpty);
    final local = await Process.run(
      'dart',
      [File('tool/check_release_metadata.dart').absolute.path],
      workingDirectory: root.path,
      runInShell: Platform.isWindows,
    );
    expect(local.exitCode, 0, reason: '${local.stderr}');
    expect(local.stdout, contains('Local release metadata OK'));

    final rel = await Process.run(
      'dart',
      [File('tool/check_release_metadata.dart').absolute.path, '--release'],
      workingDirectory: root.path,
      runInShell: Platform.isWindows,
    );
    expect(rel.exitCode, 0, reason: '${rel.stderr}');
    expect(rel.stdout, contains('Release metadata OK'));
  });

  test('rejects placeholders, malformed and mismatched versions', () async {
    final pubspec = File('${root.path}/pubspec.yaml');
    pubspec.writeAsStringSync(
      'description: A new Flutter project\nversion: malformed\n',
    );
    final failures = await release.checkReleaseMetadata(root: root);
    expect(failures, contains(contains('template placeholder')));
    expect(failures, contains(contains('not `<build-name>+<build-number>`')));
    pubspec.writeAsStringSync(
      'description: A sufficiently descriptive fixture application\nversion: 1.2.4+5\n',
    );
    final mismatch = await release.checkReleaseMetadata(
      root: root,
      expectedVersion: '1.2.3',
    );
    expect(mismatch, contains(contains('displayed version differs')));
    expect(mismatch, contains(contains('version mismatch')));
  });

  test(
    'push and PR verification precedes builds without ownership dependency',
    () {
      final workflow =
          loadYaml(File('.github/workflows/ci.yml').readAsStringSync())
              as YamlMap;
      final triggers = workflow['on'] as YamlMap;
      expect(triggers.keys, containsAll(['push', 'pull_request']));
      final jobs = workflow['jobs'] as YamlMap;
      final steps = ((jobs['analyze'] as YamlMap)['steps'] as YamlList)
          .whereType<YamlMap>()
          .toList();
      final shared = steps.singleWhere(
        (step) => step['run'] == 'dart run tool/verify.dart',
      );
      expect(shared.containsKey('if'), isFalse);
      expect(shared.containsKey('continue-on-error'), isFalse);
      final commands = [
        for (final command in verificationCommands)
          '${command.executable} ${command.arguments.join(' ')}',
      ];
      final local = commands.indexOf(
        'dart run tool/check_release_metadata.dart',
      );
      final analyze = commands.indexOf('flutter analyze');
      expect(local, greaterThanOrEqualTo(0));
      expect(local, lessThan(analyze));
      final testSteps = ((jobs['test'] as YamlMap)['steps'] as YamlList)
          .whereType<YamlMap>();
      expect(
        testSteps.where((step) => step['name'] == 'Test').single['run'],
        contains('flutter test'),
      );
      expect(commands[local], 'dart run tool/check_release_metadata.dart');
      expect(
        File('.github/workflows/ci.yml').readAsStringSync(),
        isNot(contains('FLATHUB_VERIFICATION_TOKEN')),
      );
      expect((jobs['build'] as YamlMap)['needs'], ['analyze', 'test']);
    },
  );
}
