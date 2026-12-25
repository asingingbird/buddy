/// The display copy for a catalog speech model, resolved from the catalog at
/// RENDER time instead of read off the entry.
///
/// [SpeechModel] carries curated English prose — `summary`, `notes`,
/// `strengths`, `limitations`, `languages` — and the details sheet used to print
/// those fields verbatim, so a Chinese screen listed "Push-to-talk only" and
/// "Excellent CJK accuracy" in English. Translating the catalog itself was not
/// an option: those values are the canonical description of a specific model
/// build, quoted in logs and bug reports, and `speech_backend_resolver` matches
/// `languages` when it picks a backend for a language.
///
/// So the catalog keeps its raw data and this resolves the copy BY MODEL ID —
/// the stable catalog identity, unchanged by any rewording — with the raw values
/// as the fallback for an id the catalog of copy has not caught up with.
library;

import '../../l10n/app_localizations.dart';
import 'speech_model.dart';

/// The localized text for one model's details sheet.
///
/// Field-for-field the shape the sheet renders, so the screen never has to know
/// which parts came from the catalog and which from the translations.
class SpeechModelCopy {
  const SpeechModelCopy({
    required this.summary,
    required this.notes,
    required this.strengths,
    required this.limitations,
    required this.languages,
    this.license,
  });

  /// One-line tagline under the model's name.
  final String summary;

  /// Closing remark (a recommendation, where the model comes from), or null
  /// when the model has none.
  final String? notes;

  final List<String> strengths;
  final List<String> limitations;

  /// The languages the model covers, as words a reader recognises — NOT the
  /// canonical `SpeechModel.languages`, which the backend resolver matches on.
  final List<String> languages;

  /// The model's license, its own row (owner, 2026-11-20, MODEL-1 B), or
  /// null when the copy doesn't know it.
  final String? license;
}

/// The license of the Qwen3 ASR and Kokoro models, from their model cards.
const _apache = 'Apache-2.0';

/// What Qwen3 ASR covers, from its model card: 30 languages, eight named,
/// and 22 Chinese dialects (owner, 2026-11-20, MODEL-2 A).
List<String> _qwen3Languages(AppLocalizations l10n) => [
  l10n.settingsVoiceLanguageZh,
  l10n.settingsVoiceLanguageEn,
  l10n.settingsVoiceLanguageYue,
  l10n.settingsVoiceLanguageJa,
  l10n.settingsVoiceLanguageKo,
  l10n.translateLangFr,
  l10n.translateLangDe,
  l10n.translateLangEs,
  l10n.speechModelLanguageMore(22),
  l10n.speechModelChineseDialects(22),
];

/// The localized copy for [model].
///
/// Keyed on [SpeechModel.id]. An id with no entry here falls back to the
/// catalog's own English, which is accurate but untranslated — a visible gap
/// rather than a wrong description, and the targeted display-field test names it.
SpeechModelCopy speechModelCopy(AppLocalizations l10n, SpeechModel model) =>
    switch (model.id) {
      'sherpa-sensevoice-int8' => SpeechModelCopy(
        summary: l10n.speechModelSenseVoiceSummary,
        notes: l10n.speechModelSenseVoiceNotes,
        strengths: [
          l10n.speechModelSenseVoiceStrength1,
          l10n.speechModelSenseVoiceStrength2,
          l10n.speechModelSenseVoiceStrength3,
        ],
        limitations: [
          l10n.speechModelSenseVoiceLimitation1,
          l10n.speechModelSenseVoiceLimitation2,
        ],
        // Chinese, not Mandarin: the build covers several Chinese dialects
        // (sherpa-onnx's model list; owner, 2026-11-20, MODEL-2 A).
        languages: [
          l10n.settingsVoiceLanguageZh,
          l10n.settingsVoiceLanguageYue,
          l10n.settingsVoiceLanguageEn,
          l10n.settingsVoiceLanguageJa,
          l10n.settingsVoiceLanguageKo,
        ],
        license: l10n.speechModelSenseVoiceLicense,
      ),
      'sherpa-qwen3-asr-0.6b' => SpeechModelCopy(
        summary: l10n.speechModelQwen3AsrSummary,
        notes: l10n.speechModelQwen3AsrNotes,
        strengths: [
          l10n.speechModelQwen3AsrStrength1,
          l10n.speechModelQwen3AsrStrength2,
        ],
        limitations: [
          l10n.speechModelQwen3AsrLimitation1,
          l10n.speechModelQwen3AsrLimitation2,
          l10n.speechModelQwen3AsrLimitation3,
        ],
        languages: _qwen3Languages(l10n),
        license: _apache,
      ),
      'sherpa-qwen3-asr-1.7b' => SpeechModelCopy(
        summary: l10n.speechModelQwen3Asr17bSummary,
        notes: l10n.speechModelQwen3Asr17bNotes,
        strengths: [
          l10n.speechModelQwen3Asr17bStrength1,
          l10n.speechModelQwen3Asr17bStrength2,
        ],
        limitations: [
          l10n.speechModelQwen3Asr17bLimitation1,
          l10n.speechModelQwen3Asr17bLimitation2,
          l10n.speechModelQwen3Asr17bLimitation3,
        ],
        languages: _qwen3Languages(l10n),
        license: _apache,
      ),
      'sherpa-kokoro-multi-lang-v1_0' => SpeechModelCopy(
        summary: l10n.speechModelKokoroEnSummary,
        notes: l10n.speechModelKokoroEnNotes,
        strengths: [
          l10n.speechModelKokoroEnStrength1,
          l10n.speechModelKokoroEnStrength2,
        ],
        limitations: [
          l10n.speechModelKokoroEnLimitation1,
          l10n.speechModelKokoroEnLimitation2,
        ],
        languages: [l10n.settingsVoiceLanguageEn],
        license: _apache,
      ),
      _ => SpeechModelCopy(
        summary: model.summary,
        notes: model.notes,
        strengths: model.strengths,
        limitations: model.limitations,
        languages: model.languages,
      ),
    };
