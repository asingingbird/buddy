import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

import '../tool/check_release_metadata.dart' as release;

/// Round 78: the seventeenth review's platform, CI and release gaps.
void main() {
  group('PLAT-26 line 1: the metainfo follows the release', () {
    late Directory root;
    late File metainfo;
    setUp(() {
      root = Directory.systemTemp.createTempSync('r78-metainfo-');
      File('${root.path}/pubspec.yaml').writeAsStringSync(
        'description: A sufficiently descriptive fixture application\n'
        'version: 1.4.1+43\n',
      );
      final info = File('${root.path}/lib/core/app_build_info.dart');
      info.parent.createSync(recursive: true);
      info.writeAsStringSync(
        "const String appVersionName = '1.4.1';\n"
        'const int appBuildNumber = 43;\n',
      );
      metainfo = File(
        '${root.path}/linux/packaging/flatpak/io.github.asingingbird.buddy.metainfo.xml',
      );
      metainfo.parent.createSync(recursive: true);
    });
    tearDown(() => root.deleteSync(recursive: true));

    void releases(List<String> versions) => metainfo.writeAsStringSync(
      '<component>\n  <releases>\n'
      '${versions.map((v) => '    <release version="$v" date="2026-11-17"/>\n').join()}'
      '  </releases>\n</component>\n',
    );

    test('a hotfix bumped by hand without the metainfo fails the gate, '
        'locally and on the tag', () async {
      releases(['1.4.0', '1.3.0']);
      final local = await release.checkReleaseMetadata(
        root: root,
        expectedVersion: '1.4.1',
      );
      expect(local, [
        allOf(contains('metainfo'), contains('"1.4.0"'), contains('"1.4.1"')),
      ]);
      final tag = await release.checkReleaseMetadata(
        root: root,
        expectedVersion: '1.4.1',
      );
      expect(tag, contains(contains('metainfo')));
    });

    test('the metainfo naming the release passes', () async {
      releases(['1.4.1', '1.4.0']);
      expect(
        await release.checkReleaseMetadata(
          root: root,
          expectedVersion: '1.4.1',
        ),
        isEmpty,
      );
    });

    test('the repository itself passes', () async {
      expect(await release.checkReleaseMetadata(), isEmpty);
    });
  });

  group('IMP-33: the CI test split', () {
    late String script;
    late List<String> allFiles;
    setUpAll(() {
      final jobs =
          (loadYaml(File('.github/workflows/ci.yml').readAsStringSync())
                  as YamlMap)['jobs']
              as YamlMap;
      final steps = ((jobs['test'] as YamlMap)['steps'] as YamlList)
          .whereType<YamlMap>();
      script =
          steps.singleWhere((step) => step['name'] == 'Test')['run'] as String;
      allFiles =
          Directory('test')
              .listSync(recursive: true)
              .whereType<File>()
              .map((file) => file.path)
              .where((path) => path.endsWith('_test.dart'))
              .toList()
            ..sort();
    });

    /// Runs the Test step as job [index] of [total], with `flutter test`
    /// replaced by printing the files it was given.
    Future<ProcessResult> run(int index, int total, {String? directory}) {
      expect(script, contains(r'${{ strategy.job-index }}'));
      expect(script, contains(r'${{ strategy.job-total }}'));
      final body = script
          .replaceAll(r'${{ strategy.job-index }}', '$index')
          .replaceAll(r'${{ strategy.job-total }}', '$total')
          .replaceAll('flutter test ', "printf 'FILE %s\\n' ");
      return Process.run('bash', [
        '-e',
        '-c',
        body,
      ], workingDirectory: directory);
    }

    for (final total in [4, 3]) {
      test('$total jobs run every test file exactly once', () async {
        final seen = <String>[];
        for (var index = 0; index < total; index++) {
          final result = await run(index, total);
          expect(result.exitCode, 0, reason: '${result.stderr}');
          seen.addAll(
            '${result.stdout}'
                .split('\n')
                .where((line) => line.startsWith('FILE '))
                .map((line) => line.substring(5)),
          );
        }
        expect(seen..sort(), allFiles);
      });
    }

    test(
      'a job that selects no files fails instead of running the suite',
      () async {
        final empty = Directory.systemTemp.createTempSync('r78-shard-');
        addTearDown(() => empty.deleteSync(recursive: true));
        Directory('${empty.path}/test').createSync();
        final none = await run(0, 4, directory: empty.path);
        expect(none.exitCode, isNot(0));
        expect('${none.stdout}', isNot(contains('FILE')));
        // No test directory at all: find prints nothing and fails.
        Directory('${empty.path}/test').deleteSync();
        final missing = await run(0, 4, directory: empty.path);
        expect(missing.exitCode, isNot(0));
      },
    );

    test('a failing find stops the job even when it printed files', () async {
      // find exits 1 on a directory it can't read, after printing the rest.
      // Without pipefail awk's 0 would win and the job would test only part
      // of the suite.
      final root = Directory.systemTemp.createTempSync('r78-shard-');
      final locked = Directory('${root.path}/test/locked')
        ..createSync(recursive: true);
      addTearDown(() {
        Process.runSync('chmod', ['755', locked.path]);
        root.deleteSync(recursive: true);
      });
      File('${root.path}/test/a_test.dart').writeAsStringSync('');
      Process.runSync('chmod', ['000', locked.path]);
      final find = Process.runSync('find', [
        'test',
        '-name',
        '*_test.dart',
      ], workingDirectory: root.path);
      expect(find.exitCode, isNot(0), reason: 'find must fail here');
      expect('${find.stdout}', contains('test/a_test.dart'));
      final result = await run(0, 1, directory: root.path);
      expect(result.exitCode, isNot(0));
      expect('${result.stdout}', isNot(contains('FILE')));
    });

    test('the matrix is the only place that sets the job count', () {
      final ci = File('.github/workflows/ci.yml').readAsStringSync();
      expect(ci, isNot(contains('of 4)')));
      expect(script, isNot(contains('% 4')));
      expect(script, isNot(contains('matrix.shard')));
    });
  });

  test('IMP-34: make upgrade fails when flutter analyze fails', () async {
    // The SDK's own VM, not flutter/bin/dart's wrapper script, so the fakes
    // below are the only flutter and dart on PATH.
    final wrapper = (await Process.run('bash', [
      '-c',
      'command -v dart',
    ])).stdout.toString().trim();
    final vm = File('${File(wrapper).parent.path}/cache/dart-sdk/bin/dart');
    final dart = vm.existsSync() ? vm.path : wrapper;
    expect(dart, isNotEmpty);
    final bin = Directory.systemTemp.createTempSync('r78-upgrade-');
    addTearDown(() => bin.deleteSync(recursive: true));
    final log = File('${bin.path}/calls.log');
    for (final name in ['flutter', 'dart']) {
      final fake = File('${bin.path}/$name')
        ..writeAsStringSync(
          '#!/bin/sh\n'
          'echo "$name \$*" >> "${log.path}"\n'
          '${name == 'dart' ? 'if [ "\$1" = run ] && [ "\$2" = tool/verify.dart ]; then exec "$dart" "${File('tool/verify.dart').absolute.path}"; fi\n' : ''}'
          '[ "\$1" = analyze ] && exit 1\n'
          'exit 0\n',
        );
      Process.runSync('chmod', ['+x', fake.path]);
    }
    final result = await Process.run(
      dart,
      [File('tool/run.dart').absolute.path, 'upgrade-major'],
      workingDirectory: bin.path,
      environment: {
        'PATH': '${bin.path}:/usr/bin:/bin',
        'HOME': Platform.environment['HOME'] ?? bin.path,
      },
      includeParentEnvironment: false,
    );
    expect(log.readAsStringSync(), contains('flutter analyze'));
    expect(result.exitCode, isNot(0), reason: '${result.stdout}');
    expect('${result.stdout}', isNot(contains('Upgraded.')));
  });
}
