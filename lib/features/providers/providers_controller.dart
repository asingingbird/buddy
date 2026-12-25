import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../../core/remote_endpoint.dart';
import '../../core/stable_sort.dart';
import '../../data/repos/provider_repo.dart';
import '../../data/repos/repos_provider.dart';
import '../../data/secure/mask_secret.dart';
import '../../domain/entities/provider.dart' as ent;
import '../../domain/llm/llm.dart';
import '../../l10n/app_localizations.dart';
import '../../services/credentials/provider_credentials_service.dart';
import '../../services/llm/anthropic/anthropic_adapter.dart';
import '../../services/llm/api_client.dart';
import '../../services/llm/google/google_genai_adapter.dart';
import '../../services/llm/known_context_limits.dart';
import '../../services/llm/llm_service.dart' show LlmCancelToken;
import '../../services/llm/llm_service_provider.dart';
import '../../services/llm/openai/openai_adapter.dart';
import '../../services/models/model_auto_tags.dart';
import '../../services/notification/durable_removal.dart';
import '../../services/notification/report.dart';
import '../../services/settings/app_localizations_provider.dart';
import '../../services/speech/cloud/cloud_speech_adapter.dart'
    show kVoiceVendorTag;
import '../../services/speech/models/speech_model_catalog.dart';
import '../../services/speech/speech_service_provider.dart';
import '../../ui/tag_content_palette.dart';
import '../models/model_display_name.dart';

export '../../data/secure/mask_secret.dart' show maskSecret;

/// The canonical default API base URL for a provider [kind], or '' when there
/// is none (openAiCompatible). Shared by the controller (to persist
/// a default when the user leaves the field blank) and the settings UI (to show
/// it as a hint placeholder). Keeping it in one place stops the two from
/// drifting.
String defaultBaseUrlFor(ProviderKind kind) => switch (kind) {
  ProviderKind.openai => 'https://api.openai.com',
  ProviderKind.anthropic => 'https://api.anthropic.com',
  ProviderKind.googleGenAI => 'https://generativelanguage.googleapis.com',
  ProviderKind.openAiCompatible => '',
};

/// Whether a provider of [kind] may be saved without an API key: an
/// OpenAI-compatible server such as Ollama or LM Studio, which needs none
/// unless one is turned on in it. A vendor's own API, and a cloud speech
/// service ([kVoiceVendorTag] in [extraHeaders]), always needs one.
bool providerKeyOptional(
  ProviderKind kind, {
  Map<String, String> extraHeaders = const {},
}) =>
    kind == ProviderKind.openAiCompatible &&
    !extraHeaders.containsKey(kVoiceVendorTag);

/// Whether [model] can answer text: a language model that isn't an image
/// model. Draw's image models are saved with the chat kind and `imageGen`, so
/// the kind alone lets one into the text tools' pickers and, once Draw used it
/// last, makes it Chat's default.
bool isChatModel(ent.Model model) =>
    model.kind == ModelKind.chat && !model.caps.imageGen;

/// How a tool names [model] in its settings and a model picker reports it:
/// `providerId/modelId`.
String modelRefOf(ent.Model model) => '${model.providerId}/${model.id}';

class ProvidersState {
  const ProvidersState({
    this.providers = const [],
    this.models = const [],
    this.tags = const [],
    this.voiceTags = const [],
    this.pinnedTagIds = const {},
    this.pinnedModelRefs = const [],
  });

  final List<ent.Provider> providers;
  final List<ent.Model> models;

  /// LANGUAGE-model tags (Local, Coding, Vision …), the pinned first.
  /// Excludes the voice vocabulary.
  final List<ent.Tag> tags;

  /// The [tags] pinned in Manage tags' editor (owner, 2026-11-20).
  final Set<String> pinnedTagIds;

  /// The models the user pinned in a model picker, as `providerId/modelId`,
  /// in the order they were pinned: one list for every picker, each showing
  /// the ones its filter keeps first (owner, 2026-12-01). Only [models]'
  /// own: a pin of a model that is gone is dropped as it is read.
  final List<String> pinnedModelRefs;

  /// This state with [refs] as its [pinnedModelRefs].
  ProvidersState withPinnedModels(List<String> refs) => ProvidersState(
    providers: providers,
    models: models,
    tags: tags,
    voiceTags: voiceTags,
    pinnedTagIds: pinnedTagIds,
    pinnedModelRefs: List.unmodifiable(refs),
  );

  /// The VOICE vocabulary, all predefined and assigned automatically (see
  /// `withAutoTags`): Local, the one tag shared with [tags], then STT, TTS,
  /// Live and Batch.
  final List<ent.Tag> voiceTags;

  List<ent.Model> modelsFor(String providerId) =>
      models.where((m) => m.providerId == providerId).toList();

  /// Models of a given modality (chat/image/stt/tts/translate).
  List<ent.Model> modelsOfKind(ModelKind kind) =>
      models.where((m) => m.kind == kind).toList();

  /// On-device (downloadable) models — those owned by the synthetic `local`
  /// provider. Their file/download state lives in `ModelDownloads`.
  List<ent.Model> get localModels => models.where((m) => m.isLocal).toList();

  /// Provider-served models (everything that is NOT on-device).
  List<ent.Model> get remoteModels => models.where((m) => !m.isLocal).toList();

  /// Models that have been used at least once, most-recent first.
  List<ent.Model> recentlyUsedModels({int limit = 5}) {
    final used = models.where((m) => m.lastUsedAt > 0).toList()
      ..sort((a, b) => b.lastUsedAt.compareTo(a.lastUsedAt));
    return used.take(limit).toList();
  }

