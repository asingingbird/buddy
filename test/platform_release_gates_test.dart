import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

import '../tool/verify.dart' show verificationCommands;
import 'support/private_notes.dart';
import 'support/release_gate_guard.dart';

void main() {
  for (final workflow in ['ci', 'release']) {
    test(
      '$workflow enforces a present lockfile for every dependency working directory',
      () async {
        final document =
            loadYaml(File('.github/workflows/$workflow.yml').readAsStringSync())
                as YamlMap;
        final jobs = document['jobs'] as YamlMap;
        // Before any command that would resolve packages itself (REG-303
        // line 27); the expanded runner below doesn't count for this.
        expect(lockfileOrderFailures(jobs), isEmpty);
        final trackedLocks = await Process.run('git', [
          'ls-files',
          'packages/*/pubspec.lock',
        ]);
        expect(trackedLocks.exitCode, 0);
        final packageDirectories = (trackedLocks.stdout as String)
            .split('\n')
            .where((path) => path.endsWith('/pubspec.lock'))
            .map(
              (path) => path.substring(0, path.length - '/pubspec.lock'.length),
            )
            .toSet();
        expect(packageDirectories, isNotEmpty);
        final verifiedPackages = <String>{};
        for (final job in jobs.values.cast<YamlMap>()) {
          for (final step in releaseGateSteps(job)) {
            final command = step['run'] as String? ?? '';
            if (!command.contains('pub get --enforce-lockfile')) continue;
            final directory = step['working-directory'] as String? ?? '.';
            final lock = File('$directory/pubspec.lock');
            expect(
              lock.existsSync(),
              isTrue,
              reason: '$workflow resolves $directory with lock enforcement',
            );
            final resolution = loadYaml(lock.readAsStringSync()) as YamlMap;
            expect((resolution['packages'] as YamlMap).isNotEmpty, isTrue);
            // An untracked local lock can hide a clean-checkout CI failure.
            final tracked = await Process.run('git', [
              'ls-files',
              '--error-unmatch',
              lock.path,
            ]);
            expect(
              tracked.exitCode,
              0,
              reason: '$workflow must ship ${lock.path}',
            );
            if (packageDirectories.contains(directory)) {
              final manifest =
                  loadYaml(File('$directory/pubspec.yaml').readAsStringSync())
                      as YamlMap;
              final dependencies = manifest['dependencies'] as YamlMap?;
              final sdk = dependencies?.containsKey('flutter') == true
                  ? 'flutter'
                  : 'dart';
              expect(command, contains('$sdk pub get --enforce-lockfile'));
              expect(command, contains('$sdk analyze'));
              expect(command, contains('$sdk test'));
              if (workflow == 'ci' || identical(job, jobs['verify'])) {
                verifiedPackages.add(directory);
              }
            }
          }
        }
        expect(
          verifiedPackages,
          containsAll(packageDirectories),
          reason: '$workflow must independently verify every tracked package',
        );
        final analyzer =
            loadYaml(File('analysis_options.yaml').readAsStringSync())
                as YamlMap;
        expect(
          (analyzer['analyzer'] as YamlMap)['exclude'],
          contains('packages/**'),
        );
      },
    );
  }

  // PLAT-33 line 5: the root analysis excludes packages/**, and its comment
  // said every package there is analyzed in CI and release verify, while
  // only dart_onnx was. Each path dependency under packages/ is named, and
  // what it says matches tool/verify.dart.
  test('analysis_options names each package under packages/ as analyzed by '
      'tool/verify.dart or not analyzed, and is right', () {
    final pubspec =
        loadYaml(File('pubspec.yaml').readAsStringSync()) as YamlMap;
    final packages = <String>{
      for (final section in ['dependencies', 'dev_dependencies'])
        for (final dependency
            in ((pubspec[section] as YamlMap?)?.values ?? const <Object?>[]))
          if (dependency is YamlMap &&
              '${dependency['path']}'.startsWith('packages/'))
            '${dependency['path']}',
    };
    expect(packages, isNotEmpty);
    final analyzed = {
      for (final command in verificationCommands)
        if (command.arguments.contains('analyze') &&
            command.workingDirectory != null)
          command.workingDirectory!,
    };
    // The comment lines right above `- packages/**`, as one text.
    final lines = File('analysis_options.yaml').readAsLinesSync();
    final exclude = lines.indexWhere((l) => l.trim() == '- packages/**');
    expect(exclude, isNot(-1));
    final comment = [
      for (final line
          in lines
              .take(exclude)
              .toList()
              .reversed
              .takeWhile((l) => l.trim().startsWith('#')))
        line.trim().substring(1).trim(),
    ].reversed.join(' ');
    for (final package in packages) {
      final at = comment.indexOf('$package:');
      expect(at, isNot(-1), reason: '$package is named');
      final next = comment.indexOf('packages/', at + package.length);
      final said = comment.substring(at, next == -1 ? null : next);
      expect(
        said.contains('not analyzed'),
        !analyzed.contains(package),
        reason: '$package: "$said"',
      );
    }
  });

  test('macOS Release enables hardened runtime for Developer ID export', () {
    final release = File(
      'macos/Runner/Configs/Release.xcconfig',
    ).readAsStringSync();
    expect(
      release,
      matches(
        RegExp(r'^ENABLE_HARDENED_RUNTIME\s*=\s*YES\s*$', multiLine: true),
      ),
    );
  });

  test(
    'Flatpak uses its implicit own-name permission and release lints the manifest',
    () {
      final manifest =
          loadYaml(
                File(
                  'linux/packaging/flatpak/io.github.asingingbird.buddy.yml',
                ).readAsStringSync(),
              )
              as YamlMap;
      final appId = manifest['app-id'] as String;
      expect(manifest['finish-args'], isNot(contains('--own-name=$appId')));
      final workflow =
          loadYaml(File('.github/workflows/release.yml').readAsStringSync())
              as YamlMap;
      final steps =
          ((workflow['jobs'] as YamlMap)['build'] as YamlMap)['steps']
              as YamlList;
      expect(
        steps
            .whereType<YamlMap>()
            .map((step) => step['run'])
            .whereType<String>(),
        contains(
          predicate<String>(
            (run) =>
                run.contains('flatpak-builder-lint') &&
                run.contains('io.github.asingingbird.buddy.yml'),
          ),
        ),
      );
    },
  );

  test('a tag runs every gate a pull request runs', () {
    YamlMap jobs(String workflow) =>
        (loadYaml(File('.github/workflows/$workflow.yml').readAsStringSync())
                as YamlMap)['jobs']
            as YamlMap;
    Iterable<YamlMap> steps(Object? job) =>
        ((job as YamlMap)['steps'] as YamlList).whereType<YamlMap>();
    final ci = jobs('ci');
    final release = jobs('release');
    // A tag pushed from a branch that never went through a PR: every job CI's
    // builds wait for has its commands in release's verify, which its builds
    // wait for. CI's test jobs each run a share of the files; verify runs the
    // whole suite in one `flutter test`.
    final gates = ((ci['build'] as YamlMap)['needs'] as YamlList)
        .cast<String>();
    expect(gates, containsAll(['analyze', 'test']));
    expect((release['build'] as YamlMap)['needs'], contains('verify'));
    expect(releaseGateFailures(ci, release), isEmpty);
    // The Kotlin unit tests, the only tests of Android's incoming-file code.
    final kotlin = steps(
      ci['build'],
    ).singleWhere((step) => '${step['run']}'.contains('testDebugUnitTest'));
    final releaseKotlin = steps(release['build']).where(
      (step) =>
          step['run'] == kotlin['run'] &&
          step['working-directory'] == kotlin['working-directory'],
    );
    expect(releaseKotlin, hasLength(1));
    expect('${releaseKotlin.single['if']}', contains('android'));
    // PLAT-44 line 15: the Linux runner's native tests (incoming file
    // forwarding and its inbox), which no Dart test builds, run in both Linux
    // build legs, after the step that installs gio's headers.
    for (final (job, target) in [
      (ci['build'], 'Linux'),
      (release['build'], 'linux'),
    ]) {
      final all = steps(job).toList();
      final native = all.indexWhere(
        (step) => '${step['run']}'.contains(
          'bash tool/platform/check_linux_forwarded_paths.sh',
        ),
      );
      expect(native, isNonNegative, reason: target);
      expect('${all[native]['if']}', "matrix.target == '$target'");
      expect(
        native,
        greaterThan(
          all.indexWhere((step) => '${step['run']}'.contains('libgtk-3-dev')),
        ),
      );
    }
  });

  // PLAT-35 line 2: CI runs the daylight-saving cases again in New York; a
  // hotfix tag, which only release's verify tests, ran them in UTC only,
  // where they skip, and the guard reduced CI's zone step to `flutter test`.
  test('a CI test step run in its own zone needs the same step in verify', () {
    /// The workflow's jobs as plain maps and lists, to edit a copy.
    Map<dynamic, dynamic> jobs(String workflow) =>
        jsonDecode(
              jsonEncode(
                (loadYaml(
                      File(
                        '.github/workflows/$workflow.yml',
                      ).readAsStringSync(),
                    )
                    as YamlMap)['jobs'],
              ),
            )
            as Map<dynamic, dynamic>;
    List<dynamic> steps(Map<dynamic, dynamic> jobs, String job) =>
        (jobs[job] as Map<dynamic, dynamic>)['steps'] as List<dynamic>;
    bool inZone(Object? step) =>
        step is Map && step['env'] is Map && (step['env'] as Map)['TZ'] != null;

    final ci = jobs('ci');
    final zone = steps(ci, 'test').where(inZone).single as Map;
    expect((zone['env'] as Map)['TZ'], 'America/New_York');
    final run = (zone['run'] as String).trim();
    // PLAT-44 line 13: Call's local-time check runs only off UTC.
    expect(
      run,
      'flutter test test/fx_history_utc_date_test.dart '
      'test/weather_panel_l10n_test.dart test/call_free_talk_test.dart',
    );
    expect(releaseGateFailures(ci, jobs('release')), isEmpty);

    final missing = 'verify misses test: $run (env TZ=America/New_York)';
    for (final (name, edit) in <(String, void Function(List<dynamic>))>[
      ('removed', (s) => s.removeWhere(inZone)),
      ('without its zone', (s) => (s.singleWhere(inZone) as Map).remove('env')),
      (
        'in UTC',
        (s) => ((s.singleWhere(inZone) as Map)['env'] as Map)['TZ'] = 'UTC',
      ),
    ]) {
      final release = jobs('release');
      edit(steps(release, 'verify'));
      expect(
        releaseGateFailures(ci, release),
        contains(missing),
        reason: 'verify\'s zone step $name',
      );
    }
    // The whole suite in New York instead is not the suite CI runs.
    final release = jobs('release');
    final verify = steps(release, 'verify');
    verify.removeWhere(inZone);
    (verify.singleWhere((s) => (s as Map)['run'] == 'flutter test')
        as Map)['env'] = {
      'TZ': 'America/New_York',
    };
    expect(
      releaseGateFailures(ci, release),
      containsAll([missing, 'verify misses test: flutter test']),
    );
  });

  test('Flatpak checklist grants sandbox read access', () {
    final checks = File('docs/review/checks.md').readAsStringSync();
    expect(
      checks,
      contains(
        r'flatpak run --filesystem="$PWD":ro --command=flatpak-builder-lint',
      ),
    );
    expect(checks, contains('does not make a failing bare lint exit 0'));
  }, skip: skipWithoutPrivateNote('docs/review/checks.md'));

  test('git ignores the signing keys the manual release steps use', () async {
    // docs/RELEASE.md notarizes with `--key AuthKey.p8`, in the checkout;
    // Android's key and keystores, Apple's certificates and profiles sit
    // beside it, and a Windows code-signing file (.pfx), which the runbook
    // no longer uses (PLAT-33.1 B), stays ignored too.
    const keys = [
      'cert.pfx',
      'windows/cert.pfx',
      'AuthKey.p8',
      'ios/AuthKey_ABC123.p8',
      'dist.p12',
      'macos/x.provisionprofile',
      'ios/x.mobileprovision',
      'android/key.properties',
      'android/app/upload.keystore',
      'upload.jks',
    ];
    final result = await Process.run('git', ['check-ignore', ...keys]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect((result.stdout as String).trim().split('\n'), keys);
  });

  group('glibc bundle guard', () {
    late Directory root;
    late Directory bundle;
    late Directory bin;
    final script = File('linux/packaging/check_glibc.sh').absolute.path;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('buddy-glibc-gate-');
      bundle = await Directory('${root.path}/bundle').create();
      bin = await Directory('${root.path}/bin').create();
      for (final name in ['find', 'dpkg', 'mktemp', 'rm']) {
        await Link('${bin.path}/$name').create('/usr/bin/$name');
      }
    });
    tearDown(() => root.delete(recursive: true));

    Future<void> tool(String name, String body) async {
      final file = File('${bin.path}/$name');
      if (await FileSystemEntity.isLink(file.path)) {
        await Link(file.path).delete();
      }
      await file.writeAsString('#!/bin/bash\n$body\n');
      final permission = await Process.run('/bin/chmod', ['+x', file.path]);
      expect(permission.exitCode, 0);
    }

    Future<ProcessResult> check([String? directory]) => Process.run(
      '/bin/bash',
      [script, directory ?? bundle.path],
      environment: {'PATH': bin.path},
      includeParentEnvironment: true,
    );

    Future<void> elf() => File(
      '${bundle.path}/arbitrary-name',
    ).writeAsBytes([0x7f, 0x45, 0x4c, 0x46, 1]);

    test('missing and empty bundle directories never report success', () async {
      await tool('objdump', "printf 'GLIBC_2.39\\n'");
      expect((await check('${root.path}/missing')).exitCode, isNot(0));
      final empty = await check();
      expect(empty.exitCode, isNot(0));
      expect(empty.stdout, isNot(contains('within')));
    });

    test('missing objdump and failed enumeration fail closed', () async {
      await elf();
      expect((await check()).exitCode, isNot(0));
      await tool('objdump', "printf 'GLIBC_2.39\\n'");
      await tool('find', 'exit 7');
      expect((await check()).exitCode, isNot(0));
    });

    test(
      'objdump failure is not mistaken for an ELF with no requirements',
      () async {
        await elf();
        await tool('objdump', 'exit 9');
        final result = await check();
        expect(result.exitCode, isNot(0));
        expect(result.stdout, isNot(contains('within')));
      },
    );

    test(
      'ELF magic is scanned regardless of filename and versions enforce ceiling',
      () async {
        await elf();
        await tool('objdump', "printf 'GLIBC_2.17 GLIBC_2.39\\n'");
        expect((await check()).exitCode, 0);
        await tool('objdump', "printf 'GLIBC_2.40\\n'");
        expect((await check()).exitCode, isNot(0));
      },
    );
  }, skip: !Platform.isLinux);
}
