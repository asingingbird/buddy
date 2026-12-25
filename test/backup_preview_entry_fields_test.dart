import 'dart:io';

import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/config/config_service_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';

const _pass = 'Tr0ubad0ur&3';

/// REG-250 line 1: a backup header entry's optional fields, `sessionKind`
/// (DATA-47.1) and `textBytes` (`7bf7e4ea`), are read by Restore's history
/// picker as a String and an int. One of another type (a backup edited or
/// made by another tool with its passphrase) is a damaged backup, as a
/// `title` or `bytes` of the wrong type already was, so Restore says so at
/// Unlock instead of the picker breaking into an error box. A backup without
/// them (made before they existed) still lists its history.
void main() {
  for (final (field, value) in <(String, Object)>[
    ('sessionKind', 5),
    ('sessionKind', ['workshop']),
    ('textBytes', 'x'),
    ('textBytes', -1),
  ]) {
    backupTestWidgets('REG-250.1: a $field of $value is a damaged backup', (
      tester,
    ) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      final file = await _backup(tester, fixture, (entry) {
        entry[field] = value;
      });
      final l10n = await _unlock(tester, fixture, file);
      await backupWait(
        tester,
        () =>
            find.text(l10n.backupImportCorrupt).evaluate().isNotEmpty ||
            backupSection(l10n.backupRestoreInclude).evaluate().isNotEmpty,
      );
      expect(find.text(l10n.backupImportCorrupt), findsOneWidget);
      expect(backupSection(l10n.backupRestoreInclude), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  backupTestWidgets(
    'REG-250.1: a backup made before sessionKind and textBytes lists its '
    'history',
    (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      final file = await _backup(tester, fixture, (entry) {
        entry
          ..remove('sessionKind')
          ..remove('textBytes');
      });
      final l10n = await _unlock(tester, fixture, file);
      await backupWait(
        tester,
        () =>
            find.text(l10n.backupImportCorrupt).evaluate().isNotEmpty ||
            backupSection(l10n.backupRestoreInclude).evaluate().isNotEmpty,
      );
      expect(find.text(l10n.backupImportCorrupt), findsNothing);
      final row = find.text(l10n.backupChatHistory).last;
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(ErrorWidget), findsNothing);
      final sheet = find.byType(BottomSheet);
      expect(
        find.descendant(
          of: sheet,
          matching: find.text(l10n.backupItemUntitledChat),
        ),
        findsNWidgets(2),
      );
    },
  );

  for (final value in <Object>[
    12345,
    <String>['x'],
  ]) {
    backupTestWidgets('DATA-49.1: a creation date of $value is a damaged '
        'backup', (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      final file = await _backup(
        tester,
        fixture,
        (_) {},
        editHeader: (header) => header['created'] = value,
      );
      final l10n = await _unlock(tester, fixture, file);
      await backupWait(
        tester,
        () =>
            find.text(l10n.backupImportCorrupt).evaluate().isNotEmpty ||
            backupSection(l10n.backupRestoreInclude).evaluate().isNotEmpty,
      );
      // Before: it unlocked, and the file card broke into an error box
      // 100,000 px tall above what Restore would restore.
      expect(tester.takeException(), isNull);
      expect(find.byType(ErrorWidget), findsNothing);
      expect(find.text(l10n.backupImportCorrupt), findsOneWidget);
      expect(backupSection(l10n.backupRestoreInclude), findsNothing);
    });
  }

  for (final created in <String?>[null, '2026-11-14T09:30:00.000Z']) {
    backupTestWidgets('DATA-49.1: a backup ${created == null ? 'without a '
                  'creation date' : 'with a text creation date'} unlocks with '
        'its file card whole', (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      final file = await _backup(
        tester,
        fixture,
        (_) {},
        editHeader: (header) => created == null
            ? header.remove('created')
            : header['created'] = created,
      );
      final l10n = await _unlock(tester, fixture, file);
      await backupWait(
        tester,
        () =>
            find.text(l10n.backupImportCorrupt).evaluate().isNotEmpty ||
            backupSection(l10n.backupRestoreInclude).evaluate().isNotEmpty,
      );
      expect(tester.takeException(), isNull);
      expect(find.text(l10n.backupImportCorrupt), findsNothing);
      expect(find.byType(ErrorWidget), findsNothing);
      expect(find.text('restore.bbk'), findsOneWidget);
      expect(find.text(l10n.backupChangeFile), findsOneWidget);
      expect(
        find.textContaining(l10n.backupCreatedAt('').trim()),
        created == null ? findsNothing : findsOneWidget,
      );
      expect(
        tester.getTopLeft(backupSection(l10n.backupRestoreInclude)).dy,
        lessThan(844),
        reason: 'what Restore would restore starts on the first screen',
      );
    });
  }
}

/// A backup of an untitled Workshop session and an untitled chat, whose
/// Workshop entry in the header is changed by [edit], and the header itself
/// by [editHeader], before it is written.
Future<File> _backup(
  WidgetTester tester,
  BackupUiFixture fixture,
  void Function(Map<String, dynamic> entry) edit, {
  void Function(Map<String, dynamic> header)? editHeader,
}) async {
  late File file;
  await tester.runAsync(() async {
    final sessions = fixture.container.read(sessionRepoProvider);
    for (final (id, kind) in [
      ('w0', SessionKind.workshop),
      ('c0', SessionKind.chat),
    ]) {
      await sessions.upsertSession(
        SessionRow(id: id, title: '', createdAt: 1, updatedAt: 2, kind: kind),
      );
      await sessions.insertMessage(
        StoredMessage(
          id: '$id-1',
          sessionId: id,
          createdAt: 1,
          message: Message(role: Role.user, parts: [TextPart('Turn $id')]),
        ),
      );
    }
    final plan = await fixture.container
        .read(configServiceProvider)
        .prepareBackup(
          const BackupSelection(
            providers: false,
            secrets: false,
            settings: true,
            chatIds: null,
          ),
        );
    final entries = (plan.header['entries'] as List)
        .cast<Map<String, dynamic>>();
    final workshop = entries.singleWhere((e) => e['id'] == 'w0');
    expect(workshop['sessionKind'], 'workshop');
    expect(workshop['textBytes'], isA<int>());
    edit(workshop);
    editHeader?.call(plan.header);
    file = File('${fixture.root.path}/restore.bbk');
    await BackupV3.write(
      file,
      passphrase: _pass,
      header: plan.header,
      entries: Stream.fromIterable(plan.entries),
      secrets: plan.secrets,
      iterations: 100000,
    );
  });
  return file;
}

Future<AppLocalizations> _unlock(
  WidgetTester tester,
  BackupUiFixture fixture,
  File file,
) async {
  await fixture.pump(
    tester,
    BackupRestoreScreen(filePath: file.path),
    size: const Size(390, 844),
  );
  final l10n = AppLocalizations.of(
    tester.element(find.byType(BackupRestoreScreen)),
  );
  await tester.enterText(find.byType(TextField), _pass);
  await tester.pump();
  await backupStart(
    tester,
    find.widgetWithText(FilledButton, l10n.backupUnlock),
  );
  return l10n;
}
