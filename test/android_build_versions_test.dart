// Flutter's Gradle plugin stops every Android build whose Gradle, Android
// Gradle Plugin (AGP), Kotlin Gradle Plugin (KGP) or Java is older than the
// minimums in its DependencyVersionChecker.kt. Flutter 3.50.1 raised them
// past the Gradle 9.1.0 and AGP 9.0.1 that android/ named, so
// `flutter build apk` failed, debug and release (device check of
// 2026-11-28, finding 1), while no test noticed. These read the versions the
// project names and the minimums of the Flutter SDK running the tests, so
// a Flutter upgrade that raises them fails here as well as in a build.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

/// Flutter's own file, relative to the SDK.
const _checkerPath =
    'packages/flutter_tools/gradle/src/main/kotlin/'
    'DependencyVersionChecker.kt';

String? _checkerFile() {
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root == null || root.isEmpty) return null;
  final file = File('$root/$_checkerPath');
  return file.existsSync() ? file.path : null;
}

/// `9.3.1` → [9, 3, 1]; a missing part counts as 0, as Flutter's `Version`
/// reads it. Anything but plain numbers (a `-rc-1`, an `-alpha01`) is
/// refused: a pre-release is older than its release, and these files name
/// releases.
List<int> _parse(String version) {
  expect(
    version,
    matches(RegExp(r'^\d+(\.\d+){0,2}$')),
    reason: 'a release version',
  );
  final parts = version.split('.').map(int.parse).toList();
  while (parts.length < 3) {
    parts.add(0);
  }
  return parts;
}

bool _atLeast(List<int> version, List<int> minimum) {
  for (var i = 0; i < 3; i++) {
    if (version[i] != minimum[i]) return version[i] > minimum[i];
  }
  return true;
}

String _match(String text, RegExp pattern, String what, String file) {
  final match = pattern.firstMatch(text);
  expect(
    match,
    isNotNull,
    reason:
        'could not read $what from $file: if its format changed, '
        'update this test to read it again',
  );
  return match!.group(1)!;
}

/// The `error` minimum [name] in DependencyVersionChecker.kt, written as
/// `Version(9, 3, 1)` or `AndroidPluginVersion(9, 1, 1)`.
List<int> _minimum(String checker, String path, String name) => _parse(
  _match(
    checker,
    RegExp(
      '\\b$name\\s*:\\s*\\w+\\s*=\\s*\\w+\\(\\s*(\\d+\\s*,\\s*\\d+\\s*,\\s*\\d+)'
      '\\s*\\)',
    ),
    name,
    path,
  ).replaceAll(RegExp(r'\s'), '').replaceAll(',', '.'),
);

/// The version a `plugins { id("<id>") version "<v>" }` line names.
String _plugin(String settings, String id) => _match(
  settings,
  RegExp('id\\("${RegExp.escape(id)}"\\)\\s+version\\s+"([^"]+)"'),
  '$id\'s version',
  'android/settings.gradle.kts',
);

