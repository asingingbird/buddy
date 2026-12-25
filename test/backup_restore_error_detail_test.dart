import 'dart:io';

import 'package:buddy/features/settings/backup/backup_flow.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';

void main() {
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    backupTestWidgets(
      'restore generic error title appears once (${locale.languageCode})',
      (tester) async {
        final fixture = BackupUiFixture();
        await fixture.init(tester);
        await fixture.pump(
          tester,
          BackupRestoreScreen(filePath: '${fixture.root.path}/missing.bdy'),
          locale: locale,
        );
        await backupWait(
          tester,
          () => find.byType(BackupDoneView).evaluate().isNotEmpty,
        );
        final l10n = AppLocalizations.of(
          tester.element(find.byType(BackupRestoreScreen)),
        );
        final panel = tester.widget<BackupDoneView>(
          find.byType(BackupDoneView),
        );
        expect(panel.error, isTrue);
        expect(panel.details, l10n.backupImportFailed);
        expect(find.text(l10n.backupRestoreFailedTitle), findsOneWidget);
        expect(
          find.widgetWithText(FilledButton, l10n.backupTryAgain),
          findsOneWidget,
        );
        expect(l10n.backupChooseAnother.endsWith('…'), isTrue);
      },
    );

    backupTestWidgets(
      'restore retains distinct error detail (${locale.languageCode})',
      (tester) async {
        final fixture = BackupUiFixture();
        await fixture.init(tester);
        final file = File('${fixture.root.path}/invalid.bdy');
        await tester.runAsync(() => file.writeAsString('not a Buddy backup'));
        await fixture.pump(
          tester,
          BackupRestoreScreen(filePath: file.path),
          locale: locale,
        );
        await backupWait(
          tester,
          () => find.byType(BackupDoneView).evaluate().isNotEmpty,
        );
        final l10n = AppLocalizations.of(
          tester.element(find.byType(BackupRestoreScreen)),
        );
        final panel = tester.widget<BackupDoneView>(
          find.byType(BackupDoneView),
        );
        expect(panel.details, l10n.backupImportUnsupportedFormat);
        expect(find.text(l10n.backupRestoreFailedTitle), findsOneWidget);
        expect(find.text(l10n.backupTryAgain), findsNothing);
        expect(find.text(l10n.backupImportUnsupportedFormat), findsOneWidget);
      },
    );
  }
}
