import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// XC-45 line 26 (Android 15 emulator): after the app language changed
/// from English to Chinese, a mic tap with no voice-input model showed the
/// saved warning's English sentence with Chinese buttons (查看, 下载, 忽略).
/// The service re-showed the saved notice with its stored words. The saved
/// copy keeps them, as DESIGN.md says saved notices do (a record of what was
/// raised, in its language); the pop-up of the new tap is raised now, so it
/// says the sentence the tap raised, in the language of now, and a tap on it
/// opens the notification centre with that one saved copy.
void main() {
  late AppDatabase db;
  late ProviderContainer container;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() => pumpEventQueue(times: 20));
    await tester.pumpAndSettle();
  }

  testWidgets('a repeat tap after a switch to Chinese shows the warning in '
      'Chinese; the saved copy keeps its English', (tester) async {
    final en = lookupAppLocalizations(const Locale('en'));
    final zh = lookupAppLocalizations(const Locale('zh'));
    final service = container.read(notificationServiceProvider.notifier);

    await tester.pumpWidget(
      l10nProviderHost(container, const Text('Home'), scaffold: true),
    );
    await settle(tester);
    service.missingSpeechInput(en.voiceNoInputModelRemedy);
    await settle(tester);
    expect(find.text(en.voiceNoInputModelRemedy), findsOneWidget);
    await tester.tap(findTooltip(en.actionDismiss));
    await settle(tester);

    // The app now in Chinese; the mic raises the warning in it.
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const Text('Home'),
        scaffold: true,
        locale: const Locale('zh'),
      ),
    );
    await settle(tester);
    service.missingSpeechInput(zh.voiceNoInputModelRemedy);
    await settle(tester);

    expect(find.text(zh.voiceNoInputModelRemedy), findsOneWidget);
    expect(find.text(en.voiceNoInputModelRemedy), findsNothing);
    expect(findTooltip(zh.actionDismiss), findsOneWidget);
    expect(find.text(zh.actionView), findsNothing);
    expect(find.text(zh.modelActionDownload), findsNothing);

    final saved = container.read(notificationServiceProvider);
    expect(saved, hasLength(1), reason: 'one saved copy, as before');
    expect(saved.single.message, en.voiceNoInputModelRemedy);
    expect(saved.single.action, NotificationAction.speechModels);
  });
}
