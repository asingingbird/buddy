import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/app/app_exit_guard.dart';
import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/settings/backup/backup_export_screen.dart';
import 'package:buddy/features/settings/backup/backup_flow.dart';
import 'package:buddy/features/settings/backup_settings_screen.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';

void main() {
  backupTestWidgets(
    'save location precedes working, done shows file and hub records local receipt',
    (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      fixture.picker.savePath = '${fixture.root.path}/selected.bbk';
      await fixture.pump(tester, const BackupSettingsScreen());
      expect(find.text('No backup created on this device yet'), findsOneWidget);
      await tester.tap(find.text('Set up backup'));
      await tester.pump();
      await backupWait(
        tester,
        () => find.byType(Checkbox).evaluate().length == 6,
      );
      await tester.enterText(find.byType(TextField).first, 'Tr0ubad0ur&3');
      await tester.enterText(find.byType(TextField).at(1), 'Tr0ubad0ur&3');
      await tester.pump();
      expect(fixture.picker.saves, 0);
      await backupStart(
        tester,
        find.widgetWithText(FilledButton, 'Save backup…'),
      );
      await tester.pump();
      await backupWait(
        tester,
        () => find.byType(BackupWorkingView).evaluate().isNotEmpty,
      );
      expect(fixture.picker.saves, 1);
      expect(fixture.picker.types!.single.extensions, ['bbk']);
      expect(find.byType(TextField), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      await backupWait(
        tester,
        () => find.text('Backup saved').evaluate().isNotEmpty,
      );
      expect(find.text('Show in folder'), findsOneWidget);
      expect(find.byType(BackupExportScreen), findsOneWidget);
      expect(find.textContaining('selected.bbk'), findsOneWidget);
      await tester.runAsync(() async {
        final file = File(fixture.picker.savePath!);
        final receipt =
            jsonDecode(
                  (await fixture.container
                      .read(settingsRepoProvider)
                      .getString(lastBackupKey))!,
                )
                as Map;
        expect(receipt.keys.toSet(), {'at', 'bytes'});
        expect(receipt['bytes'], await file.length());
        expect(receipt['at'], isA<int>());
        // Back up keys the file with the shipped round count (IMP-32): the
        // KDF header follows the 5-byte magic and its 4-byte length.
        final bytes = await file.readAsBytes();
        final length = ByteData.sublistView(
          bytes,
          5,
          9,
        ).getUint32(0, Endian.little);
        final kdf =
            jsonDecode(utf8.decode(bytes.sublist(9, 9 + length))) as Map;
        expect(kdf['iterations'], 600000);
      });
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      await backupWait(
        tester,
        () => find.textContaining('Last backup:').evaluate().isNotEmpty,
      );
      expect(find.text('No backup created on this device yet'), findsNothing);
    },
    skip: Platform.isAndroid || Platform.isIOS,
  );

  backupTestWidgets('cancelled save location stays in setup with no receipt', (
    tester,
  ) async {
    final fixture = BackupUiFixture();
    await fixture.init(tester);
    await fixture.pump(tester, const BackupExportScreen());
    await backupWait(
      tester,
      () => find.byType(Checkbox).evaluate().length == 6,
    );
    await tester.enterText(find.byType(TextField).first, 'Tr0ubad0ur&3');
    await tester.enterText(find.byType(TextField).at(1), 'Tr0ubad0ur&3');
    await tester.pump();
    await backupStart(
      tester,
      find.widgetWithText(FilledButton, 'Save backup…'),
    );
    await tester.pumpAndSettle();
    expect(fixture.picker.saves, 1);
    expect(find.byType(BackupWorkingView), findsNothing);
    expect(find.byType(TextField), findsNWidgets(2));
    await tester.runAsync(
      () async => expect(
        await fixture.container
            .read(settingsRepoProvider)
            .getString(lastBackupKey),
        isNull,
      ),
    );
  }, skip: Platform.isAndroid || Platform.isIOS);
  backupTestWidgets('cancel removes incomplete export and restores setup', (
    tester,
  ) async {
    final fixture = BackupUiFixture();
    await fixture.init(tester);
    final path = '${fixture.root.path}/cancelled.bbk';
    fixture.picker.savePath = path;
    await fixture.pump(tester, const BackupExportScreen());
    await backupWait(
      tester,
      () => find.byType(Checkbox).evaluate().length == 6,
    );
    await tester.enterText(find.byType(TextField).first, 'Tr0ubad0ur&3');
    await tester.enterText(find.byType(TextField).at(1), 'Tr0ubad0ur&3');
    await tester.pump();
    await backupStart(
      tester,
      find.widgetWithText(FilledButton, 'Save backup…'),
    );
    await backupWait(
      tester,
      () => find.byType(BackupWorkingView).evaluate().isNotEmpty,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await backupWait(
      tester,
      () => find.byType(TextField).evaluate().length == 2,
    );
    await tester.runAsync(
      () async => expect(await File(path).exists(), isFalse),
    );
  }, skip: Platform.isAndroid || Platform.isIOS);

  backupTestWidgets(
    'export failure has a retry action and retains setup choices',
    (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      fixture.picker.savePath = fixture.root.path;
      await fixture.pump(tester, const BackupExportScreen());
      await backupWait(
        tester,
        () => find.byType(Checkbox).evaluate().length == 6,
      );
      await tester.enterText(find.byType(TextField).first, 'Tr0ubad0ur&3');
      await tester.enterText(find.byType(TextField).at(1), 'Tr0ubad0ur&3');
      await tester.pump();
      await backupStart(
        tester,
        find.widgetWithText(FilledButton, 'Save backup…'),
      );
      await backupWait(
        tester,
        () => find.text('Try again').evaluate().isNotEmpty,
      );
      expect(find.text('Export failed.'), findsOneWidget);
      await tester.tap(find.text('Try again'));
      await tester.pump();
      expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        'Tr0ubad0ur&3',
      );
    },
    skip: Platform.isAndroid || Platform.isIOS,
  );
  backupTestWidgets(
    'phone export shares automatically once and retains the file for repeat sharing until Done',
    (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      const channel = MethodChannel('dev.fluttercommunity.plus/share');
      final deliveries = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            final path =
                ((call.arguments as Map)['paths'] as List).single as String;
            expect(await File(path).exists(), isTrue);
            deliveries.add(path);
            return deliveries.length == 1 ? '' : 'test-target';
          });
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });
      await fixture.pump(tester, const BackupSettingsScreen());
      await tester.tap(find.text('Set up backup'));
      await tester.pump();
      await backupWait(
        tester,
        () => find.byType(Checkbox).evaluate().length == 6,
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'Tr0ubad0ur&3');
      await tester.enterText(find.byType(TextField).at(1), 'Tr0ubad0ur&3');
      await tester.pump();
      await backupStart(tester, find.widgetWithText(FilledButton, 'Back up'));
      // The page shows the file as soon as it is written; the sheet it opens
      // by itself is answered (dismissed) afterwards.
      await backupWait(
        tester,
        () =>
            deliveries.length == 1 &&
            find.text('Backup not shared yet').evaluate().isNotEmpty,
      );
      expect(deliveries, hasLength(1));
      expect(fixture.picker.saves, 0);
      expect(find.text('Show in folder'), findsNothing);
      expect(find.text('Backup saved'), findsNothing);
      expect(find.widgetWithText(FilledButton, 'Share backup'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, 'Done'), findsOneWidget);
      await tester.runAsync(() async {
        expect(
          await fixture.container
              .read(settingsRepoProvider)
              .getString(lastBackupKey),
          isNull,
        );
      });
      await backupStart(tester, find.text('Share backup'));
      await backupWait(tester, () => deliveries.length == 2);
      await backupWait(
        tester,
        () => find.text('Backup saved').evaluate().isNotEmpty,
      );
      expect(deliveries, hasLength(2));
      expect(deliveries.last, deliveries.first);
      await tester.runAsync(() async {
        expect(await File(deliveries.first).exists(), isTrue);
        expect(
          await fixture.container
              .read(settingsRepoProvider)
              .getString(lastBackupKey),
          isNotNull,
        );
      });
      final path = deliveries.first;
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        for (
          var attempt = 0;
          attempt < 100 && await File(path).exists();
          attempt++
        ) {
          await tester.pump(const Duration(milliseconds: 20));
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(await File(path).exists(), isFalse);
      });
    },
  );
  backupTestWidgets(
    'Export is single-flight while the save picker is pending and cancellation releases it',
    (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      fixture.picker.pendingSave = Completer();
      await fixture.pump(tester, const BackupExportScreen());
      await backupWait(
        tester,
        () => find.byType(Checkbox).evaluate().length == 6,
      );
      await tester.enterText(find.byType(TextField).first, 'Tr0ubad0ur&3');
      await tester.enterText(find.byType(TextField).at(1), 'Tr0ubad0ur&3');
      await tester.pump();
      final export = tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Save backup…'),
          )
          .onPressed!;
      await tester.runAsync(() async {
        // A second gesture can use the previous frame's callback before rebuild.
        export();
        export();
        await tester.pump();
      });
      expect(fixture.picker.saves, 1);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Save backup…'),
            )
            .onPressed,
        isNull,
      );
      fixture.picker.pendingSave!.complete(null);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Save backup…'),
            )
            .onPressed,
        isNotNull,
      );
      fixture.picker.pendingSave = null;
      await backupStart(
        tester,
        find.widgetWithText(FilledButton, 'Save backup…'),
      );
      expect(fixture.picker.saves, 2);
      expect(find.byType(BackupWorkingView), findsNothing);
    },
  );
  backupTestWidgets(
    'the open save dialog is a data operation and quit there stops the export',
    (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      // macOS quits through this channel once every operation has ended.
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      const lifecycle = MethodChannel('app/lifecycle');
      final exits = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        lifecycle,
        (call) async {
          exits.add(call.method);
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          lifecycle,
          null,
        ),
      );
      fixture.picker.pendingSave = Completer();
      await fixture.pump(tester, const BackupExportScreen());
      await backupWait(
        tester,
        () => find.byType(Checkbox).evaluate().length == 6,
      );
      await tester.enterText(find.byType(TextField).first, 'Tr0ubad0ur&3');
      await tester.enterText(find.byType(TextField).at(1), 'Tr0ubad0ur&3');
      await tester.pump();
      await backupStart(
        tester,
        find.widgetWithText(FilledButton, 'Save backup…'),
      );
      expect(fixture.picker.saves, 1);
      // An OS-opened backup waits on this token instead of opening above.
      expect(ActivityRegistry.instance.exclusive, Activity.backup);
      expect(AppExitGuard.mayExit(), isFalse);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Cancel'));
      await tester.pump();
      final chosen = File('${fixture.root.path}/chosen-late.bbk');
      fixture.picker.pendingSave!.complete(FileSaveLocation(chosen.path));
      await backupWait(tester, () => exits.isNotEmpty);
      expect(ActivityRegistry.instance.exclusive, isNull);
      expect(find.byType(BackupWorkingView), findsNothing);
      await tester.runAsync(() async {
        expect(await chosen.exists(), isFalse);
        expect(
          await fixture.container
              .read(settingsRepoProvider)
              .getString(lastBackupKey),
          isNull,
        );
      });
      fixture.picker.pendingSave = null;
    },
  );
}
