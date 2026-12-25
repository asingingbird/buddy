import 'dart:convert';
import 'dart:io';

import 'package:buddy/core/bundled_licenses.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('REG152 locked copyleft packages have source-availability notices', () {
    final lock = loadYaml(File('pubspec.lock').readAsStringSync()) as YamlMap;
    final packages = lock['packages'] as YamlMap;
    final configFile = File('.dart_tool/package_config.json').absolute;
    final config =
        jsonDecode(configFile.readAsStringSync()) as Map<String, dynamic>;
    final notices = File('THIRD_PARTY_NOTICES.md').readAsStringSync();
    final covered = <String>[];
    for (final entry in config['packages'] as List) {
      final name = entry['name'] as String;
      final locked = packages[name];
      if (locked is! YamlMap || locked['source'] != 'hosted') continue;
      final root = configFile.uri.resolve(entry['rootUri'] as String);
      // package_config rootUri is a directory even when its spelling omits '/'.
      final licenseFile = File.fromUri(
        Uri.parse(
          '${root.toString().replaceFirst(RegExp(r'/+$'), '')}/LICENSE',
        ),
      );
      if (!licenseFile.existsSync()) continue;
      final text = licenseFile.readAsStringSync();
      if (!RegExp(
        r'Mozilla Public License|GNU (?:Lesser |Affero )?General Public License',
        caseSensitive: false,
      ).hasMatch(text)) {
        continue;
      }
      covered.add(name);
      expect(
        notices,
        contains('| $name ${locked['version']} |'),
        reason: '$name must name its exact locked source release',
      );
      expect(
        notices,
        contains(
          'https://pub.dev/packages/$name/versions/${locked['version']}',
        ),
        reason: name,
      );
    }
    expect(covered, contains('dbus'));
  });
  test('every bundled license asset is packaged and non-empty', () async {
    for (final path in bundledLicenseAssets) {
      final text = await rootBundle.loadString(path);
      expect(text.trim(), isNotEmpty, reason: path);
    }
  });

  test('font and data notices match their registered licenses', () async {
    registerBundledLicenses();
    final registered = <String, String>{};
    await for (final entry in LicenseRegistry.licenses) {
      final text = entry.paragraphs
          .map((paragraph) => paragraph.text)
          .join('\n');
      for (final package in entry.packages) {
        registered[package] = text;
      }
    }
    final notices = File('THIRD_PARTY_NOTICES.md').readAsStringSync();
    for (final (package, license) in [
      ('Weather Icons', 'SIL OPEN FONT LICENSE Version 1.1'),
      ('Droid Sans Mono', 'Apache License'),
      ('Unicode CLDR currency names', 'UNICODE LICENSE V3'),
      ('Twemoji Mozilla', 'Apache-2.0'),
      ('SecLists', 'MIT License'),
      ('dbus', 'MPL-2.0'),
    ]) {
      expect(registered[package], contains(license), reason: package);
      expect(notices, contains('| $package'), reason: package);
    }
    expect(
      registered['dbus'],
      contains('https://pub.dev/packages/dbus/versions/0.7.15'),
    );
    expect(
      registered['dbus'],
      contains('https://github.com/canonical/dbus.dart'),
    );
    final weather = registered['Weather Icons']!;
    expect(weather, contains('Erik Flowers'));
    expect(weather, contains('Lukas Bischoff'));
    expect(weather, contains('TERMINATION'));
    expect(weather, contains('DISCLAIMER'));
    expect(weather, isNot(contains('Rishi Banerjee')));
    expect(
      File('assets/licenses/model-pronunciation-NOTICE.txt').existsSync(),
      isFalse,
    );
  });

  test('PLAT18 native library notices match the shipped releases', () async {
    registerBundledLicenses();
    final registered = <String, String>{};
    await for (final entry in LicenseRegistry.licenses) {
      final text = entry.paragraphs
          .map((paragraph) => paragraph.text)
          .join('\n');
      for (final package in entry.packages) {
        registered[package] = text;
      }
    }
    final lock = loadYaml(File('pubspec.lock').readAsStringSync()) as YamlMap;
    final sherpa =
        ((lock['packages'] as YamlMap)['sherpa_onnx'] as YamlMap)['version'];
    final ort = RegExp(r"_ortVersion = '([^']+)'")
        .firstMatch(
          File('packages/dart_onnx/hook/build.dart').readAsStringSync(),
        )!
        .group(1)!;
    // iOS links Microsoft's onnxruntime-c pod into the app for OCR.
    final pod = RegExp(
      r'- onnxruntime-c \(([\d.]+)\)',
    ).firstMatch(File('ios/Podfile.lock').readAsStringSync())!.group(1)!;

    // An upgrade of either native library must re-check its bundled code.
    final sherpaNotice = registered['sherpa-onnx']!;
    expect(sherpaNotice, contains('sherpa-onnx $sherpa native libraries'));
    expect(sherpaNotice, contains('k2-fsa/sherpa-onnx/tree/v$sherpa'));
    final ortNotice = registered['ONNX Runtime']!;
    for (final version in [ort, pod]) {
      expect(ortNotice, contains('ONNX Runtime $version release'));
      expect(ortNotice, contains('microsoft/onnxruntime/tree/v$version'));
    }

    // Both libraries carry MPL-2.0 Eigen, so each entry names where its
    // source is (MPL-2.0 §3.2(a)) and carries the license text.
    for (final (notice, source) in [
      (sherpaNotice, 'libeigen/eigen/-/archive/5.0.1/eigen-5.0.1.tar.gz'),
      (ortNotice, 'eigen-mirror/eigen/archive/1d8b82b0'),
    ]) {
      expect(notice, contains('Mozilla Public License Version 2.0'));
      expect(notice, contains(source));
    }
    expect(ortNotice, contains('protocolbuffers/protobuf'));
    final notices = File('THIRD_PARTY_NOTICES.md').readAsStringSync();
    expect(notices, contains('ONNX Runtime $pod from the `onnxruntime-c` pod'));
    expect(notices, contains('eigen-5.0.1.tar.gz'));
    expect(notices, contains('eigen-mirror/eigen/archive/1d8b82b0'));
  });

  test('registered licenses appear in the license registry', () async {
    registerBundledLicenses();
    final packages = <String>{};
    await for (final entry in LicenseRegistry.licenses) {
      packages.addAll(entry.packages);
    }
    expect(
      packages,
      containsAll([
        'ONNX Runtime',
        'SenseVoice',
        'Qwen3-ASR',
        'Unicode CLDR currency names',
      ]),
    );
    // The on-device chat engine (llama.cpp, with LiteRT and Dawn bundled by
    // llamadart) and the Qwen3.5 chat models were removed.
    expect(packages, isNot(anyOf(contains('llama.cpp'), contains('Qwen3.5'))));
  });

  // DOC-AB20 A (owner, 2026-11-30): the Android app's Java and Kotlin
  // libraries, which Flutter's license collection never sees, are named
  // with the versions the release build resolves, and their licenses are on
  // the Open-source licenses screen.
  group('DOC-AB20 Android libraries', () {
    test(
      'the entry is registered with Apache-2.0 and protobuf\'s notice',
      () async {
        registerBundledLicenses();
        final registered = <String, String>{};
        await for (final entry in LicenseRegistry.licenses) {
          final text = entry.paragraphs
              .map((paragraph) => paragraph.text)
              .join('\n');
          for (final package in entry.packages) {
            registered[package] = text;
          }
        }
        final android = registered['Android libraries']!.replaceAll(
          RegExp(r'\s+'),
          ' ',
        );
        expect(android, contains('com.google.crypto.tink:tink-android 1.23.0'));
        expect(android, contains('protobuf-javalite 4.33.6'));
        // protobuf's BSD-3-Clause asks binary copies to reproduce it.
        expect(
          android,
          contains('Copyright 2008 Google Inc. All rights reserved.'),
        );
        expect(
          android,
          contains(
            'Redistributions in binary form must reproduce the above copyright '
            'notice',
          ),
        );
        expect(android, contains('Apache License Version 2.0, January 2004'));
      },
    );

    test('every Android library the plugins pull in is named', () {
      // Each library as "group:artifact version", in running text so the
      // licenses page wraps it.
      final notice = File(
        'assets/licenses/android-libraries-NOTICE.txt',
      ).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
      final listed = {
        for (final m in RegExp(
          r'([\w.\-]+:[\w.\-]+) (\d[\w.\-]*\d)',
        ).allMatches(notice))
          m[1]!: m[2]!,
      };
      expect(listed, hasLength(greaterThanOrEqualTo(50)));
      final libraries = _pluginAndroidLibraries();
      expect(
        libraries.keys,
        containsAll([
          'androidx.security:security-crypto',
          'com.google.crypto.tink:tink-android',
          'org.jetbrains.kotlinx:kotlinx-coroutines-android',
        ]),
      );
      // The Kotlin Gradle plugin adds the standard library to every plugin
      // written in Kotlin, unnamed in its Gradle file.
      libraries['org.jetbrains.kotlin:kotlin-stdlib'] ??= '0';
      final notices = File('THIRD_PARTY_NOTICES.md').readAsStringSync();
      expect(notices, contains('## Android libraries'));
      for (final MapEntry(key: library, value: version) in libraries.entries) {
        expect(listed, contains(library), reason: library);
        // A plugin upgrade asking for a newer version than the notice names
        // means the resolved build changed: refresh the notice from it.
        expect(
          _atLeast(listed[library]!, version),
          isTrue,
          reason:
              '$library: the notice names ${listed[library]}, a plugin '
              'asks for $version',
        );
        expect(notices, contains(library.split(':').last), reason: library);
      }
      expect(
        notices,
        contains(
          '| Protocol Buffers: protobuf-javalite 4.33.6, inside Tink\'s jar',
        ),
      );
    });

    test('the Kokoro notices name the espeak-ng data Buddy skips', () {
      expect(
        File('THIRD_PARTY_NOTICES.md').readAsStringSync(),
        contains(
          '| Kokoro-82M | Apache-2.0 | hexgrad; ONNX export by sherpa-onnx. '
          'Training data includes Koniwa (CC BY 3.0) and SIWIS (CC BY 4.0). '
          'The download also holds espeak-ng language data '
          '(GPL-3.0-or-later), which Buddy doesn\'t install |',
        ),
      );
      expect(
        File(
          'assets/licenses/model-kokoro-NOTICE.txt',
        ).readAsStringSync().replaceAll(RegExp(r'\s+'), ' '),
        contains(
          'The download also holds espeak-ng language data '
          '(espeak-ng-data/), GPL-3.0-or-later, which Buddy doesn\'t '
          'install.',
        ),
      );
      // The archive's own notice says it holds the data, and extraction
      // leaves it out.
      expect(
        File('tool/model_mirror/licenses/kokoro/NOTICE').readAsStringSync(),
        contains('The archive also contains espeak-ng-data/'),
      );
      expect(
        File(
          'lib/services/speech/models/speech_model_manager.dart',
        ).readAsStringSync(),
        contains("const _unusedVoiceDataDir = 'espeak-ng-data';"),
      );
    });
  });
}

