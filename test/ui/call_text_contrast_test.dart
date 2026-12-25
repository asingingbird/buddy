import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/call/pronunciation_critic.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../r2_d_call_support.dart' show TestSpeech;

class _FixedCall extends CallController {
  _FixedCall(this.initial);
  final CallState initial;
  @override
  CallState build() => initial;
  @override
  void pause({bool hidden = false}) {}
  @override
  void mute() {}
  @override
  void unmute() {}
  // An idle screen starts or resumes its call on entry; a fixed state stays.
  @override
  Future<void> start({String language = 'en'}) async {}
  @override
  void resume() {}
}

Color _paintedHost(Element element) {
  final layers = <Color>[];
  element.visitAncestorElements((ancestor) {
    final widget = ancestor.widget;
    if (widget is Material && widget.color != null) {
      layers.add(
        ElevationOverlay.applySurfaceTint(
          widget.color!,
          widget.surfaceTintColor,
          widget.elevation,
        ),
      );
    } else if (widget is DecoratedBox && widget.decoration is BoxDecoration) {
      final color = (widget.decoration as BoxDecoration).color;
      if (color != null) layers.add(color);
    }
    return true;
  });
  expect(layers, isNotEmpty, reason: 'text must have a real painted surface');
  var background = Theme.of(element).colorScheme.surface;
  for (final layer in layers.reversed) {
    background = Color.alphaBlend(layer, background);
  }
  return background;
}

double _contrast(Color ink, Color background) {
  final a = Color.alphaBlend(ink, background).computeLuminance();
  final b = background.computeLuminance();
  return a > b ? (a + .05) / (b + .05) : (b + .05) / (a + .05);
}

void _expectContrast(WidgetTester tester, String label) {
  final finder = find.text(label);
  expect(finder, findsOneWidget);
  final element = tester.element(finder);
  final widget = element.widget;
  final style = widget is EditableText
      ? widget.style
      : widget is Text
      ? widget.style
      : (widget as SelectableText).style;
  final ink = DefaultTextStyle.of(element).style.merge(style).color!;
  expect(
    _contrast(ink, _paintedHost(element)),
    greaterThanOrEqualTo(4.5),
    reason: label,
  );
}

