import '../../l10n/app_localizations.dart';

enum ProviderKind { openai, anthropic, googleGenAI, openAiCompatible }

extension ProviderKindLabel on ProviderKind {
  /// The CANONICAL name of this kind, in English, for logs and exported config.
  ///
  /// Not for the screen — see [providerKindLabel]. A log line and a config file
  /// must read the same whatever the UI language is.
  String get label => switch (this) {
    ProviderKind.openai => 'OpenAI',
    ProviderKind.anthropic => 'Anthropic',
    ProviderKind.googleGenAI => 'Google GenAI',
    ProviderKind.openAiCompatible => 'OpenAI-Compatible',
  };
}

/// The label to SHOW for a [ProviderKind].
///
/// Vendor names stay as written; the descriptive half of "OpenAI-Compatible"
/// is localized (`OpenAI 兼容`).
///
/// [ProviderKind.label] stays the canonical English for logs and config.
String providerKindLabel(AppLocalizations l10n, ProviderKind kind) =>
    switch (kind) {
      ProviderKind.openai => 'OpenAI',
      ProviderKind.anthropic => 'Anthropic',
      ProviderKind.googleGenAI => 'Google GenAI',
      ProviderKind.openAiCompatible => l10n.providerKindOpenAiCompatible,
    };

/// What a model does — its modality/capability class. Used to route a model to
/// the right tool and to filter model pickers per surface (chat picker shows
/// only [chat], draw shows only [image], voice shows [stt]/[tts], etc.).
///
/// Persisted as the `Models.kind` column (TEXT, default `chat`). Existing rows
/// predate voice/translate and are all chat/image API models, so the `chat`
/// default is correct for them.
enum ModelKind {
  /// Text/chat completion model (the historical default).
  chat,

  /// Image generation/editing model (Draw).
  image,

  /// Speech-to-text (voice input / dictation). On-device (sherpa) or cloud.
  stt,

  /// Text-to-speech (read-aloud). On-device (sherpa) or cloud.
  tts,

  /// Translation model (future Translate tool).
  translate,

  /// Phoneme recogniser for pronunciation assessment (Call). Distinct from
  /// [stt]: it emits PHONES rather than words, and its per-frame posteriors are
  /// what GOP scores — a transcript would be useless for that.
  pronunciation,
}

extension ModelKindLabel on ModelKind {
  String get label => switch (this) {
    ModelKind.chat => 'Chat',
    ModelKind.image => 'Image',
    ModelKind.stt => 'Speech-to-text',
    ModelKind.tts => 'Text-to-speech',
    ModelKind.translate => 'Translate',
    ModelKind.pronunciation => 'Pronunciation',
  };

  /// Stable string id for persistence (drift column value).
  String get id => name;

  static ModelKind fromId(String? id) => ModelKind.values.firstWhere(
    (k) => k.name == id,
    orElse: () => ModelKind.chat,
  );
}

/// Reasoning effort levels for reasoning-capable models, ordered low→high.
/// Ordered reasoning tiers. Each backend exposes only its model's supported
/// subset; `none` is represented separately by reasoningEnabled=false.
enum ReasoningEffort { minimal, low, medium, high, xhigh, max }

/// The label to SHOW for a reasoning effort, or for the unset "let the model
/// decide" state ([effort] null).
///
/// The capability bar used to print `effort.name` — the Dart identifier, which
/// is the wire value sent to the provider — with a literal `'auto'` beside it,
/// so a Chinese screen read "medium" / "auto" while the picker one tap away read
/// 中 / 自动. Keyed on the enum, the two now agree and the wire value never moves.
String reasoningEffortLabel(AppLocalizations l10n, ReasoningEffort? effort) =>
    switch (effort) {
      null => l10n.levelAuto,
      ReasoningEffort.minimal => l10n.levelMin,
      ReasoningEffort.low => l10n.levelLow,
      ReasoningEffort.medium => l10n.levelMed,
      ReasoningEffort.high => l10n.levelHigh,
      ReasoningEffort.xhigh => l10n.levelXHigh,
      ReasoningEffort.max => l10n.levelMax,
    };

enum FinishReason { stop, length, toolCalls, contentFilter, error, unknown }

/// Which HTTP surface an image model is served through. Same provider can host
/// both (e.g. a gateway serving gemini via chat and gpt-image via the Images
/// API), so this is a per-model property.
enum ImageEndpoint {
  /// `/chat/completions` with `modalities:['image','text']` (Gemini-style).
  chat,

  /// `/images/generations` & `/images/edits` (OpenAI Images API).
  images,
}

/// How size/shape params are expressed for an image model. Passing the wrong
/// style is a hard 400 on the API, so it is chosen per-model, not guessed.
enum ImageParamStyle {
  /// A top-level `imageConfig` object: `{aspectRatio, imageSize}` (Gemini).
  imageConfig,

  /// A concrete pixel `size` string like `1024x1024` (OpenAI Images).
  size,

  /// A top-level `aspect_ratio` string like `16:9` (xAI).
  aspectRatio,
}

/// Where a [ModelCapabilities] field's CURRENT value came from.
///
/// Purely informational provenance, surfaced so a config screen (or a support
/// conversation) can tell "we guessed this from the model's api name" apart
/// from "we sent a real test request and measured it" apart from "the user
/// typed this in" apart from "the provider rejected it live and we adjusted
/// automatically". None of these gate app behavior — the existing bool/enum/
/// list fields on [ModelCapabilities] remain the single source of truth for
/// what the app actually does; this only answers *why* a field says what it
/// says. See `ModelCapabilities.capabilityProvenance`.
enum CapabilitySource {
  /// Guessed from the model's api name (`ModelCapabilities.infer`'s
  /// name-heuristic).
  inferred,

  /// Measured by sending a real, minimal test request and observing whether
  /// the provider accepted or rejected it (`APIClient.probeCapabilities`).
  probed,

  /// Set explicitly by the user (e.g. toggled a checkbox in the Edit Model
  /// dialog).
  manual,

  /// Adjusted automatically after the provider rejected an optional parameter
  /// at chat time (the existing `learnedRejectedParameters` /
  /// `learnedUnsupportedReasoningLevels` mechanism).
  runtimeLearned,
}
