import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// The hint strip on screen, and the top-bar switch that governs it.
class _FakeCall extends CallController {
  _FakeCall(this._state);
  final CallState _state;

  @override
  CallState build() => _state;
}

class _FixedContentSize extends UiTextSizeNotifier {
  _FixedContentSize(this.size);
  final double size;

  @override
  double build() => size;
}

void main() {
  Future<void> pump(WidgetTester tester, CallState state) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          callProvider.overrideWith(() => _FakeCall(state)),
        ],
        child: const MaterialApp(
          locale: Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: CallScreen(),
        ),
      ),
    );
    await tester.pump();
  }

  const hints = ["I'd probably go with", 'It reminds me of when'];

  /// A conversation for the tips to sit at the end of. They live in the
  /// transcript now — where the learner's own reply appears — so an empty
  /// screen has nowhere to show them.
  const turns = [
    CallTurn(id: 'a1', role: Role.assistant, text: 'What did you see there?'),
  ];

  testWidgets('hints show while listening, as unfinished openings', (
    tester,
  ) async {
    await pump(
      tester,
      const CallState(phase: CallPhase.listening, turns: turns, hints: hints),
    );

    expect(find.text('You could start with…'), findsOneWidget);
    // An offer, never a diagnosis. "Stuck?" tells someone who was merely
    // thinking that they were failing, and nobody wants to be asked that.
    expect(find.textContaining('Stuck'), findsNothing);
    // The ellipsis is the design: it says the sentence is unfinished and the
    // rest belongs to the learner. Without it these read as lines to recite.
    expect(find.text("I'd probably go with…"), findsOneWidget);
    expect(find.text('It reminds me of when…'), findsOneWidget);
  });

  testWidgets('hints are hidden once the model is speaking', (tester) async {
    // Suggestions for a turn that has moved on are advice about the wrong
    // thing, and clutter over someone who is listening.
    await pump(
      tester,
      const CallState(phase: CallPhase.speaking, turns: turns, hints: hints),
    );

    expect(find.text('You could start with…'), findsNothing);
  });

  testWidgets('muting keeps the hints on screen', (tester) async {
    // Reported: they vanished on mute. Muting to read the suggestions without
    // the clock running is the obvious thing to do with them, so hiding them
    // then takes them from the person using them properly.
    await pump(
      tester,
      const CallState(
        phase: CallPhase.transcribing,
        muted: true,
        turns: turns,
        hints: hints,
      ),
    );

    expect(find.text("I'd probably go with…"), findsOneWidget);
  });

  testWidgets('tapping the mic to mute keeps the hints', (tester) async {
    // Through the real BUTTON, not by handing the widget a muted state: the
    // reported bug is what happens when you actually tap mute, and a
    // hand-built state cannot catch a controller that clears them on the way.
    await pump(
      tester,
      const CallState(phase: CallPhase.listening, turns: turns, hints: hints),
    );
    expect(find.text("I'd probably go with…"), findsOneWidget);

    await tester.tap(find.byIcon(Icons.mic_none));
    await tester.pump();

    expect(
      find.text("I'd probably go with…"),
      findsOneWidget,
      reason: 'muting to read the tips is the obvious use for them',
    );

    // And they survive the finalize path mute kicks off, not just the frame
    // right after the tap.
    await tester.pump(const Duration(seconds: 2));
    expect(
      find.text("I'd probably go with…"),
      findsOneWidget,
      reason: 'they must not vanish a moment later either',
    );
  });

  testWidgets('the conversation and the tips can be selected and copied', (
    tester,
  ) async {
    // A transcript you cannot copy out of is one you can only read once —
    // looking a word up or saving a sentence to study later both need this.
    await pump(
      tester,
      const CallState(phase: CallPhase.listening, turns: turns, hints: hints),
    );

    expect(
      find.ancestor(
        of: find.text('What did you see there?'), // the model's turn
        matching: find.byType(SelectableText),
      ),
      findsAtLeastNWidgets(1),
      reason: 'the turn should be selectable',
    );
    // The tips are plain text under one selection area, so they end where
    // their label does (owner, 2026-11-11, CALL-39.6).
    expect(
      find.ancestor(
        of: find.text("I'd probably go with…"), // a tip
        matching: find.byType(SelectionArea),
      ),
      findsOneWidget,
      reason: 'the tips should be selectable',
    );
  });

  testWidgets('the end-call caption fits on one line', (tester) async {
    // "End Call" rendered as "End C…": the caption sits under a 48pt icon,
    // clipped to a single line at roughly the icon's width. One word fits
    // where two did not, and matches its neighbours (Mute, Redo, Options).
    await pump(tester, const CallState(phase: CallPhase.listening));

    final label = find.text('End');
    expect(label, findsOneWidget);
    expect(
      tester.renderObject<RenderParagraph>(label).didExceedMaxLines,
      isFalse,
      reason: 'the label must not be truncated at the default text size',
    );
  });

  testWidgets('topic pills stack vertically and wrap their labels', (
    tester,
  ) async {
    // A Wrap only breaks when a pill will not fit, so on a narrow screen two
    // sat side by side and the third dropped below — ragged, and each pill a
    // different width. Stacked, they read as a list of choices.
    const long = 'Buying clothes that never fit properly';
    await pump(
      tester,
      const CallState(
        phase: CallPhase.listening,
        topics: [
          CallTopic(label: long, opener: 'a'),
          CallTopic(label: 'Trying to stay awake after lunch', opener: 'b'),
        ],
      ),
    );

    Rect pill(String label) => tester.getRect(
      find
          .ancestor(of: find.text(label), matching: find.byType(Container))
          .first,
    );

    final first = pill(long);
    final second = pill('Trying to stay awake after lunch');

    // One above the other, sharing a left edge — not side by side.
    expect(second.top, greaterThanOrEqualTo(first.bottom - 0.5));
    expect(second.left, closeTo(first.left, 0.5));
    expect(second.width, closeTo(first.width, 0.5));
  });

  testWidgets('topic pills read at the size and weight of a spoken turn', (
    tester,
  ) async {
    // A suggested topic is a spoken-turn preview, with the same text style.
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          uiTextSizeProvider.overrideWith(() => _FixedContentSize(19.3)),
          callProvider.overrideWith(
            () => _FakeCall(
              const CallState(
                phase: CallPhase.listening,
                turns: turns,
                topics: [CallTopic(label: 'Cooking dinner', opener: 'a')],
              ),
            ),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(themeSize: 19.3),
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const CallScreen(),
        ),
      ),
    );
    await tester.pump();

    final pill = tester.widget<Text>(find.text('Cooking dinner')).style!;
    final turn = tester
        .widget<SelectableText>(
          find
              .ancestor(
                of: find.text('What did you see there?'),
                matching: find.byType(SelectableText),
              )
              .first,
        )
        .style!;
    expect(pill.fontSize, turn.fontSize);
    expect(pill.fontWeight, turn.fontWeight);
  });

  testWidgets('no hints, no strip', (tester) async {
    await pump(
      tester,
      const CallState(phase: CallPhase.listening, turns: turns),
    );

    expect(find.text('You could start with…'), findsNothing);
  });

  testWidgets('the top bar toggles hints, and the icon follows', (
    tester,
  ) async {
    await pump(
      tester,
      const CallState(phase: CallPhase.listening, turns: turns),
    );

    // On by default: the people it helps most are the least likely to go
    // hunting for a setting.
    expect(find.byIcon(Icons.lightbulb), findsOneWidget);
    expect(find.byIcon(Icons.lightbulb_outline), findsNothing);

    await tester.tap(find.byIcon(Icons.lightbulb));
    await tester.pump();

    expect(find.byIcon(Icons.lightbulb_outline), findsOneWidget);
    expect(find.byIcon(Icons.lightbulb), findsNothing);
  });

  testWidgets('turning hints off hides a strip already on screen', (
    tester,
  ) async {
    await pump(
      tester,
      const CallState(phase: CallPhase.listening, turns: turns, hints: hints),
    );
    expect(find.text("I'd probably go with…"), findsOneWidget);

    await tester.tap(find.byIcon(Icons.lightbulb));
    await tester.pump();

    expect(
      find.text("I'd probably go with…"),
      findsNothing,
      reason: 'switching hints off must clear what is already showing',
    );
  });
}
