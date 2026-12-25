import 'dart:async';
import 'dart:io';

import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('buddy/stream_background');
  final messenger = binding.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test(
    'selected app language accompanies active stream channel updates',
    () async {
      final locale = NotifierProvider<_TestLocale, Locale>(_TestLocale.new);
      final container = ProviderContainer(
        overrides: [
          appLocalizationsProvider.overrideWith(
            (ref) => lookupAppLocalizations(ref.watch(locale)),
          ),
          streamBackgroundCoordinatorProvider.overrideWith(
            (ref) => createStreamBackgroundCoordinator(
              ref,
              targetPlatform: TargetPlatform.android,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      final arguments = <Map<Object?, Object?>>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        arguments.add(call.arguments as Map<Object?, Object?>);
        return null;
      });
      final coordinator = container.read(streamBackgroundCoordinatorProvider);
      addTearDown(coordinator.dispose);
      await coordinator.updateActiveStreams(StreamSource.chat, 2);
      expect(
        arguments.single['languageCode'],
        container.read(appLocalizationsProvider).localeName,
      );
      container.read(locale.notifier).select(const Locale('en'));
      await container.pump();
      await Future<void>.delayed(Duration.zero);
      expect(
        identical(
          container.read(streamBackgroundCoordinatorProvider),
          coordinator,
        ),
        isTrue,
      );
      expect(arguments.last, {'activeStreams': 2, 'languageCode': 'en'});
      await coordinator.dispose();
      expect(arguments.last, {'activeStreams': 0, 'languageCode': 'en'});
    },
  );

  test('default platform follows the actual desktop host', () async {
    if (Platform.isAndroid || Platform.isIOS) return;
    messenger.setMockMethodCallHandler(channel, (_) async {
      fail('Actual desktop host must not invoke mobile services');
    });
    final coordinator = MethodChannelStreamBackgroundCoordinator();
    addTearDown(coordinator.dispose);
    await coordinator.updateActiveStreams(StreamSource.chat, 1);
    await coordinator.dispose();
  });

  test(
    'mobile count updates stay ordered and dispose sends zero once',
    () async {
      final firstStarted = Completer<void>();
      final releaseFirst = Completer<void>();
      final counts = <int>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'updateActiveStreams');
        final count = (call.arguments as Map)['activeStreams'] as int;
        counts.add(count);
        if (counts.length == 1) {
          firstStarted.complete();
          await releaseFirst.future;
        }
        return null;
      });
      final coordinator = MethodChannelStreamBackgroundCoordinator(
        channel: channel,
        targetPlatform: TargetPlatform.android,
        binding: binding,
      );
      addTearDown(coordinator.dispose);
      final first = coordinator.updateActiveStreams(StreamSource.chat, 1);
      final second = coordinator.updateActiveStreams(StreamSource.chat, 2);
      await firstStarted.future;
      expect(counts, [1]);
      releaseFirst.complete();
      await Future.wait([first, second]);
      await coordinator.updateActiveStreams(StreamSource.chat, 1);
      final disposing = coordinator.dispose();
      expect(identical(coordinator.dispose(), disposing), isTrue);
      await disposing;
      expect(counts, [1, 2, 1, 0]);
      await expectLater(
        coordinator.updateActiveStreams(StreamSource.chat, 1),
        throwsStateError,
      );
    },
  );

  test('failed native start still allows zero-count cleanup', () async {
    final counts = <int>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final count = (call.arguments as Map)['activeStreams'] as int;
      counts.add(count);
      if (count > 0) throw PlatformException(code: 'stream_background_failed');
      return null;
    });
    final coordinator = MethodChannelStreamBackgroundCoordinator(
      channel: channel,
      targetPlatform: TargetPlatform.iOS,
      binding: binding,
    );
    addTearDown(coordinator.dispose);
    await expectLater(
      coordinator.updateActiveStreams(StreamSource.chat, -1),
      throwsArgumentError,
    );
    await expectLater(
      coordinator.updateActiveStreams(StreamSource.chat, 1),
      throwsA(isA<PlatformException>()),
    );
    await coordinator.dispose();
    expect(counts, [1, 0]);
  });

  test('the OS is told the replies of every source together: Chat\'s and '
      'the Workshop\'s (AGT-33.2)', () async {
    final counts = <int>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      counts.add((call.arguments as Map)['activeStreams'] as int);
      return null;
    });
    final coordinator = MethodChannelStreamBackgroundCoordinator(
      channel: channel,
      targetPlatform: TargetPlatform.android,
      binding: binding,
    );
    addTearDown(coordinator.dispose);
    await coordinator.updateActiveStreams(StreamSource.chat, 1);
    await coordinator.updateActiveStreams(StreamSource.workshop, 2);
    await coordinator.updateActiveStreams(StreamSource.chat, 0);
    await coordinator.updateActiveStreams(StreamSource.workshop, 0);
    expect(counts, [1, 3, 2, 0]);
  });

  // DRAW-48 A (owner, 2026-11-30): Draw's generations and Translate's
  // images count with them.
  test("Draw's generations and Translate's images count with Chat's and "
      "the Workshop's replies (DRAW-48)", () async {
    final counts = <int>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      counts.add((call.arguments as Map)['activeStreams'] as int);
      return null;
    });
    final coordinator = MethodChannelStreamBackgroundCoordinator(
      channel: channel,
      targetPlatform: TargetPlatform.iOS,
      binding: binding,
    );
    addTearDown(coordinator.dispose);
    await coordinator.updateActiveStreams(StreamSource.chat, 1);
    await coordinator.updateActiveStreams(StreamSource.draw, 2);
    await coordinator.updateActiveStreams(StreamSource.translate, 1);
    await coordinator.updateActiveStreams(StreamSource.workshop, 1);
    await coordinator.updateActiveStreams(StreamSource.draw, 0);
    await coordinator.updateActiveStreams(StreamSource.chat, 0);
    await coordinator.updateActiveStreams(StreamSource.translate, 0);
    await coordinator.updateActiveStreams(StreamSource.workshop, 0);
    expect(counts, [1, 3, 4, 5, 3, 2, 1, 0]);
  });

  test(
    'pause checkpoints and native expiration are independent signals',
    () async {
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      final coordinator = MethodChannelStreamBackgroundCoordinator(
        channel: channel,
        targetPlatform: TargetPlatform.iOS,
        binding: binding,
      );
      addTearDown(coordinator.dispose);
      var backgrounded = 0;
      var expired = 0;
      final pauseSubscription = coordinator.backgrounded.listen(
        (_) => backgrounded++,
      );
      final expirationSubscription = coordinator.expired.listen(
        (_) => expired++,
      );
      addTearDown(pauseSubscription.cancel);
      addTearDown(expirationSubscription.cancel);
      coordinator.didChangeAppLifecycleState(AppLifecycleState.inactive);
      expect(backgrounded, 0);
      coordinator.didChangeAppLifecycleState(AppLifecycleState.paused);
      expect(backgrounded, 1);
      expect(expired, 0);
      await messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('expired'),
        ),
        (_) {},
      );
      expect(expired, 1);
      expect(backgrounded, 1);
      await coordinator.dispose();
      coordinator.didChangeAppLifecycleState(AppLifecycleState.paused);
      expect(backgrounded, 1);
    },
  );

  for (final platform in [
    TargetPlatform.linux,
    TargetPlatform.macOS,
    TargetPlatform.windows,
  ]) {
    test(
      '$platform is a no-op and Riverpod coordinator is injectable',
      () async {
        messenger.setMockMethodCallHandler(channel, (_) async {
          fail('Desktop must not invoke a mobile background service');
        });
        final coordinator = MethodChannelStreamBackgroundCoordinator(
          channel: channel,
          targetPlatform: platform,
          binding: binding,
        );
        addTearDown(coordinator.dispose);
        final container = ProviderContainer(
          overrides: [
            streamBackgroundCoordinatorProvider.overrideWithValue(coordinator),
          ],
        );
        addTearDown(container.dispose);
        expect(
          container.read(streamBackgroundCoordinatorProvider),
          same(coordinator),
        );
        final signals = <String>[];
        final pauseSubscription = coordinator.backgrounded.listen(
          (_) => signals.add('paused'),
        );
        final expirationSubscription = coordinator.expired.listen(
          (_) => signals.add('expired'),
        );
        addTearDown(pauseSubscription.cancel);
        addTearDown(expirationSubscription.cancel);
        coordinator.didChangeAppLifecycleState(AppLifecycleState.paused);
        await coordinator.updateActiveStreams(StreamSource.chat, 2);
        await coordinator.updateActiveStreams(StreamSource.chat, 0);
        await coordinator.dispose();
        expect(signals, isEmpty);
      },
    );
  }
}

class _TestLocale extends Notifier<Locale> {
  @override
  Locale build() => const Locale('zh');

  void select(Locale locale) => state = locale;
}