/// The Maven libraries (group:artifact) the Android plugins' Gradle files
/// ship (implementation or api), each with the newest version a plugin asks
/// for; a `$name` version is read from the file's `ext.name`.
Map<String, String> _pluginAndroidLibraries() {
  final dependencies =
      jsonDecode(File('.flutter-plugins-dependencies').readAsStringSync())
          as Map<String, dynamic>;
  final plugins =
      (dependencies['plugins'] as Map<String, dynamic>)['android'] as List;
  final libraries = <String, String>{};
  for (final plugin in plugins.cast<Map<String, dynamic>>()) {
    final root = Directory(plugin['path'] as String).uri;
    for (final name in ['build.gradle', 'build.gradle.kts']) {
      final file = File.fromUri(root.resolve('android/$name'));
      if (!file.existsSync()) continue;
      final gradle = file.readAsStringSync();
      final ext = {
        for (final m in RegExp(
          r"""ext\.(\w+)\s*=\s*["']([^"']+)["']""",
        ).allMatches(gradle))
          m[1]!: m[2]!,
      };
      for (final m in RegExp(
        r"""^\s*(?:implementation|api)\s*\(?\s*["']([\w.\-]+):([\w.\-]+):([^"']+)["']""",
        multiLine: true,
      ).allMatches(gradle)) {
        final version = m[3]!.replaceAllMapped(
          RegExp(r'\$\{?(\w+)\}?'),
          (v) => ext[v[1]] ?? v[0]!,
        );
        libraries.update(
          '${m[1]}:${m[2]}',
          (old) => _atLeast(old, version) ? old : version,
          ifAbsent: () => version,
        );
      }
    }
  }
  return libraries;
}

/// Whether version [a] is [b] or later, by their numbers.
bool _atLeast(String a, String b) {
  List<int> numbers(String v) => [
    for (final n in v.split(RegExp(r'[^0-9]+')))
      if (n.isNotEmpty) int.parse(n),
  ];
  final x = numbers(a);
  final y = numbers(b);
  for (var i = 0; i < x.length || i < y.length; i++) {
    final p = i < x.length ? x[i] : 0;
    final q = i < y.length ? y[i] : 0;
    if (p != q) return p > q;
  }
  return true;
}
