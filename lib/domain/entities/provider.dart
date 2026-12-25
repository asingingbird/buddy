import '../../l10n/app_localizations.dart';
import '../../services/llm/reasoning_profile.dart';
import '../llm/llm_enums.dart';

/// Records WHERE one [ModelCapabilities] field's current value came from and
/// WHEN it was last set that way.
///
/// Identifies inferred defaults that may be refreshed on upgrade, while keeping
/// measured and deliberate overrides. It also lets a config screen explain a
/// value ("why is vision off?" → "inferred from the name on Jan 3", vs.
/// "probed live on Jan 10 and the provider rejected it").
class CapabilityProvenance {
  const CapabilityProvenance({
    required this.source,
    required this.updatedAtMs,
    this.sourceUrl,
    this.sourceVersion,
  });

  final CapabilitySource source;

  /// `DateTime.millisecondsSinceEpoch` of when this field was last set by
  /// [source]. A plain int (not a [DateTime]) so this survives the same
  /// JSON round-trip as every other field here without a custom codec.
  final int updatedAtMs;

  /// Official documentation and pinned model/catalog version, when available.
  final String? sourceUrl;
  final String? sourceVersion;

  DateTime get updatedAt => DateTime.fromMillisecondsSinceEpoch(updatedAtMs);

  Map<String, dynamic> toJson() => {
    'source': source.name,
    'updatedAtMs': updatedAtMs,
    if (sourceUrl != null) 'sourceUrl': sourceUrl,
    if (sourceVersion != null) 'sourceVersion': sourceVersion,
  };

  /// Returns null for a shape this can't make sense of (missing/renamed
  /// field, unknown source), so a caller building the provenance map can
  /// simply skip an entry it doesn't recognize rather than crash on it.
  static CapabilityProvenance? tryFromJson(dynamic json) {
    if (json is! Map) return null;
    final sourceName = json['source'];
    final updatedAtMs = json['updatedAtMs'];
    if (sourceName is! String || updatedAtMs is! num) return null;
    final source = CapabilitySource.values
        .where((s) => s.name == sourceName)
        .firstOrNull;
    if (source == null) return null;
    return CapabilityProvenance(
      source: source,
      updatedAtMs: updatedAtMs.toInt(),
      sourceUrl: json['sourceUrl'] is String
          ? json['sourceUrl'] as String
          : null,
      sourceVersion: json['sourceVersion'] is String
          ? json['sourceVersion'] as String
          : null,
    );
  }
}

class ModelCapabilities {
  const ModelCapabilities({
    this.contextWindow = 0,
    this.maxOutputTokens = 0,
    this.tools = false,
    this.vision = false,
    this.documents = false,
    this.video = false,
    this.acceptsReasoningEffort = false,
    this.reasoningOutput = false,
    this.acceptsTemperature = true,
    this.imageGen = false,
    this.imageEdit = false,
    this.audioIn = false,
    this.audioOut = false,
    ImageEndpoint? imageEndpoint,
    this.imageParamStyle = ImageParamStyle.imageConfig,
    this.imageSizes = const [],
    this.imageAspectRatios = const [],
    this.imageResolutions = const [],
    this.imageNativeBatch = false,
    this.learnedRejectedParameters = const {},
    this.supportedReasoningLevels = const [],
    this.unsupportedReasoningLevels = const [],
    this.learnedUnsupportedReasoningLevels = const [],
    this.learnedOverrideGeneration = 0,
    this.capabilityProvenance = const {},
  }) : imageEndpoint = imageEndpoint ?? ImageEndpoint.chat,
       hasImageEndpoint = imageEndpoint != null;

  final int contextWindow;
  final int maxOutputTokens;
  final bool tools;
  final bool vision;

  /// Whether the model reads PDFs (and, with [video], video). Text files need
  /// no document support: they go to every model as text.
  final bool documents;

  /// Whether the model accepts VIDEO input. Separate from [documents] because
  /// they are genuinely different capabilities and probed separately: a model
  /// that reads a PDF very often cannot watch an mp4. The document label used to
  /// claim "PDF / text / video" while only a PDF was ever tested.
  final bool video;

  /// Whether the model ACCEPTS a reasoning-effort control parameter
  /// (`reasoning_effort` on OpenAI, `thinking.budget_tokens` on Anthropic).
  /// Gates the "Reasoning effort" control in the config bar.
  final bool acceptsReasoningEffort;

  /// Whether the model EMITS reasoning/thinking content in its response that we
  /// can surface to the user. Distinct from [reasoning]: a model may accept the
  /// effort param but not stream visible thinking, or vice-versa. Gates the
  /// "Show reasoning" toggle in the config bar.
  final bool reasoningOutput;

  /// Whether the model accepts a custom `temperature`. Reasoning models that
  /// reject it (on strict backends) set this false; auto-detected via probe.
  final bool acceptsTemperature;
  final bool imageGen;

  /// Reference-image editing, independent of text-to-image generation.
  /// Known generation-only families are not inferred to accept references.
  final bool imageEdit;
  final bool audioIn;
  final bool audioOut;

  /// Which HTTP surface this image model uses (chat vs Images API). Per-model
  /// because one provider/gateway can host both styles.
  final ImageEndpoint imageEndpoint;

  /// False only when transport was never configured. Keep that absence through
  /// copies and persistence so ImageService can apply the legacy family default
  /// without mistaking it for an explicit choice of chat.
  final bool hasImageEndpoint;

  /// How size/shape params are expressed for this image model.
  final ImageParamStyle imageParamStyle;

  /// Concrete pixel sizes this model accepts (for [ImageParamStyle.size]),
  /// e.g. `['1024x1024','1536x1024','1024x1536','auto']`. The UI offers ONLY
  /// these; an unlisted value would be a hard 400 on the API.
  final List<String> imageSizes;

