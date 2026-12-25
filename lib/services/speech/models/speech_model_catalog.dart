import '../../../domain/llm/llm_enums.dart';
import '../../../domain/speech/speech_model.dart';
import '../../../features/call/call_voices.dart';

/// The static, curated catalog of downloadable on-device speech models
/// (sherpa-onnx). Bundled as a Dart const list (no server); can move to remote
/// JSON later. Every model here is a FREE, open download — no key, no account,
/// no per-use cost (the availability-first baseline).
///
/// URLs + sizes + layouts verified from k2-fsa/sherpa-onnx GitHub releases
/// (`asr-models` / `tts-models` tags), 2026-07. Sizes are the archive bytes.
///
/// The extracted directory name (the archive's top-level folder) is what
/// `SpeechModelManager` records as the model's local dir; the sherpa backends
/// then point their recognizer/tts config at the files inside it.
abstract final class SpeechModelCatalog {
  /// Add an entry when a published model is replaced.
  static const Map<String, String> retired = {};

  // NOT `const`: [_kokoroEn] derives its `voices` list at load time from
  // `call_voices.dart`'s canonical data (see [_kokoroEn]'s doc comment), which
  // a compile-time const list cannot express. Still built exactly once
  // (`static final`), so every reader shares the same immutable list.
  static final List<SpeechModel> all = [
    _senseVoice,
    _qwen3Asr,
    _qwen3Asr17b,
    _kokoroEn,
  ];

  static List<SpeechModel> ofKind(ModelKind kind) =>
      all.where((m) => m.kind == kind).toList();

  static SpeechModel? byId(String id) {
    for (final m in all) {
      if (m.id == id) return m;
    }
    return null;
  }

  // ---- STT ----

  /// Default dictation STT: multilingual, batch, auto-detect. int8 (~163 MB)
  /// rather than the ~1 GB float32 archive — plenty accurate for dictation.
  static const _senseVoice = SpeechModel(
    id: 'sherpa-sensevoice-int8',
    kind: ModelKind.stt,
    family: 'senseVoice',
    displayName: 'SenseVoice',
    summary: 'Fast dictation in 5 languages; detects which one you speak',
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2',
    sizeBytes: 163002883,
    streaming: false,
    strengths: [
      '5 languages + automatic detection',
      'Very fast: about 70 ms for 10 s of audio, 15× faster than Whisper-Large',
      'Better than Whisper on Chinese and Cantonese',
    ],
    limitations: [
      'Push-to-talk only (no live streaming captions)',
      'Five languages only; for others use Qwen3 ASR or a cloud model',
    ],
    languages: ['English', 'Mandarin', 'Cantonese', 'Japanese', 'Korean'],
    notes: 'Recommended default for voice input.',
  );

  /// Higher-accuracy dictation: Qwen3-ASR-0.6B (LLM-based). Better than
  /// SenseVoice on en+zh code-switching, accents, and punctuation, at the cost
  /// of slower (autoregressive) decode — best on desktop / for short-to-medium
  /// utterances. int8. Verified on-device (M4): ~1s for a short clip.
  ///
  /// Offered on phones as on computers (owner, 2026-11-30, QWEN3-PHONES B).
  /// It was desktop-only from 31e11235, when [SpeechModelManager] extracted
  /// `.tar.bz2` archives whole in memory, several GB of peak RSS at 878 MB
  /// compressed; extraction now streams (SPEECH-55). Its memory and speed
  /// while dictating on a phone are unmeasured (a device check). The 1.7B
  /// multi-file variant stays desktop-only for its size and memory.
  static const _qwen3Asr = SpeechModel(
    id: 'sherpa-qwen3-asr-0.6b',
    kind: ModelKind.stt,
    family: 'qwen3',
    displayName: 'Qwen3 ASR',
    summary:
        'Accurate dictation in 30 languages and 22 Chinese dialects; a little slower',
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25.tar.bz2',
    sizeBytes: 878702423,
    streaming: false,
    strengths: [
      'Accurate on mixed Chinese and English, with punctuation',
      'Robust to accents, noise and even singing',
    ],
    limitations: [
      'Slower than SenseVoice (autoregressive) — a short pause per utterance',
      'Larger download (~840 MB)',
      "Push to talk in Buddy: this build doesn't stream",
    ],
    languages: ['English', 'Mandarin', 'and more'],
    notes: 'Accuracy-first alternative to SenseVoice.',
  );

