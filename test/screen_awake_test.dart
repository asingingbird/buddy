import 'package:buddy/services/screen_awake.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// CALL-57 A (owner, 2026-11-30): on Android and iOS a live call keeps the
/// screen on through the runners' `buddy/screen_awake` channel; a computer's
/// screen is left as it is, and a runner without the channel changes
/// nothing else.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('buddy/screen_awake');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<MethodCall> calls;
  setUp(() {
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    test('a phone (${platform.name}) is asked to keep the screen on, then '
        'let it sleep', () async {
      final awake = MethodChannelScreenAwake(targetPlatform: platform);
      await awake.keepOn(true);
      await awake.keepOn(false);
      expect(
        [for (final c in calls) '${c.method} ${c.arguments}'],
        ['keepOn true', 'keepOn false'],
      );
    });
  }

  for (final platform in [
    TargetPlatform.linux,
    TargetPlatform.macOS,
    TargetPlatform.windows,
  ]) {
    test('a computer (${platform.name}) is never asked', () async {
      final awake = MethodChannelScreenAwake(targetPlatform: platform);
      await awake.keepOn(true);
      await awake.keepOn(false);
      expect(calls, isEmpty);
    });
  }

  test('a runner without the channel throws nothing', () async {
    messenger.setMockMethodCallHandler(channel, null);
    final awake = MethodChannelScreenAwake(
      targetPlatform: TargetPlatform.android,
    );
    await expectLater(awake.keepOn(true), completes);
  });
}
