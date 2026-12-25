import 'package:buddy/features/settings/about_settings_screen.dart';
import 'package:buddy/features/settings/backup_settings_screen.dart';
import 'package:buddy/features/settings/notifications_screen.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';
import 'support/l10n_host.dart';

void main() {
  testWidgets('About screen renders zh', (tester) async {
    await tester.pumpWidget(
      l10nHost(const AboutSettingsScreen(), locale: const Locale('zh')),
    );
    await tester.pumpAndSettle();
    expect(find.text('关于'), findsOneWidget);
    expect(find.text('应用程序'), findsOneWidget);
  });

  testWidgets('Notifications screen renders zh', (tester) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c
        .read(notificationServiceProvider.notifier)
        .push('A test notification', level: NotificationLevel.info);

    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const NotificationsScreen(),
        locale: const Locale('zh'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('通知'), findsOneWidget);
    // The header counts the alerts (owner, 2026-11-13, NOTIF-2 A).
    expect(find.text('最近的提醒（1）'), findsOneWidget);
    expect(find.text('全部清除'), findsOneWidget);
    expect(find.text('信息'), findsOneWidget);
    expect(find.text('刚刚'), findsOneWidget);
  });

  backupTestWidgets('Backup screen renders zh', (tester) async {
    final fixture = BackupUiFixture();
    await fixture.init(tester);
    await fixture.pump(
      tester,
      const BackupSettingsScreen(),
      locale: const Locale('zh'),
    );
    expect(find.text('备份与恢复'), findsOneWidget);
    expect(find.text('创建备份'), findsOneWidget);
  });
}
