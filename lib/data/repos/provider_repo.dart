import 'dart:convert';

import 'package:drift/drift.dart';

import '../../domain/entities/provider.dart';
import '../../domain/llm/llm_enums.dart';
import '../../domain/speech/speech_model.dart';
import '../../ui/tag_content_palette.dart';
import '../db/database.dart' as db;

class ProviderRepo {
  ProviderRepo(this._db);

  final db.AppDatabase _db;

  ProviderKind _kindFromName(String name) => ProviderKind.values.firstWhere(
    (k) => k.name == name,
    orElse: () => ProviderKind.openAiCompatible,
  );

  Provider _toProvider(db.Provider r) => Provider(
    id: r.id,
    name: r.name,
    kind: _kindFromName(r.kind),
    baseUrl: r.baseUrl,
    keyRef: r.keyRef,
    keyPreview: r.keyPreview,
    extraHeaders: (jsonDecode(r.extraHeaders) as Map<String, dynamic>).map(
      (k, v) => MapEntry(k, v.toString()),
    ),
    enabled: r.enabled,
  );

  Model _toModel(db.Model r) => Model(
    id: r.id,
    providerId: r.providerId,
    apiName: r.apiName,
    displayName: r.displayName,
    kind: ModelKindLabel.fromId(r.kind),
    caps:
        ModelCapabilities.fromJson(
              jsonDecode(r.capabilities) as Map<String, dynamic>,
            )
            .refreshCapabilityInference(r.apiName)
            .refreshImageParamInference(r.apiName),
    tagIds: (jsonDecode(r.tagIds) as List).cast<String>(),
    favorite: r.favorite,
    lastUsedAt: r.lastUsedAt,
  );

  Future<List<Provider>> allProviders() async =>
      (await _db.select(_db.providers).get()).map(_toProvider).toList();

  Future<void> upsertProvider(Provider p) => _db
      .into(_db.providers)
      .insertOnConflictUpdate(
        db.ProvidersCompanion.insert(
          id: p.id,
          name: p.name,
          kind: p.kind.name,
          baseUrl: p.baseUrl,
          keyRef: p.keyRef,
          keyPreview: Value(p.keyPreview),
          extraHeaders: Value(jsonEncode(p.extraHeaders)),
          enabled: Value(p.enabled),
        ),
      );

  Future<void> deleteProvider(String id) => _db.transaction(() async {
    await deleteModelsForProvider(id);
    await (_db.delete(_db.providers)..where((p) => p.id.equals(id))).go();
  });

  Future<void> deleteModelsForProvider(String id) async {
    await (_db.delete(
      _db.models,
    )..where((model) => model.providerId.equals(id))).go();
  }

  /// Runs [action] as a single database transaction: either every write it
  /// makes commits, or (on any thrown error, BEFORE or DURING the writes)
  /// none of them do.
  ///
  /// Exists so a config Replace/merge can validate and parse an entire
  /// import payload, then delete the old providers/tags and write the new
  /// ones atomically — a malformed entry partway through no longer leaves
  /// the database with the OLD config already deleted and the NEW one only
  /// half-written. Nests correctly with other repos sharing this same
  /// [db.AppDatabase] (drift supports nested transactions on one connection),
  /// so a caller can freely mix in SessionRepo/DrawingsRepo/etc. calls inside
  /// [action].
  Future<T> transaction<T>(Future<T> Function() action) =>
      _db.transaction(action);

  Future<List<Model>> modelsFor(String providerId) async =>
      (await (_db.select(
            _db.models,
          )..where((m) => m.providerId.equals(providerId))).get())
          .map(_toModel)
          .toList();

  Future<List<Model>> allModels() async =>
      (await _db.select(_db.models).get()).map(_toModel).toList();

  Future<void> upsertModel(Model m) => _db
      .into(_db.models)
      .insertOnConflictUpdate(
        db.ModelsCompanion.insert(
          id: m.id,
          providerId: m.providerId,
          apiName: m.apiName,
          displayName: m.displayName,
          kind: Value(m.kind.id),
          capabilities: Value(jsonEncode(m.caps.toJson())),
          tagIds: Value(jsonEncode(m.tagIds)),
          favorite: Value(m.favorite),
          lastUsedAt: Value(m.lastUsedAt),
        ),
      );

  Future<bool> learnRejectedParameter(
    String modelId,
    String parameter,
    String? value,
    int expectedGeneration,
  ) => _db.transaction(() async {
    final row = await (_db.select(
      _db.models,
    )..where((model) => model.id.equals(modelId))).getSingleOrNull();
    if (row == null) return false;
    final json = jsonDecode(row.capabilities) as Map<String, dynamic>;
    final caps = ModelCapabilities.fromJson(json);
    if (caps.learnedOverrideGeneration != expectedGeneration) return false;
    if (caps.learnedRejectedParameters.containsKey(parameter)) return true;
    final next = caps
        .copyWith(
          learnedRejectedParameters: {
            ...caps.learnedRejectedParameters,
            parameter: value,
          },
        )
        .stampProvenance({parameter: CapabilitySource.runtimeLearned});
    await (_db.update(
      _db.models,
    )..where((model) => model.id.equals(modelId))).write(
      db.ModelsCompanion(capabilities: Value(jsonEncode(next.toJson()))),
    );
    return true;
  });

