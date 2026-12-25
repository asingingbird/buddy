// Release-metadata gate — cross-platform (pure Dart, no grep/bash).
//
// Catches the four ways a release goes out wrong without anyone noticing:
//
//   1. Template placeholders ship to a store. "A new Flutter project" in a
//      listing is unreviewable and, on Play, a rejection.
//   2. `version:` in pubspec.yaml is malformed, so `--build-number` arithmetic
//      or a store upload fails at the very end of a long release build.
//   3. A tag and the pubspec disagree, so v1.4.0 ships 1.3.0 binaries.
//   4. The bundled Public Suffix List wasn't refreshed for the release, so
//      platforms added since read as a publisher's own domain.
//
// The `--release` flag is accepted for compatibility with release scripts and
// CI workflows; Flathub verifies `io.github.asingingbird.buddy` via GitHub, so
// no custom-domain ownership probe is needed.
//   dart run tool/check_release_metadata.dart --release --expect-version 1.4.0
import 'dart:convert';
import 'dart:io';

/// Strings `flutter create` leaves behind. Any of these reaching a release
/// artifact means a metadata field was never filled in.
const _placeholders = [
  'A new Flutter project',
  'com.example',
  'TODO: Add your own signing config',
  'TODO: Specify your own unique Application ID',
];

/// Files whose user-visible metadata a store or an OS surfaces directly.
const _metadataFiles = [
  'pubspec.yaml',
  'android/app/build.gradle.kts',
  'android/app/src/main/AndroidManifest.xml',
  'ios/Runner/Info.plist',
  'macos/Runner/Info.plist',
  'macos/Runner/Configs/AppInfo.xcconfig',
  'linux/runner/resources/io.github.asingingbird.buddy.desktop',
  'windows/runner/Runner.rc',
];

/// `<build-name>+<build-number>`: a three-part semver core, an optional
/// pre-release/build suffix on the name, then a bare integer build number.
final _versionPattern = RegExp(r'^(\d+\.\d+\.\d+(?:[-+.\w]*?))\+(\d+)$');

final _pubspecVersion = RegExp(r'^version:\s*(\S+)\s*$', multiLine: true);
final _pubspecDescription = RegExp(r'^description:\s*(.+)$', multiLine: true);

Future<void> main(List<String> argv) async {
  if (!File('pubspec.yaml').existsSync()) {
    stderr.writeln('✗ run from the project root (no pubspec.yaml here)');
    exit(2);
  }

  final expected = _expectedVersionArg(argv);
  for (var i = 0; i < argv.length; i++) {
    if (argv[i] == '--expect-version') {
      i++;
    } else if (argv[i] != '--release' &&
        !argv[i].startsWith('--expect-version=')) {
      stderr.writeln('✗ unknown argument: ${argv[i]}');
      exit(2);
    }
  }
  final release = argv.contains('--release');
  final failures = await checkReleaseMetadata(expectedVersion: expected);
  if (failures.isNotEmpty) {
    stderr.writeln('✗ Release-metadata gate failed:');
    for (final f in failures) {
      stderr.writeln('  $f');
    }
    stderr.writeln('\nSee docs/RELEASE.md for what each field must contain.');
    exit(1);
  }
  stdout.writeln(
    release ? '✓ Release metadata OK' : '✓ Local release metadata OK',
  );
}

/// Validates release metadata (placeholders, version alignment, metainfo
/// `<releases>`, and bundled Public Suffix List freshness).
Future<List<String>> checkReleaseMetadata({
  Directory? root,
  String? expectedVersion,
}) async {
  final directory = root ?? Directory.current;
  File file(String path) => File('${directory.path}/$path');
  final pubspec = file('pubspec.yaml').readAsStringSync();
  final failures = <String>[
    ..._checkPlaceholders(directory),
    ..._checkDescription(pubspec),
  ];

  final version = _pubspecVersion.firstMatch(pubspec)?.group(1);
  if (version == null) {
    failures.add('pubspec.yaml: no `version:` line');
  } else {
    failures.addAll(_checkVersion(version, expectedVersion));
    final match = _versionPattern.firstMatch(version);
    if (match != null) {
      final info = file('lib/core/app_build_info.dart').readAsStringSync();
      final name = RegExp(
        r"const String appVersionName = '([^']+)';",
      ).firstMatch(info)?.group(1);
      final number = RegExp(
        r'const int appBuildNumber = (\d+);',
      ).firstMatch(info)?.group(1);
      if (name != match.group(1) || number != match.group(2)) {
        failures.add(
          'lib/core/app_build_info.dart: displayed version differs from pubspec.yaml; change it to match pubspec.yaml (make bump only bumps from an aligned tree)',
        );
      }
      failures.addAll(_checkMetainfo(directory, match.group(1)!));
    }
  }
  failures.addAll(_checkPublicSuffixList(directory));
  return failures;
}

