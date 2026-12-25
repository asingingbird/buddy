import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/features/providers/capability_check_row.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// The per-capability re-probe row.
///
/// A full auto-detect is eight requests. Usually only one flag is in doubt — a
/// gateway returned a generic 400, or a model gained a capability — so each row
/// can re-probe just itself.
void main() {
  // The row reads its tooltip from l10n, so the delegates have to be present.
  Widget host(Widget child) => MaterialApp(
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: child),
  );

  testWidgets('the checkbox stays editable, because a probe can be wrong', (
    tester,
  ) async {
    var value = false;
    await tester.pumpWidget(
      host(
        CapabilityCheckRow(
          label: 'Vision',
          value: value,
          onChanged: (v) => value = v,
          onProbe: () async {},
        ),
      ),
    );

    await tester.tap(find.byType(Checkbox));

    expect(value, isTrue);
  });

  testWidgets('tapping the button probes this capability', (tester) async {
    var probes = 0;
    await tester.pumpWidget(
      host(
        CapabilityCheckRow(
          label: 'Audio input',
          value: false,
          onChanged: (_) {},
          onProbe: () async => probes++,
        ),
      ),
    );

    await tester.tap(find.byType(IconButton));
    await tester.pump();

    expect(probes, 1);
  });

  testWidgets('no button when there is nothing to probe against', (
    tester,
  ) async {
    // e.g. before an API name has been entered.
    await tester.pumpWidget(
      host(CapabilityCheckRow(label: 'Tools', value: false, onChanged: (_) {})),
    );

    expect(find.byType(IconButton), findsNothing);
    expect(find.byType(Checkbox), findsOneWidget);
  });

  testWidgets('a running probe becomes Stop and cannot be re-fired', (
    tester,
  ) async {
    var probes = 0;
    var stops = 0;
    await tester.pumpWidget(
      host(
        CapabilityCheckRow(
          label: 'Documents',
          value: false,
          onChanged: (_) {},
          probing: true,
          onProbe: () async => probes++,
          onStop: () => stops++,
        ),
      ),
    );

    expect(find.byType(StopGlyph), findsOneWidget);
    expect(tester.widget<StopGlyph>(find.byType(StopGlyph)).size, 18);
    await tester.tap(find.byType(IconButton));
    await tester.pump();

    expect(probes, 0, reason: 'a second probe would race the first');
    expect(stops, 1);
  });

  testWidgets('another probe running disables this one', (tester) async {
    // Two probes against the same model would race to write the same fields.
    var probes = 0;
    await tester.pumpWidget(
      host(
        CapabilityCheckRow(
          label: 'Video input',
          value: false,
          onChanged: (_) {},
          busy: true,
          onProbe: () async => probes++,
        ),
      ),
    );

    await tester.tap(find.byType(IconButton));
    await tester.pump();

    expect(probes, 0);
    expect(
      find.byType(CircularProgressIndicator),
      findsNothing,
      reason: 'the spinner belongs to whichever row is actually probing',
    );
  });

  testWidgets('the tooltip names the capability', (tester) async {
    await tester.pumpWidget(
      host(
        CapabilityCheckRow(
          label: 'Vision (image input)',
          value: false,
          onChanged: (_) {},
          onProbe: () async {},
        ),
      ),
    );

    final tooltip = tester.widget<Tooltip>(find.byType(Tooltip));
    expect(tooltip.message, contains('Vision (image input)'));
    // The button's own tooltip (SET-42 line 2) takes its placement from the
    // row's TooltipTheme.
    final theme = TooltipTheme.of(tester.element(find.byType(Tooltip)));
    expect(tooltip.preferBelow ?? theme.preferBelow, isTrue);
  });
}
