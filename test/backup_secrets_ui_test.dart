import 'package:buddy/features/settings/backup/backup_export_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';
import 'support/tooltip_finder.dart';

void main() {
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    backupTestWidgets(
      'export gates explain selection, policy and mismatch (${locale.languageCode})',
      (tester) async {
        final fixture = BackupUiFixture();
        await fixture.init(tester);
        await fixture.pump(tester, const BackupExportScreen(), locale: locale);
        await backupWait(
          tester,
          () => find.byType(Checkbox).evaluate().length == 6,
        );
        final l10n = AppLocalizations.of(
          tester.element(find.byType(BackupExportScreen)),
        );
        final initialRules = tester
            .widgetList<Semantics>(find.byType(Semantics))
            .where(
              (w) =>
                  w.properties.label?.contains(
                    locale.languageCode == 'en' ? ': not met' : '：未满足',
                  ) ==
                  true,
            );
        expect(
          initialRules,
          hasLength(6),
          reason:
              'An untouched passphrase satisfies no rules, including the common-password rule',
        );
        final english = locale.languageCode == 'en';
        final settings = english ? 'App settings' : '应用设置';
        final providers = english ? 'Providers & models' : '服务商与模型';
        final keys = english ? 'API keys' : 'API 密钥';
        expect(tester.widget<Checkbox>(backupCheckbox(keys)).value, isFalse);
        expect(find.text(l10n.backupPolicyUnmet), findsOneWidget);
        await backupTap(tester, backupCheckbox(settings));
        await backupTap(tester, backupCheckbox(providers));
        expect(find.text(l10n.backupNothingSelected), findsOneWidget);
        expect(
          tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull,
        );
        await backupTap(tester, backupCheckbox(settings));
        for (final pass in [
          'Ab1!',
          'abcdefghij1!',
          'ABCDEFGHIJ1!',
          'Abcdefghij!',
          'Abcdefghi1',
          'Password1!',
        ]) {
          await tester.enterText(find.byType(TextField).first, pass);
          await tester.enterText(find.byType(TextField).at(1), pass);
          await tester.pump();
          expect(
            tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
            isNull,
            reason: pass,
          );
        }
        await tester.enterText(find.byType(TextField).first, 'Tr0ubad0ur&3');
        await tester.enterText(find.byType(TextField).at(1), 'different');
        await tester.pump();
        expect(
          tester
              .widget<TextField>(find.byType(TextField).at(1))
              .decoration!
              .errorText,
          isNotNull,
        );
        expect(
          tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull,
        );
        await tester.enterText(find.byType(TextField).at(1), 'Tr0ubad0ur&3');
        await tester.pump();
        expect(
          tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNotNull,
        );
        expect(
          find
              .byType(Semantics)
              .evaluate()
              .where(
                (e) =>
                    (e.widget as Semantics).properties.label?.contains(
                      english ? ': met' : '：已满足',
                    ) ==
                    true,
              )
              .length,
          6,
        );
      },
    );
  }

  backupTestWidgets(
    'one labelled visibility action toggles both matching standard fields',
    (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      await fixture.pump(tester, const BackupExportScreen());
      await backupWait(
        tester,
        () => find.byType(Checkbox).evaluate().length == 6,
      );
      final first = tester.widget<TextField>(find.byType(TextField).first);
      final second = tester.widget<TextField>(find.byType(TextField).at(1));
      expect(first.decoration!.border, second.decoration!.border);
      expect(first.decoration!.border, isA<OutlineInputBorder>());
      expect(first.obscureText && second.obscureText, isTrue);
      await backupTap(tester, findTooltip('Show passphrase'));
      expect(
        tester
            .widgetList<TextField>(find.byType(TextField))
            .every((f) => !f.obscureText),
        isTrue,
      );
      expect(findTooltip('Hide passphrase'), findsOneWidget);
    },
  );

  backupTestWidgets(
    'keys imply providers while retaining the consequence text',
    (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      await fixture.pump(tester, const BackupExportScreen());
      await backupWait(
        tester,
        () => find.byType(Checkbox).evaluate().length == 6,
      );
      await backupTap(tester, backupCheckbox('Providers & models'));
      await backupTap(tester, backupCheckbox('API keys'));
      final providerBox = tester.widget<Checkbox>(
        backupCheckbox('Providers & models'),
      );
      expect(providerBox.value, isTrue);
      expect(providerBox.onChanged, isNull);
      expect(find.textContaining('Anyone with this file'), findsOneWidget);
      expect(find.text('Required when including API keys'), findsOneWidget);
    },
  );
}