  /// Most-recently-added models first. Model ids are creation microsecond
  /// timestamps, so a descending id sort gives newest-added order; an
  /// on-device model's id is a catalog name, which sorts last.
  ///
  /// With [where], only the models it keeps, before the cut: a picker's
  /// own, so models of other kinds added after them don't push them out
  /// (owner, 2026-11-25, XC-70.10 A).
  List<ent.Model> recentlyAddedModels({
    int limit = 5,
    bool Function(ent.Model)? where,
  }) {
    int age(ent.Model m) => int.tryParse(m.id) ?? 0;
    // Stable: models whose ids give no age keep their listed order
    // (XC-73.9 A).
    final sorted = stableSorted(
      where == null ? models : models.where(where),
      (a, b) => age(b).compareTo(age(a)),
    );
    return sorted.take(limit).toList();
  }

  ent.Tag? tagById(String id) => tags.where((t) => t.id == id).firstOrNull;
}

class ProvidersController extends AsyncNotifier<ProvidersState> {
  ProviderRepo get _repo => ref.read(providerRepoProvider);
  ProviderCredentialsService get _keys =>
      ref.read(providerCredentialsServiceProvider);
  final _removedProviders = <String>{};
  final _removedModels = <String>{};
  final _removedTags = <String>{};

  /// Set while the lists may leave out a stored item: an Undo put it back but
  /// the reload after it failed, or they failed to load at all. The lists
  /// then reload when next shown (a screen that shows them opens), not only
  /// at the next change (SET-33 line 15, SET-57 line 11).
  var _reloadWhenShown = false;

  @override
  Future<ProvidersState> build() async {
    ref.onAddListener(() {
      if (!_reloadWhenShown) return;
      _reloadWhenShown = false;
      // After the build that started listening, which mustn't change state.
      Future.microtask(_reloadStale);
    });
    try {
      final loaded = await _load();
      _reloadWhenShown = false;
      return loaded;
    } on Object {
      // A load that failed for good (past Riverpod's retries, or an Error,
      // which it never retries) would otherwise stay failed until Buddy
      // restarts: every page showing the lists says it couldn't load them.
      _reloadWhenShown = true;
      rethrow;
    }
  }

  /// Predefined starter tags offered on first launch. Users can delete these
  /// or add their own; the seed only runs once (guarded by an AppMeta flag).
  /// Each is stored with its English label and shown by its id in the app's
  /// language ([ent.tagLabel]).
  static const _defaultTags = <(String, String, int)>[
    (ent.kDailyTagId, 'Daily', TagContentPalette.blue),
    (ent.kCodingTagId, 'Coding', TagContentPalette.green),
    (ent.kVisionTagId, 'Vision', TagContentPalette.cyan),
    (ent.kReasoningTagId, 'Reasoning', TagContentPalette.purple),
    (ent.kFastTagId, 'Fast', TagContentPalette.yellow),
    (ent.kCheapTagId, 'Cheap', TagContentPalette.pink),
  ];

  Future<ProvidersState> _load() async {
    final repo = _repo;
    await _seedDefaultTags();
    if (!ref.mounted) return const ProvidersState();
    await _ensureVoiceTags();
    if (!ref.mounted) return const ProvidersState();
    await _pruneStaleVoiceTags();
    if (!ref.mounted) return const ProvidersState();
    await _pruneHandmadeVoiceTags();
    if (!ref.mounted) return const ProvidersState();
    await _keys.remaskSavedKeys(_repo);
    if (!ref.mounted) return const ProvidersState();
    // Ensure the synthetic `local` provider exists (owns on-device models).
    // Idempotent; re-seeds if a stray delete ever removed it.
    await repo.ensureLocalProvider();
    if (!ref.mounted) return const ProvidersState();
    final providers = await repo.allProviders();
    if (!ref.mounted) return const ProvidersState();
    final providerById = {
      for (final provider in providers) provider.id: provider,
    };
    final storedModels = await repo.allModels();
    if (!ref.mounted) return const ProvidersState();
    final models = <ent.Model>[];
    for (final model in storedModels) {
      final provider = providerById[model.providerId];
      if (provider == null) continue;
      final seeded = seedKnownCloudContext(provider, model.apiName, model.caps);
      final effective = identical(seeded, model.caps)
          ? model
          : model.copyWith(caps: seeded);
      if (!identical(effective, model)) {
        await repo.upsertModel(effective);
        if (!ref.mounted) return const ProvidersState();
      }
      models.add(withAutoTags(_withCatalogName(effective)));
    }
    // Two vocabularies from one table: language-model tags here, the voice set
    // (Local, STT, TTS, Live, Batch) in voiceTags. See kVoiceTagIdPrefix.
    final all = await repo.allTags();
    if (!ref.mounted) return const ProvidersState();
    final pins = await _readTagPins();
    if (!ref.mounted) return const ProvidersState();
    final language = [
      for (final t in all)
        if (!t.id.startsWith(ent.kVoiceTagIdPrefix)) t,
    ];
    final languageIds = {for (final t in language) t.id};
    _pinnedTags = [
      for (final id in pins)
        if (languageIds.contains(id)) id,
    ];
    final tags = [
      for (final id in _pinnedTags) language.firstWhere((t) => t.id == id),
      for (final t in language)
        if (!_pinnedTags.contains(t.id)) t,
    ];
    _tagOrder = [for (final t in tags) t.id];
    final byId = {for (final t in all) t.id: t};
    final voiceTags = [
      for (final id in [ent.kLocalTagId, for (final s in _voiceTagSeeds) s.id])
        ?byId[id],
    ];
    _modelPins ??= await _readModelPins({
      for (final m in models) modelRefOf(m),
    });
    if (!ref.mounted) return const ProvidersState();
    final visible = models
        .where(
          (m) =>
              !_removedModels.contains(m.id) &&
              !_removedProviders.contains(m.providerId),
        )
        .map(
          (m) => m.tagIds.any(_removedTags.contains)
              ? m.copyWith(
                  tagIds: m.tagIds
                      .where((id) => !_removedTags.contains(id))
                      .toList(),
                )
              : m,
        )
        .toList();
    return ProvidersState(
      providers: providers
          .where((p) => !_removedProviders.contains(p.id))
          .toList(),
      models: visible,
      tags: tags.where((t) => !_removedTags.contains(t.id)).toList(),
      voiceTags: voiceTags.where((t) => !_removedTags.contains(t.id)).toList(),
      pinnedTagIds: {..._pinnedTags},
    ).withPinnedModels(_shownModelPins(visible));
  }

