import 'package:buddy/features/providers/probe_text_field.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('max output probe fills the text field', (tester) async {
    final controller = TextEditingController();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ProbeTextField(
            controller: controller,
            label: 'Max output tokens (optional)',
            hint: 'Provider default',
            probeLabel: 'Max output tokens',
            onProbe: () async => controller.text = '32768',
          ),
        ),
      ),
    );
    await tester.tap(find.byIcon(AppIcons.connectivityOk));
    await tester.pumpAndSettle();
    expect(find.text('32768'), findsOneWidget);
    final tooltip = tester.widget<Tooltip>(find.byType(Tooltip));
    expect(tooltip.message, 'Detect Max output tokens');
    expect(tooltip.message, isNot(contains('optional')));
  });
}
