// Apple Privacy Manifest — build verification gate.
//
// Static wiring is covered by `test/tool/privacy_manifest_test.dart` (fast,
// runs anywhere, no Xcode needed). This script does the thing that test
// can't: prove the manifest actually lands inside a REAL unsigned iOS/macOS
// release .app bundle produced by `flutter build`, at the path iOS/macOS
// Privacy Manifest validation actually inspects.
//
//   dart run tool/verify_privacy_manifest.dart            # builds + verifies both
//   dart run tool/verify_privacy_manifest.dart --ios       # iOS only
//   dart run tool/verify_privacy_manifest.dart --macos     # macOS only
//   dart run tool/verify_privacy_manifest.dart --no-build  # verify an
//       already-built bundle only (skips the slow `flutter build` step —
//       useful right after `make run-macos` / a CI build job already ran it)
//
// Exits non-zero with a clear reason on any failure. Only runs on macOS
// (Xcode/xcodebuild is required to build either target); on any other host
// it prints why and exits 0 so it's safe to leave in a cross-platform CI
// matrix without gating non-macOS jobs.
import 'dart:io';

Future<void> main(List<String> argv) async {
  if (!Platform.isMacOS) {
    stdout.writeln(
      '○ skipping: iOS/macOS privacy-manifest build verification requires '
      'Xcode, which only runs on macOS (host is ${Platform.operatingSystem})',
    );
    return;
  }
  if (!File('pubspec.yaml').existsSync()) {
    stderr.writeln('✗ run from the project root (no pubspec.yaml here)');
    exit(2);
  }

  final doIos = argv.contains('--ios') || !argv.contains('--macos');
  final doMacos = argv.contains('--macos') || !argv.contains('--ios');
  final build = !argv.contains('--no-build');

  final failures = <String>[];

  if (doIos) {
    failures.addAll(await _verifyIos(build: build));
  }
  if (doMacos) {
    failures.addAll(await _verifyMacos(build: build));
  }

  if (failures.isNotEmpty) {
    stderr.writeln('✗ Privacy-manifest build gate failed:');
    for (final f in failures) {
      stderr.writeln('  - $f');
    }
    exit(1);
  }
  stdout.writeln(
    '✓ PrivacyInfo.xcprivacy present and valid in every built bundle checked',
  );
}

Future<List<String>> _verifyIos({required bool build}) async {
  const bundlePath = 'build/ios/iphoneos/Runner.app';
  if (build) {
    stdout.writeln('==> flutter build ios --release --no-codesign');
    final result = await Process.run('flutter', [
      'build',
      'ios',
      '--release',
      '--no-codesign',
    ], runInShell: true);
    stdout.write(result.stdout);
    stderr.write(result.stderr);
    if (result.exitCode != 0) {
      return ['iOS build failed (exit ${result.exitCode}) — see output above'];
    }
  }
  return _verifyBundle(
    platform: 'iOS',
    bundlePath: bundlePath,
    manifestRelPath: 'PrivacyInfo.xcprivacy',
  );
}

Future<List<String>> _verifyMacos({required bool build}) async {
  // PRODUCT_NAME comes from macos/Runner/Configs/AppInfo.xcconfig
  // ("Buddy") — the built bundle is capitalized even though the Xcode
  // project's internal target/file references still say "buddy.app".
  const bundlePath = 'build/macos/Build/Products/Release/Buddy.app';
  if (build) {
    stdout.writeln('==> flutter build macos --release');
    final result = await Process.run('flutter', [
      'build',
      'macos',
      '--release',
    ], runInShell: true);
    stdout.write(result.stdout);
    stderr.write(result.stderr);
    if (result.exitCode != 0) {
      return [
        'macOS build failed (exit ${result.exitCode}) — see output above',
      ];
    }
  }
  return _verifyBundle(
    platform: 'macOS',
    bundlePath: bundlePath,
    // macOS .app bundles keep top-level resources under Contents/Resources,
    // unlike iOS's flat bundle layout.
    manifestRelPath: 'Contents/Resources/PrivacyInfo.xcprivacy',
  );
}

/// Confirms the built bundle exists, contains the manifest at the path Apple's
/// tooling reads it from, and that the copied resource's content matches the
/// source manifest.
///
/// iOS release builds convert plist RESOURCES (this one included) from XML to
/// Apple's binary plist format as a normal Xcode packaging step — the exact
/// format App Store Connect itself reads — so a raw byte/text comparison
/// against the XML source would always fail there. `plutil -convert xml1`
/// normalizes both sides back to XML text before comparing, on any host
/// (macOS-only tool, but this function only runs under `Platform.isMacOS`).
List<String> _verifyBundle({
  required String platform,
  required String bundlePath,
  required String manifestRelPath,
}) {
  final failures = <String>[];
  final bundle = Directory(bundlePath);
  if (!bundle.existsSync()) {
    return ['$platform: built bundle not found at $bundlePath'];
  }

  final builtManifest = File('$bundlePath/$manifestRelPath');
  if (!builtManifest.existsSync()) {
    return [
      '$platform: PrivacyInfo.xcprivacy missing from built bundle '
          '(expected $bundlePath/$manifestRelPath)',
    ];
  }

  final sourcePath = platform == 'iOS'
      ? 'ios/Runner/PrivacyInfo.xcprivacy'
      : 'macos/Runner/PrivacyInfo.xcprivacy';
  final source = File(sourcePath);
  if (!source.existsSync()) {
    return ['$platform: source manifest missing at $sourcePath'];
  }

  final builtXml = _asXmlPlist(builtManifest.path);
  final sourceXml = _asXmlPlist(source.path);
  if (builtXml != sourceXml) {
    failures.add(
      '$platform: built manifest at $bundlePath/$manifestRelPath does not '
      'match source $sourcePath once both are normalized to XML plist',
    );
  }

  for (final key in [
    'NSPrivacyTracking',
    'NSPrivacyTrackingDomains',
    'NSPrivacyCollectedDataTypes',
    'NSPrivacyAccessedAPITypes',
  ]) {
    if (!builtXml.contains('<key>$key</key>')) {
      failures.add('$platform: built manifest is missing key $key');
    }
  }

  if (failures.isEmpty) {
    stdout.writeln(
      '✓ $platform: PrivacyInfo.xcprivacy verified in $bundlePath',
    );
  }
  return failures;
}

/// Runs `plutil -convert xml1 -o -` (print to stdout, leave the file
/// untouched) so a binary-plist build output and its XML source can be
/// compared on equal footing.
String _asXmlPlist(String path) {
  final result = Process.runSync('plutil', [
    '-convert',
    'xml1',
    '-o',
    '-',
    path,
  ]);
  if (result.exitCode != 0) {
    throw StateError('plutil failed on $path: ${result.stderr}');
  }
  return (result.stdout as String).trim();
}
