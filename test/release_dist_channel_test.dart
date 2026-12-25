import 'dart:io';

import 'package:buddy/core/dist_channel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

/// Every shipped build names where it is distributed, so About's Check for
/// updates asks the right source and opens the right page: the release
/// workflow's builds and the runbook's local and Apple builds, each with
/// its own `DIST_CHANNEL` (docs/RELEASE.md §4.1).
///
/// A build without one has no Check for updates row, so a channel lost from
/// a build step would ship a release that can't tell its users about the
/// next one, and nothing else would fail.
void main() {
  /// The channel each `flutter build` target is distributed on. macOS is the
  /// notarized .dmg until a Mac App Store build exists; the Linux bundle is
  /// the .deb and, in a Flatpak sandbox, reads as the .flatpak bundle
  /// (flatpak) at run time: only a flathub define is Flathub's.
  const expected = {
    'appbundle': 'play',
    'apk': 'apk',
    'ios': 'appstore',
    'ipa': 'appstore',
    'macos': 'dmg',
    'windows': 'windows',
    'linux': 'deb',
  };

  final channelDefine = RegExp(r'--dart-define=DIST_CHANNEL=(\S+)');

  test('the release workflow passes each build its channel', () {
    final workflow =
        loadYaml(File('.github/workflows/release.yml').readAsStringSync())
            as YamlMap;
    final builds = <String, List<String>>{};
    for (final job in (workflow['jobs'] as YamlMap).values) {
      for (final step in ((job as YamlMap)['steps'] as YamlList? ?? [])) {
        final run = (step as YamlMap)['run'];
        if (run is! String) continue;
        final target = RegExp(r'flutter build (\w+)').firstMatch(run)?[1];
        if (target == null) continue;
        builds[target] = [for (final m in channelDefine.allMatches(run)) m[1]!];
      }
    }
    expect(builds.keys.toSet(), {
      'appbundle',
      'apk',
      'ios',
      'macos',
      'windows',
      'linux',
    });
    for (final MapEntry(key: target, value: channels) in builds.entries) {
      expect(channels, [expected[target]], reason: 'flutter build $target');
      expect(DistChannel.tryParse(channels.single), isNotNull);
    }
  });

  // PLAT-33 line 8: `make linux-release`, `deb`, `flatpak` and `apt-repo`
  // built the bundle with a bare `flutter build linux --release`: no channel,
  // support values or obfuscation, so no Check for updates, Help, Privacy
  // policy or Contact support.
  group('the local Linux packages build the bundle as §4.2 does', () {
    late Directory root;
    late File log;
    setUp(() async {
      root = await Directory.systemTemp.createTemp('package-sh-');
      log = File('${root.path}/flutter.log');
      final bin = await Directory('${root.path}/bin').create();
      // A flutter that notes its arguments and fails, so package.sh stops
      // before packaging anything.
      final flutter = File('${bin.path}/flutter');
      await flutter.writeAsString(
        '#!/bin/sh\nprintf "%s\\n" "\$@" > "${log.path}"\nexit 3\n',
      );
      expect((await Process.run('chmod', ['+x', flutter.path])).exitCode, 0);
    });
    tearDown(() => root.delete(recursive: true));

    Future<List<String>> build(Map<String, String> values) async {
      final run = await Process.run(
        'linux/packaging/package.sh',
        ['deb'],
        environment: {
          'PATH': '${root.path}/bin:/usr/bin:/bin',
          'HOME': root.path,
          ...values,
        },
        includeParentEnvironment: false,
      );
      expect(run.exitCode, 3, reason: '${run.stdout}${run.stderr}');
      return log.readAsLines();
    }

    test(
      'with the three values set, each is passed with the channel',
      () async {
        final args = await build({
          'SUPPORT_EMAIL': 'support@example.test',
          'PRIVACY_POLICY_URL': 'https://example.test/privacy',
          'HELP_URL': 'https://example.test/help',
        });
        expect(args.take(3), ['build', 'linux', '--release']);
        expect(args, contains('--obfuscate'));
        expect(
          args.where((a) => a.startsWith('--split-debug-info=')),
          hasLength(1),
        );
        expect(
          args.where((a) => a.startsWith('--dart-define=')),
          unorderedEquals([
            '--dart-define=DIST_CHANNEL=${expected['linux']}',
            '--dart-define=SUPPORT_EMAIL=support@example.test',
            '--dart-define=PRIVACY_POLICY_URL=https://example.test/privacy',
            '--dart-define=HELP_URL=https://example.test/help',
          ]),
        );
      },
    );

    test('with none set, the channel alone and no empty value', () async {
      final args = await build({});
      expect(args.where((a) => a.startsWith('--dart-define=')), [
        '--dart-define=DIST_CHANNEL=${expected['linux']}',
      ]);
      expect(args, contains('--obfuscate'));
    });
  }, skip: !Platform.isLinux && !Platform.isMacOS);

  group('the runbook\'s builds pass the same channels', () {
    final runbook = File('docs/RELEASE.md').readAsStringSync();
    String section(String start, String end) {
      final from = runbook.indexOf(start);
      expect(from, greaterThanOrEqualTo(0), reason: start);
      final to = runbook.indexOf(end, from + start.length);
      expect(to, greaterThan(from), reason: end);
      return runbook.substring(from, to);
    }

    // Read in each test: a section missing fails that test, not the load.
    const sections = {
      '4.2': ('### 4.2 ', '\n---\n'),
      '5.2': ('### 5.2 iOS', '### 5.3 macOS'),
      '5.3': ('### 5.3 macOS', '### 5.4 Windows'),
    };

    for (final MapEntry(key: name, value: (start, end)) in sections.entries) {
      test('§$name', () async {
        final text = section(start, end);
        final builds = <List<String>>[];
        for (final m in RegExp(r'```bash\n([\s\S]*?)```').allMatches(text)) {
          final block = m[1]!;
          if (!block.contains('flutter build')) continue;
          // The block as written, flutter stubbed to print its arguments.
          final run = await Process.run(
            '/bin/bash',
            [
              '-eu',
              '-c',
              'flutter() { echo "@@flutter"; printf "%s\\n" "\$@"; }\n'
                  'open() { :; }\n'
                  '$block',
            ],
            environment: {
              'SUPPORT_EMAIL': 'support@example.test',
              'PRIVACY_POLICY_URL': 'https://example.test/privacy',
              'HELP_URL': 'https://example.test/help',
              'V': '1.4.0',
              'B': '42',
            },
          );
          expect(run.exitCode, 0, reason: '${run.stderr}');
          builds.addAll([
            for (final call in (run.stdout as String).split('@@flutter\n'))
              if (call.startsWith('build\n')) call.trim().split('\n'),
          ]);
        }
        expect(builds, isNotEmpty);
        for (final args in builds) {
          final target = args[1];
          expect(
            args.where((a) => a.startsWith('--dart-define=DIST_CHANNEL=')),
            ['--dart-define=DIST_CHANNEL=${expected[target]}'],
            reason: '$args',
          );
        }
      });
    }

    test('§4.1 lists each build\'s channel as the workflow sets it', () {
      final table = section('### 4.1 ', '### 4.2 ');
      for (final (target, channel) in [
        ('appbundle', 'play'),
        ('apk', 'apk'),
        ('ios', 'appstore'),
        ('macos', 'dmg'),
        ('windows', 'windows'),
        ('linux', 'deb'),
      ]) {
        expect(
          RegExp(
            '^\\| `flutter build $target`[^|]*\\| `$channel` \\|',
            multiLine: true,
          ).hasMatch(table),
          isTrue,
          reason: target,
        );
      }
      expect(table, contains('`flathub`'));
      expect(table, contains('`macappstore`'));
      expect(table, contains('`msstore`'));
    });

    // CH-10 (owner, 2026-11-27, note: "show a dialog before downloading,
    // let uer choose").
    test('§4.1 and §8 say an .apk build asks which APK to download, by the '
        'ABI its name carries, and DESIGN.md says so', () {
      final apkRow = RegExp(
        r'^\| `flutter build apk` \|.*$',
        multiLine: true,
      ).firstMatch(section('### 4.1 ', '### 4.2 '))![0]!;
      expect(
        apkRow,
        contains("first asks which of the release's APKs to download"),
      );
      expect(apkRow, contains("the first of Android's `Build.SUPPORTED_ABIS`"));
      expect(apkRow, contains('the ABI the running build was compiled for'));
      for (final abi in ['arm64-v8a', 'armeabi-v7a', 'x86_64']) {
        expect(apkRow, contains('`$abi`'));
      }
      expect(apkRow, contains('with none listed, the release page'));
      final publishing = section(
        '## 8. Publishing',
        '## 9. Rollback',
      ).replaceAll(RegExp(r'\s+'), ' ');
      expect(publishing, contains('(`app-<abi>-release.apk`, one per ABI'));
      expect(
        publishing,
        contains(
          'an `.apk` build offers them to choose from, the one best for the '
          'device marked',
        ),
      );
      expect(
        File('DESIGN.md').readAsStringSync().replaceAll(RegExp(r'\s+'), ' '),
        contains(
          "An `.apk` build's Download version X first asks which of the "
          "release's APKs to download",
        ),
      );
    });

    // DOC-AA17: the .apk is a public download the app updates from (§4.1,
    // §8), not a sideload for internal testing, which is Play's (§7).
    test('§1 calls the .apk the public release\'s download', () {
      final row = RegExp(
        r'^\| Android \(direct\) \|.*$',
        multiLine: true,
      ).firstMatch(section('**Supported targets**', '## 1. '))![0]!;
      expect(row, contains('Direct download from the public release (§8)'));
      expect(row, isNot(contains('internal QA')));
    });

    // §5.3 exports a Developer ID app built as `dmg`, §6.1 notarizes it into
    // the .dmg, and §7 and §8 test and publish that .dmg: no .pkg and no Mac
    // App Store build ships, so §1's table names neither.
    test('§1, §6, §7 and §8 ship macOS as the notarized .dmg', () {
      String row(String text) =>
          RegExp(r'^\| macOS \|.*$', multiLine: true).firstMatch(text)![0]!;
      final targets = row(section('**Supported targets**', '## 1. '));
      expect(
        targets,
        allOf(
          contains('notarized `.dmg`'),
          contains('Direct download from the public release (§8)'),
        ),
      );
      expect(targets, isNot(contains('.pkg')));
      expect(targets, isNot(contains('App Store')));
      expect(
        section('### 5.3 macOS', '### 5.4 Windows'),
        allOf(
          contains('--dart-define=DIST_CHANNEL=dmg'),
          contains('Distribute App > Developer ID'),
        ),
      );
      expect(
        section('### 6.1 ', '### 6.2 '),
        contains('hdiutil create -volname Buddy'),
      );
      expect(
        row(section('## 6. ', '### 6.1 ')),
        contains('signed+notarized `.dmg`'),
      );
      expect(row(section('## 7. ', '## 8. ')), contains('Direct `.dmg`'));
      expect(
        row(section('## 8. ', '## 9. ')),
        contains('Publish the notarized `.dmg`'),
      );
    });

    // DOC-AA16: latest.json is one file for every download, written from
    // the tag the Docs workflow publishes. A rollback that leaves it on the
    // bad version keeps offering that version to every older .apk and .dmg
    // build, whatever platform the fault was on; replacing the bad
    // release's .dmg would hand them the previous build under its number.
    test('§9.2 rolls every download back through latest.json', () {
      final spread = section(
        '### 9.2 ',
        '### 9.3 ',
      ).replaceAll(RegExp(r'\s+'), ' ');
      final downloads = RegExp(
        r'- \*\*Downloads\*\* .*$',
      ).firstMatch(spread)?[0];
      expect(downloads, isNotNull);
      expect(
        downloads,
        contains(
          '(the `.apk`, `.dmg` and `.flatpak`, and the `.deb` through '
          '`/apt`), whichever ',
        ),
      );
      expect(
        downloads,
        contains(
          'run the Docs workflow by hand with the previous tag (§6.2), so '
          "the website's `latest.json` names the previous release again",
        ),
      );
      expect(
        downloads,
        contains(
          'mark the bad **public** release in `asingingbird/buddy` as a '
          'pre-release, so the install page\'s "latest release" `.flatpak` '
          'is the previous one and a later Docs run with no tag (§6.2) '
          'publishes the previous release, not the bad one',
        ),
      );
      final republish = section(
        '### 6.2 ',
        '### 6.3 ',
      ).replaceAll(RegExp(r'\s+'), ' ');
      expect(
        republish,
        contains(
          'It publishes the latest stable release of `asingingbird/buddy` '
          '(a release rolled back by §9.2 is a pre-release there), or the '
          'tag you enter.',
        ),
      );
      for (final platform in ['Android', 'macOS', 'Linux']) {
        final row = RegExp(
          '- \\*\\*$platform\\*\\* — (.*?)(?= - \\*\\*)',
        ).firstMatch(spread)![1]!;
        expect(
          row,
          contains('with the other downloads (below)'),
          reason: platform,
        );
      }
      expect(spread, isNot(contains('replace the download')));
    });

    // SET-57 line 14 (owner, 2026-11-30, SET-57.14 A, note: "the update
    // command should only upgrade buddy, "sudo apt upgrade" would upgrade
    // all packages"): a .deb taken from the public release adds no apt
    // source, so the apt command its Check for updates shows can't update
    // it. The public release carries no .deb; the apt repository keeps it.
    test('the public release carries no .deb: users get it only through '
        'apt', () {
      String folded(String text) => text.replaceAll(RegExp(r'\s+'), ' ');
      final publishing = folded(section('## 8. ', '## 9. '));
      final linux = RegExp(
        r'\| Linux \|.*?\|',
      ).firstMatch(section('## 8. ', '## 9. '))![0]!;
      expect(
        linux,
        contains(
          'Attach download assets (`.apk`, `.dmg`, `.flatpak`), excluding '
          'the `.deb`, which users get only through apt (§6.2)',
        ),
      );
      // The list of the public release's assets names no .deb but to
      // leave it out.
      final assets = RegExp(
        r'with its download assets \((.*?)\), before publishing',
      ).firstMatch(publishing)![1]!;
      expect(
        assets,
        'the `.apk`, `.dmg` and `io.github.asingingbird.buddy-<version>.flatpak`; a '
        'Windows installer once one is added, §5.4; never the `.deb`, which '
        'users get only through apt (§6.2), nor the Store\'s `.msix`',
      );
      final apt = folded(section('### 6.2 ', '### 6.3 '));
      expect(
        apt,
        contains(
          'The `.deb` is not one of them: users get it only from the apt '
          'repository, so every `.deb` updates through apt, as Check for '
          'updates tells it to; a `.deb` downloaded from the release page '
          'would add no apt source (owner, 2026-11-30, SET-57.14 A).',
        ),
      );
      // It stays in the apt repository and on the release draft, for
      // testers (§7) and the repository the Docs workflow serves.
      expect(
        folded(section('## 7. ', '## 8. ')),
        contains("Send the draft release's `.deb` and `.flatpak`"),
      );
      final workflow = File('.github/workflows/release.yml').readAsStringSync();
      expect(workflow, contains('linux/packaging/build_apt_repo.sh dist/apt'));
      expect(
        workflow.replaceAll(RegExp(r'\s+#?\s*'), ' '),
        contains(
          'The loose .deb on this draft is for testers (§7) and stays off '
          'the public release in asingingbird/buddy: users get the .deb only '
          'through apt',
        ),
      );
      // The update command, wherever the runbook gives it, upgrades Buddy
      // alone.
      final runbookText = folded(runbook);
      expect(runbookText, isNot(contains('sudo apt upgrade')));
      expect(
        RegExp(
          r'sudo apt update && sudo apt install --only-upgrade buddy',
        ).allMatches(runbookText),
        hasLength(2),
      );
    });

    test('only Flathub\'s own build is flathub: §6.3 asks its manifest for '
        'the define, and the bundle\'s manifest sets none', () {
      final flatpak = section('### 6.3 Linux Flatpak', '### 6.4 ');
      expect(flatpak, contains('`--dart-define=DIST_CHANNEL=flathub`'));
      // The release's own bundle repackages the deb-built binary, which
      // reads as the .flatpak bundle (the website), never as Flathub.
      final manifest = File(
        'linux/packaging/flatpak/io.github.asingingbird.buddy.yml',
      ).readAsStringSync();
      expect(manifest, isNot(contains('DIST_CHANNEL')));
      expect(manifest, isNot(contains('flathub')));
    });

    // PLAT-33 lines 1 and 6, the owner's PLAT-33.1 B (2026-11-27): Windows
    // ships as the Microsoft Store MSIX only, for now, the Store signing it;
    // the MSIX is the msstore build's, never the windows build's, which would
    // ask the website and offer its download.
    group('§5.4 builds and packs the Store MSIX', () {
      String windows() => section('### 5.4 Windows', '### 5.5 Linux');

      test('its build is msstore with the product id and no public '
          'support values, then the pack step', () async {
        final calls = <List<String>>[];
        for (final m in RegExp(
          r'```bash\n([\s\S]*?)```',
        ).allMatches(windows())) {
          final run = await Process.run(
            '/bin/bash',
            [
              '-eu',
              '-c',
              'flutter() { echo "@@flutter"; printf "%s\\n" "\$@"; }\n'
                  'dart() { echo "@@dart"; printf "%s\\n" "\$@"; }\n'
                  '${m[1]!}',
            ],
            environment: {
              'SUPPORT_EMAIL': 'support@example.test',
              'PRIVACY_POLICY_URL': 'https://example.test/privacy',
              'HELP_URL': 'https://example.test/help',
              'MS_STORE_PRODUCT_ID': '9NBLGGH4NNS1',
              'V': '1.4.0',
              'B': '42',
            },
          );
          expect(run.exitCode, 0, reason: '${run.stderr}');
          for (final call in (run.stdout as String).split('@@')) {
            if (call.trim().isEmpty) continue;
            calls.add(call.trim().split('\n'));
          }
        }
        expect(calls.map((c) => c.take(3).join(' ')), [
          'flutter build windows',
          'dart run tool/release/pack_msix.dart',
        ]);
        final build = calls.first;
        expect(
          build.where((a) => a.startsWith('--dart-define=')),
          unorderedEquals([
            '--dart-define=DIST_CHANNEL=msstore',
            '--dart-define=MS_STORE_PRODUCT_ID=9NBLGGH4NNS1',
          ]),
        );
        for (final flag in [
          '--release',
          '--obfuscate',
          '--split-debug-info=build/symbols',
          '--build-name=1.4.0',
          '--build-number=42',
        ]) {
          expect(build, contains(flag));
        }
        expect(calls.last.skip(3), ['--version=1.4.0']);
      });

      test('no certificate, and never the windows build in an MSIX', () {
        final text = windows().replaceAll(RegExp(r'\s+'), ' ');
        expect(text, contains('is never packaged from the `windows` build'));
        expect(text, isNot(contains('signtool')));
        expect(text, isNot(contains('WINDOWS_CERT')));
        expect(text, isNot(contains('installer or MSIX')));
        final variables = section('## 10. ', '## 11. ');
        expect(variables, isNot(contains('WINDOWS_CERT')));
        expect(variables, isNot(contains('.pfx')));
        for (final name in [
          'MS_STORE_PRODUCT_ID',
          'MS_STORE_IDENTITY_NAME',
          'MS_STORE_PUBLISHER',
          'MS_STORE_PUBLISHER_DISPLAY_NAME',
          'MS_STORE_DISPLAY_NAME',
        ]) {
          expect(variables, contains('| `$name` (public) | §5.4'));
        }
      });

      test('§1, §6, §7 and §8 ship Windows through the Store', () {
        String row(String text) =>
            RegExp(r'^\| Windows \|.*$', multiLine: true).firstMatch(text)![0]!;
        expect(
          row(section('**Supported targets**', '## 1. ')),
          contains('Microsoft Store, which signs it'),
        );
        expect(
          row(section('## 6. ', '### 6.1 ')),
          allOf(contains('Buddy-<V>.msix'), contains('`msstore` build')),
        );
        expect(
          row(section('## 7. ', '## 8. ')),
          contains('Microsoft Store **package flight**'),
        );
        final publishing = section('## 8. ', '## 9. ');
        expect(row(publishing), contains('Partner Center'));
        // The bundle carries its version in its name (owner, 2026-11-27,
        // SET-51.10 A).
        expect(
          publishing.replaceAll(RegExp(r'\s+'), ' '),
          contains(
            '(the `.apk`, `.dmg` and '
            '`io.github.asingingbird.buddy-<version>.flatpak`;',
          ),
        );
        for (final text in [
          section('## 6. ', '### 6.1 '),
          section('## 7. ', '## 8. '),
          publishing,
        ]) {
          expect(text, isNot(contains('signed installer')));
        }
      });
    });
  });
}
