import 'dart:math' as math;
import 'dart:typed_data';

import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/services/speech/cloud/adapters/elevenlabs_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/adapters/openai_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

/// A second of near-silent 16 kHz PCM16, as a quiet room reaches the mic.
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
  // CALL-36 line 4: a Call listening turn with a batch cloud recognizer
  // uploaded every 30 s of silence, and after 60 s of it dropped all later
  // audio, so the learner who spoke after a quiet minute wasn't heard.
  for (final vendor in const ['openai', 'elevenlabs']) {
    test('AndChk19Call C1 ($vendor): a quiet minute and a half uploads '
        'nothing, and the speech after it is uploaded and heard', () async {
      final uploads = <int>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (request, handler) {
              final file = (request.data as FormData).files.single.value;
              uploads.add(file.length);
              handler.resolve(
                Response(
                  requestOptions: request,
                  statusCode: 200,
                  data: <String, dynamic>{'text': 'I went hiking'},
                ),
              );
            },
          ),
        );
      addTearDown(dio.close);
      final CloudSttAdapter adapter = vendor == 'openai'
          ? OpenAiSpeechAdapter(dio: dio)
          : ElevenLabsSpeechAdapter(dio: dio);
      final pcm = Stream<Uint8List>.fromIterable([
        for (var i = 0; i < 90; i++) _quietSecond(),
        _speech(2500),
        _quietSecond(),
      ]);
      final events = await adapter
          .transcribe(
            pcm,
            const CloudSpeechConfig(
              baseUrl: '',
              apiKey: 'sk-test',
              apiName: 'whisper-1',
            ),
          )
          .toList();
      expect(
        uploads,
        hasLength(1),
        reason: 'only the chunk with speech is a request',
      );
      // A WAV of at most the lead-in, the speech and the cut's pause.
      expect(uploads.single, lessThan(44 + 32 * (500 + 2500 + 1000)));
      final finals = events.whereType<SttFinal>().toList();
      expect(finals.single.text, 'I went hiking');
    });
  }
}
