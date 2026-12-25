import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/composer_shell.dart';
import 'package:buddy/ui/widgets/download_indicator.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'support/tooltip_finder.dart';

void main() {
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    for (final dark in [false, true]) {
      testWidgets(
        'download circle Stop has a localized tooltip ${locale.languageCode} dark=$dark',
        (tester) async {
          var stopped = false;
          await tester.pumpWidget(
            MaterialApp(
              locale: locale,
              theme: dark ? AppTheme.dark() : AppTheme.light(),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: DownloadIndicator(
                  fraction: 0.01,
                  onCancel: () => stopped = true,
                ),
              ),
            ),
          );
          final l10n = AppLocalizations.of(
            tester.element(find.byType(DownloadIndicator)),
          );
          expect(find.text(l10n.actionStop), findsNothing);
          expect(findTooltip(l10n.actionStop), findsOneWidget);
          // No separate progress ring: the download's progress is the
          // Stop's own ring.
          expect(find.byType(CircularProgressIndicator), findsNothing);
          expect(
            tester.widget<StopGlyph>(find.byType(StopGlyph)).progress,
            .01,
          );
          await tester.tap(find.byType(CircleStopButton));
          await tester.pump();
          expect(stopped, isTrue);
        },
      );
    }
  }
  testWidgets(
    'narrow busy composer retains input and a separate cancellation action',
    (tester) async {
      tester.view.physicalSize = const Size(280, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var stopped = false;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: ComposerShell(
              textField: const TextField(),
              actions: [
                CircleStopButton(diameter: 40, onStop: () => stopped = true),
              ],
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      await tester.enterText(find.byType(TextField), 'Still editable');
      await tester.tap(find.byType(CircleStopButton));
      await tester.pump();
      expect(stopped, isTrue);
      expect(tester.takeException(), isNull);
    },
  );
}
