import 'dart:convert';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/speech/speaker.dart';
import 'package:buddy/services/speech/cloud/adapters/openai_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// Gemini TTS behind an OpenAI-compatible gateway takes Gemini voice names and
/// answers OpenAI's (`alloy`) or another vendor's voice id with a 400.
class _AudioAdapter implements HttpClientAdapter {
  RequestOptions? request;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    request = options;
    return ResponseBody.fromBytes(const [1, 2, 3, 4], 200);
  }

  @override
  void close({bool force = false}) {}
}

CloudSpeechConfig _config(String apiName) => CloudSpeechConfig(
  baseUrl: 'https://gateway.example',
  apiKey: 'key',
  apiName: apiName,
);

void main() {
  group('OpenAI-compatible route', () {
    test('a Gemini TTS model lists Gemini voices, not OpenAI ones', () async {
      final adapter = OpenAiSpeechAdapter(dio: Dio());
      for (final apiName in [
        'gateway/google/gemini-3.8-flash-tts',
        'gemini-3.8-flash-lite-tts',
      ]) {
        final ids = [
          for (final v in await adapter.listVoices(_config(apiName))) v.voiceId,
        ];
        expect(ids, hasLength(30), reason: apiName);
        expect(ids, containsAll(['Kore', 'Puck', 'Sulafat']), reason: apiName);
        expect(ids, isNot(contains('alloy')), reason: apiName);
      }
      final openAi = [
        for (final v in await adapter.listVoices(_config('tts-1'))) v.voiceId,
      ];
      expect(openAi, contains('alloy'));
      expect(openAi, isNot(contains('Kore')));
    });

    test('with no voice chosen, each model gets a voice it accepts', () async {
      final wire = _AudioAdapter();
      final adapter = OpenAiSpeechAdapter(dio: Dio()..httpClientAdapter = wire);
      final sent = <String, Object?>{};
      for (final apiName in ['gateway/google/gemini-3.8-flash-tts', 'tts-1']) {
        await adapter.synthesize('hello', _config(apiName));
        sent[apiName] = (wire.request!.data as Map)['voice'];
      }
      expect(sent, {
        'gateway/google/gemini-3.8-flash-tts': 'Kore',
        'tts-1': 'alloy',
      });
    });
  });

  group('read-aloud voice', () {
    late AppDatabase db;
    late SettingsRepo settings;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      settings = SettingsRepo(db);
    });
    tearDown(() => db.close());

    Future<String?> voiceOf(String modelId) =>
        SpeechBackendResolver.readAloudVoiceOf(settings, modelId);

    test('is the model\'s pick, else its first imported speaker', () async {
      // Another model's voice never reaches this one.
      await settings.setString('model.eleven.speaker.selected', 'FGY2Wh');
      expect(await voiceOf('gemini'), isNull);

      await settings.setString(
        'model.gemini.speakers',
        jsonEncode([
          for (final id in ['Kore', 'Puck'])
            Speaker(
              name: id,
              voiceId: id,
              gender: SpeakerGender.unspecified,
              description: '',
            ).toJson(),
        ]),
      );
      expect(await voiceOf('gemini'), 'Kore');

      await settings.setString('model.gemini.speaker.selected', 'Puck');
      expect(await voiceOf('gemini'), 'Puck');
    });
  });
}
