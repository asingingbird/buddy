import 'dart:io';

import 'package:buddy/features/settings/backup/backup_export_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/config/backup_container.dart';
import 'package:buddy/ui/widgets/save_location.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';

/// XC-70.6 (owner, 2026-11-25, A): Back up offers a name stamped with the
/// save's date and time, as every other save Buddy names is
/// (`stampedFileName`, TR-41 line 11 B), so a second backup into one folder
/// never takes the first one's name.
void main() {
  for (final locale in const [Locale('en'), Locale('zh')]) {
    backupTestWidgets('Back up offers buddy_<date>-<time>.bbk '
        '(${locale.languageCode})', (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      await fixture.pump(tester, const BackupExportScreen(), locale: locale);
      await backupWait(
        tester,
        () => find.byType(Checkbox).evaluate().length == 6,
      );
      await tester.enterText(find.byType(TextField).first, 'Tr0ubad0ur&3');
      await tester.enterText(find.byType(TextField).at(1), 'Tr0ubad0ur&3');
      await tester.pump();
      final before = DateTime.now();
      await backupStart(
        tester,
        find.widgetWithText(
          FilledButton,
          lookupAppLocalizations(locale).backupExportBtn,
        ),
      );
      await backupWait(tester, () => fixture.picker.saves == 1);
      final after = DateTime.now();
      final name = fixture.picker.suggestedName!;
      expect(name, matches(RegExp(r'^buddy_\d{8}-\d{6}\.bbk$')));
      // The stamp is the save's own time, to the second.
      final offered = {
        for (
          var at = before.subtract(const Duration(seconds: 1));
          !at.isAfter(after.add(const Duration(seconds: 1)));
          at = at.add(const Duration(milliseconds: 500))
        )
          stampedFileName('buddy.bbk', at: at),
      };
      expect(offered, contains(name));
      expect(tester.takeException(), isNull);
    });
  }

  test('two backups a second apart on one day are offered two names', () {
    final morning = DateTime(2026, 11, 25, 9, 15, 3);
    String name(DateTime at) =>
        stampedFileName(BackupContainer.baseName, at: at);
    expect(name(morning), 'buddy_20261125-091503.bbk');
    expect(name(morning), isNot(name(morning.add(const Duration(seconds: 1)))));
  });

  test('the Backup guides and DESIGN.md name the stamped backup', () {
    String prose(String path) =>
        File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    expect(
      prose('website/content/en/settings/backup.md'),
      contains(
        'The backup is named with the date and time you make it (for '
        'example `buddy_20261125-153012.bbk`), so a second backup never '
        'replaces the first.',
      ),
    );
    expect(
      prose('website/content/zh/settings/backup.md'),
      contains(
        '备份文件名带有备份时的日期和时间（例如 `buddy_20261125-153012.bbk`），'
        '再次备份不会覆盖之前的文件。',
      ),
    );
    expect(prose('DESIGN.md'), contains('a backup ("buddy_….bbk"'));
    expect(prose('docs/ARCHITECTURE.md'), isNot(contains('buddy-YYYY-MM-DD')));
  });
}
