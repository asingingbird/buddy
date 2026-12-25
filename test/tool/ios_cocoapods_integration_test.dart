// Guard CocoaPods/SwiftPM wiring against missing or orphaned build phases.
// use_frameworks! does not make static_framework pods dynamic. iOS currently
// has only static fallback pods and macOS only the empty FlutterMacOS
// placeholder, so neither needs a CocoaPods embed phase nor a resources
// phase. Pin that exception to the reviewed dependency sets; any new pod must
// have its packaging requirements reviewed. CI builds on Apple hosts verify
// the generated integration beyond these static checks.
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

/// A project.pbxproj is an old-style (NeXTSTEP) plist, not XML. Confirms a
/// `[CP] <phaseName>` shell-script build phase (as `pod install` generates)
/// both exists and is actually listed in the given native target's
/// `buildPhases` array — a phase can be defined but orphaned (not attached
/// to any target), in which case Xcode never runs it.
void _expectCocoaPodsPhaseRunsOnTarget(
  File pbxproj, {
  required String phaseName,
  required String targetBuildPhasesAnchor,
}) {
  final text = pbxproj.readAsStringSync();

  expect(
    text.contains(
      '/* [CP] $phaseName */ = {\n\t\t\tisa = PBXShellScriptBuildPhase;',
    ),
    isTrue,
    reason:
        '[CP] $phaseName has no PBXShellScriptBuildPhase definition in '
        '${pbxproj.path} — pod install did not generate it, or it was '
        'hand-deleted',
  );

  // Find the whole buildPhases array containing a known Runner phase, not
  // just its suffix: the manifest check precedes Flutter's Run Script.
  final anchorIndex = text.indexOf(targetBuildPhasesAnchor);
  expect(
    anchorIndex,
    greaterThan(-1),
    reason:
        'could not find the Runner target buildPhases anchor '
        '"$targetBuildPhasesAnchor" in ${pbxproj.path} — has the target been '
        'restructured? Update this test\'s anchor to match.',
  );
  final arrayEnd = text.indexOf(');', anchorIndex);
  final arrayStart = text.lastIndexOf('buildPhases = (', anchorIndex);
  expect(arrayStart, greaterThan(-1));
  final buildPhasesArray = text.substring(arrayStart, arrayEnd);

  expect(
    buildPhasesArray.contains('/* [CP] $phaseName */,'),
    isTrue,
    reason:
        '[CP] $phaseName is defined in ${pbxproj.path} but not listed in the '
        'Runner target\'s buildPhases array — Xcode will never run it, so '
        'pods using use_frameworks! (or shipping resource bundles) will be '
        'missing from the built app',
  );
}

/// The pod names a Podfile.lock resolved, from its top-level `PODS:` list.
Set<String> _lockedPods(File lock) {
  final pods = lock
      .readAsStringSync()
      .split('PODS:\n')[1]
      .split('\nDEPENDENCIES:')[0];
  return RegExp(
    r'^  - ([^ (]+)',
    multiLine: true,
  ).allMatches(pods).map((match) => match.group(1)!).toSet();
}

/// CocoaPods generates these phases only when a pod needs them: absent is
/// fine, but a generated one must not be orphaned.
void _expectOptionalCocoaPodsPhasesRunOnTarget(
  File pbxproj, {
  required String targetBuildPhasesAnchor,
}) {
  final text = pbxproj.readAsStringSync();
  for (final phase in ['Embed Pods Frameworks', 'Copy Pods Resources']) {
    if (text.contains('/* [CP] $phase */ = {')) {
      _expectCocoaPodsPhaseRunsOnTarget(
        pbxproj,
        phaseName: phase,
        targetBuildPhasesAnchor: targetBuildPhasesAnchor,
      );
    }
  }
}

