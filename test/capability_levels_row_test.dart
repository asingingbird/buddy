import 'package:buddy/features/providers/capability_check_row.dart';
import 'package:buddy/features/providers/capability_levels_row.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'thinking levels uses eye and lidar actions without inline levels',
    (tester) async {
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
            body: CapabilityLevelsRow(
              label: 'Thinking levels',
              onView: () {},
              onProbe: () async {},
            ),
          ),
        ),
      );
      expect(find.text('Thinking levels'), findsOneWidget);
      expect(find.byIcon(AppIcons.modelDetails), findsOneWidget);
      expect(find.byIcon(AppIcons.connectivityOk), findsOneWidget);
      expect(find.textContaining('minimal'), findsNothing);
      expect(
        tester.getSize(
          find
              .ancestor(
                of: find.byIcon(AppIcons.modelDetails),
                matching: find.byType(IconButton),
              )
              .first,
        ),
        const Size(48, 48),
      );
    },
  );

  testWidgets('eye occupies the same center as a capability checkbox', (
    tester,
  ) async {
    Widget host(Widget child) => MaterialApp(
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: child),
    );

    await tester.pumpWidget(
      host(
        CapabilityLevelsRow(
          label: 'Thinking levels',
          onView: () {},
          onProbe: () async {},
        ),
      ),
    );
    final eyeCenter = tester.getCenter(find.byIcon(AppIcons.modelDetails));
    final levelsStyle = tester.widget<Text>(find.text('Thinking levels')).style;

    await tester.pumpWidget(
      host(
        CapabilityCheckRow(
          label: 'Temperature',
          value: true,
          onChanged: (_) {},
          onProbe: () async {},
        ),
      ),
    );
    final checkboxCenter = tester.getCenter(find.byType(Checkbox));
    final checkStyle = tester.widget<Text>(find.text('Temperature')).style;

    expect(eyeCenter.dx, checkboxCenter.dx);
    expect(eyeCenter.dy, checkboxCenter.dy);
    expect(levelsStyle, checkStyle);
  });
}