  /// Aspect-ratio tokens this model accepts (for [ImageParamStyle.imageConfig]),
  /// e.g. `['1:1','16:9','9:16']`.
  final List<String> imageAspectRatios;

  /// Resolution tiers this model accepts (for [ImageParamStyle.imageConfig]),
  /// e.g. `['1K','2K','4K']`. Empty when the model has no such knob.
  final List<String> imageResolutions;

  /// Whether the model natively produces multiple candidates in one request
  /// (`n>1`). gpt-image does; gemini image rejects `n>1` ("only one candidate
  /// supported"), so the service must fan out parallel calls for it. Per-model
  /// even on the same endpoint.
  final bool imageNativeBatch;

  /// Optional request parameters this exact model rejected at runtime.
  /// The current implementation stores null values: learning is parameter-wide,
  /// because a retry proves the whole optional knob was the failing difference.
  /// Auto-detect clears this map so an updated API can be tried again.
  final Map<String, String?> learnedRejectedParameters;
  final List<String> supportedReasoningLevels;
  final List<String> unsupportedReasoningLevels;
  final List<String> learnedUnsupportedReasoningLevels;
  final int learnedOverrideGeneration;

  /// Where each capability field's CURRENT value came from, keyed by the
  /// field's Dart name (e.g. `'vision'`, `'acceptsReasoningEffort'`,
  /// `'imageGen'`). Entries are added on a best-effort basis by whichever
  /// layer set the field (see [ModelCapabilities.stampedWith] / the probe
  /// controller / the runtime-learning path) — a field with no entry simply
  /// has unknown provenance (e.g. every model saved before this existed).
  /// Missing provenance is never treated as permission to replace a saved value.
  final Map<String, CapabilityProvenance> capabilityProvenance;

  Map<String, dynamic> toJson() => {
    'contextWindow': contextWindow,
    'maxOutputTokens': maxOutputTokens,
    'tools': tools,
    'vision': vision,
    'documents': documents,
    'video': video,
    'reasoning': acceptsReasoningEffort,
    'reasoningOutput': reasoningOutput,
    'acceptsTemperature': acceptsTemperature,
    'imageGen': imageGen,
    'imageEdit': imageEdit,
    'audioIn': audioIn,
    'audioOut': audioOut,
    if (hasImageEndpoint) 'imageEndpoint': imageEndpoint.name,
    'imageParamStyle': imageParamStyle.name,
    'imageSizes': imageSizes,
    'imageAspectRatios': imageAspectRatios,
    'imageResolutions': imageResolutions,
    'imageNativeBatch': imageNativeBatch,
    if (learnedRejectedParameters.isNotEmpty)
      'learnedRejectedParameters': learnedRejectedParameters,
    if (supportedReasoningLevels.isNotEmpty)
      'supportedReasoningLevels': supportedReasoningLevels,
    if (unsupportedReasoningLevels.isNotEmpty)
      'unsupportedReasoningLevels': unsupportedReasoningLevels,
    if (learnedUnsupportedReasoningLevels.isNotEmpty)
      'learnedUnsupportedReasoningLevels': learnedUnsupportedReasoningLevels,
    'learnedOverrideGeneration': learnedOverrideGeneration,
    if (capabilityProvenance.isNotEmpty)
      'capabilityProvenance': capabilityProvenance.map(
        (field, provenance) => MapEntry(field, provenance.toJson()),
      ),
  };