  /// Highest-accuracy dictation: Qwen3-ASR **1.7B** (int8). Desktop-only
  /// (~2.2 GB on disk, needs >2.5 GB RAM). No sherpa GitHub/HF archive exists
  /// (GitHub's 2 GB asset cap — the decoder alone is ~2.1 GB), so this is a
  /// MULTI-FILE download of the loose ONNX exports from ModelScope
  /// (zengshuishui/Qwen3-ASR-onnx, `model_1.7B/`). Same sherpa Qwen3-ASR file
  /// layout as the 0.6B (conv_frontend/encoder/decoder/tokenizer), so the STT
  /// backend runs it with no engine change.
  static const _qwen3Asr17b = SpeechModel(
    id: 'sherpa-qwen3-asr-1.7b',
    kind: ModelKind.stt,
    family: 'qwen3',
    displayName: 'Qwen3 ASR 1.7B',
    summary:
        'The most accurate dictation, in 30 languages and 22 Chinese dialects; computers only (~2.2 GB)',
    desktopOnly: true,
    // Total ≈ 2.2 GB in displayed binary units (decoder ≈ 1.9 GB). Files live under
    // `model_1.7B/`; the tokenizer is a SHARED dir at the repo root and is
    // pulled into the model's local `tokenizer/` (where SherpaOnnxStt expects
    // it). Direct ModelScope `resolve/master/<path>` URLs (verified 200).
    sizeBytes: 2404228614,
    files: [
      ModelFile(
        relPath: 'conv_frontend.onnx',
        url:
            'https://modelscope.cn/models/zengshuishui/Qwen3-ASR-onnx/resolve/master/model_1.7B/conv_frontend.onnx',
        sizeBytes: 48080441,
        sha256:
            'fa894a4ba53da6a4238f2a6ca0b09362e505d39cecbd646051b033e2e8d7e2fb',
      ),
      ModelFile(
        relPath: 'encoder.int8.onnx',
        url:
            'https://modelscope.cn/models/zengshuishui/Qwen3-ASR-onnx/resolve/master/model_1.7B/encoder.int8.onnx',
        sizeBytes: 314222162,
      ),
      ModelFile(
        relPath: 'decoder.int8.onnx',
        url:
            'https://modelscope.cn/models/zengshuishui/Qwen3-ASR-onnx/resolve/master/model_1.7B/decoder.int8.onnx',
        sizeBytes: 2037458645,
        sha256:
            'c43c853fa6e97d08365cb8a5502b360b595cd43c00dc60e4d8ca7cc18cad460b',
      ),
      ModelFile(
        relPath: 'tokenizer/vocab.json',
        url:
            'https://modelscope.cn/models/zengshuishui/Qwen3-ASR-onnx/resolve/master/tokenizer/vocab.json',
        sizeBytes: 2776833,
      ),
      ModelFile(
        relPath: 'tokenizer/merges.txt',
        url:
            'https://modelscope.cn/models/zengshuishui/Qwen3-ASR-onnx/resolve/master/tokenizer/merges.txt',
        sizeBytes: 1671853,
      ),
      ModelFile(
        relPath: 'tokenizer/tokenizer_config.json',
        url:
            'https://modelscope.cn/models/zengshuishui/Qwen3-ASR-onnx/resolve/master/tokenizer/tokenizer_config.json',
        sizeBytes: 12487,
      ),
      ModelFile(
        relPath: 'tokenizer/config.json',
        url:
            'https://modelscope.cn/models/zengshuishui/Qwen3-ASR-onnx/resolve/master/tokenizer/config.json',
        sizeBytes: 6193,
      ),
    ],
    streaming: false,
    strengths: [
      "Qwen's tests rank it first among open-source models, close to commercial services",
      'Most robust to accents and noise',
    ],
    limitations: [
      'Computers only (~2.2 GB download, >2.5 GB RAM)',
      'Slower than SenseVoice (autoregressive)',
      "Push to talk in Buddy: this build doesn't stream",
    ],
    languages: ['English', 'Mandarin', 'and more'],
    notes:
        'Highest-accuracy dictation. Computers only. Model by Qwen; converted '
        'for on-device use by zengshuishui (ModelScope).',
  );

  // ---- TTS ----

  /// Kokoro v1.0 multi-lang pack: Buddy's only on-device voice, American
  /// English only. sherpa-onnx 2.0 has no espeak-ng, so Buddy phonemizes the
  /// text itself from the pack's `lexicon-us-en.txt` (`english_g2p.dart`).
  /// Every other language, Chinese included, is read by a cloud voice.
  ///
  /// NOT `const`: [voices] is DERIVED from `call_voices.dart`'s canonical
  /// English `kCallVoicesEn` (via [callVoiceCatalogLabels]) rather than
  /// hand-typed here, so the catalog's prose can never drift from the picker's
  /// actual curated set — a re-graded voice or a swapped recommendation in
  /// `call_voices.dart` updates this automatically instead of needing a second,
  /// easy-to-forget edit in the catalog.
  static final _kokoroEn = SpeechModel(
    id: 'sherpa-kokoro-multi-lang-v1_0',
    kind: ModelKind.tts,
    family: 'kokoro',
    displayName: 'Kokoro',
    summary:
        'Natural American English read-aloud; a small 82M-parameter model that runs offline',
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kokoro-multi-lang-v1_0.tar.bz2',
    sizeBytes: 349418188,
    streaming: false,
    strengths: const [
      'Natural American English voices',
      "Nine American English voices, chosen from the model's best-graded",
    ],
    voices: callVoiceCatalogLabels(),
    limitations: const [
      'American English only in Buddy (the model has 8 languages); other languages need a cloud voice',
      'Larger download (~333 MB)',
    ],
    languages: const ['English'],
    notes: 'Kokoro v1.0 read-aloud engine for English.',
  );
}
