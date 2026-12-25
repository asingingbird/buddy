import 'dart:convert';
import 'dart:typed_data';

import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/call/pronunciation_critic.dart';
import 'package:buddy/features/call/pronunciation_scorer.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:flutter_test/flutter_test.dart';

class _Listener implements LlmService {
  ChatTurnRequest? request;

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    request = req;
    yield const TextDelta('{"score":85,"words":[],"overall":"Clear vowels."}');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const note = {
    'word': 'visit',
    'issue': 'mispronounced',
    'detail': 'The first sound was /w/.',
    'how': 'Touch your top teeth to your lower lip for /v/.',
    'repeat': 'Visit the village.',
  };
  PronCritique? parse(
    Map<String, Object?> value, {
    CallLevel level = CallLevel.intermediate,
  }) => PronunciationCritic.parseCritique(jsonEncode(value), level: level);

  test('score, assessed level, praise and actionable advice survive', () {
    final result = parse({
      'score': 84,
      'words': [note],
      'overall': 'Your vowels were clear.',
    }, level: CallLevel.beginner)!;
    expect(result.score, 84);
    expect(result.level, CallLevel.beginner);
    expect(result.overall, 'Your vowels were clear.');
    expect(result.words.single.word, 'visit');
    expect(result.words.single.issue, PronIssue.mispronounced);
    expect(result.words.single.how, contains('lower lip'));
    expect(result.words.single.repeat, 'Visit the village.');
    final stored = PronCritique.fromJson(result.toJson())!;
    expect(stored.score, result.score);
    expect(stored.level, result.level);
    expect(stored.words.single.repeat, result.words.single.repeat);
  });

  test(
    'optional IPA and plain-language sound cues are typed and persisted',
    () {
      final result = parse({
        'score': 80,
        'words': [
          {...note, 'ipa': '/ˈvɪz.ɪt/', 'soundHint': 'V as in very.'},
        ],
        'overall': 'Clear vowels.',
      })!;
      expect(result.words.single.ipa, '/ˈvɪz.ɪt/');
      expect(result.words.single.soundHint, 'V as in very.');
      final stored = PronCritique.fromJson(result.toJson())!;
      expect(stored.words.single.soundHint, result.words.single.soundHint);
    },
  );

  test('clean speech needs no invented practice point', () {
    final result = parse({
      'score': 100,
      'words': [],
      'overall': 'Clear sounds.',
    })!;
    expect(result.isClean, isTrue);
    expect(result.score, 100);
  });

  test('score boundaries are inclusive; invalid values are not clamped', () {
    for (final score in [0, 100]) {
      expect(
        parse({'score': score, 'words': [], 'overall': 'Feedback'})!.score,
        score,
      );
    }
    for (final score in [
      null,
      -1,
      101,
      80.5,
      80.0,
      '80',
      true,
      <Object?>[],
      <String, Object?>{},
    ]) {
      final result = parse({
        'score': score,
        'words': [note],
        'overall': 'Feedback',
      })!;
      expect(result.score, isNull, reason: '$score');
      expect(result.words, hasLength(1));
    }
    expect(parse({'words': [], 'overall': 'Feedback'})!.score, isNull);
  });

  test('stored score without a known assessed level is hidden', () {
    for (final level in [null, 'expert', 42]) {
      final result = PronCritique.fromJson({
        'score': 90,
        'level': level,
        'words': <Object?>[],
        'overall': 'Feedback',
      })!;
      expect(result.score, isNull);
    }
    expect(
      PronCritique.fromJson({
        'score': 101,
        'level': 'beginner',
        'words': <Object?>[],
        'overall': 'Feedback',
      })!.score,
      isNull,
    );
  });

  test('strict note field types and enums cannot become invented advice', () {
    for (final bad in [
      {...note, 'word': 42},
      {...note, 'issue': 'slurred'},
      {...note, 'detail': <Object?>[]},
      {...note, 'how': ''},
      {...note, 'repeat': null},
      {...note, 'extra': 'unexpected'},
      {...note, 'ipa': 42},
      {...note, 'soundHint': null},
    ]) {
      final result = parse({
        'score': 80,
        'words': [bad, note],
        'overall': 'Feedback',
      })!;
      expect(result.words, hasLength(1), reason: '$bad');
    }
    expect(
      parse({'score': 80, 'words': [], 'overall': {}, 'extra': true}),
      isNull,
    );
    expect(parse({'words': 'wrong type', 'overall': 42}), isNull);
  });

  test('suggestion count is clamped to three, including stored feedback', () {
    final result = parse({
      'score': 80,
      'words': List.filled(9, note),
      'overall': 'Feedback',
    })!;
    expect(result.words, hasLength(3));
    expect(
      PronCritique.fromJson({
        'words': List.filled(9, note),
        'overall': 'Feedback',
      })!.words,
      hasLength(3),
    );
  });

  test('fences and prose are tolerated, malformed output is not', () {
    const json = '{"score":90,"words":[],"overall":"Clear."}';
    for (final raw in ['```json\n$json\n```', 'Here is feedback: $json']) {
      expect(PronunciationCritic.parseCritique(raw)!.score, 90);
    }
    for (final raw in [
      '[$json]',
      '```json\n[$json]\n```',
      'Feedback: [$json]',
    ]) {
      expect(PronunciationCritic.parseCritique(raw), isNull);
    }
    for (final raw in [
      '',
      '{}',
      'null',
      'No audio',
      '{"words":[',
      '[{}]',
      '{{{',
    ]) {
      expect(PronunciationCritic.parseCritique(raw), isNull, reason: raw);
    }
  });

  test(
    'level calibration prioritizes intelligibility without automatic bonuses',
    () {
      final beginner = PronunciationScorer.rubric(CallLevel.beginner);
      final intermediate = PronunciationScorer.rubric(CallLevel.intermediate);
      final advanced = PronunciationScorer.rubric(CallLevel.advanced);
      expect(beginner, contains('even with noticeable sound or stress slips'));
      expect(intermediate, contains('mostly clear sounds and word stress'));
      expect(advanced, contains('consistent precision'));
      expect(advanced, contains('never require a native accent'));
      for (final level in CallLevel.values) {
        expect(
          parse({
            'score': 40,
            'words': [],
            'overall': 'Feedback',
          }, level: level)!.score,
          40,
        );
      }
    },
  );

  test(
    'cloud listener receives audio, selected rubric and UI language',
    () async {
      for (final level in CallLevel.values) {
        final listener = _Listener();
        final audio = Uint8List.fromList([1, 2, 3]);
        final result = await PronunciationCritic(listener).critique(
          modelRef: 'cloud/audio',
          wav: audio,
          target: 'I visit the village.',
          level: level,
          language: 'en',
          feedbackLanguage: 'zh',
        );
        expect(result.error, isNull);
        expect(result.critique!.level, level);
        final request = listener.request!;
        final prompt = (request.messages.first.parts.single as TextPart).text;
        expect(prompt, contains(PronunciationScorer.rubric(level)));
        expect(prompt, contains('Feedback language: zh'));
        expect(prompt, contains('Never penalize accent alone'));
        expect(prompt, contains('score:null'));
        expect(
          request.messages.last.parts.whereType<InlineAudioPart>().single.bytes,
          audio,
        );
      }
    },
  );
}