/// `--expect-version <v>` / `--expect-version=<v>`, or null when absent.
/// The value may carry a leading `v` so a git tag can be passed through as-is.
String? _expectedVersionArg(List<String> argv) {
  for (var i = 0; i < argv.length; i++) {
    final arg = argv[i];
    if (arg == '--expect-version') {
      if (i + 1 >= argv.length) {
        stderr.writeln('✗ --expect-version needs a value');
        exit(2);
      }
      return _stripV(argv[i + 1]);
    }
    if (arg.startsWith('--expect-version=')) {
      return _stripV(arg.split('=').sublist(1).join('='));
    }
  }
  return null;
}

String _stripV(String v) => v.startsWith('v') ? v.substring(1) : v;

List<String> _checkPlaceholders(Directory root) {
  final failures = <String>[];
  for (final path in _metadataFiles) {
    final file = File('${root.path}/$path');
    if (!file.existsSync()) continue;
    final lines = file.readAsLinesSync();
    for (var i = 0; i < lines.length; i++) {
      for (final placeholder in _placeholders) {
        if (lines[i].contains(placeholder)) {
          failures.add('$path:${i + 1}: template placeholder "$placeholder"');
        }
      }
    }
  }
  return failures;
}

List<String> _checkDescription(String pubspec) {
  final raw = _pubspecDescription.firstMatch(pubspec)?.group(1)?.trim();
  if (raw == null) return ['pubspec.yaml: no `description:` line'];

  final description = raw.replaceAll(RegExp(r'''^['"]|['"]$'''), '');
  // Play requires a non-trivial listing description; 30 characters is far
  // below any store minimum but still catches a one-word stand-in.
  if (description.length < 30) {
    return ['pubspec.yaml: description is too short to be a real listing'];
  }
  return const [];
}

const _metainfoPath =
    'linux/packaging/flatpak/io.github.asingingbird.buddy.metainfo.xml';

/// The Flatpak's AppStream `<releases>` list, which Flathub and software
/// centres read the version and history from. Its newest (first) entry must
/// be the release being built, or the tagged Flatpak names the previous one.
List<String> _checkMetainfo(Directory root, String buildName) {
  final file = File('${root.path}/$_metainfoPath');
  if (!file.existsSync()) return const [];
  final source = file.readAsStringSync();
  final newest = RegExp(
    r'<release\s+version="([^"]+)"',
  ).firstMatch(source)?.group(1);
  if (newest == buildName) return const [];
  // A release adds a new first entry, as make bump does: rewriting the newest
  // one would drop that release from the history.
  final listed = RegExp(
    '<release\\s+version="${RegExp.escape(buildName)}"',
  ).hasMatch(source);
  final today = DateTime.now().toIso8601String().substring(0, 10);
  final repair = listed
      ? ', which <releases> lists further down: move that entry first, or set pubspec.yaml and lib/core/app_build_info.dart to "$newest" if they are behind'
      : '; add <release version="$buildName" date="$today"/> as the first entry of <releases>, keeping the older ones';
  return [
    '$_metainfoPath: newest <release> is "${newest ?? 'none'}" but pubspec.yaml says "$buildName"$repair (make bump only bumps from an aligned tree)',
  ];
}

/// The bundled Public Suffix List (owner, 2026-11-18, REG-272.psl A):
/// `make psl` writes it from [publicSuffixListUrl] unmodified.
const publicSuffixListPath = 'assets/security/public_suffix_list.dat';
const publicSuffixListUrl =
    'https://publicsuffix.org/list/public_suffix_list.dat';

/// How much older than the release being built the bundled list may be: it
/// is refreshed for each release, and publicsuffix.org publishes a new one
/// most weekdays.
const publicSuffixListMaxAge = Duration(days: 14);

