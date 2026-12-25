import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

/// The Linux build's artifact as release.yml uploads it, for build name
/// [version]: the downloaded folder's name and the archive's inside it.
({String folder, String archive}) _linuxArtifact(String version) {
  final release =
      loadYaml(File('.github/workflows/release.yml').readAsStringSync())
          as YamlMap;
  for (final job in (release['jobs'] as YamlMap).values.cast<YamlMap>()) {
    final include =
        ((job['strategy'] as YamlMap?)?['matrix'] as YamlMap?)?['include']
            as YamlList?;
    final linux = include?.cast<YamlMap>().where((e) => e['target'] == 'linux');
    if (linux == null || linux.isEmpty) continue;
    final entry = linux.single;
    String expand(String template) => template
        .replaceAll(r'${{ matrix.artifact }}', '${entry['artifact']}')
        .replaceAll(r'${{ matrix.target }}', '${entry['target']}')
        .replaceAll(r'${{ needs.version.outputs.build-name }}', version);
    final steps = (job['steps'] as YamlList).cast<YamlMap>();
    // The bundle's own upload, named after the matrix's artifact (the .deb,
    // the Flatpak and the symbols go up under names of their own).
    final upload = steps.singleWhere(
      (s) =>
          '${s['uses']}'.startsWith('actions/upload-artifact@') &&
          '${(s['with'] as YamlMap)['name']}'.contains(
            r'${{ matrix.artifact }}',
          ),
    );
    final archiving = steps.singleWhere(
      (s) => '${s['run']}'.contains('release-archive/'),
    );
    final folder = expand('${(upload['with'] as YamlMap)['name']}');
    final archive = expand(
      RegExp(
        r'release-archive/([^"/]+\.tar)"',
      ).firstMatch('${archiving['run']}')![1]!,
    );
    // The upload sends that same archive for Linux.
    expect(
      '${(upload['with'] as YamlMap)['path']}',
      contains(
        "format('{0}/release-archive/{1}.tar', runner.temp, "
        'matrix.target)',
      ),
    );
    expect('$folder/$archive', isNot(contains(r'${{')));
    return (folder: folder, archive: archive);
  }
  fail('release.yml builds no Linux target');
}

void main() {
  // REG-94, PLAT-44 line 9: the download's layout comes from release.yml, so
  // the runbook's tar command and the artifact the workflow uploads can't
  // drift apart with this test passing.
  test(
    'documented Linux extraction works with all-artifacts download layout',
    () async {
      final doc = await File('docs/RELEASE.md').readAsString();
      final section = doc.substring(
        doc.indexOf('For example, after the all-artifacts download'),
      );
      final command = RegExp(
        r'```bash\n([\s\S]*?)```',
      ).firstMatch(section)!.group(1)!;
      final version = RegExp(
        r'^V=(\S+)$',
        multiLine: true,
      ).firstMatch(command)![1]!;
      final artifact = _linuxArtifact(version);
      final root = await Directory.systemTemp.createTemp(
        'buddy-release-extraction-',
      );
      try {
        final payload = await Directory('${root.path}/payload').create();
        await File('${payload.path}/buddy').writeAsString('fixture executable');
        final folder = await Directory(
          '${root.path}/artifacts/${artifact.folder}',
        ).create(recursive: true);
        final archive = await Process.run('tar', [
          '-cf',
          '${folder.path}/${artifact.archive}',
          '-C',
          payload.path,
          'buddy',
        ]);
        expect(archive.exitCode, 0, reason: '${archive.stderr}');
        final extraction = await Process.run('/bin/bash', [
          '-eu',
          '-c',
          command,
        ], workingDirectory: root.path);
        expect(extraction.exitCode, 0, reason: '${extraction.stderr}');
        expect(
          await File('${root.path}/artifacts/linux/buddy').readAsString(),
          'fixture executable',
        );
      } finally {
        await root.delete(recursive: true);
      }
    },
    skip: !Platform.isLinux && !Platform.isMacOS,
  );
}
