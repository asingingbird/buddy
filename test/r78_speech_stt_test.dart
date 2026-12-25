// Round 78 (the seventeenth review's fix round): cloud recognition fixes.
import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/services/speech/cloud/adapters/elevenlabs_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/adapters/openai_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/vad_chunker.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

/// [ms] of a sine of [amplitude] at 200 Hz, 16 kHz PCM16.
Uint8List _tone(int ms, {int amplitude = 12000}) {
  final samples = 16 * ms;
  final data = ByteData(samples * 2);
  for (var i = 0; i < samples; i++) {
    data.setInt16(
      i * 2,
      (math.sin(2 * math.pi * 200 * i / 16000) * amplitude).round(),
      Endian.little,
    );
  }
  return data.buffer.asUint8List();
}

/// A second of near-silent PCM16, as a quiet room reaches the mic.
Uint8List _quietSecond() {
  final data = ByteData(16000 * 2);
  final rnd = math.Random(7);
  for (var i = 0; i < 16000; i++) {
    data.setInt16(i * 2, rnd.nextInt(17) - 8, Endian.little);
  }
  return data.buffer.asUint8List();
}

const _cfg = CloudSpeechConfig(
  baseUrl: '',
  apiKey: 'sk-test',
  apiName: 'whisper-1',
);

void main() {
  group('SPEECH-37', () {
    final refusals = <String, ({int status, Object? body, bool fatal})>{
      '401 key rejected': (status: 401, body: null, fatal: true),
      '402 billing': (status: 402, body: null, fatal: true),
      '403 forbidden': (status: 403, body: null, fatal: true),
      '404 model removed': (status: 404, body: null, fatal: true),
      '429 used-up quota': (
        status: 429,
        body: <String, dynamic>{
          'error': {'type': 'insufficient_quota', 'code': 'insufficient_quota'},
        },
        fatal: true,
      ),
      '429 throttled': (
        status: 429,
        body: <String, dynamic>{
          'error': {'type': 'requests', 'code': 'rate_limit_exceeded'},
        },
        fatal: false,
      ),
      '503 server error': (status: 503, body: null, fatal: false),
    };
    for (final vendor in const ['openai', 'elevenlabs']) {
      for (final MapEntry(key: name, value: refusal) in refusals.entries) {
        // A failure that may pass is sent once more, then ends the
        // dictation as a refusal does (owner, 2026-11-30, SPEECH-53 A).
        test(
          '$vendor, every upload answered $name: '
          '${refusal.fatal ? 'the error arrives while the mic is open' : 'sent once more, then the error arrives while the mic is open'}',
          () async {
            var uploads = 0;
            final dio = Dio()
              ..interceptors.add(
                InterceptorsWrapper(
                  onRequest: (request, handler) {
                    uploads++;
                    handler.reject(
                      DioException(
                        requestOptions: request,
                        type: DioExceptionType.badResponse,
                        response: Response(
                          requestOptions: request,
                          statusCode: refusal.status,
                          data: refusal.body,
                        ),
                      ),
                    );
                  },
                ),
              );
            addTearDown(dio.close);
            final CloudSttAdapter adapter = vendor == 'openai'
                ? OpenAiSpeechAdapter(dio: dio)
                : ElevenLabsSpeechAdapter(dio: dio);
            final mic = StreamController<Uint8List>();
            final events = <SttEvent>[];
            final done = Completer<void>();
            adapter
                .transcribe(mic.stream, _cfg)
                .listen(events.add, onDone: done.complete);
            // Two sentences with pauses; the mic stays open.
            for (var i = 0; i < 2; i++) {
              mic.add(_tone(2000));
              mic.add(_quietSecond());
              mic.add(_quietSecond());
            }
            for (var i = 0; i < 150 && !done.isCompleted; i++) {
              await Future<void>.delayed(const Duration(milliseconds: 20));
            }
            expect(done.isCompleted, isTrue, reason: 'still listening');
            expect(uploads, refusal.fatal ? 1 : 2);
            final error = events.whereType<SttError>().single;
            expect(error.permanent, isTrue);
            expect(error.cause, isA<DioException>());
            expect(events.last, isA<SttStateChanged>());
            await mic.close();
            await done.future.timeout(const Duration(seconds: 3));
            expect(events.whereType<SttError>().single.permanent, isTrue);
          },
        );
      }
    }

    test(
      'a refusal after text came back stops with that text and the error',
      () async {
        var uploads = 0;
        final dio = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (request, handler) {
                uploads++;
                if (uploads == 1) {
                  handler.resolve(
                    Response(
                      requestOptions: request,
                      statusCode: 200,
                      data: <String, dynamic>{'text': 'I went hiking'},
                    ),
                  );
                  return;
                }
                handler.reject(
                  DioException(
                    requestOptions: request,
                    type: DioExceptionType.badResponse,
                    response: Response(
                      requestOptions: request,
                      statusCode: 401,
                    ),
                  ),
                );
              },
            ),
          );
        addTearDown(dio.close);
        final mic = StreamController<Uint8List>();
        final eventsFuture = OpenAiSpeechAdapter(
          dio: dio,
        ).transcribe(mic.stream, _cfg).toList();
        for (var i = 0; i < 3; i++) {
          mic.add(_tone(2000));
          mic.add(_quietSecond());
          mic.add(_quietSecond());
        }
        await mic.close();
        final events = await eventsFuture;
        expect(uploads, 2);
        expect(events.whereType<SttFinal>().single.text, 'I went hiking');
        expect(events.whereType<SttError>().single.permanent, isTrue);
      },
    );
  });

  group('SPEECH-38 line 5', () {
    test('the upload chunker measures a loud frame\'s exact RMS', () {
      for (final amplitude in const [100, 1000, 6000, 10000, 20000, 32000]) {
        // 20 ms (one frame), a whole number of 200 Hz periods.
        final frame = _tone(20, amplitude: amplitude);
        final view = ByteData.sublistView(frame);
        var sum = 0.0;
        for (var i = 0; i < frame.length ~/ 2; i++) {
          final s = view.getInt16(i * 2, Endian.little);
          sum += s * s;
        }
        final exact = math.sqrt(sum / (frame.length ~/ 2));
        expect(
          VadChunker.rms(frame),
          closeTo(exact, exact * 1e-9),
          reason: 'amplitude $amplitude',
        );
      }
      expect(VadChunker.rms(Uint8List(640)), 0);
    });
  });
}
