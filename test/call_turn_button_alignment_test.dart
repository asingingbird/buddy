import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/pronunciation_critic.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'support/tooltip_finder.dart';

/// Every button under a user turn is laid out to ONE width, on ONE edge.
///
/// Pronunciation, Grammar, Replay and Read stack in a single column beneath a
/// turn. Sized to their own labels they came out four different widths, and a
/// ragged column reads as disorder before any of the labels are read.
///
/// Asserted against the REAL widget rather than a rebuilt copy: the point is
/// that these four specific buttons agree with each other, and a local
/// reconstruction would keep passing after one of them drifted.
const _audioChannels = [
  'xyz.luan/audioplayers',
  'xyz.luan/audioplayers.global',
];

void main() {
  const turn = CallTurn(
    id: 'u1',
    role: Role.user,
    text: 'I visit the museum yesterday',
    // Everything switched on at once: all four buttons must be on screen
    // together, since the bug is in how they line up with each other.
    reviewed: true,
    grammarScore: 72,
    // No audioPath: Replay builds an AudioPlayer, whose platform channel keeps
    // a timer alive that the test binding then fails on. Read sits in the same
    // row and is covered here, so the layout question is answered without
    // dragging the audio plugin into it.
    correction: 'I visited the museum yesterday',
    explanation: 'Past tense for something finished.',
    pronCritique: PronCritique(
      words: [
        PronWordNote(
          word: 'visit',
          issue: PronIssue.unclear,
          detail: 'The vowel was swallowed.',
          how: '',
          ipa: '/ˈvɪz.ɪt/',
        ),
      ],
      overall: 'Clear overall.',
    ),
  );

  Future<void> pump(
    WidgetTester tester, {
    String? audioPath,
    double width = 1200,
    double textScale = 1.0,
    ThemeData? theme,
  }) async {
    tester.view.physicalSize = Size(width, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // In-memory DB: the bubble reads the UI font-size setting, which opens the
    // real database and leaves a timer the test binding fails on.
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          theme: theme,
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: CallBubble(
                turn: audioPath == null
                    ? turn
                    : turn.copyWith(audioPath: audioPath),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  // Every button under the turn paints on its own Material: the chips' tint
  // and border are on it, so their ink shows over them (owner, 2026-11-14).
  Finder boxFor(String label) =>
      find.ancestor(of: find.text(label), matching: find.byType(Material));

  testWidgets('the score rows share one width', (tester) async {
    await pump(tester);

    double widthOf(String label) {
      expect(
        boxFor(label),
        findsAtLeastNWidgets(1),
        reason: 'expected a button labelled "$label" under the turn',
      );
      return tester.getSize(boxFor(label).first).width;
    }

    expect(widthOf('Grammar'), widthOf('Pronunciation'));
  });

  testWidgets('the score is laid out beside the label, never truncated away', (
    tester,
  ) async {
    // Grammar scores still have their own column. Pronunciation is now a
    // scoreless cloud critique, so its label must fit without a fake number.
    await pump(tester);

    expect(find.text('Pronunciation'), findsOneWidget);
    expect(find.text('88'), findsNothing);
    expect(find.text('72'), findsOneWidget);

    for (final label in ['Pronunciation', 'Grammar']) {
      // The rendered label is the whole word, not a clipped prefix.
      final painter = tester.renderObject<RenderParagraph>(find.text(label));
      expect(
        painter.didExceedMaxLines,
        isFalse,
        reason: '"$label" must fit, or the score gets pushed out',
      );
    }
  });

  testWidgets('Replay and Read sit side by side, splitting one row', (
    tester,
  ) async {
    // The shape the learner asked for:
    //   | Pronunciation     v |
    //   | Grammar        72 v |
    //   |  Replay  ||   Read  |
    //
    // Needs a turn WITH a recording, which builds an AudioPlayer, so the
    // plugin's channels are stubbed rather than the case going untested.
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in _audioChannels) {
      messenger.setMockMethodCallHandler(
        MethodChannel(name),
        (_) async => null,
      );
    }
    addTearDown(() {
      for (final name in _audioChannels) {
        messenger.setMockMethodCallHandler(MethodChannel(name), null);
      }
    });

    await pump(tester, audioPath: '/tmp/u1.wav');

    final chip = tester.getRect(boxFor('Pronunciation').first);
    final replay = tester.getRect(boxFor('Replay').first);
    final read = tester.getRect(boxFor('Read').first);

    // One row: same vertical band.
    expect(read.top, closeTo(replay.top, 0.5));
    // Replay on the left, Read on the right, neither overlapping.
    expect(replay.right, lessThanOrEqualTo(read.left));
    // Together they span exactly the chip above them.
    expect(replay.left, closeTo(chip.left, 0.5));
    expect(read.right, closeTo(chip.right, 0.5));
  });

  for (final brightness in Brightness.values) {
    testWidgets('idle Read is drawn exactly like Replay ($brightness)', (
      tester,
    ) async {
      // The two sit side by side on Call's black canvas in every theme: a
      // light-grey Read beside a dark Replay read as two different controls.
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      for (final name in _audioChannels) {
        messenger.setMockMethodCallHandler(
          MethodChannel(name),
          (_) async => null,
        );
      }
      addTearDown(() {
        for (final name in _audioChannels) {
          messenger.setMockMethodCallHandler(MethodChannel(name), null);
        }
      });

      await pump(
        tester,
        audioPath: '/tmp/u1.wav',
        theme: brightness == Brightness.dark
            ? AppTheme.dark()
            : AppTheme.light(),
      );

      final replay = tester.widget<Material>(boxFor('Replay').first);
      final read = tester.widget<Material>(boxFor('Read').first);
      expect(read.color, replay.color);
      expect(read.shape, replay.shape);
      expect(
        tester.widget<Text>(find.text('Read')).style?.color,
        tester.widget<Text>(find.text('Replay')).style?.color,
      );
    });
  }

  testWidgets('the block survives narrow phones at large text sizes', (
    tester,
  ) async {
    // A fixed 252pt row is only right at 1.0x. Scaled up it overflowed by
    // 8-36pt depending on the phone, and someone who has raised their text
    // size is exactly the person who cannot read a broken layout.
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in _audioChannels) {
      messenger.setMockMethodCallHandler(
        MethodChannel(name),
        (_) async => null,
      );
    }
    addTearDown(() {
      for (final name in _audioChannels) {
        messenger.setMockMethodCallHandler(MethodChannel(name), null);
      }
    });

    for (final width in [320.0, 375.0]) {
      for (final scale in [1.0, 1.5, 2.0]) {
        await pump(
          tester,
          audioPath: '/tmp/u1.wav',
          width: width,
          textScale: scale,
        );

        expect(
          tester.takeException(),
          isNull,
          reason: 'overflowed at ${width}pt / ${scale}x text',
        );
        // The real grammar score survives shrinking; pronunciation is scoreless.
        expect(
          find.text('72'),
          findsOneWidget,
          reason: 'score vanished at ${width}pt / ${scale}x text',
        );
      }
    }
  });

  testWidgets('Read alone still fills the score-row width', (tester) async {
    // With no recording there is no Replay, so Read has the row to itself and
    // the column keeps its single straight edge.
    await pump(tester);

    expect(
      tester.getSize(boxFor('Read').first).width,
      tester.getSize(boxFor('Pronunciation').first).width,
    );
  });

  testWidgets('the row hugs its content instead of a fixed width', (
    tester,
  ) async {
    // The rows were pinned to 252pt, a number measured under the test font and
    // much wider than the real one — so on screen they ran well past the text
    // they held. The width now comes from the content itself.
    await pump(tester);

    final chipFinder = boxFor('Pronunciation').first;
    final chip = tester.getSize(chipFinder).width;
    final label = tester.renderObject<RenderParagraph>(
      find.text('Pronunciation'),
    );
    final painter = TextPainter(
      text: label.text,
      textDirection: label.textDirection,
      textScaler: label.textScaler,
    )..layout();
    addTearDown(painter.dispose);
    // The chip's 1 px border is drawn inside its padding, which keeps its room.
    final inset = tester.widget<Padding>(
      find.descendant(of: chipFinder, matching: find.byType(Padding)).first,
    );
    final iconWidth = find
        .descendant(of: chipFinder, matching: find.byType(Icon))
        .evaluate()
        .fold<double>(
          0,
          (sum, element) =>
              sum + tester.getSize(find.byWidget(element.widget)).width,
        );
    final gapWidth = (inset.child! as Row).children
        .whereType<SizedBox>()
        .fold<double>(0, (sum, box) => sum + (box.width ?? 0));
    final padding = inset.padding.resolve(label.textDirection).horizontal;
    // Use intrinsic text and the actual chrome, not the former 13px/14px
    // glyph constants. A fixed row would introduce slack and fail this check.
    expect(findTooltip('Stop'), findsNothing);
    expect(
      chip,
      closeTo(painter.width + iconWidth + gapWidth + padding, 1.0),
      reason: 'the row should be its content plus padding, nothing more',
    );
  });

  testWidgets('they also share one right edge', (tester) async {
    // Equal widths alone are not enough: two of these in a Row would be twice
    // as wide as one chip, so they have to stack to keep the edge straight.
    await pump(tester);

    double rightOf(String label) => tester.getRect(boxFor(label).first).right;

    final pron = rightOf('Pronunciation');

    expect(rightOf('Grammar'), closeTo(pron, 0.5));
    expect(rightOf('Read'), closeTo(pron, 0.5));
  });
}