  /// An on-device model shows the catalog's name, which the app owns: a saved
  /// row keeps the name it was created with, and the user can't rename it.
  static ent.Model _withCatalogName(ent.Model m) {
    if (!m.isLocal) return m;
    final name = SpeechModelCatalog.byId(m.id)?.displayName;
    return name == null || name == m.displayName
        ? m
        : m.copyWith(displayName: name);
  }

  /// The predefined VOICE tags (see [ent.kVoiceTagIdPrefix]). App-owned: kept
  /// as defined here on every load, so they can't drift or go missing.
  ///
  /// Kept here — app-wide, on the providers controller — rather than in the
  /// voice settings screen, which only runs if the user happens to open it.
  static const _voiceTagSeeds = <({String id, String label, int color})>[
    (id: ent.kSttTagId, label: 'STT', color: TagContentPalette.blue),
    (id: ent.kTtsTagId, label: 'TTS', color: TagContentPalette.pink),
    (id: ent.kLiveTagId, label: 'Live', color: TagContentPalette.cyan),
    (id: ent.kBatchTagId, label: 'Batch', color: TagContentPalette.orange),
  ];

  Future<void> _ensureVoiceTags() async {
    final stored = {for (final t in await _repo.allTags()) t.id: t};
    if (!ref.mounted) return;
    var order = 0;
    for (final seed in _voiceTagSeeds) {
      final tag = ent.Tag(
        id: seed.id,
        label: seed.label,
        colorValue: seed.color,
        sortOrder: order++,
      );
      final current = stored[seed.id];
      if (current != null &&
          current.label == tag.label &&
          current.colorValue == tag.colorValue &&
          current.sortOrder == tag.sortOrder) {
        continue;
      }
      await _repo.upsertTag(tag);
      if (!ref.mounted) return;
    }
  }

  /// Voice tags this app no longer defines.
  ///
  /// Earlier builds seeded Fast and Multilingual into the VOICE vocabulary as
  /// well, so those labels appeared twice wherever tags are listed. Pruning lives
  /// here — on the providers controller, which loads app-wide — rather than in the
  /// voice settings screen, which only runs if the user happens to open it.
  static const _retiredVoiceTagIds = <String>{
    '${ent.kVoiceTagIdPrefix}fast',
    '${ent.kVoiceTagIdPrefix}multilingual',
    '${ent.kVoiceTagIdPrefix}streaming',
  };

  Future<void> _pruneStaleVoiceTags() async {
    if (await _repo.getMeta('voice_tags_pruned_v1') == 'true') return;
    if (!ref.mounted) return;
    for (final id in _retiredVoiceTagIds) {
      await _repo.deleteTag(id);
      if (!ref.mounted) return;
    }
    await _repo.setMeta('voice_tags_pruned_v1', 'true');
  }

  Future<void> _pruneHandmadeVoiceTags() async {
    if (await _repo.getMeta('handmade_voice_tags_pruned_v1') == 'true') return;
    for (final model in await _repo.allModels()) {
      if (model.tagIds.any(ent.isRetiredVoiceTagId)) {
        await _repo.upsertModel(
          model.copyWith(
            tagIds: model.tagIds
                .where((id) => !ent.isRetiredVoiceTagId(id))
                .toList(),
          ),
        );
      }
    }
    for (final tag in await _repo.allTags()) {
      if (ent.isRetiredVoiceTagId(tag.id)) {
        await _repo.deleteTag(tag.id);
      }
    }
    await _repo.setMeta('handmade_voice_tags_pruned_v1', 'true');
  }

  Future<void> _seedDefaultTags() async {
    if (await _repo.getMeta('tags_seeded') == 'true') return;
    if (!ref.mounted) return;
    var order = 0;
    for (final (id, label, color) in _defaultTags) {
      await _repo.upsertTag(
        ent.Tag(id: id, label: label, colorValue: color, sortOrder: order++),
      );
      if (!ref.mounted) return;
    }
    await _repo.setMeta('tags_seeded', 'true');
  }

  Future<void> _refresh() async {
    if (!ref.mounted) return;
    final loaded = await _load();
    if (!ref.mounted) return;
    state = AsyncData(loaded);
    _reloadWhenShown = false;
  }

  /// The reload [_reloadWhenShown] asks for. Its failure was already said
  /// (after the Undo, or by the page for a failed load), so it is only
  /// logged, and the next showing tries again.
  Future<void> _reloadStale() async {
    try {
      await _refresh();
    } on Object catch (error, stack) {
      _reloadWhenShown = true;
      AppLog.error('provider', 'stale list reload failed', error, stack);
    }
  }

