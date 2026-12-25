import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// APP-33 A (owner, 2026-11-30): on every Android, Back at Chat's main
/// screen sends Buddy to the background, as Home does, and nothing it runs
/// stops. At the Chat root no page takes Back, so the framework hands it to
/// the system with `SystemNavigator.pop`; Flutter's PlatformPlugin then asks
/// the activity's `popSystemNavigator()` and, refused, finished the activity,
/// whose engine goes with it (`shouldDestroyEngineWithHost`): Android 15 and
/// older closed Buddy and stopped a reply, call, download or drawing. Android
/// 16 sends Buddy to the background before Flutter hears of Back, and stays
/// so. Kotlin has no Dart test runner here: these read the runner's source.
void main() {
  final activity = File(
    'android/app/src/main/kotlin/io/github/asingingbird/buddy/MainActivity.kt',
  ).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');

  test('the runner answers SystemNavigator.pop by sending Buddy to the '
      'background, never by finishing', () {
    expect(
      activity,
      contains(
        'override fun popSystemNavigator(): Boolean { '
        'moveTaskToBack(true) return true }',
      ),
    );
  });

  test("Quit on the start-up screens closes Buddy through the runner's "
      'buddy/app quit', () {
    expect(activity, contains('"buddy/app"'));
    expect(
      activity,
      contains('if (call.method == "quit") { result.success(null) finish() }'),
    );
  });

  test('the engine still goes with the activity, so only Back changed', () {
    expect(
      activity,
      contains('override fun shouldDestroyEngineWithHost(): Boolean = true'),
    );
  });
}
