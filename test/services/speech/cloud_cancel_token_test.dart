import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/services/speech/cloud/adapters/deepgram_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/adapters/elevenlabs_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/adapters/openai_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

/// Records the request and the cancel handle dio hands the transport. A null
/// [cancelFuture] at fetch time means NO CancelToken was threaded — the
/// request cannot be aborted mid-flight, so a user stop still pays (and waits
/// for) the full provider round-trip.
class _CaptureAdapter implements HttpClientAdapter {
  RequestOptions? request;
  Future<void>? cancelFuture;

  /// While non-null, the response parks on it — an in-flight upload/download.
  Completer<ResponseBody>? gate;

  /// Response served when not gated.
  ResponseBody Function()? respond;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    request = options;
    this.cancelFuture = cancelFuture;
    // Drain the outgoing body so a multipart upload completes its send side.
    await requestStream?.drain<void>();
    final g = gate;
    if (g != null) return g.future;
    return respond?.call() ??
        ResponseBody.fromString(
          '{}',
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
  }

  @override
  void close({bool force = false}) {}
}

CloudSpeechConfig cfg() => const CloudSpeechConfig(
  baseUrl: 'https://api.example/v1',
  apiKey: 'secret',
  apiName: 'model-1',
  voice: 'voice-1',
);

/// One loud second of 16 kHz PCM16: the VAD chunker sees speech, and closing
/// the stream flushes it as exactly one upload.
Uint8List loudPcm() {
  final pcm = Uint8List(16000 * 2);
  final view = ByteData.sublistView(pcm);
  for (var i = 0; i < 16000; i++) {
    view.setInt16(i * 2, i.isEven ? 3000 : -3000, Endian.little);
  }
  return pcm;
}

void main() {
  group('TTS synthesize threads a live CancelToken', () {
    for (final make in <String, CloudTtsAdapter Function(Dio)>{
      'openai': (dio) => OpenAiSpeechAdapter(dio: dio),
      'deepgram': (dio) => DeepgramSpeechAdapter(dio: dio),
      'elevenlabs': (dio) => ElevenLabsSpeechAdapter(dio: dio),
    }.entries) {
      test(
        '${make.key}: the token is passed and tied to the CancelSignal',
        () async {
          final capture = _CaptureAdapter()
            ..respond = () =>
                ResponseBody.fromBytes(Uint8List.fromList([1, 2, 3]), 200);
          final adapter = make.value(Dio()..httpClientAdapter = capture);
          final cancel = CancelSignal();

          await adapter.synthesize('hello', cfg(), cancel: cancel);

          expect(
            capture.cancelFuture,
            isNotNull,
            reason:
                '${make.key}: no CancelToken — a stop cannot abort the '
                'in-flight download',
          );

          // And it is the SIGNAL's token: cancelling the signal trips it.
          final captured = capture.cancelFuture!;
          var fired = false;
          unawaited(captured.then((_) => fired = true));
          cancel.cancel();
          await pumpEventQueue();
          expect(fired, isTrue);
        },
      );

      test(
        '${make.key}: an already-cancelled signal aborts before dispatch',
        () async {
          final capture = _CaptureAdapter();
          final adapter = make.value(Dio()..httpClientAdapter = capture);
          final cancel = CancelSignal()..cancel();

          await expectLater(
            adapter.synthesize('hello', cfg(), cancel: cancel),
            throwsA(
              isA<DioException>().having(
                (e) => e.type,
                'type',
                DioExceptionType.cancel,
              ),
            ),
            reason:
                '${make.key}: a cancelled call must never reach the wire — '
                'the provider would still bill it',
          );
          expect(capture.request, isNull);
        },
      );

      test('${make.key}: cancelling mid-flight rejects the request', () async {
        final capture = _CaptureAdapter()..gate = Completer<ResponseBody>();
        final adapter = make.value(Dio()..httpClientAdapter = capture);
        final cancel = CancelSignal();

        final pending = adapter.synthesize('hello', cfg(), cancel: cancel);
        await pumpEventQueue();
        expect(capture.request, isNotNull, reason: 'request is in flight');

        cancel.cancel();
        await expectLater(
          pending,
          throwsA(
            isA<DioException>().having(
              (e) => e.type,
              'type',
              DioExceptionType.cancel,
            ),
          ),
        );
      });
    }
  });

  group('STT upload threads a live CancelToken', () {
    test('openai: the utterance upload is aborted by the signal', () async {
      final capture = _CaptureAdapter()..gate = Completer<ResponseBody>();
      final adapter = OpenAiSpeechAdapter(
        dio: Dio()..httpClientAdapter = capture,
      );
      final cancel = CancelSignal();

      final events = <SttEvent>[];
      final done = Completer<void>();
      adapter
          .transcribe(Stream.value(loudPcm()), cfg(), cancel: cancel)
          .listen(events.add, onDone: done.complete);

      // Wait until the upload is actually in flight (parked on the gate).
      while (capture.request == null) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(
        capture.cancelFuture,
        isNotNull,
        reason: 'openai STT: no CancelToken — a stop cannot abort the upload',
      );

      cancel.cancel();
      await done.future.timeout(const Duration(seconds: 5));
      expect(
        events.whereType<SttFinal>(),
        isEmpty,
        reason: 'a cancelled utterance must not produce a transcript',
      );
    });

    test('elevenlabs: the utterance upload is aborted by the signal', () async {
      final capture = _CaptureAdapter()..gate = Completer<ResponseBody>();
      final adapter = ElevenLabsSpeechAdapter(
        dio: Dio()..httpClientAdapter = capture,
      );
      final cancel = CancelSignal();

      final events = <SttEvent>[];
      final done = Completer<void>();
      adapter
          .transcribe(Stream.value(loudPcm()), cfg(), cancel: cancel)
          .listen(events.add, onDone: done.complete);

      while (capture.request == null) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(
        capture.cancelFuture,
        isNotNull,
        reason:
            'elevenlabs STT: no CancelToken — a stop cannot abort the upload',
      );

      cancel.cancel();
      await done.future.timeout(const Duration(seconds: 5));
      expect(events.whereType<SttFinal>(), isEmpty);
    });
  });
}