  APIClient _adapterFor(ProviderKind kind) => switch (kind) {
    ProviderKind.anthropic => AnthropicAdapter(),
    ProviderKind.openai => OpenAiAdapter(),
    ProviderKind.googleGenAI => GoogleGenAiAdapter(),
    _ => OpenAiAdapter(kind: ProviderKind.openAiCompatible),
  };

  String _defaultBaseUrl(ProviderKind kind) => defaultBaseUrlFor(kind);

  Future<void> addProvider({
    required String name,
    required ProviderKind kind,
    required String apiKey,
    String? baseUrl,
    Map<String, String> extraHeaders = const {},
  }) async {
    final key = apiKey.trim();
    if (key.isEmpty && !providerKeyOptional(kind, extraHeaders: extraHeaders)) {
      throw ArgumentError.value(apiKey, 'apiKey', 'An API key is required.');
    }
    // Enforce endpoint security BEFORE touching the secure store, so an
    // unsafe destination cannot leave an orphaned secret. Syntax is not checked.
    final resolvedBaseUrl = kind == ProviderKind.openAiCompatible
        ? requireSafeRemoteEndpoint(baseUrl ?? '', withKey: key.isNotEmpty)
        : (baseUrl == null || baseUrl.isEmpty)
        ? _defaultBaseUrl(kind)
        : requireSafeRemoteEndpoint(baseUrl, withKey: key.isNotEmpty);

    final id = DateTime.now().microsecondsSinceEpoch.toString();
    // Saved without a key, a provider has no key slot (ent.Provider.keyless).
    final keyRef = key.isEmpty ? '' : '$id.key';
    if (key.isNotEmpty) await _keys.write(keyRef, key);
    try {
      await _repo.upsertProvider(
        ent.Provider(
          id: id,
          name: name.trim(),
          kind: kind,
          baseUrl: resolvedBaseUrl,
          keyRef: keyRef,
          keyPreview: maskSecret(key) ?? '',
          extraHeaders: extraHeaders,
        ),
      );
    } catch (error, stackTrace) {
      // Compensate: the row was never created, so the secret must not linger.
      try {
        if (key.isNotEmpty) await _keys.delete(keyRef);
      } catch (cleanupError) {
        AppLog.logLazy(
          'provider',
          () =>
              'failed to remove a key after provider save failed: '
              '$cleanupError',
        );
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
    await _refresh();
  }

  /// Reloads the lists with [id] hidden as removed. A reload that fails (a
  /// locked database) takes [id] out of [removed] again before rethrowing, so
  /// the removal can be tried again and no later reload hides an item that
  /// was never offered for removal.
  Future<void> _refreshWithout(Set<String> removed, String id) async {
    try {
      await _refresh();
    } on Object {
      removed.remove(id);
      rethrow;
    }
  }

  /// Reloads the lists once an Undo (or a failed commit) has put an item
  /// back. A reload that fails is logged and said in the screen's own words
  /// for a list that can't be loaded, rather than left uncaught; the item,
  /// still stored, shows again at the next reload, which also comes when the
  /// lists are next shown.
  Future<void> _refreshRestored() async {
    try {
      await _refresh();
    } on Object catch (error, stack) {
      _reloadWhenShown = true;
      if (!ref.mounted) {
        AppLog.error('provider', 'list reload after Undo failed', error, stack);
        return;
      }
      Report.error(
        ref,
        'provider',
        ref.read(appLocalizationsProvider).modelCatalogLoadFailed,
        error: error,
        stack: stack,
      );
    }
  }

  /// Reloads the lists after a commit deleted the item, which they already
  /// leave out. A reload that fails is only logged: the removal itself was
  /// written, so it isn't reported as failed or undone (REG-237).
  Future<void> _refreshCommitted() async {
    try {
      await _refresh();
    } on Object catch (error, stack) {
      AppLog.error(
        'provider',
        'list reload after removal failed',
        error,
        stack,
      );
    }
  }

  Future<void> deleteProvider(ent.Provider p) async {
    // The synthetic `local` provider owns all on-device models — never delete it
    // (would orphan every downloaded voice model). Guarded here + in the UI.
    if (p.id == ent.kLocalProviderId) return;
    if (!_removedProviders.add(p.id)) return;
    for (final model in state.value?.modelsFor(p.id) ?? <ent.Model>[]) {
      if (ref.read(llmServiceProvider.exists)) {
        ref.read(llmServiceProvider).cancelRequestsFor('${p.id}/${model.id}');
      }
    }
    await _refreshWithout(_removedProviders, p.id);
    unawaited(
      ref
          .read(durableRemovalServiceProvider)
          .offer(
            successMessage: ref
                .read(appLocalizationsProvider)
                .removalItemRemoved,
            failureMessage: ref
                .read(appLocalizationsProvider)
                .providerRemoveFailed,
            restore: () {
              _removedProviders.remove(p.id);
              unawaited(_refreshRestored());
            },
            commit: () async {
              await _repo.deleteProvider(p.id);
              _removedProviders.remove(p.id);
              try {
                if (p.keyRef.isNotEmpty) await _keys.delete(p.keyRef);
              } on Object catch (error, stack) {
                AppLog.error('provider', 'key cleanup failed', error, stack);
              }
              await _refreshCommitted();
            },
          ),
    );
  }

  Future<void> addModel({
    required String providerId,
    required String apiName,
    required String displayName,
    ModelKind kind = ModelKind.chat,
    ent.ModelCapabilities? caps,
    List<String> tagIds = const [],
  }) async {
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final provider = (await _repo.allProviders())
        .where((p) => p.id == providerId)
        .firstOrNull;
    final initial = caps ?? ent.ModelCapabilities.infer(apiName);
    await _repo.upsertModel(
      ent.Model(
        id: id,
        providerId: providerId,
        apiName: apiName,
        displayName: displayName.isEmpty
            ? readableModelName(apiName)
            : displayName,
        kind: kind,
        caps: provider == null
            ? initial
            : seedKnownCloudContext(provider, apiName, initial),
        tagIds: tagIds,
      ),
    );
    await _refresh();
  }

  /// Updates a provider's editable fields. If [newKey] is non-null and
  /// non-empty, the stored secret and masked preview are refreshed too.
  ///
  /// [removeKey] drops the saved key of an OpenAI-compatible provider: it is
  /// then saved as one added without a key (no key slot, no Authorization
  /// header, plain HTTP at a local network address), and the secret is
  /// deleted once the row is saved (owner, 2026-11-30, REMOVE-KEY A). A key
  /// typed in the same save replaces instead.
  Future<void> updateProvider(
    ent.Provider p, {
    required String name,
    required String baseUrl,
    String? newKey,
    bool removeKey = false,
  }) async {
    final trimmedKey = newKey?.trim();
    final changingKey = trimmedKey != null && trimmedKey.isNotEmpty;
    final removingKey =
        removeKey && !changingKey && p.kind == ProviderKind.openAiCompatible;
    // Reject unsafe destinations before mutating the secure store, with the
    // key the provider will have: the one typed, else the saved one. URL
    // drafts are otherwise preserved; connection errors belong to the
    // transport.
    final withKey =
        changingKey ||
        (!removingKey &&
            (p.keyPreview.isNotEmpty || await _keys.hasSaved(p.keyRef)));
    final resolvedBaseUrl = p.kind == ProviderKind.openAiCompatible
        ? requireSafeRemoteEndpoint(baseUrl, withKey: withKey)
        : baseUrl.isEmpty
        ? _defaultBaseUrl(p.kind)
        : requireSafeRemoteEndpoint(baseUrl, withKey: withKey);

    // A provider saved without a key gets a slot for the one typed.
    final keyRef = removingKey
        ? ''
        : p.keyRef.isEmpty && changingKey
        ? '${p.id}.key'
        : p.keyRef;
    // Capture the prior secret BEFORE overwriting it, so a failed save can be
    // compensated by restoring exactly what was there before.
    final keyChange = await _keys.stageChange(
      keyRef,
      changingKey ? trimmedKey : null,
    );
    var preview = removingKey ? '' : p.keyPreview;
    if (changingKey) {
      preview = maskSecret(trimmedKey) ?? '';
    }
    try {
      await _repo.upsertProvider(
        ent.Provider(
          id: p.id,
          name: name.trim().isEmpty ? p.name : name.trim(),
          kind: p.kind,
          baseUrl: resolvedBaseUrl,
          keyRef: keyRef,
          keyPreview: preview,
          extraHeaders: p.extraHeaders,
          enabled: p.enabled,
        ),
      );
    } catch (error, stackTrace) {
      // Compensate: restore the previous secret so a failed save doesn't
      // leave the new key live under the old row's stale preview.
      if (changingKey) {
        try {
          await _keys.rollback(keyChange);
        } catch (cleanupError) {
          AppLog.logLazy(
            'provider',
            () =>
                'failed to restore a key after provider save failed: '
                '$cleanupError',
          );
        }
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
    if (removingKey && p.keyRef.isNotEmpty) {
      // After the row no longer points at it; a failure leaves an unused
      // secret, never a provider without its key.
      try {
        await _keys.delete(p.keyRef);
      } catch (error) {
        AppLog.logLazy(
          'provider',
          () => 'failed to delete a removed key: $error',
        );
      }
    }
    await _refresh();
  }

  /// Updates a model's apiName / displayName (id and provider are preserved).
  ///
  /// [clearLearnedOverrides] forwards an explicit "wipe the learned rejected
  /// params / unsupported reasoning levels" intent to the repo, applied
  /// atomically as part of this same save — see
  /// [ProviderRepo.updateModelPreservingLearned] for why it must not be
  /// inferred from the passed [caps].
  Future<void> updateModel(
    ent.Model m, {
    required String apiName,
    required String displayName,
    ent.ModelCapabilities? caps,
    List<String>? tagIds,
    bool clearLearnedOverrides = false,
  }) async {
    await _repo.updateModelPreservingLearned(
      ent.Model(
        id: m.id,
        providerId: m.providerId,
        apiName: apiName.isEmpty ? m.apiName : apiName,
        displayName: displayName.isNotEmpty
            ? displayName
            : readableModelName(apiName.isEmpty ? m.apiName : apiName),
        // Model.kind defaults to chat, so it MUST be carried over explicitly —
        // omitting it silently converted stt/tts/image models into chat models
        // (which then vanished from kind-filtered lists).
        kind: m.kind,
        caps: caps ?? m.caps,
        tagIds: await _retainedTags(m.id, tagIds ?? m.tagIds),
        favorite: m.favorite,
        lastUsedAt: m.lastUsedAt,
      ),
      clearLearnedOverrides: clearLearnedOverrides,
    );
    await _refresh();
  }

  Future<void> deleteModel(ent.Model m) async {
    if (!_removedModels.add(m.id)) return;
    if (ref.read(llmServiceProvider.exists)) {
      ref.read(llmServiceProvider).cancelRequestsFor('${m.providerId}/${m.id}');
    }
    await _refreshWithout(_removedModels, m.id);
    unawaited(
      ref
          .read(durableRemovalServiceProvider)
          .offer(
            successMessage: ref
                .read(appLocalizationsProvider)
                .removalItemRemoved,
            failureMessage: ref
                .read(appLocalizationsProvider)
                .modelRemoveFailed,
            restore: () {
              _removedModels.remove(m.id);
              unawaited(_refreshRestored());
            },
            commit: () async {
              await _repo.deleteModel(m.id);
              _removedModels.remove(m.id);
              await _refreshCommitted();
            },
          ),
    );
  }

  Future<ProviderProbeResult> probeEdit(
    ent.Provider provider, {
    required String apiKey,
    required String baseUrl,
    LlmCancelToken? cancelToken,
  }) async {
    final url = baseUrl.isEmpty
        ? defaultBaseUrlFor(provider.kind)
        : requireSafeRemoteEndpoint(
            baseUrl,
            withKey: apiKey.trim().isNotEmpty || provider.keyPreview.isNotEmpty,
          );
    final voiceVendor = provider.extraHeaders['x-voice-vendor'];
    if (voiceVendor != null) {
      final adapter = ref.read(cloudSpeechAdaptersProvider)[voiceVendor];
      if (adapter == null) return const ProviderProbeResult(ok: false);
      return _keys.probeEdit(
        _adapterFor(provider.kind),
        provider,
        enteredKey: apiKey,
        baseUrl: url,
        speechAdapter: adapter,
        cancelToken: cancelToken,
      );
    }
    return _keys.probeEdit(
      _adapterFor(provider.kind),
      provider,
      enteredKey: apiKey,
      baseUrl: url,
      cancelToken: cancelToken,
    );
  }

  /// Real capability probe: sends minimal test requests (1px image, tiny PDF,
  /// dummy tool, over-large max_tokens) to detect vision/documents/tools and
  /// the max output cap. Throws on auth/network failure.
  Future<ProbedCapabilities> probeCapabilities(
    ent.Provider p,
    String modelApiName, {
    ProbeTarget? only,
    void Function(ProbeProgress progress)? onProgress,
    LlmCancelToken? cancelToken,
  }) async {
    final result = await _keys.capabilities(
      _adapterFor(p.kind),
      p,
      modelApiName,
      only: only,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
    AppLog.logLazy(
      'probe',
      () =>
          '$modelApiName via ${p.kind.name}: '
          'vision=${result.vision} documents=${result.documents} '
          'tools=${result.tools} reasoning=${result.reasoning} '
          'imageGen=${result.imageGen} imageEdit=${result.imageEdit} '
          'maxOut=${result.maxOutputTokens} errors=${result.errors.length}',
    );
    return result;
  }

  /// Test an unsaved key/kind/baseUrl combination (used by the in-dialog
  /// "Test connection" button before the provider is persisted).
  Future<ProviderProbeResult> probeDraft({
    required ProviderKind kind,
    required String apiKey,
    String? baseUrl,
    LlmCancelToken? cancelToken,
  }) async {
    final key = apiKey.trim();
    if (key.isEmpty && !providerKeyOptional(kind)) {
      return const FailedProviderProbe(LlmError(LlmErrorKind.authMissing, ''));
    }
    return _keys.probeDraft(
      _adapterFor(kind),
      ProviderCredentials(
        apiKey: key,
        baseUrl: kind == ProviderKind.openAiCompatible
            ? requireSafeRemoteEndpoint(baseUrl ?? '', withKey: key.isNotEmpty)
            : (baseUrl == null || baseUrl.isEmpty)
            ? _defaultBaseUrl(kind)
            : requireSafeRemoteEndpoint(baseUrl, withKey: key.isNotEmpty),
      ),
      cancelToken: cancelToken,
    );
  }

  /// Fetches the provider's available model ids via its /models endpoint,
  /// normalizing vendor shapes (strips Google's "models/" prefix). Empty if
  /// the provider exposes no listing. Probe failures are not empty catalogs.
  Future<List<String>> fetchModels(
    ent.Provider p, {
    LlmCancelToken? cancelToken,
  }) async {
    final result = await _keys.probe(
      _adapterFor(p.kind),
      p,
      cancelToken: cancelToken,
    );
    if (result is FailedProviderProbe) throw result.error;
    if (!result.ok) {
      throw LlmError(LlmErrorKind.unknown, result.message ?? '');
    }
    return [
      for (final id in result.models ?? const <String>[])
        id.startsWith('models/') ? id.substring(7) : id,
    ];
  }

  // ---- Tags ----------------------------------------------------------------

  Future<void> createTag(String label, int colorValue) async {
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    await _repo.upsertTag(
      ent.Tag(
        id: id,
        label: label,
        colorValue: colorValue,
        sortOrder: state.value?.tags.length ?? 0,
      ),
    );
    await _refresh();
  }

  static const _tagPinsKey = 'providers.pinnedTags';

  /// The pinned tags' ids, in their order.
  List<String> _pinnedTags = const [];

  /// Every language tag's id as last loaded, the pinned first, including a
  /// tag whose delete can still be undone.
  List<String> _tagOrder = const [];

  /// [ids] with each tag whose delete can still be undone put back in its
  /// place from [before], which holds it: before the first tag that followed
  /// it there, or after the last that preceded it. The lists the editor
  /// reports don't hold such a tag, which it doesn't show.
  List<String> _withPendingTags(List<String> ids, List<String> before) {
    final result = [...ids];
    for (final (index, id) in before.indexed) {
      if (!_removedTags.contains(id) || result.contains(id)) continue;
      final successors = before.skip(index + 1).toSet();
      final next = result.indexWhere(successors.contains);
      if (next >= 0) {
        result.insert(next, id);
        continue;
      }
      final predecessors = before.take(index).toSet();
      result.insert(result.lastIndexWhere(predecessors.contains) + 1, id);
    }
    return result;
  }

  Future<List<String>> _readTagPins() async {
    final raw = await ref.read(settingsRepoProvider).getString(_tagPinsKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      return (jsonDecode(raw) as List).whereType<String>().toList();
    } on FormatException {
      return const [];
    }
  }

  /// Puts the language tags in [order] (ids, the pinned first), [pins]
  /// pinned: their sort order and the pins are saved, so every list of tags
  /// follows. A tag whose delete can still be undone keeps its pin and its
  /// place, so Undo brings it back as it was (SET-47).
  Future<void> _arrangeTags(List<String> order, List<String> pins) async {
    final fullOrder = _withPendingTags(order, _tagOrder);
    final fullPins = _withPendingTags(pins, _pinnedTags);
    var pinned = const <String>[];
    await _repo.transaction(() async {
      // The stored tags, so a tag whose delete was committed meanwhile is
      // not written back.
      final byId = {
        for (final t in await _repo.allTags())
          if (!t.id.startsWith(ent.kVoiceTagIdPrefix)) t.id: t,
      };
      final ids = [
        for (final id in fullOrder)
          if (byId.containsKey(id)) id,
        for (final id in byId.keys)
          if (!fullOrder.contains(id)) id,
      ];
      pinned = [
        for (final id in fullPins)
          if (byId.containsKey(id)) id,
      ];
      final arranged = [
        ...pinned,
        for (final id in ids)
          if (!pinned.contains(id)) id,
      ];
      for (final (i, id) in arranged.indexed) {
        final t = byId[id]!;
        if (t.sortOrder == i) continue;
        await _repo.upsertTag(
          ent.Tag(
            id: t.id,
            label: t.label,
            colorValue: t.colorValue,
            sortOrder: i,
          ),
        );
      }
    });
    await ref
        .read(settingsRepoProvider)
        .setString(_tagPinsKey, jsonEncode(pinned));
    await _refresh();
  }

  /// Reorders the language tags as the editor reports (ids, pinned first):
  /// the pinned keep the order they were dragged into.
  Future<void> reorderTags(List<String> order) => _arrangeTags(order, [
    for (final id in order)
      if (_pinnedTags.contains(id)) id,
  ]);

  /// Pins [id] after the pinned tags, or unpins it to the front of the
  /// others, saying Unpinned with Undo as every unpin does (REG-156).
  Future<void> toggleTagPin(String id) async {
    final before = [
      for (final t in state.value?.tags ?? const <ent.Tag>[]) t.id,
    ];
    if (!before.contains(id)) return;
    final pins = [..._pinnedTags];
    final wasPinned = pins.contains(id);
    final nextPins = wasPinned
        ? [
            for (final p in pins)
              if (p != id) p,
          ]
        : [...pins, id];
    await _arrangeTags([
      ...nextPins,
      if (wasPinned) id,
      for (final t in before)
        if (!nextPins.contains(t) && t != id) t,
    ], nextPins);
    if (!wasPinned || !ref.mounted) return;
    final l10n = ref.read(appLocalizationsProvider);
    unawaited(
      ref
          .read(durableRemovalServiceProvider)
          .offer(
            successMessage: l10n.removalItemUnpinned,
            failureMessage: l10n.removalTagUnpinFailed,
            restore: () => unawaited(_arrangeTags(before, pins)),
            // The unpin was saved at once.
            commit: () async {},
          ),
    );
  }

  static const _modelPinsKey = 'providers.pinnedModels';

  /// The models pinned in the model pickers, by [modelRefOf], in the order
  /// they were pinned; null until the first load reads them.
  List<String>? _modelPins;

  /// Unpins whose Undo is still open: saved until it closes (XC-22), as
  /// Convert's currency pins are.
  final _modelPinRemovals = PendingListRemovals<String>();

  /// The saved model pins, without one of a model that is not among
  /// [stored] (`providerId/modelId`): it is dropped as it is read.
  Future<List<String>> _readModelPins(Set<String> stored) async {
    final raw = await ref.read(settingsRepoProvider).getString(_modelPinsKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final saved = jsonDecode(raw);
      if (saved is! List) return const [];
      return {...saved.whereType<String>().where(stored.contains)}.toList();
    } on FormatException {
      return const [];
    }
  }

  /// The model pins of [models], in their order.
  List<String> _shownModelPins(List<ent.Model> models) {
    final shown = {for (final m in models) modelRefOf(m)};
    return [
      for (final pin in _modelPins ?? const <String>[])
        if (shown.contains(pin)) pin,
    ];
  }

  void _showModelPins() {
    final current = state.value;
    if (current == null) return;
    state = AsyncData(
      current.withPinnedModels(_shownModelPins(current.models)),
    );
  }

  /// Saves the model pins, an unpin whose Undo is open included, leaving out
  /// the pin of a model removed meanwhile.
  Future<void> _persistModelPins() async {
    final stored = {for (final m in await _repo.allModels()) modelRefOf(m)};
    final pins = _modelPins;
    if (pins == null) return;
    _modelPins = [
      for (final pin in pins)
        if (stored.contains(pin)) pin,
    ];
    await ref
        .read(settingsRepoProvider)
        .setString(
          _modelPinsKey,
          jsonEncode([
            for (final pin in _modelPinRemovals.including(
              _modelPins!,
              (p) => p,
            ))
              if (stored.contains(pin)) pin,
          ]),
        );
  }

  /// Pins the model [modelRef] names (`providerId/modelId`) after the
  /// pinned, in every model picker, or unpins it, saying Unpinned with Undo
  /// as every unpin does (REG-156) (owner, 2026-12-01).
  Future<void> toggleModelPin(String modelRef) async {
    final current = state.value;
    final pins = _modelPins;
    if (current == null || pins == null) return;
    PendingRemoval? removal;
    if (pins.contains(modelRef)) {
      removal = _modelPinRemovals.detach(modelRef, pins, (p) => p);
      _modelPins = [
        for (final pin in pins)
          if (pin != modelRef) pin,
      ];
    } else {
      if (!current.models.any((m) => modelRefOf(m) == modelRef)) return;
      _modelPinRemovals.forget(modelRef);
      _modelPins = [...pins, modelRef];
    }
    _showModelPins();
    await _persistModelPins();
    if (removal == null || !ref.mounted) return;
    final l10n = ref.read(appLocalizationsProvider);
    final attempt = removal;
    unawaited(
      ref
          .read(durableRemovalServiceProvider)
          .offer(
            successMessage: l10n.removalItemUnpinned,
            failureMessage: l10n.removalModelUnpinFailed,
            removal: attempt,
            restore: () {
              _modelPins = _modelPinRemovals.restore(
                attempt,
                _modelPins ?? const [],
                (p) => p,
              );
              _showModelPins();
            },
            commit: () => _modelPinRemovals.commit(
              attempt,
              _persistModelPins,
              isActive: () => ref.mounted,
            ),
          ),
    );
  }

  Future<void> deleteTag(String id) async {
    if (ent.isAppOwnedTag(id)) return;
    if (!_removedTags.add(id)) return;
    await _refreshWithout(_removedTags, id);
    unawaited(
      ref
          .read(durableRemovalServiceProvider)
          .offer(
            successMessage: ref
                .read(appLocalizationsProvider)
                .historyItemDeleted,
            failureMessage: ref.read(appLocalizationsProvider).removalTagFailed,
            restore: () {
              _removedTags.remove(id);
              unawaited(_refreshRestored());
            },
            commit: () async {
              await _repo.transaction(() async {
                final models = await _repo.allModels();
                for (final m in models.where((m) => m.tagIds.contains(id))) {
                  await _repo.updateModelPreservingLearned(
                    m.copyWith(tagIds: m.tagIds.where((t) => t != id).toList()),
                  );
                }
                await _repo.deleteTag(id);
              });
              _removedTags.remove(id);
              await _refreshCommitted();
            },
          ),
    );
  }

  Future<List<String>> _retainedTags(String modelId, List<String> tags) async {
    if (_removedTags.isEmpty) return tags;
    final model = (await _repo.allModels())
        .where((m) => m.id == modelId)
        .firstOrNull;
    if (model == null) return tags;
    final retained = [...tags];
    for (final id in model.tagIds.where(_removedTags.contains)) {
      if (!retained.contains(id)) {
        retained.insert(model.tagIds.indexOf(id).clamp(0, retained.length), id);
      }
    }
    return retained;
  }

  Future<void> setModelTags(ent.Model m, List<String> tagIds) async {
    await _repo.updateModelPreservingLearned(
      ent.Model(
        id: m.id,
        providerId: m.providerId,
        apiName: m.apiName,
        displayName: m.displayName,
        kind: m.kind, // preserve: defaults to chat if omitted
        caps: m.caps,
        tagIds: await _retainedTags(m.id, tagIds),
        favorite: m.favorite,
        lastUsedAt: m.lastUsedAt,
      ),
    );
    await _refresh();
  }

  /// Records use now for the picker's most-recent-first main list and Chat's
  /// default model. `modelRef` is "providerId/modelId".
  Future<void> markModelUsed(String modelRef) async {
    if (!ref.mounted) return;
    final repo = _repo;
    final slash = modelRef.indexOf('/');
    if (slash < 0) return;
    final modelId = modelRef.substring(slash + 1);
    final models = await repo.allModels();
    if (!ref.mounted) return;
    final m = models.where((x) => x.id == modelId).firstOrNull;
    if (m == null) return;
    // Use now, but guarantee it's strictly greater than every existing
    // lastUsedAt so back-to-back selections within the same millisecond keep a
    // deterministic most-recent order.
    final maxUsed = models.fold<int>(
      0,
      (mx, x) => x.lastUsedAt > mx ? x.lastUsedAt : mx,
    );
    final now = DateTime.now().millisecondsSinceEpoch;
    final stamp = now > maxUsed ? now : maxUsed + 1;
    await repo.updateModelPreservingLearned(
      ent.Model(
        id: m.id,
        providerId: m.providerId,
        apiName: m.apiName,
        displayName: m.displayName,
        kind: m.kind, // preserve: defaults to chat if omitted
        caps: m.caps,
        tagIds: await _retainedTags(m.id, m.tagIds),
        favorite: m.favorite,
        lastUsedAt: stamp,
      ),
    );
    // Chat and Draw deliberately don't await this preference write. Disposal
    // retires its UI refresh, rather than reading the old provider's Ref.
    if (!ref.mounted) return;
    await _refresh();
  }
}

final providersControllerProvider =
    AsyncNotifierProvider<ProvidersController, ProvidersState>(
      ProvidersController.new,
    );

/// The display name of a stored model ref, without exposing opaque ids.
String modelDisplayName(WidgetRef ref, String modelRef) {
  return ref.read(modelDisplayNameProvider(modelRef)) ??
      AppLocalizations.of(ref.context).removedModel;
}
