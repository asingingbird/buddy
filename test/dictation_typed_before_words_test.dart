import 'dart:async';

import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/voice/mic_button.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Speech implements SpeechService {
  final events = StreamController<SttEvent>.broadcast();

  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async => const SpeechAvailability.available('test');

  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) =>
      SpeechInputSession(
        events: events.stream,
        stop: () async {},
        cancel: cancelListening,
        pause: () async {},
        resume: () async {},
        onSetLanguage: (_) async {},
      );

  @override
  Future<void> cancelListening() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  // Each case types into the box after dictation starts but before any word is
  // recognized, then ends the session; the typed text must survive it.
  for (final (name, typed, partial, cancel, finalText, expected) in [
    // Stop with nothing recognized: the final transcript is empty.
    ('Stop', 'draft check two', null, false, '', 'draft check two '),
    // Words recognized after the edit join the typed text.
    (
      'words',
      'draft check two',
      'and three',
      false,
      'and three',
      'draft check two and three',
    ),
    // Clearing the box is an edit too; the words replace nothing.
    ('cleared', '', null, false, 'fresh start', 'fresh start'),
    // Cancelling the final decode keeps what was typed.
    ('Cancel', 'draft check two', null, true, 'late', 'draft check two'),
  ]) {
    testWidgets('text typed before the first word survives $name', (
      tester,
    ) async {
      final speech = _Speech();
      final scope = ProviderContainer(
        overrides: [speechServiceProvider.overrideWithValue(speech)],
      );
      final text = TextEditingController(text: 'draft check');
      addTearDown(scope.dispose);
      addTearDown(text.dispose);
      addTearDown(speech.events.close);
      await tester.pumpWidget(
        l10nProviderHost(
          scope,
          Column(
            children: [
              TextField(controller: text),
              MicButton(controller: text, enabled: true),
            ],
          ),
          scaffold: true,
        ),
      );
      await tester.tap(
        find.descendant(
          of: find.byType(MicButton),
          matching: find.byType(IconButton),
        ),
      );
      await tester.pump();
      speech.events.add(const SttStateChanged(SttListenState.listening));
      await tester.pump();
      expect(findTooltip('Stop'), findsOneWidget);

      await tester.enterText(find.byType(TextField), typed);
      await tester.pump();
      expect(text.text, typed);
      if (partial != null) {
        speech.events.add(SttPartial(partial));
        await tester.pump();
        // Let the word-by-word reveal finish.
        await tester.pump(const Duration(seconds: 1));
        expect(text.text, expected);
      }

      await tester.tap(findTooltip('Stop'));
      await tester.pump();
      if (cancel) await tester.tap(findTooltip('Stop'));
      speech.events.add(SttFinal(finalText));
      speech.events.add(const SttStateChanged(SttListenState.done));
      await tester.pump();
      expect(text.text, expected);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
