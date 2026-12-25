import 'package:buddy/ui/widgets/download_indicator.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

void main() {
  testWidgets(
    'Stop explains discarded progress and cannot cancel a replacement attempt',
    (tester) async {
      var stops = 0;
      var nextStops = 0;
      void first() {
        stops++;
      }

      void second() {
        nextStops++;
      }

      late StateSetter update;
      var callback = first;
      await tester.pumpWidget(
        l10nHost(
          StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return DownloadIndicator(fraction: 0.5, onCancel: callback);
            },
          ),
          scaffold: true,
        ),
      );
      expect(find.byType(CircleStopButton), findsOneWidget);
      expect(findTooltip('Stop'), findsOneWidget);
      await tester.tap(find.byType(CircleStopButton));
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.text(
          'Stopping discards the partial download. You will need to start over.',
        ),
        findsOneWidget,
      );
      expect(find.text('Cancel'), findsOneWidget);
      update(() {
        callback = second;
      });
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Stop'));
      await tester.pump();
      expect(stops, 0);
      expect(nextStops, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    for (final paused in [false, true]) {
      testWidgets(
        'Stop dismissal leaves paused=$paused unchanged (${locale.languageCode})',
        (tester) async {
          var stops = 0;
          var resumes = 0;
          await tester.pumpWidget(
            l10nHost(
              DownloadIndicator(
                fraction: 0.5,
                paused: paused,
                onCancel: () => stops++,
                onPauseResume: () => resumes++,
              ),
              locale: locale,
              scaffold: true,
            ),
          );
          await tester.tap(find.byType(CircleStopButton));
          await tester.pump(const Duration(milliseconds: 300));
          await tester.tap(
            find.text(locale.languageCode == 'en' ? 'Cancel' : '取消'),
          );
          await tester.pump(const Duration(milliseconds: 300));
          expect(find.byType(AlertDialog), findsNothing);
          expect(stops, 0);
          expect(resumes, 0);
          expect(
            tester
                .widget<DownloadIndicator>(find.byType(DownloadIndicator))
                .paused,
            paused,
          );
        },
      );
    }
  }
}
