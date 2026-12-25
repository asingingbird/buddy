import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart'
    show NotificationLevel;
import 'package:buddy/services/notification/report.dart';
import 'package:buddy/ui/widgets/confirm_destructive_dialog.dart';
import 'package:buddy/ui/widgets/fade_toast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'confirmDestructive returns true on confirm and false on cancel',
    (tester) async {
      bool? confirmed;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  confirmed = await confirmDestructive(
                    context,
                    title: AppLocalizations.of(
                      context,
                    ).confirmRemovalTitle('Provider'),
                    body: AppLocalizations.of(
                      context,
                    ).confirmDestructiveProvider,
                    actionLabel: AppLocalizations.of(context).providerRemove,
                  );
                },
                child: const Text('Open Dialog'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap to open dialog.
      await tester.tap(find.text('Open Dialog'));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('Remove Provider?'), findsOneWidget);
      expect(find.textContaining('Undo for eight seconds'), findsOneWidget);
      expect(find.text('Remove'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);

      // Cancel:
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(confirmed, isFalse);

      // Tap again to confirm:
      await tester.tap(find.text('Open Dialog'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(confirmed, isTrue);
    },
  );

  testWidgets('toast action allows undoing deletion', (tester) async {
    var deleted = false;
    final hiddenIds = <String>{};

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                hiddenIds.add('session-1');
                final reason = await showFadeToast(
                  Overlay.of(context),
                  message: 'Item deleted',
                  level: NotificationLevel.info,
                  duration: const Duration(seconds: 8),
                  action: ToastAction(
                    label: 'Undo',
                    onPressed: () => hiddenIds.remove('session-1'),
                  ),
                );
                if (reason != ToastDismissReason.action) {
                  deleted = true;
                }
              },
              child: const Text('Delete Session'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Trigger delete.
    await tester.tap(find.text('Delete Session'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 750));

    expect(find.text('Item deleted'), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);
    expect(hiddenIds, contains('session-1'));
    expect(deleted, isFalse);

    // Tap Undo before the action opportunity expires.
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();

    expect(hiddenIds, isNot(contains('session-1')));
    expect(deleted, isFalse);
  });
}
