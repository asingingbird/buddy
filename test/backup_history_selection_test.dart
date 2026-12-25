import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/features/settings/backup/backup_export_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';

void main() {
  backupTestWidgets(
    'history rows show counts and sizes; row picker edits are transactional',
    (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      await tester.runAsync(() async {
        for (var i = 0; i < 2; i++) {
          await fixture.container
              .read(sessionRepoProvider)
              .upsertSession(
                SessionRow(
                  id: '$i',
                  title: i == 0 ? 'Apples' : 'Bananas',
                  createdAt: i,
                  updatedAt: i,
                ),
              );
        }
      });
      await fixture.pump(tester, const BackupExportScreen());
      await backupWait(
        tester,
        () => find.textContaining('2 of 2 selected ·').evaluate().isNotEmpty,
      );
      expect(find.byIcon(Icons.checklist_rtl), findsNothing);
      expect(
        tester.widget<Checkbox>(backupCheckbox('Chat history')).value,
        isTrue,
      );
      await backupTap(tester, find.text('Chat history'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'Apples');
      await tester.pump();
      expect(find.text('Bananas'), findsNothing);
      await tester.tap(find.text('Apples').last);
      await tester.pump();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<Checkbox>(backupCheckbox('Chat history')).value,
        isTrue,
      );
      await backupTap(tester, find.text('Chat history'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Bananas'));
      await tester.pump();
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<Checkbox>(backupCheckbox('Chat history')).value,
        isNull,
      );
      expect(find.textContaining('1 of 2 selected ·'), findsOneWidget);
      await backupTap(tester, backupCheckbox('Chat history'));
      expect(
        tester.widget<Checkbox>(backupCheckbox('Chat history')).value,
        isTrue,
      );
      await backupTap(tester, backupCheckbox('Chat history'));
      expect(
        tester.widget<Checkbox>(backupCheckbox('Chat history')).value,
        isFalse,
      );
      expect(find.text('None of 2 selected'), findsOneWidget);
    },
  );
}
