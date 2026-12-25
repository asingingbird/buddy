import 'dart:io';

import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/features/settings/backup_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';

/// AndHandoff2 F2 and N4: on Android, Back up & restore picks a backup through
/// the runner, which streams it into the inbox under the picked file's name,
/// never through file_selector, which reads the whole file into memory.
void main() {
  const channel = MethodChannel('incoming_file');
  final l10n = lookupAppLocalizations(const Locale('en'));

  /// Answers the runner's `pickBackup` with [answer] (a path, null, or a
  /// thrown PlatformException) and counts the calls.
  List<MethodCall> fakeRunner(Object? Function() answer) {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return call.method == 'pickBackup' ? answer() : null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    return calls;
  }

  /// A real backup at the runner's kind of inbox path, named as the user's file.
  Future<String> inboxCopy(
    WidgetTester tester,
    BackupUiFixture fixture,
    String name,
  ) async {
    final backup = await fixture.backup(tester);
    late String path;
    await tester.runAsync(() async {
      final folder = Directory(
        '${fixture.root.path}/incoming/buddy-import-${name.hashCode}',
      )..createSync(recursive: true);
      path = (await backup.copy('${folder.path}/$name')).path;
    });
    return path;
  }

  backupTestWidgets(
    'Android: Choose backup file… streams through the runner and shows the picked name',
    (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      final path = await inboxCopy(tester, fixture, 'big-2026-11-11.bbk');
      final calls = fakeRunner(() => path);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await fixture.pump(tester, const BackupSettingsScreen());

      await backupTap(tester, find.text(l10n.backupChooseFile));
      await backupWait(
        tester,
        () => find.byType(BackupRestoreScreen).evaluate().isNotEmpty,
      );

      expect(calls.map((call) => call.method), ['pickBackup']);
      expect(fixture.picker.opens, 0, reason: 'file_selector loads it whole');
      final screen = tester.widget<BackupRestoreScreen>(
        find.byType(BackupRestoreScreen),
      );
      expect(screen.filePath, path);
      expect(screen.incoming, isTrue, reason: 'the page deletes the copy');
      await backupWait(
        tester,
        () => find.text('big-2026-11-11.bbk').evaluate().isNotEmpty,
      );
      expect(tester.takeException(), isNull);
    },
  );

  backupTestWidgets(
    'Android: Change file… streams through the runner and shows the new name',
    (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      final first = await inboxCopy(tester, fixture, 'buddy-2026-11-10.bbk');
      final second = await inboxCopy(tester, fixture, 'cut32.bin');
      final calls = fakeRunner(() => second);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await fixture.pump(
        tester,
        BackupRestoreScreen(filePath: first, incoming: true),
      );
      expect(find.text('buddy-2026-11-10.bbk'), findsOneWidget);

      await backupTap(tester, find.text(l10n.backupChangeFile));
      await backupWait(
        tester,
        () => find.text('cut32.bin').evaluate().isNotEmpty,
      );

      expect(calls.map((call) => call.method), ['pickBackup']);
      expect(fixture.picker.opens, 0);
      expect(find.text('buddy-2026-11-10.bbk'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  backupTestWidgets('Android: a cancelled or unreadable pick stays put', (
    tester,
  ) async {
    final fixture = BackupUiFixture();
    await fixture.init(tester);
    Object? answer;
    final calls = fakeRunner(() {
      if (answer case final PlatformException error) throw error;
      return answer;
    });
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await fixture.pump(tester, const BackupSettingsScreen());

    await backupTap(tester, find.text(l10n.backupChooseFile));
    await tester.pumpAndSettle();
    answer = PlatformException(code: 'unreadable');
    await backupTap(tester, find.text(l10n.backupChooseFile));
    await tester.pumpAndSettle();

    expect(calls.length, 2);
    expect(find.byType(BackupRestoreScreen), findsNothing);
    expect(tester.takeException(), isNull);
  });

  backupTestWidgets('desktop keeps picking with file_selector', (tester) async {
    final fixture = BackupUiFixture();
    await fixture.init(tester);
    final calls = fakeRunner(() => null);
    await fixture.pump(tester, const BackupSettingsScreen());

    await backupTap(tester, find.text(l10n.backupChooseFile));
    await backupWait(tester, () => fixture.picker.opens == 1);

    expect(calls, isEmpty);
    expect(fixture.picker.types!.single.extensions, ['bbk']);
  });
}
