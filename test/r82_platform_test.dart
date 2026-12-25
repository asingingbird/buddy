import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

import '../tool/check_release_metadata.dart' show checkReleaseMetadata;
import '../tool/model_mirror/src/prepare.dart' show StagedFile;
import '../tool/model_mirror/src/upload.dart' show UploadReceipt;
import '../tool/verify.dart' show verificationCommands;
import 'support/mirror_receipt.dart';
import 'support/release_gate_guard.dart';

/// A workflow's jobs as plain maps and lists, so a test can edit a copy.
Map<dynamic, dynamic> _jobs(String name) =>
    jsonDecode(
          jsonEncode(
            (loadYaml(File('.github/workflows/$name.yml').readAsStringSync())
                as YamlMap)['jobs'],
          ),
        )
        as Map<dynamic, dynamic>;

List<Map<dynamic, dynamic>> _steps(Map<dynamic, dynamic> jobs, String job) =>
    ((jobs[job] as Map<dynamic, dynamic>)['steps'] as List<dynamic>)
        .cast<Map<dynamic, dynamic>>();

/// The mirror's licence files whose uploads the receipt's addenda record
/// (DOC-V13, DOC-V14), with their staged copies.
const _recordedLicences = {
  'models/speech/sensevoice/v1/LICENSE':
      'tool/model_mirror/licenses/sensevoice/LICENSE',
  'models/speech/sensevoice/v1/NOTICE':
      'tool/model_mirror/licenses/sensevoice/NOTICE',
  'models/ocr/pp-ocrv6-medium/v1/NOTICE':
      'tool/model_mirror/licenses/ppocr/NOTICE',
};

