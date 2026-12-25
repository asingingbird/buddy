import 'dart:async';
import 'dart:io';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/settings/backup/backup_export_screen.dart';
import 'package:buddy/features/settings/backup_settings_screen.dart';
import 'package:buddy/services/config/backup_staging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';

const _channel = MethodChannel('dev.fluttercommunity.plus/share');

/// A phone's share sheet that answers only when the test says so: Android
/// never answers at all when Buddy is chosen in its own sheet.
class _Sheet {
  final calls = <MethodCall>[];
  final answers = <Completer<String?>>[];
}

Future<_Sheet> _phoneExport(
  WidgetTester tester,
  BackupUiFixture fixture,
) async {
  final sheet = _Sheet();
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
    call,
  ) async {
    sheet.calls.add(call);
    final answer = Completer<String?>();
    sheet.answers.add(answer);
    return answer.future;
  });
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      null,
    ),
  );
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  await fixture.pump(tester, const BackupExportScreen());
  await backupWait(tester, () => find.byType(Checkbox).evaluate().length == 6);
  await tester.enterText(find.byType(TextField).first, 'Tr0ubad0ur&3');
  await tester.enterText(find.byType(TextField).at(1), 'Tr0ubad0ur&3');
  await tester.pump();
  await backupStart(tester, find.widgetWithText(FilledButton, 'Back up'));
  return sheet;
}

Future<void> _answer(WidgetTester tester, _Sheet sheet, int i, String value) =>
    tester.runAsync(() async {
      sheet.answers[i].complete(value);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });

Future<String?> _lastBackup(WidgetTester tester, BackupUiFixture fixture) =>
    tester.runAsync<String?>(
      () =>
          fixture.container.read(settingsRepoProvider).getString(lastBackupKey),
    );

void main() {
  tearDown(ActivityRegistry.instance.reset);

  backupTestWidgets(
    'a share sheet that never answers leaves the export finished and Back up '
    'free',
    (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      final sheet = await _phoneExport(tester, fixture);
      // The sheet opens by itself once the file is written, and nothing waits
      // for its answer: the page shows the file, and the token is released.
      await backupWait(
        tester,
        () => find.text('Backup not shared yet').evaluate().isNotEmpty,
      );
      expect(sheet.calls, hasLength(1));
      final paths = (sheet.calls.single.arguments as Map)['paths'] as List;
      final file = File(paths.single as String);
      expect(file.existsSync(), isTrue);
      expect(
        file.parent.path.split(Platform.pathSeparator).last,
        startsWith(mobileBackupFolderPrefix),
      );
      expect(find.text('Saving encrypted file…'), findsNothing);
      expect(ActivityRegistry.instance.exclusive, isNull);
      expect(ActivityRegistry.instance.blockingBackup, isEmpty);
      expect(await _lastBackup(tester, fixture), isNull);
      // Its answer, when it comes, still records the handoff.
      await _answer(tester, sheet, 0, 'com.example/.Files');
      await backupWait(
        tester,
        () => find.text('Backup saved').evaluate().isNotEmpty,
      );
      expect(await _lastBackup(tester, fixture), contains('"bytes"'));
      // Leaving the page removes the folder.
      await tester.runAsync(() async {
        await tester.pumpWidget(const SizedBox());
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      expect(file.parent.existsSync(), isFalse);
    },
  );

  backupTestWidgets(
    'no second share sheet opens before the first answers; a dismissal '
    'records nothing',
    (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      final sheet = await _phoneExport(tester, fixture);
      await backupWait(
        tester,
        () => find.text('Backup not shared yet').evaluate().isNotEmpty,
      );
      // The first sheet hasn't answered: Share backup waits for it, since a
      // second sheet would empty the first one's copy (REG-247.20 C).
      final share = find.widgetWithText(FilledButton, 'Share backup');
      expect(tester.widget<FilledButton>(share).onPressed, isNull);
      await tester.tap(share);
      await tester.pump();
      expect(sheet.calls, hasLength(1));
      await _answer(tester, sheet, 0, '');
      await tester.pump();
      expect(find.text('Backup not shared yet'), findsOneWidget);
      expect(await _lastBackup(tester, fixture), isNull);
      // Dismissed: Share backup opens the sheet again.
      await tester.tap(share);
      await tester.pump();
      expect(sheet.calls, hasLength(2));
      await _answer(tester, sheet, 1, '');
      await tester.pump();
      expect(find.text('Backup not shared yet'), findsOneWidget);
      expect(await _lastBackup(tester, fixture), isNull);
    },
  );
}