  /// Best-effort capability inference from a model's API name, used as the
  /// default when a user adds a model (overridable in the UI). Most modern
  /// flagship chat models accept image + document input.
  factory ModelCapabilities.infer(String apiName) {
    final n = apiName.toLowerCase();
    final geminiVersion = RegExp(
      r'^gemini-(\d+)(?:\.|-|$)',
    ).firstMatch(n.split('/').last);
    final gemini3OrLater =
        geminiVersion != null && int.parse(geminiVersion.group(1)!) >= 3;
    final modelName = n.split('/').last;
    final gpt5OrLater = ReasoningProfile.isGpt5OrLater(modelName);
    // o3-mini/o1-mini/preview are text-only; full o1/o3 and o4-mini accept images.
    // https://developers.openai.com/api/docs/models
    final openAiVision = ReasoningProfile.supportsOpenAiVision(modelName);
    final openAiLevels = ReasoningProfile.supportedOpenAiLevels(modelName);
    bool any(List<String> needles) => needles.any(n.contains);

    final vision =
        openAiVision ||
        gemini3OrLater ||
        any([
          'gpt-4o',
          'gpt-4.1',
          'gpt-4-turbo',
          'chatgpt',
          'claude-3',
          'claude-sonnet',
          'claude-opus',
          'claude-haiku',
          'claude-4',
          'claude-fable',
          'claude-mythos',
          'gemini-1.5',
          'gemini-2',
          'gemini-pro-vision',
          'gemini-flash',
          'llama-3.2',
          'llama-4',
          'llava',
          'qwen-vl',
          'qwen2-vl',
          'qwen2.5-vl',
          'pixtral',
          'grok-vision',
          'grok-2-vision',
          'internvl',
          'vl',
        ]);
    final documents =
        openAiVision ||
        gemini3OrLater ||
        any([
          'claude-3',
          'claude-sonnet',
          'claude-opus',
          'claude-haiku',
          'claude-4',
          'claude-fable',
          'claude-mythos',
          'gemini-1.5',
          'gemini-2',
          'gemini-flash',
          'gemini-pro',
          'gpt-4o',
          'gpt-4.1',
        ]);
    // Video input is much rarer than documents: in practice the Gemini family is
    // the one that reliably watches an mp4, so the heuristic stays narrow and
    // the probe is what confirms it.
    final video =
        gemini3OrLater ||
        any(['gemini-1.5', 'gemini-2', 'gemini-flash', 'gemini-pro']);
    // Accepts a reasoning-effort/thinking control param. Includes Anthropic
    // Claude (≥3.7 Sonnet / Opus 4 family support extended thinking) and
    // Gemini 2.5+ thinking models, alongside OpenAI o-series and others.
    final acceptsReasoningEffort =
        gpt5OrLater ||
        gemini3OrLater ||
        any([
          'o1',
          'o3',
          'o4',
          'reason',
          'thinking',
          'deepseek-r',
          'qwq',
          'claude-3-7',
          'claude-sonnet-4',
          'claude-opus-4',
          'claude-4',
          'claude-opus',
          'claude-sonnet',
          'claude-haiku-4',
          'claude-haiku-5',
          'claude-fable-5',
          'claude-mythos-5',
          'gemini-2.5',
          'grok-3',
          'grok-4',
        ]);
    // Reasoning models share their output allowance with thinking, even when
    // the provider hides the thinking text (as OpenAI does).
    final reasoningOutput = acceptsReasoningEffort;
    // Image-generation models. Matches OpenAI's image families and any Gemini
    // model whose name carries the "image" marker (e.g.
    // "gemini-2.5-flash-image", "gemini-3-pro-image-preview"), plus common
    // third-party image model markers.
    final imageGen =
        any([
          'gpt-image',
          'dall-e',
          'dalle',
          'image-1',
          'gemini-2.0-flash-image',
          'gemini-2.5-flash-image',
          'gemini-3-pro-image',
          'gemini-flash-image',
          'nano-banana',
          'imagen',
          'flux',
          'stable-diffusion',
          'sdxl',
          'grok-2-image',
          'grok-imagine-image',
        ]) ||
        // any Gemini *-image* variant we don't enumerate explicitly
        (n.contains('gemini') && n.contains('image'));
    // Known text-to-image families do not imply reference-image editing.
    // Newer FLUX edit families and Kontext retain their editing inference.
    final imageEdit =
        imageGen &&
        !_generationOnlyFlux(n) &&
        !any([
          'dall-e-3',
          'dalle-3',
          'imagen',
          'stable-diffusion',
          'sdxl',
          'grok-2-image',
          'grok-imagine-image',
        ]);

    final img = imageGen
        ? _inferImageParams(n)
        : const _ImageParams(
            endpoint: ImageEndpoint.images,
            style: ImageParamStyle.imageConfig,
          );

    // Every field this heuristic actually sets is stamped [CapabilitySource.
    // inferred] at the moment of inference — a guess from the api name, not a
    // measurement — so a later probe/manual edit/runtime-learn can visibly
    // supersede it (see [stampProvenance]).
    return ModelCapabilities(
      vision: vision,
      documents: documents,
      video: video,
      acceptsReasoningEffort: acceptsReasoningEffort,
      reasoningOutput: reasoningOutput,
      supportedReasoningLevels:
          openAiLevels?.map((e) => e.name).toList() ?? const [],
      imageGen: imageGen,
      imageEdit: imageEdit,
      tools: true,
      imageEndpoint: img.endpoint,
      imageParamStyle: img.style,
      imageSizes: img.sizes,
      imageAspectRatios: img.aspectRatios,
      imageResolutions: img.resolutions,
      imageNativeBatch: img.nativeBatch,
    ).stampProvenance({
      'vision': CapabilitySource.inferred,
      'documents': CapabilitySource.inferred,
      'video': CapabilitySource.inferred,
      'acceptsReasoningEffort': CapabilitySource.inferred,
      'reasoningOutput': CapabilitySource.inferred,
      if (openAiLevels != null)
        'supportedReasoningLevels': CapabilitySource.inferred,
      'imageGen': CapabilitySource.inferred,
      'imageEdit': CapabilitySource.inferred,
      'tools': CapabilitySource.inferred,
      'imageEndpoint': CapabilitySource.inferred,
      'imageParamStyle': CapabilitySource.inferred,
      'imageSizes': CapabilitySource.inferred,
      'imageAspectRatios': CapabilitySource.inferred,
      'imageResolutions': CapabilitySource.inferred,
      'imageNativeBatch': CapabilitySource.inferred,
    });
  }

  /// FLUX.1 Schnell and FLUX Pro 1.1, text-to-image only, in each host's
  /// spelling of the lower-cased [name]: BFL's flux-pro-1.1, Together's
  /// black-forest-labs/FLUX.1-schnell and FLUX.1.1-pro, Replicate's
  /// flux-schnell and flux-1.1-pro, fal's flux/schnell and flux-pro/v1.1
  /// (LLM-46 line 1). Kontext, Fill and FLUX.2 are other families.
  static bool _generationOnlyFlux(String name) => RegExp(
    r'flux-?1?-schnell|flux-pro-v?1-1|flux-1-1-pro',
  ).hasMatch(name.replaceAll(RegExp(r'[._/\s]'), '-'));

  /// Whether the lower-cased [name] is one of the text-to-image families
  /// Buddy guesses can't edit pictures (owner, 2026-11-18, LLM-46.1 A):
  /// Stable Diffusion and SDXL, FLUX.1 Schnell and FLUX Pro 1.1, and xAI's
  /// Grok image models. Auto-detect keeps that guess when its edit probe is
  /// unclear (LLM-47.3 A).
  static bool generationOnlyImageFamily(String name) =>
      name.contains('stable-diffusion') ||
      name.contains('sdxl') ||
      _generationOnlyFlux(name) ||
      name.contains('grok-2-image') ||
      name.contains('grok-imagine-image');

