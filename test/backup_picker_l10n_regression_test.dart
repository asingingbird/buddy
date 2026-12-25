import 'package:buddy/features/settings/backup/backup_export_screen.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';

void main() {
  backupTestWidgets('REG-172 export save filter follows the Chinese UI', (
    tester,
  ) async {
    final fixture = BackupUiFixture();
    await fixture.init(tester);
    await fixture.pump(
      tester,
      const BackupExportScreen(),
      locale: const Locale('zh'),
    );
    await backupWait(
      tester,
      () => find.byType(Checkbox).evaluate().length == 6,
    );
    await tester.enterText(find.byType(TextField).first, 'Tr0ubad0ur&3');
    await tester.enterText(find.byType(TextField).at(1), 'Tr0ubad0ur&3');
    await tester.pump();
    final l10n = lookupAppLocalizations(const Locale('zh'));
    await backupStart(
      tester,
      find.widgetWithText(FilledButton, l10n.backupExportBtn),
    );
    await backupWait(tester, () => fixture.picker.saves == 1);
    expect(fixture.picker.types!.single.label, 'Buddy 备份');
    expect(fixture.picker.types!.single.extensions, ['bbk']);
    expect(tester.takeException(), isNull);
  });

  backupTestWidgets(
    'REG-172 restore Change file filter follows the Chinese UI',
    (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      await fixture.pump(
        tester,
        BackupRestoreScreen(filePath: '${fixture.root.path}/missing.bbk'),
        locale: const Locale('zh'),
      );
      final l10n = lookupAppLocalizations(const Locale('zh'));
      await backupTap(tester, find.text(l10n.backupChangeFile));
      await backupWait(tester, () => fixture.picker.opens == 1);
      expect(fixture.picker.types!.single.label, 'Buddy 备份');
      expect(fixture.picker.types!.single.extensions, ['bbk']);
      expect(tester.takeException(), isNull);
    },
  );
}
