import 'dart:io';

import '../check_release_metadata.dart';

Future<void> main(List<String> args) async {
  if (args.length != 1) {
    stderr.writeln('usage: bump_version.dart <patch|minor|major|x.y.z>');
    exitCode = 2;
    return;
  }
  try {
    final version = await bumpVersion(Directory.current, args.single);
    stdout.writeln(
      'Bumped to $version. Recheck make release-gate before committing/tagging (docs/RELEASE.md §2).',
    );
  } on Object catch (error) {
    stderr.writeln(error);
    exitCode = 1;
  }
}

/// Updates all version metadata only after release metadata checks pass.
Future<String> bumpVersion(Directory root, String bump) async {
  final pubspec = File('${root.path}/pubspec.yaml');
  final source = pubspec.readAsStringSync();
  final pattern = RegExp(
    r'^version:\s*(\d+)\.(\d+)\.(\d+)\+(\d+)\s*$',
    multiLine: true,
  );
  final current = pattern.firstMatch(source);
  if (current == null) throw StateError('pubspec version is not x.y.z+n');
  final major = int.parse(current.group(1)!);
  final minor = int.parse(current.group(2)!);
  final patch = int.parse(current.group(3)!);
  final build = int.parse(current.group(4)!);
  final number = build + 1;
  final name = switch (bump) {
    'major' => '${major + 1}.0.0',
    'minor' => '$major.${minor + 1}.0',
    'patch' => '$major.$minor.${patch + 1}',
    _ => bump,
  };
  if (!RegExp(r'^\d+\.\d+\.\d+$').hasMatch(name)) {
    throw ArgumentError('bump must be patch, minor, major or x.y.z');
  }
  final info = File('${root.path}/lib/core/app_build_info.dart');
  final infoSource = info.readAsStringSync();
  final metainfo = File(
    '${root.path}/linux/packaging/flatpak/io.github.asingingbird.buddy.metainfo.xml',
  );
  final metaSource = metainfo.readAsStringSync();
  // The first release is listed before anything ships (build 1, its date
  // written by hand): asked for again, it is dated the day of the bump, as
  // every later bump dates its own, so the release gate measures the
  // Public Suffix List against the release (PLAT-30 line 1).
  final newest = RegExp(
    r'<release\s+version="([^"]+)"[^>]*>',
  ).firstMatch(metaSource);
  final redate =
      name == '$major.$minor.$patch' && build == 1 && newest?[1] == name;
  if (!redate && metaSource.contains('<release version="$name"')) {
    throw StateError('$name is already listed in AppStream metadata');
  }
  if (!metaSource.contains('  <releases>')) {
    throw StateError('AppStream metadata has no releases section');
  }
  final failures = await checkReleaseMetadata(root: root);
  if (failures.isNotEmpty) throw StateError(failures.join('\n'));
  final date = DateTime.now().toIso8601String().substring(0, 10);
  if (redate) {
    final tag = newest!;
    final dated = tag[0]!.contains(RegExp(r'\sdate="'))
        ? tag[0]!.replaceFirst(RegExp(r'date="[^"]*"'), 'date="$date"')
        : tag[0]!.replaceFirst(
            'version="$name"',
            'version="$name" date="$date"',
          );
    metainfo.writeAsStringSync(
      metaSource.replaceRange(tag.start, tag.end, dated),
    );
    return '$name+$build';
  }
  final version = '$name+$number';
  pubspec.writeAsStringSync(
    source.replaceRange(current.start, current.end, 'version: $version\n'),
  );
  info.writeAsStringSync(
    infoSource
        .replaceAll(
          RegExp(r'^const String appVersionName = .*;', multiLine: true),
          "const String appVersionName = '$name';",
        )
        .replaceAll(
          RegExp(r'^const int appBuildNumber = .*;', multiLine: true),
          'const int appBuildNumber = $number;',
        ),
  );
  metainfo.writeAsStringSync(
    metaSource.replaceFirst(
      '  <releases>',
      '  <releases>\n    <release version="$name" date="$date"/>',
    ),
  );
  return version;
}
