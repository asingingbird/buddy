import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/mirror/mirror_manifest.dart';
import 'package:buddy/services/models/mirror/mirror_resolver.dart';
import 'package:buddy/services/models/model_install_failure.dart';
import 'package:buddy/services/speech/cloud/adapters/elevenlabs_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/adapters/openai_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/tts_segmenter.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List tone(int ms) {
  final data = ByteData(ms * 16 * 2);
  for (var i = 0; i < ms * 16; i++) {
    data.setInt16(
      i * 2,
      (math.sin(i * 2 * math.pi * 200 / 16000) * (i % 4800 < 3200 ? 12000 : 8))
          .round(),
      Endian.little,
    );
  }
  return data.buffer.asUint8List();
}

const cfg = CloudSpeechConfig(
  baseUrl: '',
  apiKey: 'test',
  apiName: 'whisper-1',
);
void main() {
  for (final vendor in ['openai', 'elevenlabs']) {
    CloudSttAdapter adapter(Dio dio) => vendor == 'openai'
        ? OpenAiSpeechAdapter(dio: dio)
        : ElevenLabsSpeechAdapter(dio: dio);
    test(
      'SPEECH-38.1 $vendor ten minutes plus a chunk keeps exactly ten minutes',
      () async {
        var uploads = 0;
        var uploadedPcmBytes = 0;
        final dio = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (r, h) {
                uploads++;
                uploadedPcmBytes +=
                    (r.data as FormData).files.single.value.length - 44;
                h.resolve(
                  Response(
                    requestOptions: r,
                    statusCode: 200,
                    data: {'text': 'Chunk $uploads.'},
                  ),
                );
              },
            ),
          );
        addTearDown(dio.close);
        final speech = tone(8000);
        final silence = Uint8List(64000);
        Stream<Uint8List> pcm() async* {
          for (var i = 0; i < 77; i++) {
            yield speech;
            yield silence;
          }
        }

        final events = await adapter(dio).transcribe(pcm(), cfg).toList();
        expect(
          events.whereType<SttFinal>().single.pcm16k!.length,
          16000 * 2 * 600,
        );
        expect(uploadedPcmBytes, 16000 * 2 * 600);
        expect(uploads, lessThan(77));
      },
    );
    test('SPEECH-38.1 $vendor retains twelve eight-second sentences', () async {
      var uploads = 0;
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (r, h) {
              uploads++;
              h.resolve(
                Response(
                  requestOptions: r,
                  statusCode: 200,
                  data: {'text': 'Sentence $uploads.'},
                ),
              );
            },
          ),
        );
      addTearDown(dio.close);
      final speech = tone(8000);
      final silence = Uint8List(32000);
      Stream<Uint8List> pcm() async* {
        for (var i = 0; i < 12; i++) {
          yield speech;
          yield silence;
          yield silence;
        }
      }

      final events = await adapter(dio).transcribe(pcm(), cfg).toList();
      expect(uploads, 12);
      expect(
        events.whereType<SttFinal>().single.text,
        contains('Sentence 12.'),
      );
    });
    test(
      'SPEECH-38.12 B $vendor final then permanent error while mic open',
      () async {
        var uploads = 0;
        final dio = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (r, h) {
                uploads++;
                if (uploads == 1) {
                  h.resolve(
                    Response(
                      requestOptions: r,
                      statusCode: 200,
                      data: {'text': 'Heard words.'},
                    ),
                  );
                } else {
                  h.reject(
                    DioException(
                      requestOptions: r,
                      type: DioExceptionType.badResponse,
                      response: Response(requestOptions: r, statusCode: 401),
                    ),
                  );
                }
              },
            ),
          );
        addTearDown(dio.close);
        final mic = StreamController<Uint8List>();
        addTearDown(() async {
          if (!mic.isClosed) await mic.close();
        });
        final future = adapter(dio).transcribe(mic.stream, cfg).toList();
        for (var i = 0; i < 2; i++) {
          mic.add(tone(2000));
          mic.add(Uint8List(64000));
        }
        final events = await future.timeout(const Duration(seconds: 3));
        final finalIndex = events.indexWhere((e) => e is SttFinal);
        expect(
          events[finalIndex],
          isA<SttFinal>()
              .having((e) => e.text, 'text', 'Heard words.')
              .having(
                (e) => e.terminalErrorFollows,
                'terminalErrorFollows',
                true,
              ),
        );
        expect(
          events[finalIndex + 1],
          isA<SttError>().having((e) => e.permanent, 'permanent', true),
        );
        expect(
          events.last,
          isA<SttStateChanged>().having(
            (e) => e.state,
            'state',
            SttListenState.done,
          ),
        );
        expect(mic.isClosed, isFalse);
      },
    );
  }
  test('SPEECH-38.3 preserves operators and separates identifiers', () {
    expect(sanitizeForSpeech('12 * 4'), '12 × 4');
    expect(sanitizeForSpeech('3*4*5'), '3 × 4 × 5');
    expect(sanitizeForSpeech('x_1'), 'x 1');
    expect(segmentForSpeech('12 * 4', language: 'en'), ['12 times 4']);
    expect(segmentForSpeech('12 * 4', language: 'zh'), ['12 × 4']);
    expect(
      sanitizeForSpeech('file_name and **bold** and _italic_ and ~~old~~'),
      'file name and bold and italic and old',
    );
    expect(sanitizeForSpeech('a*b'), 'a*b');
  });
  test('SPEECH-38.6 catalog sizes equal all manifest files', () {
    for (final model in SpeechModelCatalog.all) {
      final artifact = mirroredArtifactFor(model.id)!;
      expect(
        model.sizeBytes,
        artifact.files.fold<int>(0, (n, f) => n + f.sizeBytes),
        reason: model.id,
      );
    }
  });
  test('SPEECH-38.7-8 both bundled licenses are FunASR v1.1', () {
    for (final path in [
      'assets/licenses/model-sensevoice-LICENSE.txt',
      'tool/model_mirror/licenses/sensevoice/LICENSE',
    ]) {
      expect(File(path).readAsStringSync(), contains('Version: 1.1'));
    }
  });
  test(
    'SPEECH-38.9 storage and checksum errors are localized without paths',
    () async {
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      for (final code in [28, 122]) {
        expect(
          describeError(
            l10n,
            ModelInstallFailure(
              FileSystemException('private', '/private', OSError('', code)),
              operatingSystem: 'linux',
            ),
            context: ErrorContext.tool,
          ),
          'Not enough storage space. Free some space and try again.',
        );
      }
      for (final code in [13, 30, 1]) {
        expect(
          describeError(
            l10n,
            ModelInstallFailure(
              FileSystemException('private', '/private', OSError('', code)),
              operatingSystem: 'linux',
            ),
            context: ErrorContext.tool,
          ),
          "Buddy can't write to its storage folder.",
        );
      }
      final dir = Directory.systemTemp.createTempSync('checksum-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/private')..writeAsStringSync('bad');
      Object? failure;
      try {
        await verifyDownload(
          file: file,
          resolved: const ResolvedDownload(
            urls: ['https://test'],
            expectedBytes: 3,
            sha256: 'wrong',
          ),
        );
      } catch (e) {
        failure = e;
      }
      // The toast's short text; Notifications keeps where to choose
      // another mirror (owner, 2026-12-01, BD-SPEECH-57.1 C).
      final notice = describeErrorNotice(
        l10n,
        failure,
        context: ErrorContext.tool,
      );
      expect(notice.summary, 'The download was damaged. Try again.');
      expect(
        notice.message,
        'The download was damaged. Try again, or choose another mirror in '
        'Settings → General → Model downloads.',
      );
    },
  );
}