  Future<bool> learnRejectedReasoningLevel(
    String modelId,
    String level,
    int expectedGeneration,
  ) => _db.transaction(() async {
    final row = await (_db.select(
      _db.models,
    )..where((model) => model.id.equals(modelId))).getSingleOrNull();
    if (row == null) return false;
    final caps = ModelCapabilities.fromJson(
      jsonDecode(row.capabilities) as Map<String, dynamic>,
    );
    if (caps.learnedOverrideGeneration != expectedGeneration) return false;
    if (caps.learnedUnsupportedReasoningLevels.contains(level)) return true;
    final next = caps
        .copyWith(
          learnedUnsupportedReasoningLevels: [
            ...caps.learnedUnsupportedReasoningLevels,
            level,
          ],
        )
        .stampProvenance(const {
          ModelCapabilities.reasoningLearnedField:
              CapabilitySource.runtimeLearned,
        });
    await (_db.update(
      _db.models,
    )..where((model) => model.id.equals(modelId))).write(
      db.ModelsCompanion(capabilities: Value(jsonEncode(next.toJson()))),
    );
    return true;
  });

  Future<void> clearLearnedRejectedParameters(String modelId) =>
      _db.transaction(() async {
        final row = await (_db.select(
          _db.models,
        )..where((model) => model.id.equals(modelId))).getSingleOrNull();
        if (row == null) return;
        final current = ModelCapabilities.fromJson(
          jsonDecode(row.capabilities) as Map<String, dynamic>,
        );
        final caps = current.copyWith(
          clearLearnedRejectedParameters: true,
          learnedOverrideGeneration: current.learnedOverrideGeneration + 1,
        );
        await (_db.update(
          _db.models,
        )..where((model) => model.id.equals(modelId))).write(
          db.ModelsCompanion(capabilities: Value(jsonEncode(caps.toJson()))),
        );
      });

  /// Updates a model while preserving whatever was LEARNED at runtime
  /// (rejected params / unsupported reasoning levels) rather than letting a
  /// stale in-memory [Model] snapshot clobber it.
  ///
  /// The provenance entries EXPLAINING that learned data travel with it, via
  /// [ModelCapabilities.mergeLearnedFrom]: a snapshot taken before a live
  /// rejection landed carries no `runtimeLearned` stamp, so writing it verbatim
  /// would keep the learned value while silently dropping the record of where
  /// it came from. The same call drops those stamps when the learned data is
  /// invalidated, so provenance never outlives what it describes.
  ///
  /// [clearLearnedOverrides] is an explicit, caller-stated intent — NOT
  /// inferred from whether the passed-in caps happen to look empty. The Edit
  /// Model dialog's full Auto-detect flips it to `true` only when the user
  /// goes on to press Save; the clear then happens atomically, in the SAME
  /// transaction as the rest of the save, reading "latest" fresh from the row
  /// so a concurrent learn isn't silently discarded. Cancel/dismissal never
  /// calls this method at all, so nothing is written. Inferring intent from
  /// "local caps are empty but the stored row isn't" would be a race: a
  /// background learn that lands while the dialog is merely open (no
  /// Auto-detect click) would look identical and get wrongly cleared.
  Future<void> updateModelPreservingLearned(
    Model model, {
    bool clearLearnedOverrides = false,
  }) => _db.transaction(() async {
    final row = await (_db.select(
      _db.models,
    )..where((entry) => entry.id.equals(model.id))).getSingleOrNull();
    final latest = row == null
        ? model.caps
        : ModelCapabilities.fromJson(
            jsonDecode(row.capabilities) as Map<String, dynamic>,
          );
    final sameApiName = row == null || row.apiName == model.apiName;
    // The learned data (and the generation, and the provenance explaining it)
    // is invalidated whenever it stops applying — an apiName change OR an
    // explicit clear — so an in-flight caller holding the old generation
    // re-probes rather than trusting a rejection list that no longer holds.
    var caps = model.caps.mergeLearnedFrom(
      latest,
      retainLearned: !clearLearnedOverrides && sameApiName,
    );
    // A rename also retires what was inferred from, or measured against, the
    // OLD api name — those statements are about a different model.
    if (!sameApiName) caps = caps.retireProvenanceForApiNameChange();
    await upsertModel(
      Model(
        id: model.id,
        providerId: model.providerId,
        apiName: model.apiName,
        displayName: model.displayName,
        kind: model.kind,
        caps: caps,
        tagIds: model.tagIds,
        favorite: model.favorite,
        lastUsedAt: model.lastUsedAt,
      ),
    );
  });

