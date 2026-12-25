// SPEECH-53 A (the owner, 2026-11-30): a cloud batch dictation phrase whose
// upload fails in a way that may pass (a 503, a throttle, a time-out, a
// dropped connection) is uploaded once more after a short wait, its audio
// still in hand. If it fails again, the dictation ends the way a refusal
// does (SPEECH-38.12 B): the words heard so far, then dictation's usual
// error for the cause. Before, the phrase was dropped and the dictation
// ended with the other phrases' words and no error.
import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/speech/cloud/adapters/elevenlabs_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/adapters/openai_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

/// [ms] of a sine at 200 Hz, 16 kHz PCM16: a phrase the chunker uploads.
Uint8List _tone(int ms) {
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

/// A second of near-silent PCM16: the pause that ends a phrase.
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

const _phrases = [
  'Take the bus to the square.',
  'Do not take the ferry.',
  'The museum opens at ten.',
];

DioException _failure(RequestOptions request, String kind) => switch (kind) {
  '503' => DioException(
    requestOptions: request,
    type: DioExceptionType.badResponse,
    response: Response(requestOptions: request, statusCode: 503),
  ),
  'time-out' => DioException(
    requestOptions: request,
    type: DioExceptionType.receiveTimeout,
  ),
  _ => DioException(
    requestOptions: request,
    type: DioExceptionType.connectionError,
  ),
};

/// A dio whose uploads answer the phrases in order, except that upload
/// numbers in [failing] fail with [kind].
(Dio, List<int>) _server(Set<int> failing, String kind) {
  final uploads = <int>[];
  var phrase = 0;
  final dio = Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          final n = uploads.length + 1;
          uploads.add(phrase);
          if (failing.contains(n)) {
            handler.reject(_failure(request, kind));
            return;
          }
          handler.resolve(
            Response(
              requestOptions: request,
              statusCode: 200,
              data: <String, dynamic>{'text': _phrases[phrase++]},
            ),
          );
        },
      ),
    );
  return (dio, uploads);
}

CloudSttAdapter _adapter(String vendor, Dio dio) => vendor == 'openai'
    ? OpenAiSpeechAdapter(dio: dio)
    : ElevenLabsSpeechAdapter(dio: dio);

Future<List<SttEvent>> _dictate(CloudSttAdapter adapter) async {
  final mic = StreamController<Uint8List>();
  final events = adapter.transcribe(mic.stream, _cfg).toList();
  for (var i = 0; i < _phrases.length; i++) {
    mic.add(_tone(2000));
    mic.add(_quietSecond());
    mic.add(_quietSecond());
  }
  await mic.close();
  return events.timeout(const Duration(seconds: 10));
}

