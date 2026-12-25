import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// PLAT-44 line 6 (owner, 2026-11-30, PLAT-44.6 A): before the first release,
// or one that changes the release workflow, a pre-release tag rehearses every
// step a real tag runs. build_deb.sh refused its version ("1.0.0-rc.1 is not
// a plain x.y.z version"), so the run stopped before the apt signing and the
// draft release; a pre-release's "-" is now Debian's "~", which apt orders
// before the release.

String _prose(String path) =>
    File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');

/// deb_version.sh run on [version]: its exit code, output and error.
Future<ProcessResult> _debVersion(String version) =>
    Process.run('bash', ['linux/packaging/deb_version.sh', version]);

void main() {
  final noBash = Platform.isWindows
      ? 'bash scripts run on Linux and Mac'
      : null;

  group('the .deb\'s version for a build-name', () {
    test('a release keeps its version; a pre-release\'s "-" is "~"', () async {
      for (final (name, deb) in [
        ('1.4.0', '1.4.0'),
        ('10.20.30', '10.20.30'),
        ('1.0.0-rc.1', '1.0.0~rc.1'),
        ('1.0.0-rc.12', '1.0.0~rc.12'),
        ('2.1.0-beta.2.x', '2.1.0~beta.2.x'),
        // Already Debian's form, as a developer may pass it.
        ('1.0.0~rc.1', '1.0.0~rc.1'),
      ]) {
        final result = await _debVersion(name);
        expect(result.exitCode, 0, reason: '$name: ${result.stderr}');
        expect('${result.stdout}'.trim(), deb, reason: name);
      }
    }, skip: noBash);

    test('build metadata, a "-" inside the pre-release and anything else '
        'that isn\'t x.y.z are refused', () async {
      for (final name in [
        '1.0.0+5',
        '1.0.0-rc.1+5',
        // Debian would read "1" as a revision and order it wrongly.
        '1.0.0-rc-1',
        'v1.0.0',
        '1.0',
        '1.0.0-',
        '1.0.0-rc..1',
      ]) {
        final result = await _debVersion(name);
        expect(result.exitCode, isNot(0), reason: name);
        expect('${result.stdout}', isEmpty, reason: name);
        expect(
          '${result.stderr}',
          contains("error: '$name' is not a plain x.y.z version"),
          reason: name,
        );
      }
    }, skip: noBash);

    test('apt orders the rehearsal before the release, which a "-" would '
        'not', () async {
      Future<bool> lessThan(String a, String b) async =>
          (await Process.run('dpkg', [
            '--compare-versions',
            a,
            'lt',
            b,
          ])).exitCode ==
          0;
      final rc = '${(await _debVersion('1.0.0-rc.1')).stdout}'.trim();
      expect(await lessThan(rc, '1.0.0'), isTrue);
      expect(await lessThan('1.0.0-rc.1', '1.0.0'), isFalse);
      expect(
        await lessThan('1.0.0~rc.1', '1.0.0~rc.2'),
        isTrue,
        reason: 'a second rehearsal comes after the first',
      );
    }, skip: noBash ?? (_hasDpkg ? null : 'dpkg is not installed'));

    test('build_deb.sh takes a pre-release build-name, and names the .deb '
        'and its control version with the Debian one', () async {
      final empty = await Directory.systemTemp.createTemp('no-bundle-');
      addTearDown(() => empty.delete(recursive: true));
      Future<ProcessResult> build(String name) => Process.run('bash', [
        'linux/packaging/build_deb.sh',
        name,
        empty.path,
        '${empty.path}/out',
      ]);
      // Past the version, it stops at the missing bundle, before any tool
      // runs or anything is written.
      final rc = await build('1.0.0-rc.1');
      expect(rc.exitCode, 1);
      expect('${rc.stderr}', contains('error: no release bundle at'));
      expect('${rc.stderr}', isNot(contains('not a plain x.y.z')));
      final metadata = await build('1.0.0+5');
      expect(metadata.exitCode, isNot(0));
      expect(
        '${metadata.stderr}',
        contains("error: '1.0.0+5' is not a plain x.y.z version"),
      );
      expect(Directory('${empty.path}/out').existsSync(), isFalse);

      final script = File('linux/packaging/build_deb.sh').readAsStringSync();
      expect(script, contains(r'source "$HERE/deb_version.sh"'));
      expect(script, contains(r'version="$(deb_version "$version")"'));
      // The mapped version is the one the package and its file carry.
      expect(
        script.indexOf(r'version="$(deb_version "$version")"'),
        lessThan(script.indexOf('s|@VERSION@|')),
      );
      expect(script, contains(r'deb="$out/buddy_${version}_amd64.deb"'));
    }, skip: noBash);

    test('make deb and make linux-release copy and sign the .deb by the '
        'name build_deb.sh gives it', () {
      final package = File('linux/packaging/package.sh').readAsStringSync();
      expect(package, contains(r'source "$HERE/deb_version.sh"'));
      expect(package, contains(r'deb_name="$(deb_version "$build_name")"'));
      expect(
        package,
        contains(
          r'cp "$ROOT/build/linux/deb/buddy_${deb_name}_amd64.deb" "$out/"',
        ),
      );
      expect(
        package,
        contains(
          r'"$HERE/build_apt_repo.sh" "$out/apt" '
          r'"$out/buddy_${deb_name}_amd64.deb"',
        ),
      );
      expect(package, isNot(contains(r'buddy_${build_name}_amd64.deb')));
    });
  });

  test('RELEASE.md §4.1 rehearses a release with a pre-release tag', () {
    final release = _prose('docs/RELEASE.md');
    final ci = release.substring(
      release.indexOf('### 4.1 In CI'),
      release.indexOf('### 4.2 Locally'),
    );
    expect(
      ci,
      contains(
        'Before the first release, or one that changes the release workflow, '
        'rehearse with a pre-release tag: bump to `X.Y.Z-rc.N` with a new '
        'build number, tag `vX.Y.Z-rc.N` and let the workflow run every step '
        'a real tag runs (the signed Android builds, the apt signing, the '
        'draft release). Publish its draft as a pre-release, which the Docs '
        'workflow keeps off the website, check the artifacts, then bump to '
        '`X.Y.Z` and tag the real version. The `.deb` turns `-rc.N` into '
        '`~rc.N` (`1.0.0~rc.1`), which apt orders before `1.0.0`',
      ),
    );
    // What the paragraph relies on: the Docs workflow leaves a published
    // pre-release off the site, and the release workflow passes the tag's
    // name to build_deb.sh.
    final docs = File('.github/workflows/docs.yml').readAsStringSync();
    expect(docs, contains(r'if [ "$PRERELEASE" = "true" ]; then'));
    final workflow = File('.github/workflows/release.yml').readAsStringSync();
    expect(workflow, contains(r'build_name="${GITHUB_REF_NAME#v}"'));
    expect(
      workflow,
      contains(
        r'linux/packaging/build_deb.sh "${{ needs.version.outputs.build-name }}"',
      ),
    );
  });
}

final _hasDpkg =
    !Platform.isWindows &&
    Process.runSync('sh', ['-c', 'command -v dpkg']).exitCode == 0;