Map<dynamic, dynamic> _receipt() =>
    jsonDecode(File('tool/model_mirror/upload-receipt.json').readAsStringSync())
        as Map<dynamic, dynamic>;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('REG-303 line 27', () {
    test('CI analyze and release verify enforce the lock before dart run', () {
      expect(lockfileOrderFailures(_jobs('ci')), isEmpty);
      expect(lockfileOrderFailures(_jobs('release')), isEmpty);
    });

    test('a lock enforced late, elsewhere, skipped or not at all is refused, '
        'whatever the runner enforces itself', () {
      for (final (workflow, job) in [
        ('ci', 'analyze'),
        ('release', 'verify'),
      ]) {
        List<String> mutant(void Function(List<Map<dynamic, dynamic>>) edit) {
          final jobs = _jobs(workflow);
          edit(_steps(jobs, job));
          return lockfileOrderFailures(jobs);
        }

        int enforce(List<Map<dynamic, dynamic>> steps) => steps.indexWhere(
          (step) => step['run'] == 'flutter pub get --enforce-lockfile',
        );
        // As at 24ce017c: only tool/verify.dart's own first command enforces.
        expect(mutant((steps) => steps.removeAt(enforce(steps))), [
          '$job resolves packages in . before it enforces the lockfile '
              'there: dart run tool/verify.dart',
        ]);
        expect(
          mutant((steps) => steps.add(steps.removeAt(enforce(steps)))),
          isNotEmpty,
          reason: '$job: after the runner',
        );
        for (final (field, value) in [
          ('working-directory', 'packages/dart_onnx'),
          ('if', 'false'),
          ('continue-on-error', true),
        ]) {
          expect(
            mutant((steps) => steps[enforce(steps)][field] = value),
            isNotEmpty,
            reason: '$job: $field',
          );
        }
      }
    });
  });

  group('REG-303 line 28', () {
    /// Release with its verify step running [run] as [script] instead.
    Map<dynamic, dynamic> verifyRuns(String run, String script) {
      final release = _jobs('release');
      _steps(
        release,
        'verify',
      ).singleWhere((step) => step['run'] == run)['run'] = script;
      return release;
    }

    test('today\'s workflows pass the parity guard', () {
      expect(releaseGateFailures(_jobs('ci'), _jobs('release')), isEmpty);
    });

    test('a Test step that skips the suite or ignores its failures is '
        'refused', () {
      for (final script in [
        'set +e\nflutter test\nexit 0\n',
        'exit 0\nflutter test\n',
        'flutter test || true',
      ]) {
        expect(
          releaseGateFailures(_jobs('ci'), verifyRuns('flutter test', script)),
          contains('verify misses test: flutter test'),
          reason: script,
        );
      }
    });

    test('a wrapper that ignores the shared runner is refused even when it '
        'repeats the runner\'s commands', () {
      final wrapper = [
        'set +e',
        'dart run tool/verify.dart',
        for (final command in verificationCommands)
          if (command.workingDirectory == null)
            '${command.executable} ${command.arguments.join(' ')}',
        'exit 0',
      ].join('\n');
      expect(
        releaseGateFailures(
          _jobs('ci'),
          verifyRuns('dart run tool/verify.dart', wrapper),
        ),
        contains('verify misses analyze: dart run tool/verify.dart'),
      );
    });
  });

  test('IMP-53 a release job that can run after verify failed is refused, '
      'and the summary may', () {
    final ci = _jobs('ci');
    final release = _jobs('release');
    expect(releaseGateFailures(ci, release), isEmpty);
    // The summary only reports the build's result, and fails unless it
    // succeeded.
    expect((release['summary'] as Map<dynamic, dynamic>)['if'], 'always()');
    for (final job in ['build', 'linux-publish']) {
      for (final condition in [
        'always()',
        '!cancelled()',
        'failure()',
        r'${{ always() }}',
        "always() && github.ref_type == 'tag'",
      ]) {
        final mutant = _jobs('release');
        (mutant[job] as Map<dynamic, dynamic>)['if'] = condition;
        expect(
          releaseGateFailures(ci, mutant),
          contains('$job can run after verify failed: if: $condition'),
          reason: '$job $condition',
        );
      }
    }
  });

  group('PLAT-28 line 2', () {
    late Directory root;
    late File meta;
    setUp(() async {
      root = await Directory.systemTemp.createTemp('r82-metadata-');
      await File(
        '${root.path}/pubspec.yaml',
      ).writeAsString('description: Buddy language tools\nversion: 1.4.1+43\n');
      final info = File('${root.path}/lib/core/app_build_info.dart');
      await info.parent.create(recursive: true);
      await info.writeAsString(
        "const String appVersionName = '1.4.1';\nconst int appBuildNumber = 43;\n",
      );
      meta = File(
        '${root.path}/linux/packaging/flatpak/io.github.asingingbird.buddy.metainfo.xml',
      );
      await meta.parent.create(recursive: true);
    });
    tearDown(() => root.delete(recursive: true));

    Future<List<String>> metainfoErrors() async => [
      for (final error in await checkReleaseMetadata(root: root))
        if (error.contains('newest <release>')) error,
    ];

    test('a hand bump that forgot the metainfo is told to add a first entry, '
        'and doing so keeps the older release', () async {
      await meta.writeAsString(
        '<component>\n  <releases>\n'
        '    <release version="1.4.0" date="2026-11-01"/>\n'
        '  </releases>\n</component>\n',
      );
      final error = (await metainfoErrors()).single;
      expect(error, isNot(contains('change it to match pubspec.yaml')));
      expect(error, contains('add <release version="1.4.1" date="'));
      expect(error, contains('keeping the older ones'));
      // Done as bump_version.dart does it: a new first entry.
      await meta.writeAsString(
        (await meta.readAsString()).replaceFirst(
          '  <releases>',
          '  <releases>\n    <release version="1.4.1" date="2026-11-18"/>',
        ),
      );
      expect(await metainfoErrors(), isEmpty);
      expect(await meta.readAsString(), contains('version="1.4.0"'));
    });

    test('a pubspec behind a release the metainfo already lists is told to '
        'catch up, not to list it again', () async {
      await meta.writeAsString(
        '<component>\n  <releases>\n'
        '    <release version="1.4.2" date="2026-11-20"/>\n'
        '    <release version="1.4.1" date="2026-11-10"/>\n'
        '  </releases>\n</component>\n',
      );
      final error = (await metainfoErrors()).single;
      expect(error, isNot(contains('add <release')));
      expect(error, contains('lists further down'));
      expect(error, contains('"1.4.2" if they are behind'));
    });
  });

  group('PLAT-29 line 1', () {
    test('the recorded licence uploads hold before and after a full upload '
        'rewrites the receipt', () async {
      final current = _receipt();
      final directory = await Directory.systemTemp.createTemp('r82-receipt-');
      addTearDown(() => directory.delete(recursive: true));
      // What `model_mirror.dart upload` writes: the files it staged, with the
      // licences as they are now, and no addenda.
      final staged = [
        for (final file
            in (current['files'] as List<dynamic>)
                .cast<Map<dynamic, dynamic>>())
          if (_recordedLicences[file['path']] case final local?)
            StagedFile(
              repoPath: file['path'] as String,
              bytes: File(local).lengthSync(),
              sha256: sha256.convert(File(local).readAsBytesSync()).toString(),
            )
          else
            StagedFile(
              repoPath: file['path'] as String,
              bytes: file['bytes'] as int,
              sha256: file['sha256'] as String,
            ),
      ];
      final written = await UploadReceipt(
        repo: current['repo'] as String,
        sites: const ['ai', 'cn'],
        files: staged,
        uploadedAt: DateTime.utc(2026, 12, 1),
      ).write('${directory.path}/upload-receipt.json');
      final full =
          jsonDecode(await written.readAsString()) as Map<dynamic, dynamic>;
      expect(full.containsKey('targetedUploadAddenda'), isFalse);
      for (final MapEntry(key: path, value: local)
          in _recordedLicences.entries) {
        final bytes = File(local).readAsBytesSync();
        expect(receiptRecordMismatch(current, path, bytes), isNull);
        expect(receiptRecordMismatch(full, path, bytes), isNull);
      }
    });

    test('a later targeted upload is the record that counts, and a stale '
        'newest record is still caught', () {
      // A receipt of its own: the live one loses its addenda at the next
      // full upload.
      const notice = 'models/ocr/pp-ocrv6-medium/v1/NOTICE';
      Map<String, Object> record(String text) {
        final bytes = utf8.encode(text);
        return {
          'path': notice,
          'bytes': bytes.length,
          'sha256': sha256.convert(bytes).toString(),
        };
      }

      final receipt = {
        'files': [record('first')],
        'targetedUploadAddenda': [
          {
            'date': '2026-11-18',
            'files': [record('corrected')],
          },
          {
            'date': '2026-12-01',
            'files': [record('corrected again')],
          },
        ],
      };
      expect(
        receiptRecordMismatch(receipt, notice, utf8.encode('corrected again')),
        isNull,
      );
      expect(
        receiptRecordMismatch(receipt, notice, utf8.encode('corrected')),
        isNotNull,
      );
      final full = {
        'files': [record('first')],
      };
      expect(receiptRecordMismatch(full, notice, utf8.encode('first')), isNull);
      expect(
        receiptRecordMismatch(full, notice, utf8.encode('corrected')),
        isNotNull,
      );
    });
  });

  group('IMP-54', () {
    late Directory root;
    late File log;
    late String dart;
    setUp(() async {
      // The SDK's own VM, not flutter/bin/dart's wrapper script, so the fakes
      // below are the only flutter and dart on PATH.
      final wrapper = (await Process.run('bash', [
        '-c',
        'command -v dart',
      ])).stdout.toString().trim();
      final vm = File('${File(wrapper).parent.path}/cache/dart-sdk/bin/dart');
      dart = vm.existsSync() ? vm.path : wrapper;
      root = await Directory.systemTemp.createTemp('r82-upgrade-');
      log = File('${root.path}/calls.log');
      for (final workflow in ['ci', 'release']) {
        final copy = File('${root.path}/.github/workflows/$workflow.yml');
        await copy.parent.create(recursive: true);
        await File('.github/workflows/$workflow.yml').copy(copy.path);
      }
      final bin = await Directory('${root.path}/bin').create();
      for (final (name, body) in [
        (
          'flutter',
          '[ "\$1" = --version ] && [ "\$2" = --machine ] && '
              r'printf "{\n  \"frameworkVersion\": \"%s\",\n  \"channel\": \"stable\"\n}\n" "$FAKE_VERSION"',
        ),
        ('dart', ''),
        // No Homebrew SDK: make upgrade takes the `flutter upgrade` path.
        ('brew', 'exit 1'),
      ]) {
        final fake = File('${bin.path}/$name');
        await fake.writeAsString(
          '#!/bin/sh\n'
          'echo "$name \$*" >> "${log.path}"\n'
          '$body\n'
          'exit 0\n',
        );
        expect((await Process.run('chmod', ['+x', fake.path])).exitCode, 0);
      }
    });
    tearDown(() => root.delete(recursive: true));

    // What both workflows pin, and a version past it.
    final pin = RegExp(r'FLUTTER_VERSION: "([^"]+)"')
        .firstMatch(File('.github/workflows/ci.yml').readAsStringSync())!
        .group(1)!;
    final other = [
      ...pin.split('.').take(2),
      int.parse(pin.split('.').last) + 1,
    ].join('.');

    Future<ProcessResult> upgrade(String version) => Process.run(
      dart,
      [File('tool/run.dart').absolute.path, 'upgrade'],
      workingDirectory: root.path,
      environment: {
        'PATH': '${root.path}/bin:/usr/bin:/bin',
        'HOME': Platform.environment['HOME'] ?? root.path,
        'FAKE_VERSION': version,
      },
      includeParentEnvironment: false,
    );

    test('an SDK other than the one CI pins stops make upgrade with what '
        'to change', () async {
      final result = await upgrade(other);
      expect(result.exitCode, isNot(0), reason: '${result.stdout}');
      final output = '${result.stdout}${result.stderr}';
      expect(output, isNot(contains('Upgraded.')));
      expect(output, contains(other));
      expect(output, contains(pin));
      expect(output, contains('.github/workflows/ci.yml'));
      expect(output, contains('README.md'));
      final calls = await log.readAsLines();
      expect(calls, contains('flutter upgrade'));
      expect(calls, isNot(contains('flutter pub upgrade')));
    }, skip: !Platform.isLinux && !Platform.isMacOS);

    test('the pinned SDK goes on to the packages and the gates', () async {
      final result = await upgrade(pin);
      expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
      expect('${result.stdout}', contains('Upgraded.'));
      expect(
        await log.readAsLines(),
        containsAllInOrder([
          'flutter upgrade',
          'flutter pub upgrade',
          'dart run tool/verify.dart',
          'flutter test',
        ]),
      );
    }, skip: !Platform.isLinux && !Platform.isMacOS);
  });

  test('IMP-55 each SET-43.7 fixture names its side bar', () {
    final source = File('test/r81_ui_decisions_test.dart').readAsStringSync();
    const title = "'SET-43.7 Settings retains side inset";
    final start = source.indexOf(title);
    expect(start, greaterThan(0));
    final fixtures = source.substring(
      source.lastIndexOf('for (final fixture in const [', start),
      start,
    );
    expect(
      RegExp(
        r"'([a-z ]+)',?\s*\),",
      ).allMatches(fixtures).map((match) => match[1]),
      ['right bar', 'left bar', 'no bar', 'portrait'],
    );
    final name = source.substring(start, source.indexOf('\n', start));
    // A FakeViewPadding prints as "Instance of 'FakeViewPadding'".
    expect(name, isNot(contains(r'${fixture.$2}')));
    expect(name, contains(r'${fixture.$5}'));
  });

  test('PLAT-27 the OCR worker channel no longer says recognition aborts '
      'the process', () {
    final comments = File(
      'lib/services/ocr/isolate_worker_channel.dart',
    ).readAsStringSync().replaceAll(RegExp(r'\s*///\s*'), ' ');
    expect(comments, isNot(contains('abort the process on an unsupported')));
    expect(comments, contains('[OcrIsolate] is the sole caller today'));
  });
}