  /// Refreshes saved heuristic input, reasoning and image-edit guesses for
  /// families whose inference changed, without replacing manual, probed,
  /// runtime-learned or unattributed saved values.
  ModelCapabilities refreshCapabilityInference(String apiName) {
    final name = apiName.toLowerCase();
    final openAi =
        ReasoningProfile.isGpt5OrLater(name) ||
        ReasoningProfile.supportedOpenAiLevels(name) != null;
    final imageFamily = generationOnlyImageFamily(name);
    final reasoningFamily =
        openAi ||
        name.contains('claude-haiku-4') ||
        name.contains('claude-haiku-5') ||
        name.contains('claude-fable-5') ||
        name.contains('claude-mythos-5');
    if (!reasoningFamily && !imageFamily) {
      return this;
    }
    final inferred = ModelCapabilities.infer(apiName);
    bool refresh(String field, bool current, bool replacement) =>
        current != replacement &&
        capabilityProvenance[field]?.source == CapabilitySource.inferred;
    final effort =
        reasoningFamily &&
        refresh(
          'acceptsReasoningEffort',
          acceptsReasoningEffort,
          inferred.acceptsReasoningEffort,
        );
    final output =
        reasoningFamily &&
        refresh('reasoningOutput', reasoningOutput, inferred.reasoningOutput);
    final inputVision =
        reasoningFamily && refresh('vision', vision, inferred.vision);
    final inputDocuments =
        reasoningFamily && refresh('documents', documents, inferred.documents);
    final edit =
        imageFamily && refresh('imageEdit', imageEdit, inferred.imageEdit);
    final levels =
        openAi &&
        capabilityProvenance['supportedReasoningLevels']?.source ==
            CapabilitySource.inferred;
    var levelsChanged =
        levels &&
        supportedReasoningLevels.length !=
            inferred.supportedReasoningLevels.length;
    if (levels && !levelsChanged) {
      for (var i = 0; i < supportedReasoningLevels.length; i++) {
        if (supportedReasoningLevels[i] !=
            inferred.supportedReasoningLevels[i]) {
          levelsChanged = true;
          break;
        }
      }
    }
    if (!effort &&
        !output &&
        !inputVision &&
        !inputDocuments &&
        !levelsChanged &&
        !edit) {
      return this;
    }
    return copyWith(
      imageEdit: edit ? inferred.imageEdit : imageEdit,
      vision: inputVision ? inferred.vision : vision,
      documents: inputDocuments ? inferred.documents : documents,
      acceptsReasoningEffort: effort
          ? inferred.acceptsReasoningEffort
          : acceptsReasoningEffort,
      reasoningOutput: output ? inferred.reasoningOutput : reasoningOutput,
      supportedReasoningLevels: levelsChanged
          ? inferred.supportedReasoningLevels
          : supportedReasoningLevels,
    ).stampProvenance({
      if (edit) 'imageEdit': CapabilitySource.inferred,
      if (inputVision) 'vision': CapabilitySource.inferred,
      if (inputDocuments) 'documents': CapabilitySource.inferred,
      if (effort) 'acceptsReasoningEffort': CapabilitySource.inferred,
      if (output) 'reasoningOutput': CapabilitySource.inferred,
      if (levelsChanged) 'supportedReasoningLevels': CapabilitySource.inferred,
    });
  }

  /// Seeds the per-model image params by family. These are DEFAULTS the user
  /// can override; storage is per-model so future models just need config.
  ///
  /// On a LiteLLM proxy BOTH families are served via the native
  /// `/v1/images/generations` & `/v1/images/edits` endpoints. They differ only
  /// in HOW size/shape is expressed (OpenAI `size` vs Gemini `imageConfig`) and
  /// whether native `n>1` works (gpt-image yes; Gemini rejects it, so we fan out).
  static _ImageParams _inferImageParams(String n) {
    // xAI's Grok Imagine: its own shapes, sent as `aspect_ratio`, and native
    // batch; no size, quality or resolution (owner, 2026-11-18, DRAW-38 A).
    // Ahead of GPT Image, as "grok-2-image-1212" holds "image-1".
    if (_xaiImage(n)) {
      return const _ImageParams(
        endpoint: ImageEndpoint.images,
        style: ImageParamStyle.aspectRatio,
        aspectRatios: [
          '9:20',
          '9:19.5',
          '1:2',
          '9:16',
          '2:3',
          '3:4',
          '1:1',
          '4:3',
          '3:2',
          '16:9',
          '2:1',
          '19.5:9',
          '20:9',
          '21:9',
          '5:2',
        ],
        nativeBatch: true,
      );
    }
    // OpenAI Images API family: concrete pixel `size`, native batch.
    if (n.contains('gpt-image') || n.contains('image-1')) {
      return const _ImageParams(
        endpoint: ImageEndpoint.images,
        style: ImageParamStyle.size,
        sizes: ['1024x1024', '1536x1024', '1024x1536', 'auto'],
        nativeBatch: true,
      );
    }
    if (n.contains('dall-e-3') || n.contains('dalle-3')) {
      return const _ImageParams(
        endpoint: ImageEndpoint.images,
        style: ImageParamStyle.size,
        sizes: ['1024x1024', '1792x1024', '1024x1792'],
        nativeBatch: false, // dall-e-3 is single-image per request
      );
    }
    if (n.contains('dall-e-2') || n.contains('dalle-2')) {
      return const _ImageParams(
        endpoint: ImageEndpoint.images,
        style: ImageParamStyle.size,
        sizes: ['256x256', '512x512', '1024x1024'],
        nativeBatch: true,
      );
    }
    // Only documented Gemini families advertise a resolution control. Unknown
    // models and fixed-resolution Gemini 2.5 omit it rather than promising 4K.
    final nanoBanana2 = n.contains('nano-banana-2');
    final resolutions = n.contains('gemini-3.1-flash-lite-image')
        ? const ['1K']
        : n.contains('gemini-3-pro-image') ||
              n.contains('gemini-3.1-flash-image') ||
              nanoBanana2 ||
              n.contains('nano-banana-pro')
        ? const ['1K', '2K', '4K']
        : const <String>[];
    return _ImageParams(
      endpoint: ImageEndpoint.images,
      style: ImageParamStyle.imageConfig,
      aspectRatios: [
        '1:1',
        '5:4',
        '4:3',
        '3:2',
        '16:9',
        '21:9',
        '4:5',
        '3:4',
        '2:3',
        '9:16',
        if (nanoBanana2) ...['1:4', '4:1', '1:8', '8:1'],
      ],
      resolutions: resolutions,
      nativeBatch: false,
    );
  }