// The live call indicator animates indefinitely, so settling the whole app is
// not a completion condition. Advance only the finite sheet/tab transitions.
Future<void> _pumpTransition(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

Future<void> _mount(
  WidgetTester tester,
  Brightness brightness,
  CallState state,
) async {
  tester.view.physicalSize = const Size(1000, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final db = AppDatabase(NativeDatabase.memory());
  final speech = TestSpeech(db)..cloudTtsOverride = false;
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      speechServiceProvider.overrideWithValue(speech),
      callProvider.overrideWith(() => _FixedCall(state)),
    ],
  );
  addTearDown(() async {
    container.dispose();
    await speech.events.close();
    await db.close();
  });
  await tester.runAsync(() async {
    await container.read(callLanguageProvider.notifier).ready;
  });
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: brightness == Brightness.dark
            ? AppTheme.dark()
            : AppTheme.light(),
        locale: const Locale('en'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const CallScreen(),
      ),
    ),
  );
  await tester.runAsync(() => pumpEventQueue());
  await tester.pump();
}

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('Call Read label is readable in $brightness', (tester) async {
      await _mount(
        tester,
        brightness,
        const CallState(
          phase: CallPhase.listening,
          turns: [
            CallTurn(
              id: 'read',
              role: Role.assistant,
              text: 'A tutor sentence.',
            ),
          ],
        ),
      );
      final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
      _expectContrast(tester, l10n.callHearAgain);
    });

    testWidgets('Call topic heading is readable in $brightness', (
      tester,
    ) async {
      await _mount(
        tester,
        brightness,
        const CallState(
          phase: CallPhase.listening,
          topics: [CallTopic(label: 'A new hobby', opener: 'Tell me about it')],
        ),
      );
      final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
      _expectContrast(tester, l10n.callTopicsLabel);
      _expectContrast(tester, 'A new hobby');
    });

    testWidgets(
      'Call hint heading and suggestions are readable in $brightness',
      (tester) async {
        await _mount(
          tester,
          brightness,
          const CallState(
            phase: CallPhase.listening,
            turns: [
              CallTurn(
                id: 'a',
                role: Role.assistant,
                text: 'What do you like?',
              ),
            ],
            hints: ['I would choose', 'It reminds me of'],
          ),
        );
        final l10n = AppLocalizations.of(
          tester.element(find.byType(CallScreen)),
        );
        _expectContrast(tester, l10n.callHintsLabel);
        _expectContrast(tester, 'I would choose…');
        _expectContrast(tester, 'It reminds me of…');
      },
    );

    // Call keeps its black canvas in a light app, so everything drawn on it
    // takes Call's dark roles rather than the app theme's near-black ink.
    testWidgets(
      'Call feedback chips, pronunciation advice and Hear chips are readable '
      'in $brightness',
      (tester) async {
        await _mount(
          tester,
          brightness,
          const CallState(
            turns: [
              CallTurn(
                id: 'u1',
                role: Role.user,
                text: 'I visit the village with my family.',
                reviewed: true,
                grammarScore: 90,
                pronCritique: PronCritique(
                  score: 86,
                  level: CallLevel.beginner,
                  overall: 'Clear overall.',
                  words: [
                    PronWordNote(
                      word: 'village',
                      issue: PronIssue.mispronounced,
                      detail: 'The first sound was closer to /w/.',
                      how: 'Touch your top teeth to your lower lip.',
                      repeat: 'Visit the village.',
                      soundHint: '/v/ as in "very"',
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
        final l10n = AppLocalizations.of(
          tester.element(find.byType(CallScreen)),
        );
        await tester.tap(find.text(l10n.callPronunciation));
        await tester.pump();
        for (final label in [
          l10n.callPronunciation,
          l10n.callPronScoreValue(86),
          l10n.callGrammar,
          '90',
          l10n.callPronScoreContext(callLevelTitle(l10n, CallLevel.beginner)),
          'Clear overall.',
          l10n.callPronIssueSound,
          'village',
          'The first sound was closer to /w/.',
          'Touch your top teeth to your lower lip.',
          l10n.callPronRepeat('Visit the village.'),
          '/v/ as in "very"',
          l10n.callPronHearUs,
          l10n.callPronHearUk,
          l10n.callHearCorrect,
        ]) {
          _expectContrast(tester, label);
        }
      },
    );

    testWidgets('Call inline error is readable in $brightness', (tester) async {
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      final error = l10n.callErrorTtsFailed(l10n.errorGeneral);
      await _mount(tester, brightness, CallState(error: error));
      _expectContrast(tester, error);
    });

    // The button floats over the transcript on Call's black canvas, so it
    // takes Call's dark theme, as the search bar does (CALL-35).
    testWidgets('Call Scroll to latest message is readable in $brightness', (
      tester,
    ) async {
      await _mount(
        tester,
        brightness,
        CallState(
          phase: CallPhase.listening,
          turns: [
            for (var i = 0; i < 40; i++)
              CallTurn(
                id: 't$i',
                role: Role.assistant,
                text: 'Tutor line $i of a long call.',
              ),
          ],
        ),
      );
      await tester.drag(
        find.byWidgetPredicate((widget) => widget is FollowingListView),
        const Offset(0, 600),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final icon = find.descendant(
        of: find.byType(ScrollToBottomButton),
        matching: find.byType(Icon),
      );
      expect(icon, findsOneWidget);
      final element = tester.element(icon);
      expect(
        _contrast((element.widget as Icon).color!, _paintedHost(element)),
        greaterThanOrEqualTo(3.0),
      );
    });

    testWidgets('Call options hints follow the actual sheet in $brightness', (
      tester,
    ) async {
      await _mount(
        tester,
        brightness,
        const CallState(phase: CallPhase.listening),
      );
      final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
      await tester.tap(find.text(l10n.chatOptions));
      await tester.runAsync(() => pumpEventQueue());
      await _pumpTransition(tester);
      _expectContrast(tester, l10n.callModelsHint);
      _expectContrast(tester, l10n.callPronModelHint);
      await tester.tap(find.text(l10n.callSpeed));
      await _pumpTransition(tester);
      _expectContrast(tester, l10n.callSpeedHint);
      await tester.tapAt(const Offset(10, 10));
      await _pumpTransition(tester);
    });
  }
}
