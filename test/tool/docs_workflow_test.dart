// The Docs workflow's publishing steps (.github/workflows/docs.yml), run from
// the YAML itself with `gh` faked by a shell function: nothing asks GitHub.
// Its "Write latest.json" step is checked in test/update_check_test.dart.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

/// The `run` script of the build job's step called [name].
String _script(String name) {
  final docs =
      loadYaml(File('.github/workflows/docs.yml').readAsStringSync())
          as YamlMap;
  final steps =
      ((docs['jobs'] as YamlMap)['build'] as YamlMap)['steps'] as YamlList;
  return steps.cast<YamlMap>().firstWhere((s) => s['name'] == name)['run']
      as String;
}

/// What the step's `--jq` keeps of a release's asset names: the apt
/// repository's (the fake `gh` prints them through it).
const _aptOnly = "{ grep '^buddy-apt-repo-' || true; }";

void main() {
  // PLAT-42: a release with no apt asset (one made by hand after the Linux
  // packaging job failed) skipped /apt and went on to publish, and Publish
  // force-replaces gh-pages, so the live /apt went with it and every machine
  // with Buddy's apt source failed `apt update` until a later publish.
  group('Add the apt repository from the release, run with gh faked', () {
    late Directory dir;
    late Directory temp;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('docs-apt-step-');
      temp = await Directory('${dir.path}/runner-temp').create();
    });
    tearDown(() => dir.delete(recursive: true));

    Future<ProcessResult> step(String gh) => Process.run(
      '/bin/bash',
      [
        '-c',
        'gh() { $gh; }\n${_script('Add the apt repository from the release')}',
      ],
      workingDirectory: dir.path,
      environment: {
        'TAG': 'v1.4.1',
        'GITHUB_REPOSITORY': 'asingingbird/buddy',
        'RUNNER_TEMP': temp.path,
      },
    );

    Directory apt() => Directory('${dir.path}/build/website/apt');

    test('a release with no apt asset fails the run before Publish, so the '
        'live /apt stays', () async {
      final run = await step('''
case "\$1 \$2" in
  "release view") printf '%s\\n' buddy_1.4.1_amd64.deb SHA256SUMS | $_aptOnly ;;
  *) echo "unexpected gh \$*" >&2; return 1 ;;
esac''');
      expect(run.exitCode, isNot(0), reason: '${run.stdout}');
      expect('${run.stdout}', contains('::error::'));
      expect('${run.stdout}', contains('v1.4.1'));
      expect('${run.stdout}', contains('buddy-apt-repo-'));
      expect(apt().existsSync(), isFalse);
    });

    test('a release with its apt asset serves it at /apt', () async {
      final repo = await Directory('${dir.path}/repo').create();
      await File('${repo.path}/InRelease').writeAsString('signed');
      final tar = await Process.run('tar', [
        '-czf',
        '${dir.path}/buddy-apt-repo-1.4.1.tar.gz',
        '-C',
        repo.path,
        '.',
      ]);
      expect(tar.exitCode, 0, reason: '${tar.stderr}');
      final run = await step('''
case "\$1 \$2" in
  "release view") printf '%s\\n' buddy_1.4.1_amd64.deb buddy-apt-repo-1.4.1.tar.gz | $_aptOnly ;;
  "release download") cp '${dir.path}/buddy-apt-repo-1.4.1.tar.gz' "\$RUNNER_TEMP/" ;;
  *) echo "unexpected gh \$*" >&2; return 1 ;;
esac''');
      expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
      expect(File('${apt().path}/InRelease').readAsStringSync(), 'signed');
    });
  }, skip: !Platform.isLinux && !Platform.isMacOS);
}
