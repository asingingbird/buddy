import 'dart:async';
import 'dart:io';

import 'package:buddy/features/settings/backup/backup_file_picker.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';

/// The eleventh review's data fixes (2026-11-12): REG-249 line 3.
void main() {
  _passphraseDuringPick();
}

const _pass = 'Tr0ubad0ur&3';

/// Android's backup picker, answering only when the test says so.
class _Runner {
  final answers = <Completer<String?>>[];

  void install(WidgetTester tester) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      backupPickerChannel,
      (call) async {
        if (call.method != 'pickBackup') return null;
        final answer = Completer<String?>();
        answers.add(answer);
        return answer.future;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        backupPickerChannel,
        null,
      ),
    );
  }

  Future<void> land(WidgetTester tester, String? path) async {
    await tester.runAsync(() async {
      answers.last.complete(path);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
  }
}

/// The Restore page on Android with a second backup to pick, [other].
Future<(BackupUiFixture, _Runner, File, AppLocalizations)> _restorePage(
  WidgetTester tester,
) async {
  final fixture = BackupUiFixture();
  await fixture.init(tester);
  final file = await fixture.backup(tester);
  late File other;
  await tester.runAsync(
    () async => other = await file.copy('${fixture.root.path}/other.bbk'),
  );
  final runner = _Runner()..install(tester);
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  await fixture.pump(
    tester,
    BackupRestoreScreen(filePath: file.path),
    size: const Size(390, 844),
  );
  final l10n = AppLocalizations.of(
    tester.element(find.byType(BackupRestoreScreen)),
  );
  return (fixture, runner, other, l10n);
}

String _field(WidgetTester tester) =>
    tester.widget<TextField>(find.byType(TextField)).controller!.text;

/// REG-249 line 3: the passphrase field stays editable while "Opening the
/// file…" shows; what the user types there is for the file on its way, so the
/// landing keeps it, and it unlocks that file. A passphrase typed before the
/// pick was for the old file and is still cleared.
void _passphraseDuringPick() {
  backupTestWidgets(
    'REG-249.3: a passphrase typed while the picked backup opens is kept and '
    'unlocks it',
    (tester) async {
      final (_, runner, other, l10n) = await _restorePage(tester);
      await tester.tap(find.widgetWithText(TextButton, l10n.backupChangeFile));
      await tester.pump();
      expect(find.text(l10n.backupOpeningFile), findsOneWidget);
      await tester.enterText(find.byType(TextField), _pass);
      await tester.pump();
      await runner.land(tester, other.path);
      expect(find.text('other.bbk'), findsOneWidget);
      expect(_field(tester), _pass);
      await backupStart(
        tester,
        find.widgetWithText(FilledButton, l10n.backupUnlock),
      );
      await backupWait(
        tester,
        () => find
            .byWidgetPredicate(
              (w) =>
                  w is SettingsSectionLabel &&
                  w.label == l10n.backupRestoreInclude,
            )
            .evaluate()
            .isNotEmpty,
      );
    },
  );

  backupTestWidgets(
    'REG-249.3: a passphrase typed before Change file… is cleared when the '
    'other file lands',
    (tester) async {
      final (_, runner, other, l10n) = await _restorePage(tester);
      await tester.enterText(find.byType(TextField), _pass);
      await tester.pump();
      await tester.tap(find.widgetWithText(TextButton, l10n.backupChangeFile));
      await tester.pump();
      await runner.land(tester, other.path);
      expect(find.text('other.bbk'), findsOneWidget);
      expect(_field(tester), isEmpty);
    },
  );
}
