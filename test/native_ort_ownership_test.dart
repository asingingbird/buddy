import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Buddy delegates ORT ownership only where Sherpa exposes it', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();

    for (final platform in ['android', 'linux', 'windows']) {
      expect(pubspec, contains('- $platform'));
    }
    expect(pubspec, isNot(contains('- macos')));
  });

  test('all sherpa platform packages resolve to one version', () {
    final lock = File('pubspec.lock').readAsStringSync();
    final blocks = RegExp(
      r'^  sherpa_onnx[^:]*:\n(?:(?!^  \S).)*?^    version: "([^"]+)"',
      multiLine: true,
      dotAll: true,
    ).allMatches(lock);
    final versions = blocks.map((match) => match.group(1)).toSet();

    expect(blocks, isNotEmpty);
    // One version across every platform package: each ships its own ONNX
    // Runtime build, and mixing them would give platforms different runtimes.
    // 2.0.3 bundles ORT 1.28.2 (byte-identical to 2.0.1's), still exporting
    // OrtGetApiBase publicly, which is what lets dart_onnx bind to it on
    // Android, Linux and Windows.
    expect(versions, {'2.0.3'});
  });
}
