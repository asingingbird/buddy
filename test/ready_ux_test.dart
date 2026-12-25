import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/settings/notifications_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/idle_call_speech.dart';
import 'support/l10n_host.dart';

void main() {
  for (final dark in [false, true]) {
    final theme = dark ? AppTheme.dark() : AppTheme.light();
    testWidgets('XC08 selected tab ink meets AA in every state dark=$dark', (
      tester,
    ) async {
      await tester.pumpWidget(
        l10nHost(
          DefaultTabController(
            length: 2,
            child: Scaffold(
              body: TabBar(
                tabs: const [
                  Tab(text: 'Selected'),
                  Tab(text: 'Other'),
                ],
              ),
            ),
          ),
          theme: theme,
        ),
      );
      await tester.pumpAndSettle();
      final element = tester.element(find.text('Selected'));
      final ink = DefaultTextStyle.of(element).style.color!;
      expect(ink, AppColors.ink(theme.brightness));
      final indicator = theme.tabBarTheme.indicator! as BoxDecoration;
      for (final surface in [
        theme.colorScheme.surface,
        theme.colorScheme.surfaceContainerLow,
        AppColors.surface(theme.brightness),
      ]) {
        final selected = Color.alphaBlend(indicator.color!, surface);
        for (final states in [
          <WidgetState>{},
          {WidgetState.hovered},
          {WidgetState.focused},
          {WidgetState.pressed},
        ]) {
          final overlay = theme.tabBarTheme.overlayColor!.resolve(states);
          final background = overlay == null
              ? selected
              : Color.alphaBlend(overlay, selected);
          expect(
            contrast(ink, background),
            greaterThanOrEqualTo(4.5),
            reason: '$states',
          );
        }
      }
    });
    testWidgets(
      'XC08 Notifications warning keeps neutral text and coloured icon dark=$dark',
      (tester) async {
        final container = ProviderContainer(
          overrides: [notificationServiceProvider.overrideWith(_Warnings.new)],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            const NotificationsScreen(),
            theme: theme,
          ),
        );
        await tester.pumpAndSettle();
        // The warning badge carries the orange: its tint behind the icon, and
        // in the dark the icon too; a light card draws the icon in ink, as
        // orange alone is 1.89:1 there (owner, 2026-11-13, NOTIF-2 A).
        expect(
          tester.widget<Icon>(find.byIcon(AppIcons.statusWarning)).color,
          dark ? AppColors.systemOrange : theme.colorScheme.onSurface,
        );
        final badge = tester.widget<Container>(
          find
              .ancestor(
                of: find.byIcon(AppIcons.statusWarning),
                matching: find.byType(Container),
              )
              .first,
        );
        expect(
          (badge.decoration! as BoxDecoration).color,
          AppColors.systemOrange.withValues(alpha: 0.18),
        );
        expect(
          tester.widget<Text>(find.text('Warning')).style!.color,
          theme.colorScheme.onSurface,
        );
      },
    );
    testWidgets(
      'XC08 Call option tabs retain readable ink on resting and feedback fills dark=$dark',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            speechServiceProvider.overrideWithValue(IdleCallSpeech()),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await db.close();
        });
        await tester.pumpWidget(
          l10nProviderHost(container, const CallScreen(), theme: theme),
        );
        final l = AppLocalizations.of(tester.element(find.byType(CallScreen)));
        await tester.tap(find.text(l.chatOptions));
        await tester.runAsync(() => pumpEventQueue(times: 30));
        await tester.pumpAndSettle();
        final finder = find.text(l.callModels);
        final ink = tester.widget<Text>(finder).style!.color!;
        expect(ink, theme.colorScheme.onSurface);
        for (final alpha in [0.14, 0.26]) {
          expect(
            contrast(
              ink,
              Color.alphaBlend(
                theme.colorScheme.primary.withValues(alpha: alpha),
                theme.colorScheme.surfaceContainerLow,
              ),
            ),
            greaterThanOrEqualTo(4.5),
          );
        }
      },
    );
  }
}

class _Warnings extends NotificationService {
  @override
  List<AppNotification> build() => [
    AppNotification(
      id: 1,
      message: 'Check configuration',
      level: NotificationLevel.warning,
      at: DateTime.now(),
    ),
  ];
}

double contrast(Color a, Color b) {
  final x = a.computeLuminance();
  final y = b.computeLuminance();
  return x > y ? (x + .05) / (y + .05) : (y + .05) / (x + .05);
}
