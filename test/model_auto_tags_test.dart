import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/services/models/model_auto_tags.dart';
import 'package:flutter_test/flutter_test.dart';

Model _model(
  String id,
  ModelKind kind, {
  String providerId = 'cloud',
  List<String> tagIds = const [],
}) => Model(
  id: id,
  providerId: providerId,
  apiName: id,
  displayName: id,
  kind: kind,
  tagIds: tagIds,
);

void main() {
  test('an on-device model is Local, with its kind and STT mode', () {
    // SenseVoice is a batch (non-streaming) catalog model.
    expect(
      withAutoTags(
        _model(
          'sherpa-sensevoice-int8',
          ModelKind.stt,
          providerId: kLocalProviderId,
        ),
      ).tagIds,
      [kLocalTagId, kSttTagId, kBatchTagId],
    );
    expect(
      withAutoTags(
        _model('kokoro', ModelKind.tts, providerId: kLocalProviderId),
      ).tagIds,
      [kLocalTagId, kTtsTagId],
    );
  });

  test('a cloud STT model gets Live and Batch from its vendor mode', () {
    expect(
      withAutoTags(
        _model('nova', ModelKind.stt, tagIds: ['mode:batch+streaming']),
      ).tagIds,
      [kSttTagId, kLiveTagId, kBatchTagId, 'mode:batch+streaming'],
    );
    // No mode reported: neither Live nor Batch.
    expect(withAutoTags(_model('whisper', ModelKind.stt)).tagIds, [kSttTagId]);
  });

  test('voice tags that no longer apply are dropped, raw tags kept', () {
    final tts = withAutoTags(
      _model(
        'aura',
        ModelKind.tts,
        tagIds: [
          'vseed_multilingual',
          kSttTagId,
          kLiveTagId,
          'voice:asteria',
          'lang:en',
        ],
      ),
    );
    expect(tts.tagIds, [kTtsTagId, 'voice:asteria', 'lang:en']);
  });

  test('language models are left alone', () {
    final chat = _model('gpt', ModelKind.chat, tagIds: [kLocalTagId, 'seed_x']);
    expect(withAutoTags(chat), same(chat));
  });

  test('a model that already has its tags is returned as is', () {
    final tts = _model('aura', ModelKind.tts, tagIds: [kTtsTagId]);
    expect(withAutoTags(tts), same(tts));
  });
}