final _pslVersion = RegExp(
  r'^// VERSION: (\d{4})-(\d{2})-(\d{2})_(\d{2})-(\d{2})-(\d{2})_UTC$',
  multiLine: true,
);

/// The date a copy of the list was published (its `// VERSION:` line), or
/// null when it has none.
DateTime? publicSuffixListVersion(String text) {
  final m = _pslVersion.firstMatch(text);
  if (m == null) return null;
  final [y, mo, d, h, mi, s] = [for (var i = 1; i <= 6; i++) int.parse(m[i]!)];
  return DateTime.utc(y, mo, d, h, mi, s);
}

/// What is wrong with [text] as a whole copy of the list, or nothing: its
/// license header, VERSION line, both sections in order, and the rules
/// every copy has.
List<String> publicSuffixListProblems(String text) {
  final problems = <String>[
    if (!text.startsWith(
      '// This Source Code Form is subject to the terms of the Mozilla Public',
    ))
      'does not start with its MPL-2.0 header',
    if (publicSuffixListVersion(text) == null) 'has no VERSION line',
  ];
  var at = 0;
  for (final marker in const [
    '// ===BEGIN ICANN DOMAINS===',
    '// ===END ICANN DOMAINS===',
    '// ===BEGIN PRIVATE DOMAINS===',
    '// ===END PRIVATE DOMAINS===',
  ]) {
    final found = text.indexOf('\n$marker', at);
    if (found < 0) {
      problems.add('lacks "$marker" (cut short?)');
      break;
    }
    at = found + 1;
  }
  final rules = const LineSplitter()
      .convert(text)
      .where((line) => line.isNotEmpty && !line.startsWith('//'))
      .toSet();
  if (rules.length < 5000 ||
      !rules.containsAll(const ['com', 'co.uk', 'github.io'])) {
    problems.add('holds ${rules.length} rules, not a whole list');
  }
  return problems;
}

/// The bundled list must be a whole copy, published at most
/// [publicSuffixListMaxAge] before the date of the metainfo's newest
/// `<release>`, the one being built: `make bump` dates it, and `make psl`
/// refreshes the list. Measured against the release, not today, so a tag's
/// gate gives the same answer when its build is run again.
List<String> _checkPublicSuffixList(Directory root) {
  final list = File('${root.path}/$publicSuffixListPath');
  if (!list.existsSync()) return const [];
  final text = list.readAsStringSync();
  final problems = publicSuffixListProblems(text);
  if (problems.isNotEmpty) {
    return [
      '$publicSuffixListPath: ${problems.join('; ')}; download it again with make psl (docs/RELEASE.md §3)',
    ];
  }
  final metainfo = File('${root.path}/$_metainfoPath');
  if (!metainfo.existsSync()) return const [];
  final newest = RegExp(
    r'<release\s+version="([^"]+)"\s+date="(\d{4})-(\d{2})-(\d{2})"',
  ).firstMatch(metainfo.readAsStringSync());
  if (newest == null) return const [];
  final released = DateTime.utc(
    int.parse(newest[2]!),
    int.parse(newest[3]!),
    int.parse(newest[4]!),
  );
  final version = publicSuffixListVersion(text)!;
  if (!version.isBefore(released.subtract(publicSuffixListMaxAge))) {
    return const [];
  }
  String day(DateTime d) => d.toIso8601String().substring(0, 10);
  return [
    '$publicSuffixListPath: VERSION ${day(version)} is more than ${publicSuffixListMaxAge.inDays} days older than release ${newest[1]} (${day(released)}); refresh it with make psl and commit it (docs/RELEASE.md §3)',
  ];
}

List<String> _checkVersion(String version, String? expected) {
  final match = _versionPattern.firstMatch(version);
  if (match == null) {
    return [
      'pubspec.yaml: version "$version" is not `<build-name>+<build-number>` '
          '(e.g. 1.4.0+42) — stores reject a build without an integer build number',
    ];
  }

  final buildName = match.group(1)!;
  if (expected != null && buildName != expected) {
    return [
      'version mismatch: tag says "$expected" but pubspec.yaml says '
          '"$buildName" — bump pubspec.yaml or retag (docs/RELEASE.md §2)',
    ];
  }
  return const [];
}