void main() {
  final checkerPath = _checkerFile();
  final skip = checkerPath == null
      ? 'Flutter SDK has no $_checkerPath (FLUTTER_ROOT is '
            '${Platform.environment['FLUTTER_ROOT'] ?? 'unset'}): '
            'nothing to compare with'
      : null;
  String checker() => File(checkerPath!).readAsStringSync();
  String settings() => File('android/settings.gradle.kts').readAsStringSync();

  test('the Gradle wrapper is at least Flutter\'s minimum', () {
    final gradle = _parse(
      _match(
        File(
          'android/gradle/wrapper/gradle-wrapper.properties',
        ).readAsStringSync(),
        RegExp(
          r'^distributionUrl=.*/gradle-([^-/]+)-(?:all|bin)\.zip\s*$',
          multiLine: true,
        ),
        'the Gradle version',
        'android/gradle/wrapper/gradle-wrapper.properties',
      ),
    );
    final minimum = _minimum(checker(), checkerPath!, 'errorGradleVersion');
    expect(
      _atLeast(gradle, minimum),
      isTrue,
      reason:
          'Gradle ${gradle.join('.')} is below Flutter\'s minimum '
          '${minimum.join('.')}: raise distributionUrl in '
          'android/gradle/wrapper/gradle-wrapper.properties',
    );
  }, skip: skip);

  test('the Android Gradle Plugin is within Flutter\'s range', () {
    final agp = _parse(_plugin(settings(), 'com.android.application'));
    final text = checker();
    final minimum = _minimum(text, checkerPath!, 'errorAGPVersion');
    final unsupportedMajor = int.parse(
      _match(
        text,
        RegExp(r'\bfirstUnsupportedAGPMajorVersion\s*:\s*Int\s*=\s*(\d+)'),
        'firstUnsupportedAGPMajorVersion',
        checkerPath,
      ),
    );
    expect(
      _atLeast(agp, minimum),
      isTrue,
      reason:
          'AGP ${agp.join('.')} is below Flutter\'s minimum '
          '${minimum.join('.')}: raise com.android.application in '
          'android/settings.gradle.kts (and Gradle to what that AGP needs)',
    );
    expect(
      agp.first,
      lessThan(unsupportedMajor),
      reason: 'Flutter does not support AGP $unsupportedMajor yet',
    );
  }, skip: skip);

  // Flutter checks KGP unless AGP 9's built-in Kotlin is on; Flutter's
  // template, and android/gradle.properties, turn it off. The version named
  // here must meet the minimum itself: a lower one still builds, because
  // Flutter's own Gradle plugin depends on a newer KGP and Gradle takes the
  // newest, but then the Kotlin named is not the Kotlin used (2.3.20 was
  // named while 2.4.10 compiled the app).
  test('the Kotlin Gradle Plugin is at least Flutter\'s minimum', () {
    final settingsText = settings();
    final agp = _parse(_plugin(settingsText, 'com.android.application'));
    final builtIn = RegExp(
      r'^\s*android\.builtInKotlin\s*=\s*(\S+)\s*$',
      multiLine: true,
    ).firstMatch(File('android/gradle.properties').readAsStringSync());
    final usesBuiltInKotlin =
        agp.first >= 9 &&
        (builtIn?.group(1)!.toLowerCase() ?? 'true') == 'true';
    expect(
      usesBuiltInKotlin,
      isFalse,
      reason:
          'Buddy applies KGP itself (android.builtInKotlin=false); with '
          'built-in Kotlin, drop org.jetbrains.kotlin.android from '
          'android/settings.gradle.kts and this test',
    );
    final kgp = _parse(_plugin(settingsText, 'org.jetbrains.kotlin.android'));
    final minimum = _minimum(checker(), checkerPath!, 'errorKGPVersion');
    expect(
      _atLeast(kgp, minimum),
      isTrue,
      reason:
          'Kotlin ${kgp.join('.')} is below Flutter\'s minimum '
          '${minimum.join('.')}: raise org.jetbrains.kotlin.android in '
          'android/settings.gradle.kts',
    );
  }, skip: skip);

  test('CI builds Android with at least Flutter\'s minimum Java', () {
    final minimum = int.parse(
      _match(
        checker(),
        RegExp(
          r'\berrorJavaVersion\s*:\s*JavaVersion\s*=\s*'
          r'JavaVersion\.VERSION_(\d+)\b',
        ),
        'errorJavaVersion',
        checkerPath!,
      ),
    );
    var seen = 0;
    for (final name in ['ci', 'release']) {
      final workflow =
          loadYaml(File('.github/workflows/$name.yml').readAsStringSync())
              as Map;
      for (final job in (workflow['jobs'] as Map).values) {
        for (final step in ((job as Map)['steps'] as List? ?? const [])) {
          final uses = (step as Map)['uses'];
          if (uses is! String || !uses.startsWith('actions/setup-java@')) {
            continue;
          }
          final java = (step['with'] as Map)['java-version'].toString();
          seen++;
          expect(
            int.parse(java.split('.').first),
            greaterThanOrEqualTo(minimum),
            reason:
                '.github/workflows/$name.yml sets up Java $java; Flutter '
                'needs $minimum for Android',
          );
        }
      }
    }
    expect(seen, greaterThan(0), reason: 'CI sets up Java for Android');
  }, skip: skip);
}