  /// An xAI picture model, by a lower-cased name with "grok" and "image".
  static bool _xaiImage(String name) =>
      name.contains('grok') && name.contains('image');

  /// Replaces the shape, size and batch options Buddy guessed for a saved
  /// xAI picture model with xAI's own, as [_inferImageParams] now guesses
  /// them (owner, 2026-11-18, DRAW-38 A). When any of them was set another
  /// way, all stay as they are, so one model's options never mix sources.
  ModelCapabilities refreshImageParamInference(String apiName) {
    final name = apiName.toLowerCase();
    if (!imageGen || !_xaiImage(name)) return this;
    const fields = [
      'imageParamStyle',
      'imageSizes',
      'imageAspectRatios',
      'imageResolutions',
      'imageNativeBatch',
    ];
    if (fields.any(
      (field) =>
          capabilityProvenance[field]?.source != CapabilitySource.inferred,
    )) {
      return this;
    }
    final guess = _inferImageParams(name);
    bool same(List<String> a, List<String> b) =>
        a.length == b.length &&
        Iterable<int>.generate(a.length).every((i) => a[i] == b[i]);
    if (imageParamStyle == guess.style &&
        same(imageSizes, guess.sizes) &&
        same(imageAspectRatios, guess.aspectRatios) &&
        same(imageResolutions, guess.resolutions) &&
        imageNativeBatch == guess.nativeBatch) {
      return this;
    }
    return copyWith(
      imageParamStyle: guess.style,
      imageSizes: guess.sizes,
      imageAspectRatios: guess.aspectRatios,
      imageResolutions: guess.resolutions,
      imageNativeBatch: guess.nativeBatch,
    ).stampProvenance({
      for (final field in fields) field: CapabilitySource.inferred,
    });
  }

  ModelCapabilities copyWith({
    int? contextWindow,
    int? maxOutputTokens,
    bool? tools,
    bool? vision,
    bool? documents,
    bool? video,
    bool? acceptsReasoningEffort,
    bool? reasoningOutput,
    bool? acceptsTemperature,
    bool? imageGen,
    bool? imageEdit,
    bool? audioIn,
    bool? audioOut,
    ImageEndpoint? imageEndpoint,
    ImageParamStyle? imageParamStyle,
    List<String>? imageSizes,
    List<String>? imageAspectRatios,
    List<String>? imageResolutions,
    bool? imageNativeBatch,
    Map<String, String?>? learnedRejectedParameters,
    bool clearLearnedRejectedParameters = false,
    List<String>? supportedReasoningLevels,
    List<String>? unsupportedReasoningLevels,
    List<String>? learnedUnsupportedReasoningLevels,
    int? learnedOverrideGeneration,
    Map<String, CapabilityProvenance>? capabilityProvenance,
  }) => ModelCapabilities(
    contextWindow: contextWindow ?? this.contextWindow,
    maxOutputTokens: maxOutputTokens ?? this.maxOutputTokens,
    tools: tools ?? this.tools,
    vision: vision ?? this.vision,
    documents: documents ?? this.documents,
    video: video ?? this.video,
    acceptsReasoningEffort:
        acceptsReasoningEffort ?? this.acceptsReasoningEffort,
    reasoningOutput: reasoningOutput ?? this.reasoningOutput,
    acceptsTemperature: acceptsTemperature ?? this.acceptsTemperature,
    imageGen: imageGen ?? this.imageGen,
    imageEdit: imageEdit ?? this.imageEdit,
    audioIn: audioIn ?? this.audioIn,
    audioOut: audioOut ?? this.audioOut,
    imageEndpoint:
        imageEndpoint ?? (hasImageEndpoint ? this.imageEndpoint : null),
    imageParamStyle: imageParamStyle ?? this.imageParamStyle,
    imageSizes: imageSizes ?? this.imageSizes,
    imageAspectRatios: imageAspectRatios ?? this.imageAspectRatios,
    imageResolutions: imageResolutions ?? this.imageResolutions,
    imageNativeBatch: imageNativeBatch ?? this.imageNativeBatch,
    learnedRejectedParameters: clearLearnedRejectedParameters
        ? const {}
        : learnedRejectedParameters ?? this.learnedRejectedParameters,
    supportedReasoningLevels:
        supportedReasoningLevels ?? this.supportedReasoningLevels,
    unsupportedReasoningLevels:
        unsupportedReasoningLevels ?? this.unsupportedReasoningLevels,
    learnedUnsupportedReasoningLevels: clearLearnedRejectedParameters
        ? const []
        : learnedUnsupportedReasoningLevels ??
              this.learnedUnsupportedReasoningLevels,
    learnedOverrideGeneration:
        learnedOverrideGeneration ?? this.learnedOverrideGeneration,
    capabilityProvenance: capabilityProvenance ?? this.capabilityProvenance,
  );

  /// Returns a copy whose [capabilityProvenance] map has one entry per
  /// [fields] key set to `CapabilityProvenance(source: value, updatedAtMs:
  /// now)`, merged over any existing entries (so stamping one field never
  /// erases another's history). The plain bool/enum/list fields themselves
  /// are UNCHANGED — this only records provenance for values the caller has
  /// already set via the constructor or [copyWith].
  ModelCapabilities stampProvenance(
    Map<String, CapabilitySource> fields, {
    DateTime? at,
  }) {
    final now = (at ?? DateTime.now()).millisecondsSinceEpoch;
    return copyWith(
      capabilityProvenance: {
        ...capabilityProvenance,
        for (final entry in fields.entries)
          entry.key: CapabilityProvenance(
            source: entry.value,
            updatedAtMs: now,
          ),
      },
    );
  }

