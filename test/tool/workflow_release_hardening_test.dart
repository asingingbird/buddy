// Static checks on .github/workflows/*.yml — catches regressions in the
// release-hardening fixes without needing to actually run CI:
//   - every third-party Action (or reusable workflow) in every workflow is
//     pinned to a full commit SHA, not a mutable tag (a moved/compromised tag
//     would silently run different code on the next build); a Docker action
//     to an image digest
//   - the macOS/iOS release legs tar their build output before upload
//     (actions/upload-artifact drops Unix file modes/symlinks otherwise)
//   - the macOS build passes explicit ad-hoc/unsigned FLUTTER_XCODE_* build
//     settings (a hosted runner has neither the tracked project's personal
//     signing identity nor its team)
//   - tool/verify_privacy_manifest.dart is actually invoked, not just
//     written and left dangling
//
// Deliberately does not parse full YAML (no yaml package dependency): every
// check here is a targeted string/regex match, the same style already used
// by test/tool/privacy_manifest_test.dart for the (also non-XML) pbxproj.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// A `uses:` key (a step's or a job's, for a reusable workflow) and its
/// value, without a trailing comment.
final _usesLine = RegExp(
  r"""^\s*(?:-\s+)?uses:\s*['"]?([^'"\s#]+)['"]?\s*(?:#.*)?$""",
  multiLine: true,
);

/// Any line that holds a `uses:` key, parsed by [_usesLine] or not.
final _anyUses = RegExp(r'^\s*(?:-\s+)?uses:', multiLine: true);

/// `owner/repo@ref` or `owner/repo/path@ref` (an action in a subfolder, or a
/// reusable workflow).
final _actionRef = RegExp(r'^[\w.-]+/[\w.-]+(?:/[\w./-]+)?@(.+)$');

/// A full, lowercase git commit SHA is exactly 40 hex characters. Anything
/// shorter/non-hex (`v4`, `v2.23.0`, a 7-char short SHA) is a mutable or
/// ambiguous ref and defeats the purpose of pinning.
final _fullShaPattern = RegExp(r'^[0-9a-f]{40}$');

/// A Docker image pinned by its content digest.
final _imageDigest = RegExp(r'^docker://[^@\s]+@sha256:[0-9a-f]{64}$');

void _expectAllActionsSHAPinned(String workflowPath) {
  final text = File(workflowPath).readAsStringSync();
  final matches = _usesLine.allMatches(text).toList();
  expect(
    matches.length,
    _anyUses.allMatches(text).length,
    reason: '$workflowPath: a `uses:` line this check cannot read',
  );

  for (final match in matches) {
    final uses = match.group(1)!;
    // A local action is this repository's own code, at this commit.
    if (uses.startsWith('./')) continue;
    if (uses.startsWith('docker://')) {
      expect(
        _imageDigest.hasMatch(uses),
        isTrue,
        reason: '$workflowPath: $uses is not pinned to an image digest',
      );
      continue;
    }
    final ref = _actionRef.firstMatch(uses)?.group(1);
    expect(
      ref != null && _fullShaPattern.hasMatch(ref),
      isTrue,
      reason:
          '$workflowPath: $uses is not pinned to a full 40-character commit '
          'SHA — a mutable tag can be moved to point at different code '
          'without this workflow file changing',
    );
  }
}

void main() {
  final repoRoot = Directory.current.path;
  final ciPath = '$repoRoot/.github/workflows/ci.yml';
  final releasePath = '$repoRoot/.github/workflows/release.yml';

  // PLAT-44 line 7: RELEASE.md §11 promises every workflow is pinned, and
  // docs.yml publishes the site, latest.json and /apt with the Pages deploy
  // token; the check once read ci.yml and release.yml only, and missed an
  // `owner/repo/path@ref` action.
  group('third-party Actions are pinned to commit SHAs', () {
    final workflows =
        Directory('$repoRoot/.github/workflows')
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.yml') || f.path.endsWith('.yaml'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    test('every workflow is checked', () {
      expect(
        workflows.map((f) => f.uri.pathSegments.last),
        containsAll(['ci.yml', 'docs.yml', 'release.yml']),
      );
    });
    for (final workflow in workflows) {
      test(
        workflow.uri.pathSegments.last,
        () => _expectAllActionsSHAPinned(workflow.path),
      );
    }
  });

  group('release.yml: macOS/iOS build hardening', () {
    final text = File(releasePath).readAsStringSync();

    test('macOS build passes explicit ad-hoc/unsigned overrides', () {
      expect(text, contains('FLUTTER_XCODE_CODE_SIGNING_ALLOWED: "NO"'));
      expect(text, contains('FLUTTER_XCODE_CODE_SIGNING_REQUIRED: "NO"'));
      expect(text, contains('FLUTTER_XCODE_CODE_SIGN_IDENTITY: "-"'));
    });

    test('macOS and iOS build outputs are tarred before upload', () {
      expect(
        text,
        contains(
          r'tar -cf "$RUNNER_TEMP/release-archive/${{ matrix.target }}.tar" '
          r'-C "${{ matrix.path }}" .',
        ),
        reason:
            'actions/upload-artifact silently drops executable bits and '
            'symlinks from a raw directory upload; the Apple .app bundles '
            'must be tarred first (see actions/upload-artifact#38, #93, #508)',
      );
      // The upload step's `path:` must actually point at the tar for these
      // two targets, not the raw (mode-losing) bundle directory.
      expect(text, contains("format('{0}/release-archive/{1}.tar'"));
    });

    test('privacy manifest verifier runs against the built bundle', () {
      expect(
        text,
        contains('dart run tool/verify_privacy_manifest.dart --no-build'),
      );
    });

    test('Podfile.lock drift is checked after the pod-triggering build', () {
      expect(text, contains(r'git diff --exit-code -- "$dir/Podfile.lock"'));
    });
  });

  group('ci.yml: macOS build hardening', () {
    final text = File(ciPath).readAsStringSync();

    test('macOS build passes explicit ad-hoc/unsigned overrides', () {
      expect(text, contains('FLUTTER_XCODE_CODE_SIGNING_ALLOWED=NO'));
      expect(text, contains('FLUTTER_XCODE_CODE_SIGNING_REQUIRED=NO'));
      expect(text, contains('FLUTTER_XCODE_CODE_SIGN_IDENTITY=-'));
    });

    test('privacy manifest verifier runs against the built bundle', () {
      expect(
        text,
        contains('dart run tool/verify_privacy_manifest.dart --no-build'),
      );
    });
  });
}
