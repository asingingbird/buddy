import 'dart:async';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_correction_service.dart'
    show GrammarAlternative;
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart' show CallLevel;
import 'package:buddy/features/call/pronunciation_critic.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart' show TestAudio;
import 'support/call_stop_paint.dart';

/// A Read button must only ever stop the speech IT started.
///
/// The app has ONE shared TTS backend, so `stopSpeaking()` stops whatever is
/// currently talking, no matter who asks. These buttons appear and disappear
/// under a turn while it is being scored, and the model's reply is spoken as a
/// stream of chunks — so a button calling stop() unconditionally on dispose
/// silenced the reply after its first chunk.
class _RecordingSpeech extends SpeechService {
  _RecordingSpeech({
    required super.resolver,
    required super.settings,
    required super.audioSource,
  });

  int stopCount = 0;
  int cancelledUtterances = 0;
  @override
  Future<SpeechAvailability> ttsAvailability({String? language}) async =>
      const SpeechAvailability.available('test');

  @override
  Future<void> stopSpeaking() async => stopCount++;

  @override
  Stream<TtsEvent> speakCall(
    String text, {
    String? localeId,
    String? instruct,
  }) {
    // Model the speech facade's per-utterance cancellation contract. A global
    // stop would also silence a different owner and is deliberately counted.
    late final StreamController<TtsEvent> utterance;
    utterance = StreamController<TtsEvent>(
      onListen: () => utterance.add(const TtsStarted()),
      onCancel: () {
        cancelledUtterances++;
        unawaited(utterance.close());
      },
    );
    return utterance.stream;
  }
}

void main() {
  late _RecordingSpeech speech;

  Future<void> pump(WidgetTester tester, {required CallTurn turn}) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        audioSourceProvider.overrideWithValue(TestAudio()),
      ],
    );
    addTearDown(container.dispose);

    speech = _RecordingSpeech(
      resolver: container.read(speechBackendResolverProvider),
      settings: container.read(settingsRepoProvider),
      audioSource: container.read(audioSourceProvider),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          audioSourceProvider.overrideWithValue(TestAudio()),
          appDatabaseProvider.overrideWithValue(db),
          speechServiceProvider.overrideWithValue(speech),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              child: RepaintBoundary(
                key: const ValueKey('call-stop-scene'),
                child: CallBubble(turn: turn),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  const silent = CallTurn(
    id: 'u1',
    role: Role.user,
    text: 'I want a coffee',
    reviewed: true,
    grammarScore: 100,
    grammarAlternatives: [
      GrammarAlternative(text: "I'd love a coffee.", note: 'Warmer.'),
    ],
  );

  testWidgets('a Read button that never spoke does not stop the reply', (
    tester,
  ) async {
    // THE regression: the reply is mid-stream, this button is disposed as the
    // turn re-renders, and an unconditional stop() killed the reply with it.
    await pump(tester, turn: silent);

    // Open the panel so the alternatives' Read buttons are built...
    await tester.tap(find.text('Grammar'));
    await tester.pump();
    expect(find.text('Read'), findsNWidgets(2));

    // ...then collapse it, disposing them without either having spoken.
    await tester.tap(find.text('Grammar'));
    await tester.pump();

    expect(
      speech.stopCount,
      0,
      reason: 'a button that never spoke must not stop the shared backend',
    );
    expect(speech.cancelledUtterances, 0);
  });

  testWidgets(
    'Read Stop paints dark fill and error interaction ink in a light app',
    (tester) async {
      await pump(tester, turn: silent);
      await tester.tap(find.text('Read'));
      await tester.pump(const Duration(milliseconds: 300));
      await expectCallStopPaint(tester, find.text('Stop'));
      await tester.tap(find.text('Stop'));
      await tester.pump();
      expect(find.text('Read'), findsOneWidget);
    },
  );

  testWidgets('a Read button that IS speaking still stops on dispose', (
    tester,
  ) async {
    // The other half: a button that disappears while talking has to take its
    // own audio with it, or the voice outlives the button that started it.
    await pump(tester, turn: silent);

    await tester.tap(find.text('Grammar'));
    await tester.pump();

    await tester.tap(find.text('Read').first);
    await tester.pump();

    // Collapse the panel while that button is still speaking.
    await tester.tap(find.text('Grammar'));
    await tester.pump();

    expect(
      speech.cancelledUtterances,
      1,
      reason: 'the speaking button must stop its own audio when it goes',
    );
    expect(speech.stopCount, 0, reason: 'must not stop another owner’s speech');
  });

  const scored = CallTurn(
    id: 'u2',
    role: Role.user,
    text: 'I want a coffee',
    reviewed: true,
    grammarScore: 80,
    correction: 'I want a coffee, please.',
    explanation: 'Add please.',
    pronCritique: PronCritique(
      score: 78,
      level: CallLevel.intermediate,
      overall: 'Clear and easy to follow.',
      words: [
        PronWordNote(
          word: 'coffee',
          issue: PronIssue.stress,
          detail: 'Stress the first syllable.',
          how: 'Say CO a little louder.',
        ),
      ],
    ),
  );

  // CALL-41 line 1: opening or closing a feedback panel above the playing
  // Read must leave it playing, its pill still Stop.
  for (final panels in [
    ['Pronunciation'],
    ['Grammar'],
    ['Pronunciation', 'Grammar', 'Pronunciation', 'Grammar'],
  ]) {
    testWidgets('Read keeps speaking while ${panels.join(', ')} '
        'opens and closes above it', (tester) async {
      await pump(tester, turn: scored);
      expect(find.text('Read'), findsOneWidget);
      await tester.tap(find.text('Read'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Stop'), findsOneWidget);

      for (final panel in panels) {
        await tester.tap(find.text(panel));
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          speech.cancelledUtterances,
          0,
          reason: 'toggling $panel must not cancel the playing Read',
        );
        expect(find.text('Stop'), findsOneWidget);
      }
      expect(speech.stopCount, 0);

      await tester.tap(find.text('Stop'));
      await tester.pump();
      expect(speech.cancelledUtterances, 1);
    });
  }
}