  /// The provenance key the runtime-learning path stamps when the provider
  /// rejects a reasoning LEVEL: the observable consequence is on the
  /// reasoning-effort control as a whole, not on any one level.
  static const String reasoningLearnedField = 'acceptsReasoningEffort';

  /// Reconciles `this` — a snapshot that may have been read before the latest
  /// runtime learning landed — with the [stored] row's learned data, keeping
  /// each learned VALUE together with the provenance entry that explains it.
  ///
  /// [retainLearned] false means the learned data no longer applies (an
  /// explicit clear, or an api-name change that makes the old rejections
  /// meaningless): the learned values are dropped, the generation is bumped so
  /// an in-flight caller re-probes, and every `runtimeLearned` provenance entry
  /// goes with them — provenance describing a value that no longer exists is
  /// worse than no provenance, because it reads as an explanation.
  ///
  /// Only `runtimeLearned` entries are taken from [stored]. Every other source
  /// belongs to whoever is saving (the dialog stamps what it changed and
  /// carries the rest), so pulling those forward would let a stale row
  /// resurrect provenance the save deliberately retired.
  ModelCapabilities mergeLearnedFrom(
    ModelCapabilities stored, {
    required bool retainLearned,
  }) {
    final rejectedParameters = retainLearned
        ? stored.learnedRejectedParameters
        : const <String, String?>{};
    final unsupportedLevels = retainLearned
        ? stored.learnedUnsupportedReasoningLevels
        : const <String>[];

    final provenance = {...capabilityProvenance};
    for (final entry in stored.capabilityProvenance.entries) {
      if (entry.value.source != CapabilitySource.runtimeLearned) continue;
      final mine = provenance[entry.key];
      if (mine == null || entry.value.updatedAtMs > mine.updatedAtMs) {
        provenance[entry.key] = entry.value;
      }
    }
    // A runtimeLearned entry stands only while the learned data it describes
    // does: `learnRejectedParameter` keys its stamp by the parameter name, and
    // `learnRejectedReasoningLevel` stamps [reasoningLearnedField].
    provenance.removeWhere(
      (field, entry) =>
          entry.source == CapabilitySource.runtimeLearned &&
          !rejectedParameters.containsKey(field) &&
          !(field == reasoningLearnedField && unsupportedLevels.isNotEmpty),
    );

    return copyWith(
      learnedRejectedParameters: rejectedParameters,
      learnedUnsupportedReasoningLevels: unsupportedLevels,
      learnedOverrideGeneration: retainLearned
          ? stored.learnedOverrideGeneration
          : stored.learnedOverrideGeneration + 1,
      capabilityProvenance: provenance,
    );
  }

  /// Returns a copy with every provenance entry that was a statement about the
  /// model formerly at this api name retired, so a renamed model does not carry
  /// a stale explanation of its capabilities.
  ///
  /// [CapabilitySource.inferred] was a guess from the OLD name, and
  /// [CapabilitySource.probed] measured the OLD model — pointing either at the
  /// new name would be a claim nothing supports. [CapabilitySource.manual]
  /// survives: the user really did type that value, and the save carries the
  /// value forward with it. [CapabilitySource.runtimeLearned] goes because the
  /// learned data it describes is itself invalidated by a rename (see
  /// [mergeLearnedFrom]).
  ModelCapabilities retireProvenanceForApiNameChange() => copyWith(
    // A documented window belongs to the old ID too. User-entered windows
    // remain intact; the cloud catalog fills the new ID after this save.
    contextWindow:
        capabilityProvenance['contextWindow']?.source ==
                CapabilitySource.inferred &&
            (capabilityProvenance['contextWindow']?.sourceVersion?.startsWith(
                  'buddy-context/',
                ) ??
                false)
        ? 0
        : contextWindow,
    capabilityProvenance: {
      for (final entry in capabilityProvenance.entries)
        if (switch (entry.value.source) {
          CapabilitySource.manual => true,
          CapabilitySource.inferred => false,
          CapabilitySource.probed => false,
          CapabilitySource.runtimeLearned => false,
        })
          entry.key: entry.value,
    },
  );

  factory ModelCapabilities.fromJson(Map<String, dynamic> json) =>
      ModelCapabilities(
        contextWindow: (json['contextWindow'] as num?)?.toInt() ?? 0,
        maxOutputTokens: (json['maxOutputTokens'] as num?)?.toInt() ?? 0,
        tools: json['tools'] as bool? ?? false,
        vision: json['vision'] as bool? ?? false,
        documents: json['documents'] as bool? ?? false,
        video: json['video'] as bool? ?? false,
        acceptsReasoningEffort: json['reasoning'] as bool? ?? false,
        // Falls back to `reasoning` for models saved before this field existed.
        reasoningOutput:
            json['reasoningOutput'] as bool? ??
            (json['reasoning'] as bool? ?? false),
        acceptsTemperature: json['acceptsTemperature'] as bool? ?? true,
        imageGen: json['imageGen'] as bool? ?? false,
        imageEdit: json['imageEdit'] as bool? ?? false,
        audioIn: json['audioIn'] as bool? ?? false,
        audioOut: json['audioOut'] as bool? ?? false,
        imageEndpoint: _endpointFromName(json['imageEndpoint'] as String?),
        imageParamStyle: _styleFromName(json['imageParamStyle'] as String?),
        imageSizes: _stringList(json['imageSizes']),
        imageAspectRatios: _stringList(json['imageAspectRatios']),
        imageResolutions: _stringList(json['imageResolutions']),
        imageNativeBatch: json['imageNativeBatch'] as bool? ?? false,
        learnedRejectedParameters: _nullableStringMap(
          json['learnedRejectedParameters'],
        ),
        supportedReasoningLevels: _stringList(json['supportedReasoningLevels']),
        unsupportedReasoningLevels: _stringList(
          json['unsupportedReasoningLevels'],
        ),
        learnedUnsupportedReasoningLevels: _stringList(
          json['learnedUnsupportedReasoningLevels'],
        ),
        learnedOverrideGeneration:
            (json['learnedOverrideGeneration'] as num?)?.toInt() ?? 0,
        capabilityProvenance: _provenanceMap(json['capabilityProvenance']),
      );

