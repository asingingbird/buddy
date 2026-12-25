import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

/// pubspec.yaml's dependencies, read against what the app uses: the lock pins
/// what CI builds, but a `flutter pub downgrade`, or another package holding
/// one back, resolves anything the constraints allow; and a package nothing
/// uses any more still resolves, ships its licence and moves with upgrades.
void main() {
  final pubspec = loadYaml(File('pubspec.yaml').readAsStringSync()) as YamlMap;
  final dependencies = pubspec['dependencies'] as YamlMap;

  /// The lowest version [package]'s caret constraint allows.
  List<int> floorOf(String package) {
    final constraint = dependencies[package] as String;
    final match = RegExp(r'^\^(\d+)\.(\d+)\.(\d+)$').firstMatch(constraint);
    expect(match, isNotNull, reason: '$package: $constraint');
    return [for (var i = 1; i <= 3; i++) int.parse(match![i]!)];
  }

  bool atLeast(List<int> version, List<int> floor) {
    for (var i = 0; i < 3; i++) {
      if (version[i] != floor[i]) return version[i] > floor[i];
    }
    return true;
  }

  test("flutter_riverpod's floor has provider.exists, which the app reads", () {
    // `ref.read(someProvider.exists)` replaced Ref.exists and
    // ProviderContainer.exists; only Riverpod 3.5.0 and later have it.
    final reads = [
      for (final entity in Directory('lib').listSync(recursive: true))
        if (entity is File &&
            entity.path.endsWith('.dart') &&
            RegExp(
              r'\.read\(\w+\.exists\)',
            ).hasMatch(entity.readAsStringSync()))
          entity.path,
    ];
    expect(reads, isNotEmpty);
    final floor = floorOf('flutter_riverpod');
    expect(
      atLeast(floor, const [3, 5, 0]),
      isTrue,
      reason:
          'flutter_riverpod ^${floor.join('.')} allows a Riverpod '
          'without provider.exists, which ${reads.join(', ')} read',
    );
  });

  test('every direct dependency is used', () {
    // Packages used without a Dart import: the file that uses each, and what
    // it says there.
    const usedElsewhere = {
      'flutter_lints': ('analysis_options.yaml', 'package:flutter_lints/'),
      'build_runner': ('Makefile', 'dart run build_runner'),
      // build_runner's generator for the drift database.
      'drift_dev': ('lib/data/db/database.dart', '@DriftDatabase'),
      'flutter_launcher_icons': ('Makefile', 'dart run flutter_launcher_icons'),
    };
    final sources = [
      for (final top in ['lib', 'test', 'tool'])
        for (final entity in Directory(top).listSync(recursive: true))
          if (entity is File && entity.path.endsWith('.dart'))
            entity.readAsStringSync(),
    ].join('\n');
    final unused = <String>[];
    for (final section in ['dependencies', 'dev_dependencies']) {
      for (final package in (pubspec[section] as YamlMap).keys.cast<String>()) {
        final used = switch (usedElsewhere[package]) {
          (final file, final use) => File(
            file,
          ).readAsStringSync().contains(use),
          null => sources.contains(RegExp('[\'"]package:$package/')),
        };
        if (!used) unused.add('$section: $package');
      }
    }
    expect(unused, isEmpty, reason: 'nothing in lib, test or tool uses them');
  });
}
