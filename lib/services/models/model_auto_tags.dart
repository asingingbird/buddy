import '../../domain/entities/provider.dart';
import '../../domain/llm/llm_enums.dart';
import '../speech/models/speech_model_catalog.dart';

/// [m] with the tags it gets automatically, which the user never assigns:
///
/// * **Local** on every on-device model;
/// * **STT** or **TTS** by kind on every voice model;
/// * **Live** and **Batch** on an STT model, by the modes it supports: an
///   on-device model by whether it streams, a cloud model by the vendor's
///   `mode:` tag (none when the vendor didn't say).
///
/// A voice model's tags are exactly these: a stored voice tag that no longer
/// applies is dropped. Raw tags (`mode:`, `lang:`, `voice:`, `vad:` …) are
/// kept. Language models are returned unchanged. Returns [m] itself when
/// nothing changes.
Model withAutoTags(Model m) {
  final voice = isVoiceModelKind(m.kind);
  if (!voice && !m.isLocal) return m;
  final auto = <String>[
    if (m.isLocal) kLocalTagId,
    ...switch (m.kind) {
      ModelKind.stt => [kSttTagId, ..._sttModeTags(m)],
      ModelKind.tts => [kTtsTagId],
      _ => const <String>[],
    },
  ];
  final kept = [
    for (final id in m.tagIds)
      if (!id.startsWith(kVoiceTagIdPrefix) && !auto.contains(id)) id,
  ];
  final tagIds = [...auto, ...kept];
  if (tagIds.length == m.tagIds.length && tagIds.every(m.tagIds.contains)) {
    return m;
  }
  return m.copyWith(tagIds: tagIds);
}

/// STT and TTS models: the ones that carry the voice tag vocabulary instead of
/// the language-model one.
bool isVoiceModelKind(ModelKind kind) =>
    kind == ModelKind.stt || kind == ModelKind.tts;

List<String> _sttModeTags(Model m) {
  if (m.isLocal) {
    final streaming = SpeechModelCatalog.byId(m.id)?.streaming;
    if (streaming == null) return const [];
    return [streaming ? kLiveTagId : kBatchTagId];
  }
  final mode = m.tagIds.firstWhere(
    (t) => t.startsWith('mode:'),
    orElse: () => '',
  );
  return [
    if (mode.contains('streaming')) kLiveTagId,
    if (mode.contains('batch')) kBatchTagId,
  ];
}
