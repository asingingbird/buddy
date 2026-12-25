import 'package:buddy/features/providers/probe_progress_button.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets(
      'Auto-detect becomes a Stop in its exact box, sized for 100% ($locale)',
      (tester) async {
        var stops = 0;
        Future<Rect> pumpAt({int? percent, bool probing = false}) async {
          await tester.pumpWidget(
            l10nHost(
              Align(
                alignment: Alignment.topLeft,
                child: ProbeProgressButton(
                  label: locale.languageCode == 'en' ? 'Auto-detect' : '自动检测',
                  percent: percent,
                  onPressed: () {},
                  onStop: probing ? () => stops++ : null,
                ),
              ),
              locale: locale,
              scaffold: true,
            ),
          );
          return tester.getRect(find.byWidgetPredicate((w) => w is TextButton));
        }

        final idle = await pumpAt();
        final stop = find.text(locale.languageCode == 'en' ? 'Stop' : '停止');
        Offset? stopAt;
        // The Stop keeps the button's place and size from 0% to 100%, and
        // "Stop" keeps its place as the percentage grows.
        for (final percent in [null, 0, 9, 10, 42, 100]) {
          expect(await pumpAt(percent: percent, probing: true), idle);
          expect(tester.takeException(), isNull);
          stopAt ??= tester.getTopLeft(stop);
          expect(tester.getTopLeft(stop), stopAt);
          if (percent != null) expect(find.text('$percent%'), findsOneWidget);
        }
        await tester.tap(find.byWidgetPredicate((w) => w is TextButton));
        expect(stops, 1);
      },
    );
  }
}