  Future<void> deleteModel(String id) =>
      (_db.delete(_db.models)..where((m) => m.id.equals(id))).go();

  /// All models of a given modality (chat/image/stt/tts/translate).
  Future<List<Model>> modelsOfKind(ModelKind kind) async => (await (_db.select(
    _db.models,
  )..where((m) => m.kind.equals(kind.id))).get()).map(_toModel).toList();

  /// Ensures the synthetic `local` provider exists (owns all on-device models).
  /// Idempotent — safe to call on every boot. Never network-routed.
  Future<void> ensureLocalProvider() async {
    // The built-in "Local" tag, for on-device and self-hosted models. Seeded
    // once so it can't overwrite user edits or strip models repeatedly. On-device
    // models get it automatically (see `withAutoTags`).
    final seeded = await getMeta('local_tag_seeded');
    if (seeded != 'true') {
      await upsertTag(
        const Tag(
          id: kLocalTagId,
          label: 'Local',
          colorValue: TagContentPalette.green,
          sortOrder: 100,
        ),
      );
      await setMeta('local_tag_seeded', 'true');
    }
    final existing = await (_db.select(
      _db.providers,
    )..where((p) => p.id.equals(kLocalProviderId))).getSingleOrNull();
    if (existing != null) return;
    await upsertProvider(
      const Provider(
        id: kLocalProviderId,
        name: 'On-device',
        kind: ProviderKind.openAiCompatible,
        baseUrl: '',
        keyRef: '',
        keyPreview: '',
      ),
    );
  }

  // -------- On-device model download state (model_downloads) --------

  ModelDownload _toDownload(db.ModelDownload r) => ModelDownload(
    modelId: r.modelId,
    downloadUrl: r.downloadUrl,
    archiveFormat: r.archiveFormat,
    extractSubpath: r.extractSubpath,
    status: ModelDownloadStatusId.fromId(r.status),
    downloadedBytes: r.downloadedBytes,
    totalBytes: r.totalBytes,
    checksum: r.checksum,
    version: r.version,
    errorMessage: r.errorMessage,
    updatedAt: r.updatedAt,
  );

  Future<List<ModelDownload>> allDownloads() async =>
      (await _db.select(_db.modelDownloads).get()).map(_toDownload).toList();

  Future<ModelDownload?> downloadFor(String modelId) async {
    final r = await (_db.select(
      _db.modelDownloads,
    )..where((d) => d.modelId.equals(modelId))).getSingleOrNull();
    return r == null ? null : _toDownload(r);
  }

  Future<void> upsertDownload(ModelDownload d) => _db
      .into(_db.modelDownloads)
      .insertOnConflictUpdate(
        db.ModelDownloadsCompanion.insert(
          modelId: d.modelId,
          downloadUrl: d.downloadUrl,
          archiveFormat: Value(d.archiveFormat),
          extractSubpath: Value(d.extractSubpath),
          status: Value(d.status.id),
          downloadedBytes: Value(d.downloadedBytes),
          totalBytes: Value(d.totalBytes),
          checksum: Value(d.checksum),
          version: Value(d.version),
          errorMessage: Value(d.errorMessage),
          updatedAt: Value(d.updatedAt),
        ),
      );

  Future<void> deleteDownload(String modelId) => (_db.delete(
    _db.modelDownloads,
  )..where((d) => d.modelId.equals(modelId))).go();

  Future<List<Tag>> allTags() async =>
      (await (_db.select(
            _db.tags,
          )..orderBy([(t) => OrderingTerm(expression: t.sortOrder)])).get())
          .map(
            (r) => Tag(
              id: r.id,
              label: r.label,
              colorValue: r.colorValue,
              sortOrder: r.sortOrder,
            ),
          )
          .toList();

  Future<void> upsertTag(Tag t) => _db
      .into(_db.tags)
      .insertOnConflictUpdate(
        db.TagsCompanion.insert(
          id: t.id,
          label: t.label,
          colorValue: t.colorValue,
          sortOrder: Value(t.sortOrder),
        ),
      );

  Future<void> deleteTag(String id) =>
      (_db.delete(_db.tags)..where((t) => t.id.equals(id))).go();

  Future<String?> getMeta(String key) async {
    final row = await (_db.select(
      _db.appMeta,
    )..where((m) => m.key.equals(key))).getSingleOrNull();
    return row?.value;
  }

  Future<void> setMeta(String key, String value) => _db
      .into(_db.appMeta)
      .insertOnConflictUpdate(
        db.AppMetaCompanion.insert(key: key, value: value),
      );
}
