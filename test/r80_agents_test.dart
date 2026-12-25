import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/features/agents/agent_avatar.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final composing in [false, true]) {
    testWidgets(
      'AGT-49.6 avatar controller survives closing (IME: $composing)',
      (tester) async {
        String? picked;
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    picked = await pickAvatar(context);
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(TextField));
        await tester.pump();
        if (composing) {
          tester.testTextInput.updateEditingValue(
            const TextEditingValue(
              text: 'ni',
              selection: TextSelection.collapsed(offset: 2),
              composing: TextRange(start: 0, end: 2),
            ),
          );
        } else {
          await tester.enterText(find.byType(TextField), '🦊');
        }
        await tester.pump();
        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        for (var i = 0; i < 30; i++) {
          await tester.pump(const Duration(milliseconds: 20));
          expect(tester.takeException(), isNull);
        }
        expect(picked, composing ? 'n' : '🦊');
        expect(find.byType(TextField), findsNothing);
      },
    );
  }
}
