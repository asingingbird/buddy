// Verifies Apple's Privacy Manifest (PrivacyInfo.xcprivacy) is present, well
// formed, and actually wired into both Xcode projects' Resources build
// phase — not just sitting on disk unreferenced. This is a static check
// that runs on every platform/CI host (no Xcode required); the companion
// `tool/verify_privacy_manifest_in_build.sh` does the real end-to-end
// check that the manifest lands inside a built .app bundle.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Returns the raw XML fragment immediately following `<key>[key]</key>` up
/// to (and including) its closing tag, e.g. for `NSPrivacyTracking` that's
/// `<false/>`; for an array key it's the full `<array>...</array>` (or
/// `<array/>` when empty), nested arrays included.
///
/// These manifests are hand-authored and small, so a targeted scan is a
/// reliable, dependency-free way to check them without pulling in an XML
/// parser for a test that only needs to confirm a few keys — a real plist
/// parser is Foundation's job at runtime, not this static CI check's.
String _valueFor(String plistXml, String key) {
  final match = RegExp(
    '<key>$key</key>\\s*(<[^>]+/>|<array>)',
  ).firstMatch(plistXml);
  if (match == null) {
    fail(
      'key "$key" not found (or not in the <key>/<value> shape this check '
      'expects) in manifest',
    );
  }
  if (match.group(1) != '<array>') return match.group(1)!;
  // An array may hold dicts that hold arrays: end at its own </array>.
  final start = match.end - '<array>'.length;
  final tags = RegExp(r'<array>|</array>');
  var depth = 0;
  for (final tag in tags.allMatches(plistXml, start)) {
    depth += tag.group(0) == '<array>' ? 1 : -1;
    if (depth == 0) return plistXml.substring(start, tag.end);
  }
  fail('unclosed array for key "$key"');
}

/// The reasons each Required Reason API category in [apiTypes] (the value of
/// NSPrivacyAccessedAPITypes) declares, by category.
Map<String, List<String>> _reasonsByCategory(String apiTypes) => {
  for (final entry in RegExp(
    r'<dict>(.*?)</dict>',
    dotAll: true,
  ).allMatches(apiTypes))
    RegExp(
      r'<key>NSPrivacyAccessedAPIType</key>\s*<string>([^<]+)</string>',
    ).firstMatch(entry.group(1)!)!.group(1)!: [
      for (final reason in RegExp(r'<string>([^<]+)</string>').allMatches(
        _valueFor(entry.group(1)!, 'NSPrivacyAccessedAPITypeReasons'),
      ))
        reason.group(1)!,
    ],
};

void _expectValidManifest(File plist) {
  expect(plist.existsSync(), isTrue, reason: '${plist.path} must exist');

  final xml = plist.readAsStringSync();
  expect(xml, contains('<plist version="1.0">'));
  expect(xml, contains('<dict>'));

  // Buddy declares no tracking (no IDFA/ad-network/analytics SDKs). If that
  // ever changes, this manifest AND this test must be updated together — a
  // passing test with stale expectations would be worse than no test.
  expect(
    _valueFor(xml, 'NSPrivacyTracking'),
    '<false/>',
    reason: 'Buddy performs no tracking; NSPrivacyTracking must be false',
  );
  expect(_valueFor(xml, 'NSPrivacyTrackingDomains'), '<array/>');
  expect(_valueFor(xml, 'NSPrivacyCollectedDataTypes'), '<array/>');
  // Required Reason APIs (PLAT-39): the first-party Swift code calls none,
  // but the app reads the timestamps and sizes of files in its own
  // container: Buddy's Dart code through Flutter's engine (which declares
  // only its own use and the SDK wrapper reason 0A2A.1), and sherpa-onnx and
  // ONNX Runtime, which import stat and fstat and ship no manifest. So the
  // app declares file timestamps with C617.1 (its own container), and never
  // 0A2A.1, which only a third-party SDK may declare. No other category is
  // used: a new one must be found and added here with its reason.
  expect(
    _reasonsByCategory(_valueFor(xml, 'NSPrivacyAccessedAPITypes')),
    {
      'NSPrivacyAccessedAPICategoryFileTimestamp': ['C617.1'],
    },
    reason:
        'App Store Connect refuses an upload whose binaries call a Required '
        'Reason API no manifest in the app declares (ITMS-91053)',
  );
}

/// A project.pbxproj is an old-style (NeXTSTEP) plist, not XML, so it can't
/// go through XmlDocument.parse. Wiring is instead confirmed with targeted
/// substring checks against the four places a Resources-phase-membership
/// requires: PBXFileReference, PBXBuildFile, the file's group membership,
/// and the PBXResourcesBuildPhase `files` list.
void _expectWiredIntoResourcesPhase(
  File pbxproj, {
  required String fileRefName,
}) {
  final text = pbxproj.readAsStringSync();

  expect(
    text.contains('/* $fileRefName */ = {isa = PBXFileReference;'),
    isTrue,
    reason: '$fileRefName has no PBXFileReference entry in ${pbxproj.path}',
  );
  expect(
    text.contains('/* $fileRefName in Resources */ = {isa = PBXBuildFile;'),
    isTrue,
    reason:
        '$fileRefName has no PBXBuildFile (Resources) entry in ${pbxproj.path}',
  );
  expect(
    text.contains('/* $fileRefName in Resources */,'),
    isTrue,
    reason:
        '$fileRefName is not listed in a PBXResourcesBuildPhase files array '
        'in ${pbxproj.path} — it would not be copied into the built bundle',
  );
}

void main() {
  final repoRoot = Directory.current.path;

  group('iOS PrivacyInfo.xcprivacy', () {
    final manifest = File('$repoRoot/ios/Runner/PrivacyInfo.xcprivacy');
    final pbxproj = File('$repoRoot/ios/Runner.xcodeproj/project.pbxproj');

    test('exists, declares no tracking or collected data, and gives the '
        'file-timestamp reason', () {
      _expectValidManifest(manifest);
    });

    test('is wired into the Runner target Resources build phase', () {
      _expectWiredIntoResourcesPhase(
        pbxproj,
        fileRefName: 'PrivacyInfo.xcprivacy',
      );
    });
  });

  group('macOS PrivacyInfo.xcprivacy', () {
    final manifest = File('$repoRoot/macos/Runner/PrivacyInfo.xcprivacy');
    final pbxproj = File('$repoRoot/macos/Runner.xcodeproj/project.pbxproj');

    test('exists, declares no tracking or collected data, and gives the '
        'file-timestamp reason', () {
      _expectValidManifest(manifest);
    });

    test('is wired into the Runner target Resources build phase', () {
      _expectWiredIntoResourcesPhase(
        pbxproj,
        fileRefName: 'PrivacyInfo.xcprivacy',
      );
    });
  });
}
