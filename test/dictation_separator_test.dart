import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/voice/mic_button.dart';
import 'package:buddy/services/speech/cloud/adapters/elevenlabs_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/adapters/openai_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/services/speech/stt_isolate.dart';
import 'package:dio/dio.dart';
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
        cancel: () async {},
        pause: () async {},
        resume: () async {},
        onSetLanguage: (_) async {},
      );

  @override
  Future<void> cancelListening() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A second of near-silent 16 kHz PCM16.
Uint8List _quietSecond() {
  final data = ByteData(16000 * 2);
  final rnd = math.Random(7);
  for (var i = 0; i < 16000; i++) {
    data.setInt16(i * 2, rnd.nextInt(17) - 8, Endian.little);
  }
  return data.buffer.asUint8List();
}

/// [ms] of loud tone, which the upload chunker counts as speech.
Uint8List _speech(int ms) {
  final samples = 16 * ms;
  final data = ByteData(samples * 2);
  for (var i = 0; i < samples; i++) {
    data.setInt16(
      i * 2,
      (math.sin(2 * math.pi * 200 * i / 16000) * 12000).round(),
      Endian.little,
    );
  }
  return data.buffer.asUint8List();
}

void main() {
  // SPEECH-32 line 1: dictation put an ASCII space between the box's text and
  // the dictated words in every language, so Chinese and Japanese, written
  // without spaces, got one ("我想问一下 明天天气怎么样"), and a Stop with
  // nothing heard left a trailing one. Scripts written with spaces keep it.
  for (final (name, start, typed, words, expected) in [
    ('en', 'Hello there', null, 'how are you', 'Hello there how are you'),
    ('en, nothing heard', 'Hello there', null, '', 'Hello there '),
    ('ko', '안녕하세요', null, '내일 날씨 어때요', '안녕하세요 내일 날씨 어때요'),
    ('ru', 'Привет', null, 'как дела', 'Привет как дела'),
    ('zh', '我想问一下', null, '明天天气怎么样', '我想问一下明天天气怎么样'),
    ('zh after ，', '我想问一下', '我想问一下，', '明天天气怎么样', '我想问一下，明天天气怎么样'),
    ('zh, nothing heard', '我想问一下', null, '', '我想问一下'),
    ('ja', '今日は', null, '天気がいいですね', '今日は天気がいいですね'),
    ('zh after English', 'OK', null, '明天见', 'OK明天见'),
  ]) {
    testWidgets('dictation joins the box\'s text: $name', (tester) async {
      final speech = _Speech();
      final scope = ProviderContainer(
        overrides: [speechServiceProvider.overrideWithValue(speech)],
      );
      final text = TextEditingController(text: start);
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
      if (typed != null) {
        await tester.enterText(find.byType(TextField), typed);
        await tester.pump();
      }
      if (words.isNotEmpty) {
        // A partial first, shown word by word, then the final.
        speech.events.add(SttPartial(words));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(text.text, expected);
      }
      await tester.tap(findTooltip('Stop'));
      await tester.pump();
      speech.events.add(SttFinal(words));
      speech.events.add(const SttStateChanged(SttListenState.done));
      await tester.pump();
      expect(text.text, expected);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  // The words already written when the user edits mid-dictation were recorded
  // joined with a space, so in Chinese and Japanese the record stopped
  // matching the recognizer's cumulative transcript after a second edit, and
  // the whole utterance was written again. A transcript that spaces its
  // phrases or an English word, as recognizers do, must not repeat it either
  // (REG-249 line 8).
  for (final (name, partials, edits, expected) in [
    ('zh', ['明天', '明天天气', '明天天气怎么样'], ['明天，', '明天，天气。'], '明天，天气。怎么样'),
    (
      'ja',
      ['今日は', '今日は天気が', '今日は天気がいいですね'],
      ['今日は、', '今日は、天気が、'],
      '今日は、天気が、いいですね',
    ),
    (
      'en',
      ['see you', 'see you at the', 'see you at the station'],
      ['see you,', 'see you, at the,'],
      'see you, at the, station',
    ),
    (
      'zh, spaced phrases',
      ['我想问一下', '我想问一下 明天天气', '我想问一下 明天天气 怎么样'],
      ['我想问一下，', '我想问一下，明天天气。'],
      '我想问一下，明天天气。怎么样',
    ),
    (
      'ja, spaced phrases',
      ['今日は', '今日は 天気がいい', '今日は 天気がいい ですね'],
      ['今日は、', '今日は、天気がいい。'],
      '今日は、天気がいい。ですね',
    ),
    (
      'zh, spaced English word',
      ['我用', '我用 iPhone', '我用 iPhone 拍照'],
      ['我用，', '我用，iPhone。'],
      '我用，iPhone。拍照',
    ),
  ]) {
    testWidgets('two edits mid-dictation repeat no words: $name', (
      tester,
    ) async {
      await _dictateWithEdits(tester, partials, edits, expected);
    });
  }

  // Steps: 'p:' a partial (revealed in full), 'e:' the user's edit (caret at
  // the end), 'f:' Stop and the final. Each case checks the box after the
  // final, and after the last partial when one comes after the last edit.
  //
  // SPEECH-33 line 2: when a later partial punctuates the words already
  // written and the user edited them meanwhile, the recognizer's punctuation
  // landed after the user's own ("我想问一下？。明天天气怎么样", "Hello,
  // world! . How are you?"). It goes only where the user's text already ends
  // a sentence or clause: a corrected last word or added words keep the
  // recognizer's break (its first fix dropped it whatever the edit left). A
  // final that adds nothing keeps the separator, as a Stop with nothing
  // heard does.
  for (final (name, steps, expected) in [
    ('zh', ['p:我想问一下', 'e:我想问一下？', 'p:我想问一下。明天天气怎么样'], '我想问一下？明天天气怎么样'),
    (
      'en',
      ['p:Hello, world', 'e:Hello, world!', 'p:Hello, world. How are you?'],
      'Hello, world! How are you?',
    ),
    ('ja', ['p:今日は', 'e:今日は！', 'p:今日は。明日は晴れですか？'], '今日は！明日は晴れですか？'),
    ('ja, a comma', ['p:もしもし', 'e:もしもし！', 'p:もしもし、聞こえますか'], 'もしもし！聞こえますか'),
    ('ko', ['p:안녕하세요', 'e:안녕하세요!', 'p:안녕하세요. 잘 지내요?'], '안녕하세요! 잘 지내요?'),
    (
      'es, an opening ¿',
      ['p:Hola', 'e:Hola!', 'p:Hola. ¿Cómo estás?'],
      'Hola! ¿Cómo estás?',
    ),
    (
      'en, an ellipsis',
      ['p:Well', 'e:Well!', 'p:Well... maybe'],
      'Well! maybe',
    ),
    ('en, a dash', ['p:Wait', 'e:Wait!', 'p:Wait - stop'], 'Wait! - stop'),
    (
      'en, .NET',
      ['p:I use', 'e:We use', 'p:I use .NET daily'],
      'We use .NET daily',
    ),
    (
      'en, the last word deleted',
      ['p:Hello, world', 'e:Hello,', 'p:Hello, world. How are you?'],
      'Hello, How are you?',
    ),
    ('zh, words deleted', ['p:我想问一下', 'e:我想', 'p:我想问一下。明天天气怎么样'], '我想。明天天气怎么样'),
    (
      'en, all deleted',
      ['p:Hello, world', 'e:', 'p:Hello, world. How are you?'],
      'How are you?',
    ),
    (
      'zh, a word added',
      ['p:我想问一下', 'e:我想问一下吧', 'p:我想问一下。明天天气怎么样'],
      '我想问一下吧。明天天气怎么样',
    ),
    (
      'en, a word added',
      [
        'p:Hello, world',
        'e:Hello, world there',
        'p:Hello, world. How are you?',
      ],
      'Hello, world there. How are you?',
    ),
    (
      'zh, the last character corrected',
      ['p:我想问一夏', 'e:我想问一下', 'p:我想问一夏。明天天气怎么样'],
      '我想问一下。明天天气怎么样',
    ),
    (
      'ja, the last character corrected',
      ['p:今日は雨', 'e:今日は飴', 'p:今日は雨。明日は晴れ'],
      '今日は飴。明日は晴れ',
    ),
    (
      'en, the last word corrected',
      ['p:Hello, wrld', 'e:Hello, world', 'p:Hello, wrld. How are you?'],
      'Hello, world. How are you?',
    ),
    (
      'zh, the last character corrected, a comma',
      ['p:我想问一夏', 'e:我想问一下', 'p:我想问一夏，明天天气怎么样'],
      '我想问一下，明天天气怎么样',
    ),
    (
      'zh, an earlier character corrected',
      ['p:我想问一下', 'e:我要问一下', 'p:我想问一下。明天天气怎么样'],
      '我要问一下。明天天气怎么样',
    ),
    (
      'en, a quote left open',
      ['p:He said "hello', 'e:He said "hi', 'p:He said "hello." Then he left'],
      'He said "hi." Then he left',
    ),
    (
      'zh, a quote left open',
      ['p:他说“你好', 'e:他说“您好', 'p:他说“你好”。然后走了'],
      '他说“您好”。然后走了',
    ),
    (
      'zh, a bracket left open',
      ['p:我在家（北京', 'e:我在家（上海', 'p:我在家（北京）。明天见'],
      '我在家（上海）。明天见',
    ),
    (
      'en, a final that only adds a point',
      ['p:Hello, world', 'e:Hello, world!', 'f:Hello, world.'],
      'Hello, world! ',
    ),
    (
      'en, a final that adds nothing',
      ['p:Hello, world', 'e:Hello, world!', 'f:Hello, world'],
      'Hello, world! ',
    ),
    (
      'zh, a final that only adds a point',
      ['p:我想问一下', 'e:我想问一下？', 'f:我想问一下。'],
      '我想问一下？',
    ),
    (
      'ko, a final that only adds a point',
      ['p:안녕하세요', 'e:안녕하세요!', 'f:안녕하세요.'],
      '안녕하세요! ',
    ),
    (
      'en, no punctuation added',
      ['p:Hello, world', 'e:Hello, world!', 'p:Hello, world how are you'],
      'Hello, world! how are you',
    ),
    (
      'en, a second edit after a dropped point',
      [
        'p:Hello, world',
        'e:Hello, world!',
        'p:Hello, world. How are you',
        'e:Hello, world! How are you?',
        'p:Hello, world. How are you. I am fine',
      ],
      'Hello, world! How are you? I am fine',
    ),
  ]) {
    testWidgets('punctuation added after an edit mid-dictation: $name', (
      tester,
    ) async {
      await _dictateSteps(tester, steps, expected);
    });
  }

  // SPEECH-34 line 2: a word picked from the keyboard's suggestions ends in a
  // space, and what the recognizer joined to the last word was written after
  // it ("Hello, world . How are you?", "It cost 3 .5 dollars"). It goes on
  // the word; a break the user's text already ends is still dropped.
  for (final (name, steps, expected) in [
    (
      'en, a full stop',
      ['p:Hello, wrld', 'e:Hello, world ', 'p:Hello, wrld. How are you?'],
      'Hello, world. How are you?',
    ),
    (
      'en, a comma',
      ['p:I believe', 'e:I believe ', 'p:I believe, maybe not'],
      'I believe, maybe not',
    ),
    (
      'en, a decimal',
      ['p:It cost 3', 'e:It cost 3 ', 'p:It cost 3.5 dollars'],
      'It cost 3.5 dollars',
    ),
    (
      'en, a break the user ended',
      ['p:Great job', 'e:Great job! ', 'p:Great job. See you'],
      'Great job! See you',
    ),
  ]) {
    testWidgets('a trailing space the user left mid-dictation: $name', (
      tester,
    ) async {
      await _dictateSteps(tester, steps, expected);
    });
  }

  // SPEECH-34 line 3: a full-width point stays with the word after it only
  // before a digit (3．5); between sentences it is the recognizer's break, and
  // after the user's own it was written too (我想问一下？．明天天气怎么样).
  for (final (name, steps, expected) in [
    ('zh', ['p:我想问一下', 'e:我想问一下？', 'p:我想问一下．明天天气怎么样'], '我想问一下？明天天气怎么样'),
    ('ja', ['p:今日は', 'e:今日は！', 'p:今日は．明日は晴れ'], '今日は！明日は晴れ'),
  ]) {
    testWidgets('a full-width point after an edit mid-dictation: $name', (
      tester,
    ) async {
      await _dictateSteps(tester, steps, expected);
    });
  }

  // SPEECH-34 line 4: a partial that revised words without adding any was
  // never written, so the box kept the words the recognizer had corrected
  // until a longer partial or the final came.
  for (final (name, steps, expected) in [
    (
      'the same length',
      ['p:one two three four five', 'p:one two three four fife'],
      'one two three four fife',
    ),
    (
      'shorter',
      ['p:one two three four five', 'p:one two three forty'],
      'one two three forty',
    ),
    (
      'shorter, then longer',
      [
        'p:one two three four five',
        'p:one two three forty',
        'p:one two three forty six',
      ],
      'one two three forty six',
    ),
  ]) {
    testWidgets('a revised partial is shown at once: $name', (tester) async {
      await _dictateSteps(tester, steps, expected);
    });
  }

  // A later partial that goes on with the last written word after an edit
  // ("3" → "3.5", "don" → "don't") got a space inside it, and a closing quote
  // or bracket the user had typed was written again (我在家（上海））。明天见).
  for (final (name, steps, expected) in [
    (
      'en, 3 → 3.5',
      ['p:It costs 3', 'e:It cost 3', 'p:It costs 3.5 dollars'],
      'It cost 3.5 dollars',
    ),
    ('zh, 3 → 3.5', ['p:价格是3', 'e:价格为3', 'p:价格是3.5元'], '价格为3.5元'),
    ('zh, 3 → 3．5', ['p:价格是3', 'e:价格为3', 'p:价格是3．5元'], '价格为3．5元'),
    (
      'en, 3 → 3,000',
      ['p:about 3', 'e:About 3', 'p:about 3,000 people'],
      'About 3,000 people',
    ),
    ('en, 1 → 1:30', ['p:at 1', 'e:At 1', 'p:at 1:30 today'], 'At 1:30 today'),
    ('en, 3 → 3%', ['p:up 3', 'e:Up 3', 'p:up 3% today'], 'Up 3% today'),
    (
      'en, don → don\'t',
      ['p:I don', 'e:I do', "p:I don't know"],
      "I do't know",
    ),
    (
      'en, a quote the user closed',
      [
        'p:He said "hello',
        'e:He said "hi."',
        'p:He said "hello." Then he left',
      ],
      'He said "hi." Then he left',
    ),
    (
      'zh, a quote the user closed',
      ['p:他说“你好', 'e:他说“您好！”', 'p:他说“你好”。然后走了'],
      '他说“您好！”然后走了',
    ),
    (
      'zh, a bracket the user closed',
      ['p:我在家（北京', 'e:我在家（上海）', 'p:我在家（北京）。明天见'],
      '我在家（上海）。明天见',
    ),
    (
      'en, a bracket the user closed',
      ['p:See page (3', 'e:See page (4)', 'p:See page (3). Then stop'],
      'See page (4). Then stop',
    ),
    (
      'ja, a bracket the user closed',
      ['p:彼は「はい', 'e:彼は「いいえ」', 'p:彼は「はい」と言った'],
      '彼は「いいえ」と言った',
    ),
    (
      'zh, a second edit after a closed bracket',
      [
        'p:我在家（北京',
        'e:我在家（上海）',
        'p:我在家（北京）。明天见',
        'e:我在家（上海）。明天见！',
        'p:我在家（北京）。明天见。好的',
      ],
      '我在家（上海）。明天见！好的',
    ),
  ]) {
    testWidgets('a partial that goes on after an edit mid-dictation: $name', (
      tester,
    ) async {
      await _dictateSteps(tester, steps, expected);
    });
  }

  // The on-device recognizer (SenseVoice, Qwen3 ASR with the bundled VAD)
  // decodes each stretch of speech on its own and joined the phrases with a
  // space, Chinese ones too; its running transcript reaches every microphone
  // box, Translate's source text and Call's transcript (SPEECH-33 line 1).
  for (final (language, phrases, expected) in [
    ('zh', ['我想问一下，', '明天天气怎么样'], '我想问一下，明天天气怎么样'),
    ('zh, no comma', ['我想问一下', '明天天气怎么样'], '我想问一下明天天气怎么样'),
    ('ja', ['今日は', '天気がいいですね'], '今日は天気がいいですね'),
    ('en', ['I went hiking', 'with my sister'], 'I went hiking with my sister'),
    ('ko', ['안녕하세요', '내일 봐요'], '안녕하세요 내일 봐요'),
  ]) {
    test('on-device recognition joins $language phrases', () {
      expect(phrases.fold('', sttCommitPhrase), expected);
    });
  }

  // The batch cloud recognizers send each stretch of speech on its own and
  // joined the results with spaces, Chinese ones too.
  for (final vendor in const ['openai', 'elevenlabs']) {
    for (final (language, chunks, expected) in [
      ('zh', ['我想问一下，', '明天天气怎么样'], '我想问一下，明天天气怎么样'),
      ('ja', ['今日は', '天気がいいですね'], '今日は天気がいいですね'),
      (
        'en',
        ['I went hiking', 'with my sister'],
        'I went hiking with my sister',
      ),
      ('ko', ['안녕하세요', '내일 봐요'], '안녕하세요 내일 봐요'),
    ]) {
      test('$vendor batch recognition joins $language chunks', () async {
        var upload = 0;
        final dio = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (request, handler) => handler.resolve(
                Response(
                  requestOptions: request,
                  statusCode: 200,
                  data: <String, dynamic>{'text': chunks[upload++]},
                ),
              ),
            ),
          );
        addTearDown(dio.close);
        final CloudSttAdapter adapter = vendor == 'openai'
            ? OpenAiSpeechAdapter(dio: dio)
            : ElevenLabsSpeechAdapter(dio: dio);
        final events = await adapter
            .transcribe(
              Stream<Uint8List>.fromIterable([
                _quietSecond(),
                _speech(2500),
                _quietSecond(),
                _speech(2500),
                _quietSecond(),
              ]),
              CloudSpeechConfig(
                baseUrl: '',
                apiKey: 'sk-test',
                apiName: 'whisper-1',
                language: language,
              ),
            )
            .toList();
        expect(upload, 2);
        expect(events.whereType<SttPartial>().last.text, expected);
        expect(events.whereType<SttFinal>().single.text, expected);
      });
    }
  }
}

/// Dictates [partials] through a real MicButton, typing each of [edits] into
/// its box after the partial of the same index, and checks the box reads
/// [expected], before and after the final result.
Future<void> _dictateWithEdits(
  WidgetTester tester,
  List<String> partials,
  List<String> edits,
  String expected,
) => _dictateSteps(tester, [
  for (var i = 0; i < partials.length; i++) ...[
    'p:${partials[i]}',
    if (i < edits.length) 'e:${edits[i]}',
  ],
], expected);

/// Runs [steps] through a real MicButton: 'p:' a partial, shown in full; 'e:'
/// the user's edit, the caret at the end; 'f:' Stop and the final (the last
/// partial's text when no step gives one). The box must read [expected] after
/// the final, and after the last step when that is a partial.
Future<void> _dictateSteps(
  WidgetTester tester,
  List<String> steps,
  String expected,
) async {
  final speech = _Speech();
  final scope = ProviderContainer(
    overrides: [speechServiceProvider.overrideWithValue(speech)],
  );
  final text = TextEditingController();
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
  var last = '';
  String? finalText;
  for (final step in steps) {
    final value = step.substring(2);
    switch (step[0]) {
      case 'p':
        last = value;
        speech.events.add(SttPartial(value));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
      case 'e':
        await tester.enterText(find.byType(TextField), value);
        await tester.pump();
      case 'f':
        finalText = value;
    }
  }
  if (steps.last.startsWith('p:')) {
    expect(text.text, expected, reason: 'after the last partial');
  }
  await tester.tap(findTooltip('Stop'));
  await tester.pump();
  speech.events.add(SttFinal(finalText ?? last));
  speech.events.add(const SttStateChanged(SttListenState.done));
  await tester.pump();
  expect(text.text, expected, reason: 'after the final');
  await tester.pumpWidget(const SizedBox.shrink());
}