void main() {
  final repoRoot = Directory.current.path;

  group('iOS CocoaPods integration', () {
    final pbxproj = File('$repoRoot/ios/Runner.xcodeproj/project.pbxproj');

    test('Runner target runs [CP] Check Pods Manifest.lock', () {
      _expectCocoaPodsPhaseRunsOnTarget(
        pbxproj,
        phaseName: 'Check Pods Manifest.lock',
        targetBuildPhasesAnchor: '9740EEB61CF901F6004384FC /* Run Script */,',
      );
    });

    test(
      'phase-free fallback pods match the reviewed static dependency set',
      () {
        expect(_lockedPods(File('$repoRoot/ios/Podfile.lock')), {
          'Flutter',
          'onnxruntime-c',
        }, reason: 'New fallback pods require an embed/resource phase audit');
        _expectOptionalCocoaPodsPhasesRunOnTarget(
          pbxproj,
          targetBuildPhasesAnchor: '9740EEB61CF901F6004384FC /* Run Script */,',
        );
      },
    );

    test('Runner links both SwiftPM plugins and CocoaPods fallback code', () {
      final text = pbxproj.readAsStringSync();
      final runner = text
          .split(
            '/* Build configuration list for PBXNativeTarget "Runner" */;',
          )[1]
          .split('/* End PBXNativeTarget section */')[0];
      expect(runner, contains('/* Frameworks */,'));
      expect(runner, contains('/* FlutterGeneratedPluginSwiftPackage */,'));
      final frameworks = text
          .split('/* Begin PBXFrameworksBuildPhase section */')[1]
          .split('/* End PBXFrameworksBuildPhase section */')[0];
      expect(
        frameworks,
        contains('/* FlutterGeneratedPluginSwiftPackage in Frameworks */,'),
      );
      expect(
        frameworks,
        contains('/* Pods_Runner.framework in Frameworks */,'),
      );
      expect(
        text,
        contains(
          'relativePath = Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage;',
        ),
      );
      expect(RegExp(r'"-Wl,-u,_OrtGetApiBase"').allMatches(text), hasLength(3));
    });
  });

  group('macOS CocoaPods integration', () {
    final pbxproj = File('$repoRoot/macos/Runner.xcodeproj/project.pbxproj');

    test('phase-free fallback pods match the reviewed placeholder set', () {
      expect(_lockedPods(File('$repoRoot/macos/Podfile.lock')), {
        'FlutterMacOS',
      }, reason: 'New fallback pods require an embed/resource phase audit');
      _expectOptionalCocoaPodsPhasesRunOnTarget(
        pbxproj,
        targetBuildPhasesAnchor:
            '90813BBA111F1E721DA193B3 /* [CP] Check Pods Manifest.lock */,',
      );
    });
  });

  group('Podfile.lock is tracked (reproducible pod resolution)', () {
    // A Podfile.lock rewritten silently during `flutter build` (because it
    // was missing or stale) means the next CI run may resolve different pod
    // versions than the ones a reviewed PR built against — see
    // docs/RELEASE.md §3 and §11, and the "Podfile.lock matches Podfile"
    // drift-check step in .github/workflows/{ci,release}.yml.
    for (final platform in ['ios', 'macos']) {
      test('$platform/Podfile.lock exists and is not gitignored', () {
        final lock = File('$repoRoot/$platform/Podfile.lock');
        expect(
          lock.existsSync(),
          isTrue,
          reason:
              '$platform/Podfile.lock must be committed so CI/reviewers '
              'reproduce the same pod versions (run `pod install` in '
              '$platform/ and commit the result)',
        );

        final gitignore = File('$repoRoot/.gitignore').readAsStringSync();
        expect(
          gitignore,
          isNot(contains(RegExp(r'^\*\*/Podfile\.lock$', multiLine: true))),
          reason:
              '.gitignore must not globally ignore Podfile.lock — that '
              'silently drops it from every future commit',
        );
      });

      // pod install records the Podfile's SHA-1, comments included, and
      // rewrites the lock when it differs, which the drift check fails on.
      test('$platform/Podfile.lock records its Podfile as it is', () {
        final podfile = File('$repoRoot/$platform/Podfile').readAsBytesSync();
        final lock = File(
          '$repoRoot/$platform/Podfile.lock',
        ).readAsStringSync();
        expect(
          RegExp(
            r'^PODFILE CHECKSUM: (\w+)$',
            multiLine: true,
          ).firstMatch(lock)?.group(1),
          '${sha1.convert(podfile)}',
          reason:
              '$platform/Podfile changed without its lock: run `pod install` '
              'in $platform/ and commit the result',
        );
      });
    }
  });

  test('macOS CocoaPods lock contains only SwiftPM fallback plugins', () {
    final lock = File('$repoRoot/macos/Podfile.lock').readAsStringSync();
    final package = Platform.isMacOS
        ? File(
            '$repoRoot/macos/Flutter/ephemeral/Packages/'
            'FlutterGeneratedPluginSwiftPackage/Package.swift',
          ).readAsStringSync()
        : null;

    expect(lock, isNot(contains('flutter_tts')));
    for (final swiftPackagePlugin in [
      'flutter_secure_storage_darwin',
      'sherpa_onnx_macos',
    ]) {
      expect(lock, isNot(contains('  - $swiftPackagePlugin')));
      if (package != null) expect(package, contains(swiftPackagePlugin));
    }
  });
}