  static List<String> _stringList(dynamic v) =>
      v is List ? v.map((e) => e.toString()).toList() : const [];

  static Map<String, String?> _nullableStringMap(dynamic value) {
    if (value is! Map) return const {};
    return {
      for (final entry in value.entries)
        if (entry.key is String &&
            (entry.value == null || entry.value is String))
          entry.key as String: entry.value as String?,
    };
  }

  /// Best-effort decode of the `capabilityProvenance` field. Unrecognized
  /// entries (a renamed source, a malformed value) are DROPPED individually
  /// rather than failing the whole map — this field is purely informational,
  /// so losing one stale entry is harmless, while a config saved before this
  /// field existed simply decodes to an empty map (backward compatible).
  static Map<String, CapabilityProvenance> _provenanceMap(dynamic value) {
    if (value is! Map) return const {};
    final out = <String, CapabilityProvenance>{};
    for (final entry in value.entries) {
      if (entry.key is! String) continue;
      final provenance = CapabilityProvenance.tryFromJson(entry.value);
      if (provenance != null) out[entry.key as String] = provenance;
    }
    return out;
  }

  List<ReasoningEffort> get availableReasoningEfforts {
    final rejected = {
      ...unsupportedReasoningLevels,
      ...learnedUnsupportedReasoningLevels,
    };
    final detected = supportedReasoningLevels
        .map(
          (name) =>
              ReasoningEffort.values.where((e) => e.name == name).firstOrNull,
        )
        .whereType<ReasoningEffort>()
        .where((effort) => !rejected.contains(effort.name))
        .toList();
    if (supportedReasoningLevels.isNotEmpty) return detected;
    return ReasoningEffort.values
        .where((effort) => !rejected.contains(effort.name))
        .toList();
  }

  /// Applies documented native tiers at use time without replacing stored
  /// manual/probed lists or learned rejections. Unknown endpoints retain them.
  List<ReasoningEffort> availableReasoningEffortsForModel(String apiName) {
    final documented = ReasoningProfile.supportedLevels(apiName);
    final available = availableReasoningEfforts;
    return documented == null
        ? available
        : available.where(documented.contains).toList();
  }

  ReasoningEffort? closestReasoningEffort(
    ReasoningEffort? requested, {
    String? apiName,
    Set<ReasoningEffort> additionallyUnsupported = const {},
  }) {
    if (requested == null || !acceptsReasoningEffort) return null;
    final available =
        (apiName == null
                ? availableReasoningEfforts
                : availableReasoningEffortsForModel(apiName))
            .where((effort) => !additionallyUnsupported.contains(effort))
            .toList();
    if (available.isEmpty) return null;
    if (available.contains(requested)) return requested;
    final effective = apiName == null
        ? requested
        : ReasoningProfile.coerce(apiName, requested);
    if (available.contains(effective)) return effective;
    return available.reduce(
      (best, candidate) =>
          (candidate.index - effective.index).abs() <
              (best.index - effective.index).abs()
          ? candidate
          : best,
    );
  }

  static ImageEndpoint? _endpointFromName(String? name) =>
      ImageEndpoint.values.where((e) => e.name == name).firstOrNull;

  static ImageParamStyle _styleFromName(String? name) =>
      ImageParamStyle.values.firstWhere(
        (e) => e.name == name,
        orElse: () => ImageParamStyle.imageConfig,
      );
}

/// Internal helper bundling inferred image params for [ModelCapabilities.infer].
class _ImageParams {
  const _ImageParams({
    required this.endpoint,
    required this.style,
    this.sizes = const [],
    this.aspectRatios = const [],
    this.resolutions = const [],
    this.nativeBatch = false,
  });
  final ImageEndpoint endpoint;
  final ImageParamStyle style;
  final List<String> sizes;
  final List<String> aspectRatios;
  final List<String> resolutions;
  final bool nativeBatch;
}

class Provider {
  const Provider({
    required this.id,
    required this.name,
    required this.kind,
    required this.baseUrl,
    required this.keyRef,
    this.keyPreview = '',
    this.extraHeaders = const {},
    this.enabled = true,
  });

  final String id;
  final String name;
  final ProviderKind kind;
  final String baseUrl;

  /// Where the API key is stored; empty for a provider saved without one
  /// ([keyless]) and for the on-device provider.
  final String keyRef;
  final String keyPreview;
  final Map<String, String> extraHeaders;
  final bool enabled;

  /// Saved without an API key: an OpenAI-compatible server that needs none,
  /// such as Ollama or LM Studio. Its requests carry no key, it never needs
  /// one added, and on the local network it may use plain HTTP (owner,
  /// 2026-11-29, LAN-HTTP C). A provider whose key a restore left out is
  /// not keyless: it has a key slot, waiting for its key.
  bool get keyless => keyRef.isEmpty && id.isNotEmpty && id != kLocalProviderId;
}

class Model {
  const Model({
    required this.id,
    required this.providerId,
    required this.apiName,
    required this.displayName,
    this.kind = ModelKind.chat,
    this.caps = const ModelCapabilities(),
    this.tagIds = const [],
    this.favorite = false,
    this.lastUsedAt = 0,
  });

