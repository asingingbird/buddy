import 'package:buddy/features/providers/provider_test_button.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

void main() {
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets(
      'connection test disables duplicate requests and exposes one Stop (${locale.languageCode})',
      (tester) async {
        var busy = false;
        var tests = 0;
        var stops = 0;
        await tester.pumpWidget(
          l10nHost(
            StatefulBuilder(
              builder: (context, setState) => ConnectionTestAction(
                busy: busy,
                onTest: () => setState(() {
                  tests++;
                  busy = true;
                }),
                onStop: () => setState(() {
                  stops++;
                  busy = false;
                }),
              ),
            ),
            locale: locale,
            scaffold: true,
          ),
        );
        final l10n = AppLocalizations.of(
          tester.element(find.byType(ConnectionTestAction)),
        );
        expect(
          find.widgetWithText(OutlinedButton, l10n.actionStop),
          findsNothing,
        );
        final testButton = find.widgetWithText(
          OutlinedButton,
          l10n.providerTestConnection,
        );
        final idle = tester.getRect(testButton);
        await tester.tap(find.text(l10n.providerTestConnection));
        await tester.pump();
        expect(tests, 1);
        final stop = find.widgetWithText(OutlinedButton, l10n.actionStop);
        expect(stop, findsOneWidget);
        // The Stop takes the Test connection button's exact box, and the
        // hidden button can't be hit underneath it.
        expect(tester.getRect(stop), idle);
        expect(
          find.text(l10n.providerTestConnection).hitTestable(),
          findsNothing,
        );
        expect(tests, 1);
        await tester.tap(find.widgetWithText(OutlinedButton, l10n.actionStop));
        await tester.pump();
        expect(stops, 1);
        expect(
          find.widgetWithText(OutlinedButton, l10n.actionStop),
          findsNothing,
        );
        expect(
          tester
              .widget<OutlinedButton>(
                find.widgetWithText(
                  OutlinedButton,
                  l10n.providerTestConnection,
                ),
              )
              .onPressed,
          isNotNull,
        );
      },
    );
  }

  testWidgets('a connection result fills a fixed slot instead of growing it', (
    tester,
  ) async {
    Future<Size> slot(String? message) async {
      await tester.pumpWidget(
        l10nHost(
          Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 240,
              child: ConnectionTestResult(ok: false, message: message),
            ),
          ),
          scaffold: true,
        ),
      );
      return tester.getSize(find.byType(ConnectionTestResult));
    }

    final empty = await slot(null);
    expect(await slot('Connected'), empty);
    // A long error is cut to the reserved two lines; the tooltip has it all.
    final long = 'The server rejected the API key. ' * 6;
    expect(await slot(long), empty);
    expect(tester.takeException(), isNull);
    expect(findTooltip(long), findsOneWidget);
  });

  // XC-71 line 3: the result's words were its label and again its tooltip
  // on one node, which iOS joins, so VoiceOver would likely say them twice.
  testWidgets('a connection result is read once, by its label, and keeps '
      'its tooltip', (tester) async {
    final semantics = tester.ensureSemantics();
    const result = "Can't reach the proxy at 127.0.0.1:7890.";
    await tester.pumpWidget(
      l10nHost(
        // As Settings › Network places it.
        Semantics(
          liveRegion: true,
          child: const ConnectionTestResult(ok: false, message: result),
        ),
        scaffold: true,
      ),
    );

    expect(
      tester.getSemantics(find.text(result)),
      isSemantics(label: result, tooltip: ''),
    );
    expect(findTooltip(result), findsOneWidget);
    semantics.dispose();
  });
}
