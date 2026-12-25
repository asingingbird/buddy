import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/release/bump_version.dart';

void main() {
  test('version bump preserves metadata after mandatory ownership checks', () async {
    final root = await Directory.systemTemp.createTemp('buddy-t13-bump-');
    addTearDown(() => root.delete(recursive: true));
    final pubspec = File('${root.path}/pubspec.yaml');
    await pubspec.writeAsString(
      'name: fixture\ndescription: A sufficiently descriptive fixture application\nversion: 1.2.3+4\n',
    );
    final info = File('${root.path}/lib/core/app_build_info.dart');
    await info.parent.create(recursive: true);
    await info.writeAsString(
      "const String appVersionName = '1.2.3';\nconst int appBuildNumber = 4;\n",
    );
    final metainfo = File(
      '${root.path}/linux/packaging/flatpak/io.github.asingingbird.buddy.metainfo.xml',
    );
    await metainfo.parent.create(recursive: true);
    await metainfo.writeAsString(
      '<component>\n  <releases>\n    <release version="1.2.3"/>\n'
      '  </releases>\n</component>\n',
    );
    final version = await bumpVersion(root, 'patch');
    expect(version, '1.2.4+5');
    expect(
      pubspec.readAsStringSync(),
      'name: fixture\ndescription: A sufficiently descriptive fixture application\nversion: 1.2.4+5\n',
    );
    expect(
      info.readAsStringSync(),
      "const String appVersionName = '1.2.4';\nconst int appBuildNumber = 5;\n",
    );
    expect(
      metainfo.readAsLinesSync().where((line) => line.contains('<release ')),
      [
        matches(r'^    <release version="1\.2\.4" date="\d{4}-\d{2}-\d{2}"/>$'),
        '    <release version="1.2.3"/>',
      ],
    );
  });

  for (final value in ['27', '1.5', r'$(exit 0)', '12\nbuild-name=evil']) {
    test(
      'release resolver handles build-number ${value.replaceAll('\n', r'\n')}',
      () async {
        final source = File('.github/workflows/release.yml').readAsStringSync();
        final start = source.indexOf(
          '      - name: Resolve version from pubspec + tag',
        );
        final end = source.indexOf(
          '      - name: Release-metadata gate',
          start,
        );
        final step = source.substring(start, end);
        expect(
          step,
          contains(r'BUILD_NUMBER_OVERRIDE: ${{ inputs.build-number }}'),
        );
        final script = step
            .substring(step.indexOf('        run: |') + 14)
            .split('\n')
            .map(
              (line) =>
                  line.startsWith('          ') ? line.substring(10) : line,
            )
            .join('\n');
        final root = await Directory.systemTemp.createTemp('buddy-t13-ci-');
        addTearDown(() => root.delete(recursive: true));
        await File(
          '${root.path}/pubspec.yaml',
        ).writeAsString('version: 1.2.3+4\n');
        final output = File('${root.path}/output');

        final result = await Process.run(
          'bash',
          ['-c', script],
          workingDirectory: root.path,
          environment: {
            'BUILD_NUMBER_OVERRIDE': value,
            'GITHUB_REF_TYPE': 'branch',
            'GITHUB_OUTPUT': output.path,
          },
        );

        expect(
          result.exitCode,
          value == '27' ? 0 : 1,
          reason: '${result.stderr}',
        );
        if (value == '27') {
          expect(
            output.readAsStringSync(),
            'build-name=1.2.3\nbuild-number=27\n',
          );
        }
      },
      skip: Platform.isWindows,
    );
  }
}
