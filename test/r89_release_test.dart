import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/check_release_metadata.dart' as release;
import '../tool/release/bump_version.dart';

/// PLAT-30 line 1 (twentieth review): the first release, 1.0.0, is listed
/// in the Flatpak metainfo with a hand-written date, and the release gate
/// measures the bundled Public Suffix List against that date, so a v1.0.0
/// tag passed with a stale list. `make bump TO=1.0.0` dates that entry the
/// day it runs, as every later bump dates its own, and only while nothing
/// has shipped (build 1).
void main() {
  final bundled = File(release.publicSuffixListPath).readAsStringSync();
  String day(DateTime d) => d.toIso8601String().substring(0, 10);

  late Directory root;
  File file(String path) => File('${root.path}/$path');

  void write({required int build, String date = '2026-09-26'}) {
    file('pubspec.yaml').writeAsStringSync(
      'description: A sufficiently descriptive fixture application\n'
      'version: 1.0.0+$build\n',
    );
    file('lib/core/app_build_info.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        "const String appVersionName = '1.0.0';\n"
        'const int appBuildNumber = $build;\n',
      );
    file('linux/packaging/flatpak/io.github.asingingbird.buddy.metainfo.xml')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        '<component>\n  <releases>\n'
        '    <release version="1.0.0" date="$date"/>\n'
        '  </releases>\n</component>\n',
      );
    // A list published two weeks before the hand-written date.
    file(release.publicSuffixListPath)
      ..createSync(recursive: true)
      ..writeAsStringSync(
        bundled.replaceFirst(
          RegExp(r'^// VERSION: .*$', multiLine: true),
          '// VERSION: 2026-09-13_00-00-00_UTC',
        ),
      );
  }

  Future<String> bump() => bumpVersion(root, '1.0.0');

  Future<List<String>> pslFailures() async => [
    for (final f in await release.checkReleaseMetadata(root: root))
      if (f.contains(release.publicSuffixListPath)) f,
  ];

  setUp(() => root = Directory.systemTemp.createTempSync('r89-release-'));
  tearDown(() => root.deleteSync(recursive: true));

  test('make bump TO=1.0.0 dates the first release today, and the gate '
      'then wants a fresh list', () async {
    write(build: 1);
    // The hand-written date lets a list from September through.
    expect(await pslFailures(), isEmpty);
    expect(await bump(), '1.0.0+1');
    final today = day(DateTime.now());
    expect(
      file(
        'linux/packaging/flatpak/io.github.asingingbird.buddy.metainfo.xml',
      ).readAsLinesSync().where((l) => l.contains('<release ')),
      ['    <release version="1.0.0" date="$today"/>'],
    );
    // Nothing else moves: the first release stays 1.0.0 (1).
    expect(file('pubspec.yaml').readAsStringSync(), contains('1.0.0+1\n'));
    expect(
      file('lib/core/app_build_info.dart').readAsStringSync(),
      contains('appBuildNumber = 1;'),
    );
    expect(await pslFailures(), [contains('make psl')]);
  });

  test('a release that has shipped keeps its date', () async {
    write(build: 2);
    await expectLater(bump(), throwsA(isA<StateError>()));
    expect(
      file(
        'linux/packaging/flatpak/io.github.asingingbird.buddy.metainfo.xml',
      ).readAsStringSync(),
      contains('date="2026-09-26"'),
    );
  });

  test('the runbook dates the first release with make bump', () {
    final runbook = File('docs/RELEASE.md').readAsStringSync();
    final first = runbook
        .split('Before the first tag:')
        .last
        .split('Once Flathub accepts Buddy:')
        .first;
    expect(first, contains('make bump TO=1.0.0'));
    expect(
      first.indexOf('make psl'),
      greaterThan(first.indexOf('make bump TO=1.0.0')),
    );
  });
}
