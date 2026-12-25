import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:flutter_test/flutter_test.dart';

/// Guards the resolver's on-device vs cloud classification. The regression this
/// prevents: a bare catalog id or a `local/<id>` ref (both ON-DEVICE) must
/// never be treated as a cloud `providerId/modelId` ref — otherwise dictation /
/// read-aloud silently break when cloud support is present.
void main() {
  group('parseCloudRef classification', () {
    test('null / empty → not cloud (on-device fallthrough)', () {
      expect(SpeechBackendResolver.parseCloudRef(null), isNull);
      expect(SpeechBackendResolver.parseCloudRef(''), isNull);
    });

    test('bare catalog id → not cloud', () {
      expect(
        SpeechBackendResolver.parseCloudRef('sherpa-kokoro-multi-lang-v1_0'),
        isNull,
      );
    });

    test('local/<id> is not cloud', () {
      expect(
        SpeechBackendResolver.parseCloudRef(
          'local/sherpa-kokoro-multi-lang-v1_0',
        ),
        isNull,
      );
    });

    test('providerId/modelId with a real provider → cloud', () {
      final ref = SpeechBackendResolver.parseCloudRef('openai-1/whisper-1');
      expect(ref, isNotNull);
      expect(ref!.providerId, 'openai-1');
      expect(ref.modelId, 'whisper-1');
    });

    test('trailing slash / empty model id → not cloud', () {
      expect(SpeechBackendResolver.parseCloudRef('openai-1/'), isNull);
    });

    test('nested model id keeps everything after the first slash', () {
      final ref = SpeechBackendResolver.parseCloudRef(
        'prov/eleven_multilingual/v2',
      );
      expect(ref, isNotNull);
      expect(ref!.providerId, 'prov');
      expect(ref.modelId, 'eleven_multilingual/v2');
    });
  });
}
