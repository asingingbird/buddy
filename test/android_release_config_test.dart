import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('main manifest declares required release permissions', () {
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();
    for (final permission in [
      'android.permission.INTERNET',
      'android.permission.RECORD_AUDIO',
    ]) {
      expect(manifest, contains(permission));
    }
    expect(manifest, contains('android:label="Buddy"'));
  });

  test('the app never asks for the device location', () {
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();
    expect(manifest, isNot(contains('_LOCATION')));
  });

  test('release never silently uses debug signing', () {
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    expect(gradle, isNot(contains('getByName("debug")')));
    expect(gradle, contains('BUDDY_ANDROID_STORE_FILE'));
    expect(gradle, contains('requestsReleaseArtifact && !hasReleaseSigning'));
    expect(File('android/key.properties.example').existsSync(), isTrue);
  });

  // MainActivity is exported, so any app can start it with an intent; a
  // release build takes no engine flags from it (REG-214). Flutter 3.50
  // deprecates FlutterShellArgs and getFlutterShellArgs for removal in the
  // next stable release, logging a warning for every engine while it is
  // overridden: the flags come through getFlutterEngineFlags.
  test('a release build takes no engine flags from the launching intent', () {
    final activity = File(
      'android/app/src/main/kotlin/io/github/asingingbird/buddy/MainActivity.kt',
    ).readAsStringSync();
    expect(
      activity,
      isNot(contains('import io.flutter.embedding.engine.FlutterShellArgs')),
    );
    expect(activity, isNot(contains('override fun getFlutterShellArgs')));
    expect(
      activity.replaceAll(RegExp(r'\s+'), ' '),
      contains(
        'override fun getFlutterEngineFlags(): List<String> = '
        'if (io.flutter.BuildConfig.RELEASE) emptyList() '
        'else super.getFlutterEngineFlags()',
      ),
    );
  });
}