void main() {
  for (final vendor in const ['openai', 'elevenlabs']) {
    for (final kind in const ['503', 'time-out', 'dropped connection']) {
      test('$vendor: a $kind on a phrase is uploaded once more and the '
          'phrase is kept', () async {
        final (dio, uploads) = _server({2}, kind);
        addTearDown(dio.close);

        final events = await _dictate(_adapter(vendor, dio));

        // The second phrase was sent twice, the others once.
        expect(uploads, [0, 1, 1, 2]);
        expect(events.whereType<SttError>(), isEmpty);
        final last = events.whereType<SttFinal>().single;
        expect(last.text, _phrases.join(' '));
        expect(last.terminalErrorFollows, isFalse);
      });
    }

    test('$vendor: a phrase that fails twice ends the dictation with the '
        'words heard and the error', () async {
      final (dio, uploads) = _server({2, 3}, '503');
      addTearDown(dio.close);

      final events = await _dictate(_adapter(vendor, dio));

      // Ended at the second failure: the third phrase was never sent.
      expect(uploads, [0, 1, 1]);
      final finals = events.whereType<SttFinal>().toList();
      expect(finals.single.text, _phrases.first);
      expect(finals.single.terminalErrorFollows, isTrue);
      final error = events.whereType<SttError>().single;
      expect(error.permanent, isTrue);
      expect(
        (error.cause as DioException?)?.response?.statusCode,
        503,
        reason: 'the cause names the server error',
      );
      expect(
        events.indexOf(finals.single),
        lessThan(events.indexOf(error)),
        reason: 'the heard words land before the error',
      );
      expect(events.last, isA<SttStateChanged>());
    });

    test('$vendor: a phrase that fails twice before any word ends the '
        'dictation with the error', () async {
      final (dio, uploads) = _server({1, 2}, 'time-out');
      addTearDown(dio.close);

      final events = await _dictate(_adapter(vendor, dio));

      expect(uploads, [0, 0]);
      expect(events.whereType<SttFinal>(), isEmpty);
      final error = events.whereType<SttError>().single;
      expect(error.permanent, isTrue);
      expect(
        (error.cause as DioException?)?.type,
        DioExceptionType.receiveTimeout,
      );
    });

    test('$vendor: a refusal is not uploaded again', () async {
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
                  response: Response(requestOptions: request, statusCode: 401),
                ),
              );
            },
          ),
        );
      addTearDown(dio.close);

      final events = await _dictate(_adapter(vendor, dio));

      expect(uploads, 1);
      expect(events.whereType<SttError>().single.permanent, isTrue);
    });
  }

  test('the error shown is dictation\'s usual one for the cause (en, zh)', () {
    final request = RequestOptions();
    for (final (l10n, http503, timeout) in [
      (
        AppLocalizationsEn(),
        'The server returned an error (HTTP 503). Try again later.',
        'Request timed out. Please try again.',
      ),
      (AppLocalizationsZh(), '服务器返回了错误（HTTP 503）。请稍后重试。', '请求超时，请重试。'),
    ]) {
      expect(
        describeError(
          l10n,
          _failure(request, '503'),
          context: ErrorContext.tool,
        ),
        http503,
      );
      expect(
        describeError(
          l10n,
          _failure(request, 'time-out'),
          context: ErrorContext.tool,
        ),
        timeout,
      );
    }
  });

  group('the one more request', () {
    DioException throttled(String? retryAfter) {
      final request = RequestOptions();
      return DioException(
        requestOptions: request,
        type: DioExceptionType.badResponse,
        response: Response(
          requestOptions: request,
          statusCode: 429,
          headers: Headers.fromMap({
            if (retryAfter != null) 'retry-after': [retryAfter],
          }),
        ),
      );
    }

    /// When the second request went, after the first failed with [error].
    Duration? secondAfter(Object error) {
      Duration? at;
      fakeAsync((async) {
        var calls = 0;
        unawaited(
          sendSpeechRequestOnceMore<int>(() async {
            if (++calls == 1) throw error;
            at = async.elapsed;
            return 1;
          }).catchError((Object _) => 0),
        );
        async.elapse(const Duration(seconds: 30));
      });
      return at;
    }

    test('waits a short pause, or a 429\'s Retry-After up to 5 s', () {
      expect(secondAfter(StateError('blip')), kSpeechRetryPause);
      expect(secondAfter(throttled(null)), kSpeechRetryPause);
      expect(secondAfter(throttled('2')), const Duration(seconds: 2));
      expect(secondAfter(throttled('120')), const Duration(seconds: 5));
    });

    test('a Stop during the wait sends nothing more', () async {
      final cancel = CancelSignal();
      var calls = 0;
      final result = sendSpeechRequestOnceMore<int>(() async {
        calls++;
        throw StateError('blip');
      }, cancel: cancel);
      final failed = expectLater(result, throwsStateError);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      cancel.cancel();
      await failed;
      expect(calls, 1);
      await Future<void>.delayed(kSpeechRetryPause);
      expect(calls, 1, reason: 'nothing was sent when the wait would end');
    });
  });
}
