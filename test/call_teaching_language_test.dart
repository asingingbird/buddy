import 'dart:typed_data';

import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/call/call_correction_service.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/call/pronunciation_critic.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:flutter_test/flutter_test.dart';

class _Tutor implements LlmService {
  _Tutor(this.response);
  final String response;
  late ChatTurnRequest request;

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    this.request = request;
    yield TextDelta(response);
  }

  String get prompt => request.messages
      .expand((m) => m.parts)
      .whereType<TextPart>()
      .map((p) => p.text)
      .join('\n');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  for (final ui in ['en', 'zh']) {
    for (final practice in ['en', 'zh']) {
      test('grammar uses $ui UI notes and $practice practice phrases', () async {
        final original = practice == 'en' ? 'I has a apple' : '我有一苹果';
        final fix = practice == 'en' ? 'I have an apple.' : '我有一个苹果。';
        final alt = practice == 'en' ? 'I have one apple.' : '我手里有一个苹果。';
        final why = ui == 'en'
            ? 'Use the correct verb and article.'
            : '使用正确的动词和量词。';
        final note = ui == 'en' ? 'Emphasizes the quantity.' : '强调数量。';
        final tutor = _Tutor(
          'GRAMMAR: 65\nFIX: $fix\nWHY: $why\nALT: $alt | $note',
        );
        final result = await CallCorrectionService(tutor).correct(
          modelRef: 'fixture/tutor',
          utterance: original,
          language: practice,
          feedbackLanguage: ui,
        );
        expect(tutor.prompt, contains('UI feedback language: $ui'));
        expect(
          tutor.prompt,
          contains(
            'Keep FIX and ALT phrases in ${practice == 'en' ? 'English' : 'Mandarin Chinese'}',
          ),
        );
        expect(tutor.prompt, contains('write WHY and ALT notes in $ui'));
        expect(
          tutor.prompt,
          contains('Keep the labels GRAMMAR, OK, FIX, WHY and ALT unchanged'),
        );
        expect(result.correction, fix);
        expect(result.explanation, why);
        expect(result.alternatives.single.text, alt);
        expect(result.alternatives.single.note, note);
      });
    }

    test(
      'pronunciation uses $ui UI notes without translating repeat phrases',
      () async {
        final tutor = _Tutor(
          '{"score":80,"overall":"Clear vowels.","words":[]}',
        );
        await PronunciationCritic(tutor).critique(
          modelRef: 'fixture/audio',
          wav: Uint8List.fromList([1, 2, 3]),
          target: 'Visit the village.',
          level: CallLevel.beginner,
          language: 'en',
          feedbackLanguage: ui,
        );
        expect(tutor.prompt, contains('Feedback language: $ui'));
        expect(tutor.prompt, contains('overall, detail, how and soundHint'));
        expect(
          tutor.prompt,
          contains('keep word and repeat in the practice language'),
        );
        expect(tutor.prompt, contains('IPA in phonetic notation'));
      },
    );
  }
}
