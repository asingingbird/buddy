import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// The vendored dart_onnx's README says how Buddy uses it (DOC-AB31,
// 2026-11-30): its hook bundles ONNX Runtime unless the app lists a
// platform under external_platforms, as Buddy's pubspec does for the
// platforms where sherpa_onnx loads one.

String _read(String path) => File(path).readAsStringSync();

/// The `- name` lines after [key] in [yaml], up to the first blank line.
List<String> _listAfter(String yaml, String key) {
  final from = yaml.indexOf(key);
  expect(from, greaterThanOrEqualTo(0), reason: 'no $key');
  final to = yaml.indexOf('\n\n', from);
  return [
    for (final m in RegExp(
      r'^\s+- (\w+)$',
      multiLine: true,
    ).allMatches(yaml.substring(from, to < 0 ? yaml.length : to)))
      m[1]!,
  ];
}

void main() {
  final readme = _read('packages/dart_onnx/README.md');
  final pubspec = _read('pubspec.yaml');

  test('DOC-AB31 the README names external_platforms, with the platforms '
      'Buddy lists', () {
    final buddy = _listAfter(pubspec, 'external_platforms:');
    expect(buddy, ['android', 'linux', 'windows']);
    expect(_listAfter(readme, 'external_platforms:'), buddy);
    expect(
      readme,
      contains(
        'Buddy does this for Android, Linux, and Windows, where sherpa_onnx '
        'loads ONNX\nRuntime; on macOS it uses the runtime this package '
        'bundles.',
      ),
    );
    // The hook skips a listed platform.
    expect(
      _read('packages/dart_onnx/hook/build.dart'),
      contains(
        "final external = input.userDefines['external_platforms'];\n"
        '    if (external is List && external.contains(os.name)) return;',
      ),
    );
  });

  test('DOC-AB31 the README no longer contradicts itself or the package', () {
    // Its Setup says the hook bundles ORT on Linux and Windows; the old
    // sections then told the reader to download ORT there.
    expect(readme, isNot(contains('Download the appropriate')));
    expect(readme, contains('### Overriding the runtime (development only)'));
    // The package is 0.2.0, unpublished; its repository is nash0x7e2's.
    final package = _read('packages/dart_onnx/pubspec.yaml');
    expect(package, contains('version: 0.2.0'));
    expect(package, contains('publish_to: none'));
    expect(readme, isNot(contains('dart_onnx: ^0.1.0')));
    expect(readme, contains('path: packages/dart_onnx'));
    final repository = RegExp(
      r'^repository: (\S+)$',
      multiLine: true,
    ).firstMatch(package)![1]!;
    expect(readme, contains('($repository)'));
    expect(readme, isNot(contains('github.com/nash/')));
  });

  test('DOC-AB31 Buddy\'s pubspec says which platforms bundle dart_onnx\'s '
      'ORT and which bind to sherpa\'s', () {
    expect(pubspec, isNot(contains('independently from\n  # sherpa')));
    expect(
      pubspec.replaceAll(RegExp(r'\n\s*# '), ' '),
      contains(
        'On macOS it bundles a verified ORT through Dart native assets; on '
        'the platforms under hooks.user_defines below it binds to the ORT '
        'sherpa_onnx loads; iOS links the onnxruntime-c pod',
      ),
    );
    expect(_read('ios/Podfile'), contains("pod 'onnxruntime-c'"));
  });
}
