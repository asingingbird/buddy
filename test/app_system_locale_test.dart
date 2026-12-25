import 'dart:async';

import 'package:buddy/app/app.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/settings/ui_language_provider.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/returning_user_db.dart';

/// The language of the Android "Finishing replies and pictures" notification
/// follows the app's current language while Buddy runs (CHK-69 step 2,
/// 2026-11-10 emulator Fail F1): Buddy left at System, then the system's or
/// Buddy's per-app language changes, and the notification the native side
/// gets is told in the new language, as the UI is.
void main() {
  const channel = MethodChannel('buddy/stream_background');

  Future<(ProviderContainer, List<Map<Object?, Object?>>)> pumpApp(
    WidgetTester tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final calls = <Map<Object?, Object?>>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.arguments as Map<Object?, Object?>);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          streamBackgroundCoordinatorProvider.overrideWith(
            (ref) => createStreamBackgroundCoordinator(
              ref,
              targetPlatform: TargetPlatform.android,
            ),
          ),
        ],
        child: const BuddyApp(),
      ),
    );
    await tester.pumpAndSettle();
    return (
      ProviderScope.containerOf(tester.element(find.byType(BuddyApp))),
      calls,
    );
  }

  testWidgets('with System, a system or per-app language change while Buddy '
      'runs reaches the notification', (tester) async {
    final (container, calls) = await pumpApp(tester);
    expect(container.read(uiLanguageProvider), UiLanguage.system);
    final background = container.read(streamBackgroundCoordinatorProvider);
    await background.updateActiveStreams(StreamSource.chat, 1);
    expect(calls.last, {'activeStreams': 1, 'languageCode': 'en'});

    tester.platformDispatcher.localesTestValue = const [Locale('zh', 'CN')];
    await tester.pumpAndSettle();

    expect(container.read(appLocalizationsProvider).localeName, 'zh');
    expect(calls.last, {'activeStreams': 1, 'languageCode': 'zh'});
    await background.updateActiveStreams(StreamSource.chat, 2);
    expect(calls.last, {'activeStreams': 2, 'languageCode': 'zh'});
    await background.updateActiveStreams(StreamSource.chat, 0);
  });

  testWidgets('with System, the strings resolve the system locales as the UI '
      'does, not only the first one', (tester) async {
    final (container, _) = await pumpApp(tester);
    tester.platformDispatcher.localesTestValue = const [
      Locale('fr', 'FR'),
      Locale('zh', 'CN'),
    ];
    await tester.pumpAndSettle();

    final ui = Localizations.localeOf(
      tester.element(find.byType(Navigator).first),
    );
    expect(ui.languageCode, 'zh');
    expect(container.read(appLocalizationsProvider).localeName, 'zh');
  });

  testWidgets('a language picked in Buddy reaches the notification and stays '
      'when the system language changes', (tester) async {
    final (container, calls) = await pumpApp(tester);
    final background = container.read(streamBackgroundCoordinatorProvider);
    await background.updateActiveStreams(StreamSource.workshop, 1);
    expect(calls.last['languageCode'], 'en');

    unawaited(container.read(uiLanguageProvider.notifier).set(UiLanguage.zh));
    await tester.pumpAndSettle();
    expect(calls.last, {'activeStreams': 1, 'languageCode': 'zh'});

    tester.platformDispatcher.localesTestValue = const [Locale('en', 'GB')];
    await tester.pumpAndSettle();
    expect(container.read(appLocalizationsProvider).localeName, 'zh');
    expect(calls.last['languageCode'], 'zh');
    await background.updateActiveStreams(StreamSource.workshop, 0);
  });
}
