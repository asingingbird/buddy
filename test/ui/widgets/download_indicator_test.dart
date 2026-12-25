import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/features/settings/widgets/local_model_widgets.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/download_indicator.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import '../../support/tooltip_finder.dart';

void main() {
  testWidgets('Pause pauses without cancelling; it and Stop are the row\'s '
      'icon size', (tester) async {
    var cancelled = false;
    var pauses = 0;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: DownloadIndicator(
            fraction: 0.5,
            onCancel: () => cancelled = true,
            onPauseResume: () => pauses++,
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(findTooltip('Pause download'));
    await tester.pump();
    expect(pauses, 1);
    // Pause is the model row's own icon button; the Stop is that icon's
    // size, in the same highlight.
    final pause = find.byType(LocalModelActionButton);
    expect(pause, findsOneWidget);
    expect(
      tester.getSize(find.descendant(of: pause, matching: find.byType(Icon))),
      const Size.square(localModelActionIconSize),
    );
    expect(
      tester.getSize(find.byType(StopGlyph)),
      const Size.square(localModelActionIconSize),
    );
    Size highlight(Finder button) => tester.getSize(
      find
          .descendant(
            of: button,
            matching: find.byWidgetPredicate((w) => w is InkResponse),
          )
          .first,
    );
    expect(highlight(pause), const Size.square(localModelActionSlot));
    expect(
      highlight(find.byType(CircleStopButton)),
      const Size.square(localModelActionSlot),
    );
    // Both keep a 48 px hit target.
    expect(tester.getSize(pause), const Size(48, 48));
    expect(tester.getSize(find.byType(CircleStopButton)), const Size(48, 48));
    // Pause and the circle Stop; the download's progress is the Stop's ring.
    expect(find.byType(IconButton), findsNWidgets(2));
    expect(tester.widget<StopGlyph>(find.byType(StopGlyph)).progress, 0.5);

    expect(cancelled, isFalse, reason: 'Tapping Pause must not cancel');
  });

  testWidgets('tapping stop with > 5% progress shows confirmation dialog', (
    tester,
  ) async {
    var cancelled = false;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: DownloadIndicator(
            fraction: 0.5,
            onCancel: () => cancelled = true,
          ),
        ),
      ),
    );
    await tester.pump();

    // Tap the stop button.
    await tester.tap(find.byType(CircleStopButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // Expect the confirmation dialog.
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('Stop download?'), findsOneWidget);

    // Cancel the dialog.
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(cancelled, isFalse);

    // Tap stop again, then confirm.
    await tester.tap(find.byType(CircleStopButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.widgetWithText(FilledButton, 'Stop'));
    await tester.pump();

    expect(cancelled, isTrue);
  });

  testWidgets('tapping stop with <= 5% progress cancels without dialog', (
    tester,
  ) async {
    var cancelled = false;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: DownloadIndicator(
            fraction: 0.02,
            onCancel: () => cancelled = true,
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byType(CircleStopButton));
    await tester.pump();

    expect(find.byType(AlertDialog), findsNothing);
    expect(cancelled, isTrue);
  });
  testWidgets('Pause restores play; the paused Stop keeps its progress', (
    tester,
  ) async {
    var paused = false;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => DownloadIndicator(
              fraction: .42,
              paused: paused,
              onPauseResume: () => setState(() => paused = !paused),
              onCancel: () => fail('Pause must not discard partial files'),
            ),
          ),
        ),
      ),
    );
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    await tester.tap(findTooltip('Pause download'));
    await tester.pump();
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    expect(
      tester.getSize(find.byIcon(Icons.play_arrow_rounded)),
      const Size.square(localModelActionIconSize),
    );
    final glyph = tester.widget<StopGlyph>(find.byType(StopGlyph));
    expect(glyph.progress, .42);
    expect(glyph.spinning, isFalse);
    await tester.tap(findTooltip('Resume download'));
    await tester.pump();
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    expect(find.byType(IconButton), findsNWidgets(2));
  });
}
