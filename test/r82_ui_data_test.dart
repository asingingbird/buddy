import 'package:buddy/features/settings/backup/backup_export_screen.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';
import 'support/tooltip_finder.dart';

/// What the keyboard was last told about the focused field.
Map<String, dynamic> _sentConfig(WidgetTester tester) {
  for (final call in tester.testTextInput.log.reversed) {
    if (call.method == 'TextInput.setClient') {
      return (call.arguments as List)[1] as Map<String, dynamic>;
    }
    if (call.method == 'TextInput.updateConfig') {
      return call.arguments as Map<String, dynamic>;
    }
  }
  fail('No text input configuration was sent');
}

/// A shown passphrase goes to the keyboard as text it may not correct, learn
/// or curl ("0": smart dashes and quotes off); a hidden one, as before, as a
/// password. Suggestions stay on: off, Android would type the field as a
/// visible password, which many Chinese keyboards type only in Latin letters.
void _expectNotLearned(WidgetTester tester, {required bool shown}) {
  final config = _sentConfig(tester);
  expect(config['obscureText'], !shown);
  expect(config['autocorrect'], isFalse);
  expect(config['enableIMEPersonalizedLearning'], isFalse);
  expect(config['smartDashesType'], '0');
  expect(config['smartQuotesType'], '0');
  expect(config['enableSuggestions'], isTrue);
}

void _expectFieldNotLearned(WidgetTester tester, Finder field) {
  final editable = tester.widget<EditableText>(
    find.descendant(of: field, matching: find.byType(EditableText)),
  );
  expect(editable.autocorrect, isFalse);
  expect(editable.enableIMEPersonalizedLearning, isFalse);
  expect(editable.smartDashesType, SmartDashesType.disabled);
  expect(editable.smartQuotesType, SmartQuotesType.disabled);
  expect(editable.enableSuggestions, isTrue);
}

void main() {
  // DATA-53 line 1: with Show passphrase on, both backup passphrase fields
  // kept Flutter's keyboard defaults (autocorrect, suggestions, learning), so
  // a keyboard could learn the passphrase and offer it in other apps.
  for (final locale in const [Locale('en'), Locale('zh')]) {
    backupTestWidgets('DATA-53.1: the keyboard is told not to learn a shown '
        'passphrase, export (${locale.languageCode})', (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      await fixture.pump(tester, const BackupExportScreen(), locale: locale);
      await backupWait(
        tester,
        () => find.byType(TextField).evaluate().length == 2,
      );
      final l10n = AppLocalizations.of(
        tester.element(find.byType(BackupExportScreen)),
      );
      final passphrase = find.byType(TextField).first;
      final repeat = find.byType(TextField).last;
      await tester.tap(findTooltip(l10n.backupShowPassphrase));
      await tester.pump();
      for (final field in [passphrase, repeat]) {
        tester.testTextInput.log.clear();
        await tester.tap(field);
        await tester.pump();
        _expectNotLearned(tester, shown: true);
        _expectFieldNotLearned(tester, field);
      }
      // Hidden and shown again while typing: each configuration sent says so
      // (Android applies it at the field's next focus).
      tester.testTextInput.log.clear();
      await tester.tap(findTooltip(l10n.backupHidePassphrase));
      await tester.pump();
      _expectNotLearned(tester, shown: false);
      tester.testTextInput.log.clear();
      await tester.tap(findTooltip(l10n.backupShowPassphrase));
      await tester.pump();
      _expectNotLearned(tester, shown: true);
    });

    backupTestWidgets('DATA-53.1: the keyboard is told not to learn a shown '
        'passphrase, restore (${locale.languageCode})', (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      final file = await fixture.backup(tester);
      await fixture.pump(
        tester,
        BackupRestoreScreen(filePath: file.path),
        locale: locale,
      );
      await backupWait(
        tester,
        () => find.byType(TextField).evaluate().length == 1,
      );
      final l10n = AppLocalizations.of(
        tester.element(find.byType(BackupRestoreScreen)),
      );
      final passphrase = find.byType(TextField);
      await tester.tap(findTooltip(l10n.backupShowPassphrase));
      await tester.pump();
      tester.testTextInput.log.clear();
      await tester.tap(passphrase);
      await tester.pump();
      _expectNotLearned(tester, shown: true);
      _expectFieldNotLearned(tester, passphrase);
      tester.testTextInput.log.clear();
      await tester.tap(findTooltip(l10n.backupHidePassphrase));
      await tester.pump();
      _expectNotLearned(tester, shown: false);
      tester.testTextInput.log.clear();
      await tester.tap(findTooltip(l10n.backupShowPassphrase));
      await tester.pump();
      _expectNotLearned(tester, shown: true);
    });
  }
}
