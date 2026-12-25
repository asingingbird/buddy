import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';

/// DATA-43 line 1: a chat that Merge keeps as a copy beside a different local
/// one is titled in the app's language, and an untitled one as History names
/// it.
void main() {
  for (final (locale, named, untitled) in [
    (const Locale('en'), '旅行计划 (imported)', 'Untitled (imported)'),
    (const Locale('zh'), '旅行计划（导入）', '未命名（导入）'),
  ]) {
    backupTestWidgets(
      'a Merge copy is titled in the app language (${locale.languageCode})',
      (tester) async {
        final fixture = BackupUiFixture();
        await fixture.init(tester);
        late SessionRepo sessions;
        Future<void> say(String session, String id, String text) =>
            sessions.insertMessage(
              StoredMessage(
                id: id,
                sessionId: session,
                createdAt: 1,
                message: Message(role: Role.user, parts: [TextPart(text)]),
              ),
            );
        await tester.runAsync(() async {
          sessions = fixture.container.read(sessionRepoProvider);
          for (final (id, title) in [('trip', '旅行计划'), ('blank', '')]) {
            await sessions.upsertSession(
              SessionRow(id: id, title: title, createdAt: 1, updatedAt: 2),
            );
            await say(id, '$id-1', 'Backed-up turn of $id');
          }
        });
        final file = await fixture.backup(tester);
        // Both chats change on this device, so Merge keeps the backup's as
        // copies beside them.
        await tester.runAsync(() async {
          for (final id in ['trip', 'blank']) {
            await say(id, '$id-1', 'A different turn of $id');
          }
        });
        await fixture.pump(
          tester,
          BackupRestoreScreen(filePath: file.path),
          locale: locale,
        );
        final l10n = AppLocalizations.of(
          tester.element(find.byType(BackupRestoreScreen)),
        );
        await tester.enterText(find.byType(TextField), 'Tr0ubad0ur&3');
        await tester.pump();
        await backupStart(
          tester,
          find.widgetWithText(FilledButton, l10n.backupUnlock),
        );
        await backupWait(
          tester,
          () => backupSection(l10n.backupRestoreInclude).evaluate().isNotEmpty,
        );
        await backupStart(
          tester,
          find.widgetWithText(FilledButton, l10n.backupRestoreSection),
        );
        await backupWait(
          tester,
          () => find.text(l10n.backupRestored).evaluate().isNotEmpty,
        );
        late List<String> titles;
        await tester.runAsync(() async {
          titles = [for (final s in await sessions.allSessions()) s.title];
        });
        expect(titles, unorderedEquals(['旅行计划', '', named, untitled]));
      },
    );
  }
}