  final String id;
  final String providerId;
  final String apiName;
  final String displayName;

  /// What this model does (chat/image/stt/tts/translate). Routes the model to
  /// the right tool and filters model pickers per surface. Defaults to [chat]
  /// (correct for all pre-voice models).
  final ModelKind kind;

  final ModelCapabilities caps;
  final List<String> tagIds;
  final bool favorite;
  final int lastUsedAt;

  Model copyWith({
    String? displayName,
    ModelCapabilities? caps,
    List<String>? tagIds,
  }) => Model(
    id: id,
    providerId: providerId,
    apiName: apiName,
    displayName: displayName ?? this.displayName,
    kind: kind,
    caps: caps ?? this.caps,
    tagIds: tagIds ?? this.tagIds,
    favorite: favorite,
    lastUsedAt: lastUsedAt,
  );

  /// True for downloadable on-device models (served by the synthetic `local`
  /// provider, no API key). Their file state lives in `ModelDownloads`.
  bool get isLocal => providerId == kLocalProviderId;
}

/// The id of the synthetic provider that owns all on-device (downloadable)
/// models. Reuses `ProviderKind.openAiCompatible` but is NEVER network-routed —
/// resolvers branch on [Model.isLocal] / [Model.kind] before adapter selection.
const String kLocalProviderId = 'local';

/// Stable id of the built-in "Local" tag: every on-device model carries it
/// automatically, and a self-hosted language model may carry it by choice. It
/// is the one tag the language-model and voice vocabularies share.
const String kLocalTagId = 'seed_local';

/// Stable ids of the six starter tags Buddy seeds once, at first launch, in
/// this order: Daily, Coding, Vision, Reasoning, Fast and Cheap. The user may
/// delete them like any tag of their own.
const String kDailyTagId = 'seed_daily';
const String kCodingTagId = 'seed_coding';
const String kVisionTagId = 'seed_vision';
const String kReasoningTagId = 'seed_reasoning';
const String kFastTagId = 'seed_fast';
const String kCheapTagId = 'seed_cheap';
const kStarterTagIds = [
  kDailyTagId,
  kCodingTagId,
  kVisionTagId,
  kReasoningTagId,
  kFastTagId,
  kCheapTagId,
];

/// Id prefix marking a tag as VOICE/SPEECH-only.
///
/// Tags live in one table, but the two tag sets are separate vocabularies: STT,
/// TTS, Live and Batch mean nothing to a chat model, and a general tag like
/// Coding means nothing to a voice. Both lists filter on this prefix so
/// neither leaks into the other. Only [kLocalTagId] belongs to both.
const String kVoiceTagIdPrefix = 'vseed_';

/// The predefined voice tags, which voice models get automatically: STT or TTS
/// by kind, and Live or Batch by the modes an STT model supports.
const String kSttTagId = '${kVoiceTagIdPrefix}stt';
const String kTtsTagId = '${kVoiceTagIdPrefix}tts';

/// App-owned tags the user cannot delete: Local and the voice tags.
bool isAppOwnedTag(String id) =>
    id == kLocalTagId || id.startsWith(kVoiceTagIdPrefix);

class Tag {
  const Tag({
    required this.id,
    required this.label,
    required this.colorValue,
    this.sortOrder = 0,
  });

  final String id;
  final String label;
  final int colorValue;
  final int sortOrder;
}

/// Stable id of the built-in "Live" voice tag: an STT model that streams.
const String kLiveTagId = '${kVoiceTagIdPrefix}live';

/// Stable id of the built-in "Batch" voice tag: an STT model that transcribes
/// a whole recording.
const String kBatchTagId = '${kVoiceTagIdPrefix}batch';

/// The predefined voice tags. Every other [kVoiceTagIdPrefix] id is retired:
/// a seed this app no longer defines, or a tag made by hand in the old
/// cloud-speech Tags dialog (`vseed_<timestamp>`). Startup prunes those once,
/// and restoring a backup made before that skips them.
const Set<String> kPredefinedVoiceTagIds = {
  kSttTagId,
  kTtsTagId,
  kLiveTagId,
  kBatchTagId,
};

bool isRetiredVoiceTagId(String id) =>
    id.startsWith(kVoiceTagIdPrefix) && !kPredefinedVoiceTagIds.contains(id);

/// The label to SHOW for a [Tag].
///
/// [Tag.label] is what the DATABASE stores, and for a tag the user typed
/// themselves it is also the only copy there is — translating "MyFavorites"
/// would rename something that does not exist in any other language. But some
/// tags are APP-OWNED seeds, not user data: "Local" (id [kLocalTagId]), "Live"
/// and "Batch" (ids [kLiveTagId] / [kBatchTagId]), and the six starter tags
/// ([kStarterTagIds]; owner, 2026-11-24, SET-47 line 9 A). Those are resolved
/// by their STABLE ID here so a Chinese screen reads 本地/实时/批处理 and
/// 日常/编程/… instead of the seeded English string. STT and TTS are the same
/// in both languages. [Tag.label] itself, and every tag the user made, is
/// untouched.
String tagLabel(AppLocalizations l10n, Tag tag) => switch (tag.id) {
  kLocalTagId => l10n.tagLabelLocal,
  kLiveTagId => l10n.tagLabelLive,
  kBatchTagId => l10n.tagLabelBatch,
  kDailyTagId => l10n.tagLabelDaily,
  kCodingTagId => l10n.tagLabelCoding,
  kVisionTagId => l10n.tagLabelVision,
  kReasoningTagId => l10n.tagLabelReasoning,
  kFastTagId => l10n.tagLabelFast,
  kCheapTagId => l10n.tagLabelCheap,
  _ => tag.label,
};
