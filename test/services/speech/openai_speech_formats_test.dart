import 'dart:typed_data';

import 'package:buddy/services/speech/cloud/adapters/openai_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/pcm_wav.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

class _AudioAdapter implements HttpClientAdapter {
  _AudioAdapter(this.audio);
  final List<int> audio;
  RequestOptions? request;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    request = options;
    return ResponseBody.fromBytes(audio, 200);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test(
    'AAC synthesis retains encoded bytes and advertises audio/aac',
    () async {
      final wire = _AudioAdapter([0xff, 0xf1, 1, 2]);
      final adapter = OpenAiSpeechAdapter(dio: Dio()..httpClientAdapter = wire);
      final clip = await adapter.synthesize(
        'hello',
        const CloudSpeechConfig(
          baseUrl: 'https://speech.example/v1',
          apiKey: 'key',
          apiName: 'tts-1',
          format: 'aac',
        ),
      );
      expect((wire.request!.data as Map)['response_format'], 'aac');
      expect(clip.mime, 'audio/aac');
      expect(clip.bytes, wire.audio);
    },
  );

  test(
    'raw OpenAI PCM is wrapped as mono 24kHz PCM16 WAV for clip playback',
    () async {
      final wire = _AudioAdapter([0, 0, 0xff, 0x7f, 0, 0x80]);
      final adapter = OpenAiSpeechAdapter(dio: Dio()..httpClientAdapter = wire);
      final clip = await adapter.synthesize(
        'hello',
        const CloudSpeechConfig(
          baseUrl: 'https://speech.example/v1',
          apiKey: 'key',
          apiName: 'tts-1',
          format: 'pcm',
        ),
      );
      expect((wire.request!.data as Map)['response_format'], 'pcm');
      expect(clip.mime, 'audio/wav');
      expect(String.fromCharCodes(clip.bytes.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(clip.bytes.sublist(8, 12)), 'WAVE');
      final header = ByteData.sublistView(clip.bytes);
      expect(header.getUint16(20, Endian.little), 1);
      expect(header.getUint16(22, Endian.little), 1);
      expect(header.getUint32(24, Endian.little), 24000);
      expect(header.getUint16(34, Endian.little), 16);
      expect(header.getUint32(40, Endian.little), wire.audio.length);
      expect(clip.bytes.sublist(44), wire.audio);
    },
  );

  test(
    'a `pcm` response that is already a WAV file is not wrapped again',
    () async {
      // LiteLLM → Gemini TTS answers `pcm` with Gemini's own WAV (audio, then a
      // C2PA chunk); a second header would play all of it as raw samples.
      final wav = BytesBuilder()
        ..add(encodeWavFromPcm16(Uint8List.fromList([1, 0, 2, 0]), 24000))
        ..add('C2PA'.codeUnits)
        ..add([2, 0, 0, 0, 9, 9]);
      final riff = wav.toBytes();
      ByteData.sublistView(riff).setUint32(4, riff.length - 8, Endian.little);
      final wire = _AudioAdapter(riff);
      final adapter = OpenAiSpeechAdapter(dio: Dio()..httpClientAdapter = wire);
      final clip = await adapter.synthesize(
        'hello',
        const CloudSpeechConfig(
          baseUrl: 'https://speech.example/v1',
          apiKey: 'key',
          apiName: 'gateway/google/gemini-3.8-flash-tts',
          format: 'pcm',
        ),
      );
      expect(clip.mime, 'audio/wav');
      expect(clip.bytes, riff);
    },
  );
}
