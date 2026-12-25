import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/widgets/save_image_action.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

void main() {
  testWidgets('gallery failures hide platform exception details', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const channel = MethodChannel('gal');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'hasAccess') return true;
      throw PlatformException(code: 'private-storage-path');
    });
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      );
    });
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => saveImageBytes(
              context,
              bytes: Uint8List.fromList([1]),
              suggestedName: 'image',
            ),
            child: const Text('Save'),
          ),
        ),
        scaffold: true,
      ),
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.textContaining('private-storage-path'), findsNothing);
    expect(
      find.textContaining('An unexpected error has occurred'),
      findsNothing,
    );
    final message = lookupAppLocalizations(const Locale('en')).imageSaveFailed;
    expect(find.text(message), findsOneWidget);
    // A saved toast has no View (owner, 2026-11-13, TOAST-2 A): tapping it
    // opens the centre; Dismiss keeps its 48 px target.
    final l10n = lookupAppLocalizations(const Locale('en'));
    expect(find.text(l10n.actionView), findsNothing);
    final dismiss = find.ancestor(
      of: findTooltip(l10n.actionDismiss),
      matching: find.byType(IconButton),
    );
    expect(tester.getSize(dismiss).height, greaterThanOrEqualTo(48));
    final notice = container.read(notificationServiceProvider).single;
    expect(notice.message, message);
    expect(notice.level, NotificationLevel.error);
    debugDefaultTargetPlatformOverride = null;
  });
}
