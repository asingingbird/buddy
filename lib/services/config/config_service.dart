import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/log.dart';
import '../../core/remote_endpoint.dart';
import '../../data/attachments/attachment_references.dart';
import '../../data/attachments/attachment_store.dart';
import '../../data/db/database.dart' show AppDatabase;
import '../../data/repos/agent_repo.dart';
import '../../data/repos/call_repo.dart';
import '../../data/repos/draw_skill_choice.dart';
import '../../data/repos/drawings_repo.dart';
import '../../data/repos/mcp_server_repo.dart';
import '../../data/repos/provider_repo.dart';
import '../../data/repos/saved_words_repo.dart';
import '../../data/repos/session_repo.dart';
import '../../data/repos/settings_repo.dart';
import '../../data/repos/skill_choice.dart';
import '../../data/secure/mask_secret.dart';
import '../../data/secure/secure_key_store.dart';
import '../../domain/entities/drawing.dart';
import '../../domain/entities/provider.dart';
import '../../domain/llm/llm_enums.dart';
import '../../domain/llm/message.dart';
import '../../domain/search/search.dart';
import '../../features/call/call_turn_audio_io.dart'
    show turnAudioClipName, turnAudioFile;
import '../../features/dictionary/explore_panel_controller.dart'
    show DailySentence;
import '../../l10n/app_localizations.dart';
import '../../l10n/app_localizations_en.dart';
import '../../ui/tag_content_palette.dart';
import '../agents/agent_backup.dart';
import '../agents/agent_loader.dart';
import '../agents/agent_schema.dart';
import '../crypto/common_passwords.dart';
import '../crypto/passphrase_policy.dart';
import '../dictionary/recent_lookup_retention.dart';
import '../mcp/mcp_gallery.dart';
import '../network/proxy_settings.dart';
import '../network/proxy_settings_store.dart';
import '../search/search_backend.dart';
import '../search/search_config.dart';
import '../weather/recent_city_retention.dart';
import '../weather/waqi_token_store.dart';
import '../weather/weather_openmeteo.dart' show GeoCity;
import 'backup_container.dart';
import 'backup_restore_files.dart';
import 'backup_selection.dart';
import 'backup_staging.dart';
import 'backup_v3.dart';
import 'config_secrets.dart';
import 'secret_setting_keys.dart';
part 'config_backup_chunks.dart';

part 'config_backup_consent.dart';
part 'config_backup_export.dart';
part 'config_backup_import.dart';
part 'config_backup_metadata.dart';
part 'config_backup_writer.dart';

/// Import behavior for the *config* portion (providers/models/tags).
enum ImportMode {
  /// Upsert by id; existing entries with the same id are overwritten, others
  /// are kept.
  merge,

  /// Delete all existing providers/models/tags first, then import.
  replace,
}

/// Names a session that Merge keeps as a copy beside a different local one,
/// from its backed-up title ('' when it has none) and its kind.
typedef MergeCopyTitle = String Function(String title, SessionKind kind);

/// The title of a session that Merge keeps as a copy beside a different local
/// one, in [l10n]'s language: "{title} (imported)", with a session that has
/// no title named as its list names it: a chat as History does, a Workshop
/// session as the Workshop does (DATA-46.9).
String mergeCopyTitle(AppLocalizations l10n, String title, SessionKind kind) =>
    l10n.backupImportedCopyTitle(
      title.isNotEmpty
          ? title
          : switch (kind) {
              SessionKind.chat => l10n.commonUntitled,
              SessionKind.workshop => l10n.workshopNewSessionTitle,
            },
    );

String _englishMergeCopyTitle(String title, SessionKind kind) =>
    mergeCopyTitle(AppLocalizationsEn(), title, kind);

/// A search engine ([engine], its id) whose Endpoint override a restore
/// switched off, and why the HTTPS rule refuses its text ([reason]).
typedef SearchOverrideOff = ({String engine, EndpointSecurityReason reason});

/// Per-section counts returned after an import so the UI can summarize.
class ImportResult {
  const ImportResult({
    required this.providers,
    required this.models,
    required this.tags,
    this.sessionsNew = 0,
    this.sessionsUpdated = 0,
    this.sessionsSkipped = 0,
    this.sessionsForked = 0,
    this.drawings = 0,
    this.savedWords = 0,
    this.callSessions = 0,
    this.callTurns = 0,
    this.secrets = 0,
    this.secretsUnchanged = 0,
    this.agents = 0,
    this.skills = 0,
    this.mcpServers = 0,
    this.notRestored = const [],
    this.searchOverridesOff = const [],
  });

  /// Agents and skills left out, each holding a character too complex to
  /// display safely (owner, 2026-11-19, too-complex characters: reject just
  /// those items).
  final List<AgentRestoreRefusal> notRestored;

  /// Search engines whose Endpoint override the backup had on, restored
  /// switched off because the HTTPS rule refuses its text: its text is kept
  /// for the user to fix, and nothing is sent to it (owner, 2026-11-30,
  /// DATA-66 A).
  final List<SearchOverrideOff> searchOverridesOff;

  /// MCP servers added or changed.
  final int mcpServers;

  /// Agents and skills added or changed. Like every count here, it leaves
  /// out what the restore found already as the backup has it.
  final int agents;
  final int skills;
  final int providers;
  final int models;
  final int tags;
  final int sessionsNew;
  final int sessionsUpdated;
  final int sessionsSkipped;
  final int sessionsForked;
  final int drawings;

  /// Starred dictionary words added or changed (a newer savedAt, an answer).
  final int savedWords;

  /// Speaking-call sessions added or changed, and their turns.
  final int callSessions;
  final int callTurns;

  /// API keys written. Zero when the file carried none, or when the caller
  /// declined to restore them.
  final int secrets;

  /// API keys the restore found already stored with the backup's value.
  final int secretsUnchanged;
}

/// Exports / imports the user's portable data as a single JSON envelope (§6.3).
///
/// INCLUDED, per opt-in section:
///  * `includeProviders` — providers (without keys), models, tags, the
///    web-search routing config (engine order + override URLs/toggles) and
///    the MCP servers (no secrets, URLs without their query).
///  * `includeSettings` — the whole app_meta key/value table (UI prefs, default
///    models, target language, and every tool's preferences: convert, weather,
///    translate, scribe, dictionary, draw, call, chat, voice, …) MINUS secrets
///    and settings no backup carries (see [_isRedactedFromPlaintext] /
///    [SettingsRepo.isBackedUp]) — plus the
///    starred dictionary words (`savedWords`), which are small, vocabulary-like
///    configuration rather than bulk history.
///
/// DELIBERATELY EXCLUDED from metadata (secrets live in the providers scope):
///  * API keys — provider keys live in the OS keyring; web-search keys are
///    stripped from the config section by [_webSearchToJson]; settings-borne
///    credentials are declared in [kSecretSettingKeys], and anything merely
///    NAMED like one is withheld by [_isRedactedFromPlaintext].
///  * Regenerable caches (dictionary lookups, FX rates and their history) —
///    see [SettingsRepo.isRegenerableCache]; they re-fetch on demand and
///    would bloat the file. Retired settings ([SettingsRepo.retiredKeys])
///    stay out too.
///  * On-device model downloads — those rows point at local files that won't
///    exist on the target device.
///
/// History import uses a content-aware merge (inspired by the aihub extension):
/// sessions are fingerprinted by their message sequence and classified as
/// new / skip / update(superset) / fork(divergent -> kept as a copy, titled
/// by [mergeCopyTitle]).
///
/// The public backup reader/writer accepts only authenticated BDY3 files.
class ConfigService {
  ConfigService(
    this._repo,
    this._sessions,
    this._drawings,
    this._attachments, [
    this._search,
    this._settings,
    this._savedWords,
    this._calls,
    this._keys,
    this._agents,
    this._mcp,
  ]);

  /// Optional: when provided, the MCP servers travel in the providers scope
  /// (MCP_PLAN §8), and their secrets (`mcp.<id>.key`) with the keys.
  final McpServerRepo? _mcp;

  /// Optional: when provided, agents, skills and their links travel in the
  /// settings section (design §8). Revisions never do.
  final AgentRepo? _agents;

  final ProviderRepo _repo;
  final SessionRepo _sessions;
  final DrawingsRepo _drawings;
  final AttachmentStore _attachments;

  /// Optional: when provided, web-search settings (engine order + per-engine
  /// override URLs and toggles) are included in the config export/import.
  /// Their API keys travel only when the export asks for secrets.
  final SearchConfigRepo? _search;

  /// Optional: when provided, an export may carry the user's API keys, and an
  /// import may restore them. Without it a backup is configuration only.
  final SecureKeyStore? _keys;

  ConfigSecrets? get _secrets {
    final keys = _keys;
    return keys == null ? null : ConfigSecrets(keys, _search);
  }

  /// Optional: when provided, ALL app settings (the app_meta key/value table —
  /// UI prefs, default models, target language, config-bar state, …) are
  /// included in the export so they survive a reinstall. No secrets live here.
  final SettingsRepo? _settings;

  /// Optional: when provided, starred dictionary words travel with the settings
  /// section (they're small, vocabulary-like configuration).
  final SavedWordsRepo? _savedWords;

  /// Optional speaking-call persistence for streamed backup entries.
  final CallRepo? _calls;

  /// The current portable-data version, checked before restoring any data.
  static const exportVersion = 8;

  /// Builds metadata sections for the streamed BDY3 writer; not a file format.
  /// [withKeys] is whether the backup takes the API keys: without them, an
  /// MCP server address that may hold a secret is left out too (DATA-50 A).
  Future<String> exportConfig({
    bool includeProviders = true,
    bool includeSettings = true,
    bool withKeys = false,
  }) async {
    final payload = <String, dynamic>{};

    if (includeProviders) {
      final providers = await _repo.allProviders();
      final models = await _repo.allModels();
      final tags = await _repo.allTags();
      payload['providers'] = [for (final p in providers) _providerToJson(p)];
      payload['models'] = [for (final m in models) _modelToJson(m)];
      payload['tags'] = [for (final t in tags) _tagToJson(t)];
      // Web-search settings travel with the config (NOT the API keys).
      final websearch = await _webSearchToJson();
      if (websearch != null) payload['websearch'] = websearch;
      // MCP servers likewise, without their secrets.
      final mcp = _mcp;
      if (mcp != null) {
        payload['mcpServers'] = [
          for (final s in await mcp.all())
            _mcpServerToJson(s, withKeys: withKeys),
        ];
      }
    }

    // App settings (app_meta): UI prefs, default models, target language, etc.
    // Included by default so a backup restores the user's full configuration —
    // minus secrets (which travel only in the secrets section, under a
    // passphrase) and regenerable caches (bloat, and they re-fetch on demand).
    if (includeSettings && _settings != null) {
      final all = await _settings.allEntries();
      payload['settings'] = {
        for (final e in all.entries)
          if (!_isRedactedFromPlaintext(e.key) &&
              SettingsRepo.isBackedUp(e.key))
            e.key: e.value,
      };
    }

    // Agents and the skill library: the user's own configuration, so they
    // travel with settings. Keys, providers and revisions never do.
    if (includeSettings && _agents != null) {
      final agents = await _agents.all();
      final skills = await _agents.allSkills();
      payload['agents'] = {
        'agents': [for (final a in agents) agentToBackupJson(a)],
        'skills': [
          for (final s in skills)
            {
              ...AgentSchema.emitSkill(s),
              'origin': s.origin.name,
              'createdAt': s.createdAt?.millisecondsSinceEpoch,
            },
        ],
      };
    }

    // Starred dictionary words ride along with the settings section: a small,
    // vocabulary-like list the user curated, not bulk history.
    if (includeSettings && _savedWords != null) {
      payload['savedWords'] = [
        for (final w in await _savedWords.all()) _savedWordToJson(w),
      ];
    }

    // Collect settings-image metadata; the BDY3 writer streams its bytes.
    if (includeSettings && _settings != null) {
      final referenced = AttachmentReferences.idsInSettings(
        (payload['settings'] as Map?)?.cast<String, dynamic>() ?? const {},
      );
      if (referenced.isNotEmpty) {
        final store = (payload['attachments'] as Map?)?.cast<String, dynamic>();
        final out = store ?? <String, dynamic>{};
        for (final id in referenced) {
          out[id] = {
            'mime': (await _attachments.metadata(id))?.mime ?? 'image/png',
          };
        }
        if (out.isNotEmpty) payload['attachments'] = out;
      }
    }

    final envelope = <String, dynamic>{
      'version': exportVersion,
      'payloadSha256': _digestOf(payload),
      'payload': payload,
    };
    return const JsonEncoder.withIndent('  ').convert(envelope);
  }

  Future<ImportResult> _importConfig(
    String jsonStr, {
    ImportMode mode = ImportMode.merge,
    bool restoreSecrets = true,
    BackupDestinationResolver? resolveDestinations,
    Map<String, String>? stagedFileIds,
    List<Future<void> Function()>? afterCommit,
    _BackupApplyContext? chunkContext,
  }) async {
    if (afterCommit == null) {
      _skillIdMap = const {};
      _restoredDrawSkills = null;
    }
    final envelope = jsonDecode(jsonStr) as Map<String, dynamic>;
    final version = envelope['version'];
    if (version is int && version > exportVersion) {
      throw const FormatException('Config was exported by a newer app version');
    }
    if (version != exportVersion) {
      throw const FormatException('This backup format is not supported');
    }

    final Map<String, dynamic> payload;
    if (envelope['payload'] case final Map<String, dynamic> plain) {
      // Checked before a single row is written. The import below deliberately
      // skips a corrupt entry rather than failing a whole restore, which is
      // right for a damaged file and wrong for an edited one: without this the
      // user is told the import succeeded while whatever they broke silently
      // vanishes.
      //
      final expected = envelope['payloadSha256'];
      if (expected is! String) {
        throw const FormatException(
          'This backup is missing its integrity check',
        );
      }
      if (_digestOf(plain) != expected) {
        throw const FormatException(
          'This backup has been modified and cannot be restored',
        );
      }
      payload = plain;
    } else {
      payload =
          (envelope['payload'] as Map<String, dynamic>?) ??
          (throw const FormatException('Missing payload'));
    }
    final destinationChoices =
        chunkContext?.approved ??
        await _resolveBackupDestinations(this, payload, resolveDestinations);
    await _filterBackupDestinations(
      this,
      payload,
      destinationChoices,
      context: chunkContext,
    );

    // Parsed BEFORE any existing row is touched, and typed (not raw JSON) so
    // a malformed or unsafe entry — a bad enum, a missing id, an insecure
    // provider baseUrl — throws HERE, while the current config is still
    // fully intact. Below, `mode == replace` deletes every existing
    // provider/tag first; doing that before this parse pass meant a parse
    // failure partway through left the OLD config already gone and the NEW
    // one only half-written — an import that throws would silently wipe the
    // config it was supposed to replace. Parsing everything up front (which
    // also runs the same [requireSafeRemoteEndpoint] check the UI's "Add
    // provider" dialog does) removes that hazard, whether the exception
    // comes from a corrupt file or from a hand-edited one.
    final tagsJson = [
      for (final value in payload['tags'] as List? ?? const [])
        value as Map<String, dynamic>,
    ];
    // Retired voice tags (hand-made `vseed_` ones and dropped seeds) are
    // pruned once at startup; a backup made before that must not restore them.
    final tags = [
      for (final t in tagsJson.map(_tagFromJson))
        if (!isRetiredVoiceTagId(t.id)) t,
    ];
    final providersJson = [
      for (final value in payload['providers'] as List? ?? const [])
        value as Map<String, dynamic>,
    ];
    final providers = [
      for (final p in providersJson)
        _providerFromJson(p, secrets: payload['secrets']),
    ];
    final modelsJson = [
      for (final value in payload['models'] as List? ?? const [])
        value as Map<String, dynamic>,
    ];
    final models = [for (final m in modelsJson) _modelFromJson(m)];
    final savedWords = [
      for (final value in payload['savedWords'] as List? ?? const [])
        value as Map<String, dynamic>,
    ];
    for (final word in savedWords) {
      word['word'] as String?;
      word['direction'] as String?;
      word['savedAt'] as num?;
      word['enrichment'] as String?;
    }
    final websearch = (payload['websearch'] as Map?)?.cast<String, dynamic>();
    final settings = (payload['settings'] as Map?)?.cast<String, dynamic>();
    // A successful backup belongs to this device, not the imported settings;
    // so do the folders the last save went to and the last pick came from.
    settings?.remove('backup.lastSuccess');
    settings?.remove('files.lastSaveFolder');
    settings?.remove('files.lastOpenFolder');
    // Recovery checkpoints contain chat content and local session/file IDs.
    // They must not leak through a settings-only backup or migrate as settings.
    settings?.removeWhere((key, _) => key.startsWith('chat.summaryRecovery.'));
    if (websearch != null) {
      for (final value in websearch['engineOrder'] as List? ?? const []) {
        value as String;
      }
      final engines = (websearch['engines'] as Map?)?.cast<String, dynamic>();
      for (final entry
          in engines?.entries ??
              const Iterable<MapEntry<String, dynamic>>.empty()) {
        final value =
            (entry.value as Map?)?.cast<String, dynamic>() ?? const {};
        // A text the HTTPS rule refuses no longer refuses the restore: it
        // comes back switched off ([_backupSwitchOffRefusedOverrides]).
        value['baseUrl'] as String?;
        value['overrideOn'] as bool?;
      }
    }
    var overridesOff = const <SearchOverrideOff>[];
    // Parsed (and their addresses checked) before any row is touched.
    final mcpServers = [
      for (final raw in payload['mcpServers'] as List? ?? const [])
        _mcpServerFromJson(raw as Map<String, dynamic>),
    ];

    // Agents and skills are parsed before writes. Conflict answers were
    // collected from staged packets before the outer import transaction.
    final agentRepo = _agents;
    final agentBackup = agentRepo == null
        ? null
        : AgentBackup.parse(payload['agents']);
    final skillChoices = Map<String, SkillConflictChoice>.from(
      chunkContext?.skillChoices ?? const {},
    );
    var agentCounts = (0, 0);

    final fileIdMap = stagedFileIds ?? const <String, String>{};
    final usedAttachmentIds = <String>{};
    var providerCount = 0;
    var modelCount = 0;
    var tagCount = 0;
    var mcpCount = 0;
    var savedWordCount = 0;
    var settingsSecretCount = 0;
    var settingsSecretsUnchanged = 0;
    final keychainSecrets = <String, String>{};
    var keyDestinations = const <String, String>{};
    // Keychain slots nothing names after the restore: removed providers and
    // MCP servers, and MCP servers restored without auth.
    final removedKeyRefs = <String>[];
    // Servers already here that can take the backup's sign-in, but only
    // after its key is successfully restored (R3).
    final pendingSignIns =
        chunkContext?.pendingSignIns ?? <String, McpServerConfig>{};
    // New servers a backup from before the Settings switch went (schema v9)
    // had switched off: off in every conversation and agent once the
    // restore has written them, as the upgrade does on this device. A
    // staged restore keeps them across its packets.
    final mcpSwitchedOff = chunkContext?.mcpSwitchedOff ?? <String>{};
    if (restoreSecrets && payload['secrets'] is Map) {
      for (final entry in (payload['secrets'] as Map).entries) {
        final key = entry.key.toString();
        final value = entry.value;
        if (value is! String || value.isEmpty) continue;
        if (ConfigSecrets.isKeychainRef(key)) keychainSecrets[key] = value;
      }
    }

    // Delete (replace mode only) and write, as ONE transaction: either every
    // write below commits, or (should something still throw mid-transaction)
    // none of it does and the prior config is left exactly as it was.
    await _repo.transaction(() async {
      // What the restore found before it wrote anything, so it counts only
      // what it adds or changes: Replace deletes rows before writing them
      // back, and a large backup writes them across several chunks.
      final baseline = chunkContext == null
          ? await _RestoreBaseline.read(this)
          : chunkContext.baseline ??= await _RestoreBaseline.read(this);
      final agentBaseline = agentBackup == null
          ? null
          : chunkContext == null
          ? await AgentRestoreBaseline.read(agentRepo!)
          : chunkContext.agentBaseline ??= await AgentRestoreBaseline.read(
              agentRepo!,
            );
      // Recheck while the write transaction owns the database. A destination
      // changed locally since the consent dialog must not inherit its approval.
      await _filterBackupDestinations(
        this,
        payload,
        destinationChoices,
        context: chunkContext,
      );
      providers
        ..clear()
        ..addAll([
          for (final raw in payload['providers'] as List? ?? const [])
            _providerFromJson(
              raw as Map<String, dynamic>,
              secrets: payload['secrets'],
            ),
        ]);
      models
        ..clear()
        ..addAll([
          for (final raw in payload['models'] as List? ?? const [])
            _modelFromJson(raw as Map<String, dynamic>),
        ]);
      keychainSecrets.removeWhere(
        (key, _) => (payload['secrets'] as Map?)?.containsKey(key) != true,
      );
      final existing = {for (final p in await _repo.allProviders()) p.id: p};
      if (mode == ImportMode.replace &&
          payload.containsKey('providers') &&
          (chunkContext == null || chunkContext.replaced.add('providers'))) {
        final retainedIds =
            chunkContext?.declaredProviders ??
            {for (final p in providers) p.id};
        for (final p in existing.values) {
          if ((chunkContext != null || p.id == kLocalProviderId) &&
              retainedIds.contains(p.id)) {
            await _repo.deleteModelsForProvider(p.id);
            continue;
          }
          if (p.id != 'local' && !retainedIds.contains(p.id)) {
            removedKeyRefs.add(p.keyRef);
          }
          await _repo.deleteProvider(p.id);
        }
      }
      if (mode == ImportMode.replace &&
          payload.containsKey('tags') &&
          (chunkContext == null || chunkContext.replaced.add('tags'))) {
        for (final t in await _repo.allTags()) {
          await _repo.deleteTag(t.id);
        }
      }

      for (final t in tags) {
        await _repo.upsertTag(t);
      }
      final writtenProviders = <String>[];
      // The backup's provider keys this restore writes (API keys restored):
      // a provider taking one takes the address it was made for.
      final incomingKeys =
          chunkContext?.providerKeys ?? keychainSecrets.keys.toSet();
      for (final p in providers) {
        // The synthetic provider already belongs to this device. Rewriting
        // it is not a restored provider (and would replace its keyless ref).
        if (p.id == kLocalProviderId && existing.containsKey(p.id)) continue;
        final own = existing[p.id];
        // A key never goes over plain HTTP (owner, 2026-11-29, LAN-HTTP C):
        // a provider that keeps this device's key keeps its own address
        // rather than take a backup's one a key may not go to, as when that
        // change is declined, and as an MCP server does (owner, 2026-11-30,
        // REG-321.2 B). One with no key here takes the approved address.
        final restored =
            own != null &&
                !_isSafeWithKey(p.baseUrl) &&
                !incomingKeys.contains(p.keyRef) &&
                await _holdsKey(own)
            ? _withBaseUrl(p, own.baseUrl)
            : p;
        await _repo.upsertProvider(
          mode == ImportMode.merge
              ? _withKeyPreview(
                  _withOwnKeySlot(restored, own),
                  own?.keyPreview ?? '',
                )
              : _withOwnKeySlot(restored, own),
        );
        writtenProviders.add(p.id);
      }
      for (final model in models) {
        if (mode == ImportMode.replace) {
          await _repo.upsertModel(model);
        } else {
          await _repo.updateModelPreservingLearned(model);
        }
      }
      final writtenMcp = <String>[];
      final mcp = _mcp;
      if (mcp != null && payload.containsKey('mcpServers')) {
        mcpServers
          ..clear()
          ..addAll([
            for (final raw in payload['mcpServers'] as List? ?? const [])
              _mcpServerFromJson(raw as Map<String, dynamic>),
          ]);
        if (mode == ImportMode.replace &&
            (chunkContext == null || chunkContext.replaced.add('mcpServers'))) {
          final retainedIds =
              chunkContext?.declaredMcp ?? {for (final s in mcpServers) s.id};
          // A server this removes is deleted as Delete does it: its name is
          // kept, so agents that still name it read it so (owner,
          // 2026-11-18, REG-276.2). Written in this transaction: a restore
          // that fails keeps none. A restore applies the file's settings
          // first, so for a server both name, its title here wins.
          final removedNames = <String, String>{};
          for (final local in await mcp.all()) {
            if (retainedIds.contains(local.id)) continue;
            await mcp.delete(local.id);
            removedKeyRefs.add(local.keyRef);
            if (local.title.trim().isNotEmpty) {
              removedNames[McpServerRepo.deletedNameKey(local.id)] =
                  local.title;
            }
          }
          if (removedNames.isNotEmpty) await _settings?.setAll(removedNames);
        }
        final offInFile = {
          for (final raw in payload['mcpServers'] as List? ?? const [])
            if (raw case {'id': final String id, 'enabled': false}) id,
        };
        for (final incoming in mcpServers) {
          // A server already on this device keeps this device's choices: its
          // tool choices (on/off, approval policy, the hashes the user
          // accepted) and its sign-in (auth kind, header name and token). A
          // backup must not turn a tool on, let a tool run without asking
          // (owner, 2026-11-14, MCP-C5 B), or change how this device signs
          // in, which the review step never shows
          // (REG-256, UNC-312): a keyless copy would delete the token, a
          // header or URL kind would send it elsewhere. Only a new server,
          // which the user approved on the review step, brings the backup's.
          // The exception is a backup key this restore writes for the server
          // (API keys restored): it comes with the sign-in it was made for,
          // to the same reviewed address (a URL-kind key only when it is that
          // address), so a server this device uses without a key can take
          // the backup's (follow-up R1). What Buddy last learned from the
          // server (its status) is this device's too, kept while it is still
          // the same address and sign-in. A changed one starts unchecked; a
          // backup never carries a status. A backup made without keys may
          // leave a server's address out (DATA-50 A): a server on this device
          // keeps its own then, and a new one waits for the user to enter it.
          final local = await mcp.byId(incoming.id);
          if (local == null && offInFile.contains(incoming.id)) {
            mcpSwitchedOff.add(incoming.id);
          }
          final key = chunkContext == null
              ? keychainSecrets[incoming.keyRef]
              : chunkContext.mcpKeys[incoming.keyRef];
          final signIn =
              local == null ||
                  (key != null &&
                      incoming.hasSecret &&
                      _mcpKeyMatchesRow(incoming.keyRef, key, {
                        incoming.id: incoming,
                      }))
              ? incoming
              : local;
          // A key never goes over plain HTTP (owner, 2026-11-29, LAN-HTTP
          // C): a server this device signs in to with a key keeps its own
          // address rather than take a key-less backup's plain-HTTP one, as
          // when that change is declined (REG-321 line 2).
          final url =
              local != null &&
                  (incoming.needsAddress ||
                      (identical(signIn, local) &&
                          local.hasSecret &&
                          !_isSafeWithKey(incoming.url)))
              ? local.url
              : incoming.url;
          final server = local == null
              ? incoming
              : incoming.copyWith(
                  url: url,
                  authKind: local.authKind,
                  headerName: local.headerName,
                  clearHeaderName: local.headerName == null,
                  toolPolicy: local.toolPolicy,
                  status: local.url == url
                      ? local.status
                      : McpServerStatus.unchecked,
                );
          if (local != null &&
              (local.authKind != signIn.authKind ||
                  local.headerName != signIn.headerName)) {
            pendingSignIns[server.id] = signIn;
          }
          await mcp.upsert(server);
          writtenMcp.add(server.id);
          // Only a server this device itself uses without a secret.
          if (!server.hasSecret) removedKeyRefs.add(server.keyRef);
        }
      }
      final changed = await baseline.changed(this, [
        for (final t in tags) 'tag:${t.id}',
        for (final id in writtenProviders) 'provider:$id',
        for (final m in models) 'model:${m.id}',
        for (final id in writtenMcp) 'mcp:$id',
      ]);
      tagCount = changed['tag'] ?? 0;
      providerCount = changed['provider'] ?? 0;
      modelCount = changed['model'] ?? 0;
      mcpCount = changed['mcp'] ?? 0;
      // Web-search settings (engine order + override URLs/toggles). No keys.
      if (websearch != null) {
        overridesOff = _backupSwitchOffRefusedOverrides(payload);
        await _webSearchFromJson(websearch);
      }

      // App preferences overwrite matching keys; Merge preserves local tool
      // history entries and pins before adding incoming identities up to
      // each cap.
      // Attachments are restored FIRST: settings values can reference attachment
      // ids (translate.imageHistory), and those must be remapped to the ids this
      // import mints — otherwise the entries survive pointing at nothing.
      //
      // The streamed importer owns temporary leases until committed owners
      // have taken their references; startup recount repairs crash residue.
      if (settings != null && settings.isNotEmpty && _settings != null) {
        final (remapped, used, unrestored) = _remapSettingAttachments(
          settings,
          fileIdMap,
        );
        usedAttachmentIds.addAll(used);
        if (mode == ImportMode.merge) {
          for (final key in _toolHistoryLimits.keys) {
            final incoming = remapped[key];
            if (incoming is! String) continue;
            final local = await _settings.getString(key);
            remapped[key] = _mergeToolHistory(
              key,
              local,
              incoming,
              // A backup's card whose picture the file lacks never takes
              // the place of this device's copy (DATA-63 A).
              missing: AttachmentReferences.settingHistories.containsKey(key)
                  ? {...await _missingPictures(local), ...unrestored}
                  : const {},
            );
          }
          if (remapped[_convertPrefsKey] case final String prefs) {
            remapped[_convertPrefsKey] = _mergeCurrencyPins(
              await _settings.getString(_convertPrefsKey),
              prefs,
            );
          }
          final recent = remapped['weather.recentCities'];
          if (chunkContext != null &&
              (recent is String ||
                  remapped.containsKey('weather.recentCities.pinned'))) {
            chunkContext.retainWeather = true;
          }
          if (chunkContext == null && recent is String) {
            final pins =
                remapped['weather.recentCities.pinned'] ??
                await _settings.getString('weather.recentCities.pinned');
            final (retained, pinKeys) = retainRecentCities(
              (jsonDecode(recent) as List)
                  .map(GeoCity.fromJson)
                  .whereType<GeoCity>()
                  .toList(),
              pins is String
                  ? (jsonDecode(pins) as List).whereType<String>().toList()
                  : const [],
            );
            remapped['weather.recentCities'] = jsonEncode([
              for (final city in retained) city.toJson(),
            ]);
            remapped['weather.recentCities.pinned'] = jsonEncode(pinKeys);
          }
          // Lookup's recent words keep their pins as Weather's places do.
          final words = remapped[_recentLookupsKey];
          if (chunkContext != null &&
              (words is String || remapped.containsKey(_recentLookupPinsKey))) {
            chunkContext.retainLookups = true;
          }
          if (chunkContext == null && words is String) {
            final pins =
                remapped[_recentLookupPinsKey] ??
                await _settings.getString(_recentLookupPinsKey);
            final (kept, pinKeys) = retainRecentLookups(
              (jsonDecode(words) as List).whereType<String>().toList(),
              pins is String
                  ? (jsonDecode(pins) as List).whereType<String>().toList()
                  : const [],
            );
            remapped[_recentLookupsKey] = jsonEncode(kept);
            remapped[_recentLookupPinsKey] = jsonEncode(pinKeys);
          }
          final retained = AttachmentReferences.idsInSettings(remapped);
          used.removeWhere((id) => !retained.contains(id));
          usedAttachmentIds.clear();
          usedAttachmentIds.addAll(used);
        }
        // A restore never shows a Scribe result hidden in the file or on this
        // device, whichever copy of the card it keeps.
        if (remapped[_scribeHistoryKey] case final String history) {
          remapped[_scribeHistoryKey] = _keepScribeHides(
            history,
            local: await _settings.getString(_scribeHistoryKey),
            incoming: settings[_scribeHistoryKey],
          );
        }
        // Nor Lookup's Sentence of the day hidden on this device, when the
        // file brings the same line.
        if (remapped[_dailySentenceKey] case final String sentence) {
          remapped[_dailySentenceKey] = _keepSentenceHide(
            sentence,
            local: await _settings.getString(_dailySentenceKey),
          );
        }
        // Draw's skills choice from this file, remapped once the skills are
        // restored (below, or in a later chunk), as a chat's is.
        if (remapped[DrawSkillChoice.key] case final String drawSkills) {
          _restoredDrawSkills = drawSkills;
        }
        await _settings.setAll({
          for (final e in remapped.entries)
            if (!e.key.startsWith('notifications.')) e.key: e.value.toString(),
        });
      }
      if (restoreSecrets && payload['secrets'] is Map && _settings != null) {
        final settingsSecrets = <String, String>{};
        for (final entry in (payload['secrets'] as Map).entries) {
          final key = entry.key.toString();
          if (ConfigSecrets.isKeychainRef(key) || entry.value is! String) {
            continue;
          }
          final value = entry.value as String;
          if (value.isEmpty || key.startsWith('notifications.')) continue;
          if (await _settings.getString(key) == value) {
            settingsSecretsUnchanged++;
          } else {
            settingsSecrets[key] = value;
          }
        }
        settingsSecretCount = settingsSecrets.length;
        if (settingsSecrets.isNotEmpty) {
          await _settings.setAll(settingsSecrets);
        }
      }

      // Agents and the skill library, when included.
      if (agentBackup != null) {
        final restored = await agentBackup.restoreMapped(
          agentRepo!,
          replace:
              mode == ImportMode.replace &&
              (chunkContext == null || chunkContext.replaced.add('agents')),
          choices: skillChoices,
          baseline: agentBaseline,
        );
        agentCounts = (restored.$1, restored.$2);
        _skillIdMap = {..._skillIdMap, ...restored.$3};
        // A restored skill may have a new id here: Draw's choice from this
        // file follows it, as a chat's does. A local choice is left alone.
        final drawSkills = _restoredDrawSkills;
        if (drawSkills != null && _settings != null && _skillIdMap.isNotEmpty) {
          await _settings.setString(
            DrawSkillChoice.key,
            DrawSkillChoice.remapped(drawSkills, _skillIdMap),
          );
        }
      }
      await _mcp?.switchOff(mcpSwitchedOff);

      // Starred dictionary words, when included.
      savedWordCount = await _mergeSavedWords(savedWords);

      for (final localId in usedAttachmentIds) {
        await _attachments.incRef(localId);
      }
      if (keychainSecrets.isNotEmpty) {
        keyDestinations = await _backupKeyDestinations(
          this,
          keychainSecrets.keys,
        );
      }
    });

    Future<void> cleanup() async {
      final keys = _keys;
      if (keys != null) {
        for (final ref in removedKeyRefs) {
          try {
            await keys.delete(ref);
          } on Object catch (error) {
            AppLog.logLazy(
              'backup',
              () => 'key cleanup failed after import: $error',
            );
          }
        }
      }
    }

    if (afterCommit == null) {
      await cleanup();
    } else {
      afterCommit.add(cleanup);
    }

    // Credentials last: everything they attach to must exist first, so a key
    // whose provider did not survive can be recognised and dropped.
    final keychainKeys = await _restoreDestinationBoundKeys(
      this,
      keychainSecrets,
      keyDestinations,
      // A staged restore applies these only after its last packet.
      pendingSignIns: chunkContext == null ? pendingSignIns : const {},
    );
    final keys = _keys;
    final importedIds = {for (final p in providers) p.id};
    for (final p in await _repo.allProviders()) {
      if (!importedIds.contains(p.id)) continue;
      var preview = p.keyPreview;
      if (keys != null) {
        try {
          // Preview refresh enumerates providers, including keyless ones; it
          // must not turn an optional absent slot into a re-entry warning.
          final stored = await keys.has(p.keyRef)
              ? await keys.read(p.keyRef)
              : null;
          if (stored != null || mode == ImportMode.replace) {
            preview = maskSecret(stored) ?? '';
          }
        } on Object {
          // Preserve a merge preview when the keyring is unavailable.
        }
      }
      if (preview != p.keyPreview) {
        await _repo.upsertProvider(_withKeyPreview(p, preview));
      }
    }

    return ImportResult(
      secrets: settingsSecretCount + keychainKeys.changed,
      secretsUnchanged: settingsSecretsUnchanged + keychainKeys.unchanged,
      providers: providerCount,
      models: modelCount,
      tags: tagCount,
      savedWords: savedWordCount,
      agents: agentCounts.$1,
      skills: agentCounts.$2,
      mcpServers: mcpCount,
      notRestored: agentBackup?.refused ?? const [],
      searchOverridesOff: overridesOff,
    );
  }

  /// The digest recorded for, and checked against, a plaintext payload.
  ///
  /// Taken over `jsonEncode` of the payload map rather than the pretty-printed
  /// file text: the export indents its output for readability, and a reader
  /// that re-encoded differently -- a changed indent, a reordered key -- would
  /// compute a different digest for identical data and reject a good backup.
  static String _digestOf(Map<String, dynamic> payload) =>
      sha256.convert(utf8.encode(jsonEncode(payload))).toString();

  // ---- secret filtering (EXPORT ONLY) --------------------------------------

  /// True when an app_meta key holds a SECRET, per the declared registry in
  /// [kSecretSettingKeys].
  ///
  /// Registry membership, NOT a guess from the name. This predicate decides
  /// two things at once — what is withheld from the plaintext `settings`
  /// section, and what is collected into the encrypted `secrets` section — so
  /// a name-shaped guess is wrong in both directions at once:
  /// `chat.tokenLimit` would be diverted into a section the user may decline
  /// to restore, silently losing a preference.
  ///
  /// A credential added without registering it is caught by
  /// [_isRedactedFromPlaintext], which still withholds anything that merely
  /// LOOKS like a secret from the plaintext section.
  static bool _isSecretKey(String key) => isDeclaredSecretSettingKey(key);

  /// True when a key must not appear in the plaintext `settings` section.
  ///
  /// Wider than [_isSecretKey] on purpose, and the asymmetry is the point.
  /// Withholding a preference from the plaintext section costs the user a
  /// setting they can re-pick; writing an unregistered credential there puts
  /// a live key in a file bound for cloud storage. So the plaintext section
  /// fails closed on the naming heuristic, while only DECLARED keys are
  /// collected as credentials.
  ///
  /// The gap between the two is reported by [debugAuditSecretKeys].
  static bool _isRedactedFromPlaintext(String key) =>
      isDeclaredSecretSettingKey(key) || looksLikeSecretSettingKey(key);

  /// Settings keys that look like credentials but are not registered as such,
  /// and MCP servers whose row (plaintext in a backup) holds a credential.
  ///
  /// Each such setting is withheld from a backup's plaintext section and never
  /// restored, so an unregistered credential does not leak — but neither does
  /// it travel, and an innocent setting caught by the heuristic is quietly
  /// lost. Either way the key belongs in [kSecretSettingKeys] or under a
  /// different name. An MCP row's URL must not carry a query or user info:
  /// the secret form lives only at `mcp.<id>.key`, so such a row is reported
  /// as `mcpServers.<id>.url` (the export strips it, and the server would
  /// lose it on restore).
  /// Surfaced through a test rather than an assert so it is caught before
  /// release rather than in a debug session.
  Future<List<String>> debugAuditSecretKeys() async {
    final settings = _settings;
    final all = settings == null
        ? const <String, String>{}
        : await settings.allEntries();
    return [
      for (final key in all.keys)
        if (suspectsUndeclaredSecret(key)) key,
      for (final s in await _mcp?.all() ?? const <McpServerConfig>[])
        if (Uri.tryParse(s.url.trim()) case final uri?
            when uri.hasQuery || uri.hasFragment || uri.userInfo.isNotEmpty)
          'mcpServers.${s.id}.url',
    ]..sort();
  }

  // ---- saved words --------------------------------------------------------

  /// Restores starred dictionary words. The table's primary key is
  /// (word, direction), so a re-import updates in place instead of
  /// duplicating; the repo keeps the newer savedAt. Returns the number written.
  Future<int> _mergeSavedWords(List<Map<String, dynamic>> incoming) async {
    final repo = _savedWords;
    if (repo == null || incoming.isEmpty) return 0;
    var changed = 0;
    for (final raw in incoming) {
      final word = raw['word'] as String?;
      final direction = raw['direction'] as String?;
      if (word == null || word.isEmpty || direction == null) continue;
      final wrote = await repo.upsert(
        SavedWord(
          word,
          direction,
          DateTime.fromMillisecondsSinceEpoch(
            (raw['savedAt'] as num?)?.toInt() ?? 0,
          ),
          enrichment: raw['enrichment'] as String?,
        ),
      );
      if (wrote) changed++;
    }
    return changed;
  }

  // ---- call history -------------------------------------------------------

  /// Restores speaking-call sessions and their turns. Sessions are written
  /// FIRST so no turn ever references a missing session; a turn whose session
  /// is absent from the file (truncated/hand-edited export) is skipped rather
  /// than failing the whole import. Returns how many sessions and turns it
  /// added or changed; a session counts when its row or one of its turns did.
  Future<(int, int)> _mergeCallHistory(
    List<Map<String, dynamic>> sessions,
    List<Map<String, dynamic>> turns,
  ) async {
    final repo = _calls;
    if (repo == null || (sessions.isEmpty && turns.isEmpty)) return (0, 0);

    final localSessions = {
      for (final s in await repo.allSessionRows()) s.id: s,
    };
    final knownSessionIds = localSessions.keys.toSet();
    // Sessions the merge adds or changes, its own row or one of its turns.
    final changedSessions = <String>{};
    for (final raw in sessions) {
      final s = _callSessionFromJson(raw);
      if (s == null) continue;
      final local = localSessions[s.id];
      final row = local == null
          ? s
          : CallSessionRow(
              id: s.id,
              language: local.language,
              title: local.title.isEmpty ? s.title : local.title,
              createdAt: local.createdAt,
              updatedAt: local.updatedAt > s.updatedAt
                  ? local.updatedAt
                  : s.updatedAt,
            );
      await repo.upsertSessionRow(row);
      knownSessionIds.add(s.id);
      if (local == null ||
          jsonEncode(_callSessionToJson(local)) !=
              jsonEncode(_callSessionToJson(row))) {
        changedSessions.add(s.id);
      }
    }

    var turnCount = 0;
    for (final raw in turns) {
      final t = _callTurnFromJson(raw);
      // FK would reject this row anyway; skipping keeps the rest importable.
      if (t == null || !knownSessionIds.contains(t.sessionId)) continue;
      final local = await repo.turnRowById(t.id);
      final localAudio = local?.audioPath;
      final keepLocalAudio =
          localAudio != null &&
          (t.audioPath == null || await _usableCallAudio(localAudio));
      // A Merge is not permission to roll back a learner's review or erase
      // media omitted from the backup. Existing turns remain authoritative,
      // and a restore never shows a line, or a turn's pronunciation or
      // grammar feedback, hidden in the file or on the device.
      final row = local == null
          ? t
          : CallTurnRow(
              id: local.id,
              sessionId: local.sessionId,
              role: local.role,
              content: local.content,
              cancelled: local.cancelled,
              seq: local.seq,
              createdAt: local.createdAt,
              grammarScore: local.grammarScore ?? t.grammarScore,
              audioPath: keepLocalAudio ? localAudio : t.audioPath,
              correction: local.correction ?? t.correction,
              explanation: local.explanation ?? t.explanation,
              pronCritique: _keepFeedbackHide(
                local.pronCritique,
                t.pronCritique,
              ),
              grammarAlternatives: _keepFeedbackHide(
                local.grammarAlternatives,
                t.grammarAlternatives,
              ),
              modelRef: local.modelRef ?? t.modelRef,
              hidden: local.hidden || t.hidden,
            );
      await repo.upsertTurnRow(row);
      if (local == null ||
          jsonEncode(_callTurnToJson(local)) !=
              jsonEncode(_callTurnToJson(row))) {
        turnCount++;
        changedSessions.add(row.sessionId);
      }
    }
    return (changedSessions.length, turnCount);
  }

  /// The stored feedback JSON a merged Call turn keeps ([local]'s, else
  /// [incoming]'s), hidden when either side hid that feedback.
  static String? _keepFeedbackHide(String? local, String? incoming) {
    final kept = local ?? incoming;
    Map<String, dynamic>? decode(String? raw) {
      if (raw == null || raw.isEmpty) return null;
      try {
        final value = jsonDecode(raw);
        return value is Map<String, dynamic> ? value : null;
      } on FormatException {
        return null;
      }
    }

    final json = decode(kept);
    if (json == null ||
        json['hidden'] == true ||
        decode(incoming)?['hidden'] != true) {
      return kept;
    }
    return jsonEncode({...json, 'hidden': true});
  }

  Future<bool> _usableCallAudio(String audioRef) async {
    // A recording the Call-start sweep set aside comes back: this turn here
    // names it.
    final clip = await turnAudioFile(audioRef);
    if (clip == null) return false;
    try {
      final file = await clip.open();
      try {
        return await file.length() > 0;
      } finally {
        await file.close();
      }
    } on FileSystemException {
      return false;
    }
  }

  // ---- history merge (aihub-style content-aware) --------------------------

  static const _recentLookupsKey = 'dictionary.recentLookups';
  static const _recentLookupPinsKey = 'dictionary.recentLookups.pinned';

  static const _toolHistoryLimits = <String, int?>{
    'translate.history': null,
    // Translate's image cards and the OCR tool's, with their pictures.
    ...AttachmentReferences.settingHistories,
    'scribe.history': null,
    'weather.savedCities': null,
    'weather.recentCities': null,
    'weather.recentCities.pinned': null,
    // Capped after the merge, with its pins (retainRecentLookups).
    'dictionary.recentLookups': null,
    'dictionary.recentLookups.pinned': null,
    'dictionary.dailySentence.history': 365,
    // The model pickers' pins (ProvidersController): this device's, then
    // the backup's others, in its order (owner, 2026-12-01).
    'providers.pinnedModels': null,
    // The tag pins set in Manage tags, likewise; so do Convert's currency
    // pins, inside convert.prefs ([_mergeCurrencyPins]) (owner,
    // 2026-12-01, BD-MODEL-PINS B).
    'providers.pinnedTags': null,
  };

  static const _convertPrefsKey = 'convert.prefs';

  /// Convert's choices after a Merge brings the backup's [incoming] to this
  /// device's [local]: the backup's, as every other setting a Merge
  /// restores, except the currency pins, which keep this device's first,
  /// then the backup's others in their order, as the model pins do (owner,
  /// 2026-12-01, BD-MODEL-PINS B). Choices either side can't read leave the
  /// backup's as they are.
  static String _mergeCurrencyPins(String? local, String incoming) {
    Object? read(String? raw) {
      if (raw == null || raw.isEmpty) return null;
      try {
        return jsonDecode(raw);
      } on FormatException {
        return null;
      }
    }

    final theirs = read(incoming);
    final mine = read(local);
    if (theirs is! Map || mine is! Map) return incoming;
    Iterable<String> pins(Map<Object?, Object?> prefs) =>
        switch (prefs['currencyPins']) {
          final List<Object?> list => list.whereType<String>(),
          _ => const [],
        };
    final merged = {...pins(mine), ...pins(theirs)};
    if (merged.isEmpty) return incoming;
    return jsonEncode({...theirs, 'currencyPins': merged.toList()});
  }

  /// The tool history [key] after Merge brings the backup's [incoming] to
  /// this device's [local]. An entry on both (by identity) keeps this
  /// device's copy, unless a picture of that copy is [missing] here and the
  /// backup's copy has its own: then the backup's copy takes its place. Every
  /// entry of this device's stays (DATA-18); the backup's others follow it,
  /// in the backup's order, as many as a history with a cap has room for.
  /// Each history is stored oldest first, so those are the backup's newest.
  static String _mergeToolHistory(
    String key,
    String? local,
    String incoming, {
    Set<String> missing = const {},
  }) {
    final own = local == null || local.isEmpty
        ? const <Object?>[]
        : jsonDecode(local);
    final added = jsonDecode(incoming);
    if (own is! List || added is! List) return local ?? incoming;
    Object identity(Object? entry) {
      if (entry is! Map) return entry ?? '';
      final id = entry['id'];
      if (id is String) return id;
      if (key == 'weather.savedCities') {
        return '${entry['city']}|${entry['country']}';
      }
      if (key == 'weather.recentCities') {
        final city = GeoCity.fromJson(entry);
        if (city != null) return recentCityIdentity(city);
      }
      return jsonEncode(entry);
    }

    final theirs = <Object, Object?>{};
    for (final entry in added) {
      theirs.putIfAbsent(identity(entry), () => entry);
    }
    final seen = <Object>{};
    final mine = <Object?>[];
    for (final entry in own) {
      final id = identity(entry);
      if (!seen.add(id)) continue;
      final copy = theirs[id];
      mine.add(copy != null && _repairs(entry, copy, missing) ? copy : entry);
    }
    final fresh = [
      for (final MapEntry(key: id, value: entry) in theirs.entries)
        if (!seen.contains(id)) entry,
    ];
    final cap = _toolHistoryLimits[key];
    if (cap == null) return jsonEncode([...mine, ...fresh]);
    final room = (cap - mine.length).clamp(0, fresh.length);
    final merged = [...mine, ...fresh.sublist(fresh.length - room)];
    // A list already past its cap here keeps its newest, as its tool does.
    return jsonEncode(
      merged.length > cap ? merged.sublist(merged.length - cap) : merged,
    );
  }

  /// Whether a picture [request] (a drawing's) names, a reference picture or
  /// its mask, has no readable file here.
  Future<bool> _picturesLost(Map<String, dynamic> request) async {
    for (final id in _backupFileOccurrences(request).toSet()) {
      final path = await _attachments.backingPath(id);
      if (path == null || !await File(path).exists()) return true;
    }
    return false;
  }

  /// The request of a drawing here whose lost result the backup's copy
  /// brings back: this device's [local] request, each reference picture and
  /// the mask that are still here kept, and one lost here taken from the
  /// backup's [copy] when this restore brought it ([ids]). A reference
  /// picture is matched by its place, and only while both lists hold as
  /// many. No picture kept here is released for one the backup lacks
  /// (DATA-57).
  Future<Map<String, dynamic>> _keepingPicturesHere(
    Map<String, dynamic> local,
    Object? copy,
    Map<String, String> ids,
  ) async {
    final backup = copy is Map ? copy : const <String, Object?>{};
    // The backup's restored picture for [there], when [here] is not on
    // this device; null keeps [here].
    Future<String?> lostHere(Object? here, Object? there) async {
      final restored = there is String ? ids[there] : null;
      if (restored == null) return null;
      if (here is String && here.isNotEmpty) {
        final path = await _attachments.backingPath(here);
        if (path != null && await File(path).exists()) return null;
      }
      return restored;
    }

    final request = Map<String, dynamic>.of(local);
    final references = local['referenceIds'];
    final theirs = backup['referenceIds'];
    if (references is List &&
        theirs is List &&
        references.length == theirs.length) {
      request['referenceIds'] = [
        for (var i = 0; i < references.length; i++)
          await lostHere(references[i], theirs[i]) ?? references[i],
      ];
    }
    if (local.containsKey('maskId')) {
      request['maskId'] =
          await lostHere(local['maskId'], backup['maskId']) ?? local['maskId'];
    }
    return request;
  }

  /// Whether the backup's [drawing] brings its result and every picture its
  /// request names, all restored ([ids]): only such a copy replaces a
  /// drawing whose result is here.
  static bool _carriesPictures(
    Map<String, dynamic> drawing,
    Map<String, String> ids,
  ) {
    if (!ids.containsKey(drawing['attachmentId'])) return false;
    final pictures = _backupFileOccurrences(drawing['request']);
    return pictures.isNotEmpty && pictures.every(ids.containsKey);
  }

  /// Whether the backup's [copy] of a tool history entry replaces this
  /// device's [entry] on Merge: a picture [entry] names is [missing] here,
  /// and [copy] has pictures, none missing.
  static bool _repairs(Object? entry, Object? copy, Set<String> missing) {
    if (missing.isEmpty) return false;
    if (!AttachmentReferences.idsIn(entry).any(missing.contains)) return false;
    final pictures = AttachmentReferences.idsIn(copy);
    return pictures.isNotEmpty && !pictures.any(missing.contains);
  }

  /// The pictures [history] (a tool history's stored value) names that this
  /// device no longer has: no row, or no file.
  Future<Set<String>> _missingPictures(String? history) async {
    if (history == null || history.isEmpty) return const {};
    final Object? entries;
    try {
      entries = jsonDecode(history);
    } on FormatException {
      return const {};
    }
    final missing = <String>{};
    for (final id in AttachmentReferences.idsIn(entries).toSet()) {
      final path = await _attachments.backingPath(id);
      if (path == null || !await File(path).exists()) missing.add(id);
    }
    return missing;
  }

  static const _scribeHistoryKey = 'scribe.history';

  /// [history] with every card hidden (Report → Hide) in [local] or
  /// [incoming] hidden.
  static String _keepScribeHides(
    String history, {
    required String? local,
    required Object? incoming,
  }) {
    Set<String> hiddenIn(Object? raw) {
      if (raw is! String || raw.isEmpty) return const {};
      try {
        final list = jsonDecode(raw);
        if (list is! List) return const {};
        return {
          for (final entry in list)
            if (entry is Map &&
                entry['hidden'] == true &&
                entry['id'] is String)
              entry['id'] as String,
        };
      } on FormatException {
        return const {};
      }
    }

    final hidden = {...hiddenIn(local), ...hiddenIn(incoming)};
    if (hidden.isEmpty) return history;
    try {
      final list = jsonDecode(history);
      if (list is! List) return history;
      return jsonEncode([
        for (final entry in list)
          if (entry is Map && hidden.contains(entry['id']))
            {...entry, 'hidden': true}
          else
            entry,
      ]);
    } on FormatException {
      return history;
    }
  }

  static const _dailySentenceKey = 'dictionary.dailySentence';

  /// [incoming] (the stored `{day, sentence}`), hidden when [local] holds the
  /// same line hidden.
  static String _keepSentenceHide(String incoming, {required String? local}) {
    ({Map<String, dynamic> stored, DailySentence sentence})? decode(
      String? raw,
    ) {
      if (raw == null || raw.isEmpty) return null;
      try {
        final stored = jsonDecode(raw);
        if (stored is! Map<String, dynamic>) return null;
        final sentence = DailySentence.fromJson(stored['sentence']);
        return sentence == null ? null : (stored: stored, sentence: sentence);
      } on FormatException {
        return null;
      }
    }

    final file = decode(incoming);
    final here = decode(local)?.sentence;
    if (file == null ||
        file.sentence.hidden ||
        here == null ||
        !here.hidden ||
        here.dedupeKey != file.sentence.dedupeKey) {
      return incoming;
    }
    return jsonEncode({
      ...file.stored,
      'sentence': file.sentence.copyWith(hidden: true).toJson(),
    });
  }

  /// Rewrites the attachment ids inside those settings values to the ids the
  /// import just minted, so restored entries resolve locally. An entry whose
  /// picture the file doesn't bring (one already lost when the backup was
  /// made) is kept, with its text, naming its picture as the backup did:
  /// nothing here holds that id, so its card shows the picture missing, as
  /// on the device that made the backup and as a chat message keeps its
  /// place (owner, 2026-11-28, DATA-63 A). Such entries were once dropped,
  /// when a dangling id drew a card that loaded forever; both cards now show
  /// a missing picture instead.
  ///
  /// Returns the remapped settings, the set of local (post-[fileIdMap])
  /// attachment ids kept in them, so the caller can pin exactly those
  /// retained incoming images before releasing the import's leases, and the
  /// ids the file brought no picture for, which Merge counts as missing.
  static (Map<String, dynamic>, Set<String>, Set<String>)
  _remapSettingAttachments(
    Map<String, dynamic> settings,
    Map<String, String> fileIdMap,
  ) {
    final out = <String, dynamic>{...settings};
    final used = <String>{};
    final unrestored = <String>{};
    for (final key in AttachmentReferences.settingHistories.keys) {
      final raw = out[key];
      if (raw is! String || raw.isEmpty) continue;
      try {
        final list = jsonDecode(raw);
        if (list is! List) continue;
        final kept = <Object?>[];
        for (final e in list) {
          if (e is! Map) continue;
          final ids = AttachmentReferences.idsIn(e);
          if (ids.isEmpty) {
            kept.add(e); // no image to resolve; keep as-is
            continue;
          }
          // A picture absent from the file keeps its id, pinned by nothing.
          for (final id in ids) {
            final local = fileIdMap[id];
            if (local == null) {
              unrestored.add(id);
            } else {
              used.add(local);
            }
          }
          kept.add(AttachmentReferences.remap(e, (id) => fileIdMap[id] ?? id));
        }
        out[key] = jsonEncode(kept);
      } catch (_) {
        // Leave a corrupt value untouched.
      }
    }
    return (out, used, unrestored);
  }

  Future<Map<String, List<SessionRow>>> _buildHistoryIndex() async {
    final index = <String, List<SessionRow>>{};
    for (final session in await _sessions.allSessions(kind: null)) {
      String? firstUser;
      await for (final message in _sessions.streamMessagesFor(session.id)) {
        if (message.message.role == Role.user) {
          firstUser = message.message.text;
          break;
        }
      }
      index
          .putIfAbsent(
            '${session.kind.name}|${_historyBodyFingerprint(firstUser, session.title, session.createdAt)}',
            () => [],
          )
          .add(session);
    }
    return index;
  }

  bool _sameBackupMessage(StoredMessage local, Map<String, dynamic> incoming) {
    if (_msgSig(local) !=
        '${incoming['role']}:${_incomingText(incoming).trim()}') {
      return false;
    }
    final hasLocalMedia = local.message.parts.any(
      (part) => part is ImagePart || part is FilePart,
    );
    final parts = incoming['parts'] as List? ?? const [];
    if (hasLocalMedia &&
        !parts.any(
          (part) =>
              part is Map && (part['t'] == 'image' || part['t'] == 'file'),
        )) {
      return false;
    }
    return !_hasDifferentBackupDetails(local, incoming);
  }

  String _msgSig(StoredMessage m) =>
      '${m.message.role.name}:${m.message.text.trim()}';

  /// The text content of an exported message, derived from its structured parts.
  /// Deriving from `parts` keeps fork/skip detection consistent with what is
  /// actually stored.
  String _incomingText(Map<String, dynamic> m) {
    final parts = m['parts'] as List;
    final buf = StringBuffer();
    for (final p in parts) {
      if (p is Map && p['t'] == 'text') buf.write(p['text'] as String? ?? '');
    }
    return buf.toString();
  }

  String _historyBodyFingerprint(String? firstUser, String title, int created) {
    if (firstUser == null) return 'e:$title:$created';
    final text = firstUser.trim();
    return 'u:${text.length > 200 ? text.substring(0, 200) : text}';
  }

  /// Backup skill id → library skill id, from the restore of the `agents`
  /// section in this import. A merged skill keeps the LIBRARY's id, so a
  /// restored Workshop session working on that skill must point there.
  Map<String, String> _skillIdMap = const {};

  /// Draw's skills choice as this import's settings brought it, before its
  /// skill ids are moved through [_skillIdMap].
  String? _restoredDrawSkills;

  String? _remapTarget(String? target) {
    if (target == null || _skillIdMap.isEmpty) return target;
    try {
      final t = jsonDecode(target);
      if (t is Map && t['type'] == 'skill' && t['id'] is String) {
        final mapped = _skillIdMap[t['id']];
        if (mapped != null) return jsonEncode({'type': 'skill', 'id': mapped});
      }
    } on FormatException {
      return target;
    }
    return target;
  }

  /// A proposal document with its skill ids moved to the restored skills: a
  /// skill document's own `id`, and an agent document's `skills[].ref`.
  /// Skill ids the restore kept are left as they are.
  Map<String, Object?> _remapProposalSkills(Map<String, Object?> doc) {
    // Restored proposal snapshots are a historical boundary. Upgrade before
    // matching the current schemas so legacy refs follow merged Skill ids.
    doc = AgentSchema.upgradeLegacy(doc);
    if (_skillIdMap.isEmpty) return doc;
    // A proposal to delete a skill keeps the id it names (UNDO-AI.2 A): a
    // Merge can map a skill the round created to this device's own, which
    // must never be offered for deletion. One no longer here can't be
    // applied ("Target deleted").
    if (doc['format'] == ProposalPart.deletionFormat) return doc;
    if (doc['format'] == AgentSchema.skillFormat) {
      final mapped = _skillIdMap[doc['id']];
      return mapped == null ? doc : {...doc, 'id': mapped};
    }
    final agent = doc['agent'];
    if (doc['format'] != AgentSchema.agentFormat || agent is! Map) return doc;
    final skills = agent['skills'];
    if (skills is! List) return doc;
    return {
      ...doc,
      'agent': {
        ...agent.cast<String, Object?>(),
        'skills': [
          for (final s in skills)
            if (s is Map && _skillIdMap[s['ref']] != null)
              {...s.cast<String, Object?>(), 'ref': _skillIdMap[s['ref']]}
            else
              s,
        ],
      },
    };
  }

  /// Writes a backed-up session and [msgs]. With [copyTitle] it is a new copy
  /// beside a different local session: a fresh id, titled by [copyTitle].
  Future<SessionRow> _writeSession(
    Map<String, dynamic> raw,
    List<Map<String, dynamic>> msgs,
    Map<String, String> fileIdMap,
    Set<String> usedAttachmentIds, {
    MergeCopyTitle? copyTitle,
    SessionRow? appendTo,
    bool forkMessages = false,
  }) async {
    final forkTitle = copyTitle != null;
    // Fresh id on fork so both copies coexist; reuse incoming id otherwise.
    final now = DateTime.now().millisecondsSinceEpoch;
    final id =
        appendTo?.id ??
        (forkTitle ? '${now}_${raw['id']}' : raw['id'] as String);
    final backedUp = raw['title'] as String? ?? '';
    final kind = SessionKind.parse(raw['kind'] as String?);
    final title = copyTitle?.call(backedUp, kind) ?? backedUp;
    final session =
        appendTo ??
        SessionRow(
          id: id,
          title: title,
          agentId: raw['agentId'] as String?,
          pinned: raw['pinned'] as bool? ?? false,
          defaultModelRef: raw['defaultModelRef'] as String?,
          createdAt: (raw['createdAt'] as num?)?.toInt() ?? now,
          updatedAt: (raw['updatedAt'] as num?)?.toInt() ?? now,
          kind: kind,
          target: _remapTarget(raw['target'] as String?),
          // A restored skill may have a new id here; one not restored drops
          // out when the chat is opened, as a deleted skill does.
          skills: SkillChoice.fromJson(
            raw['skills'] as String?,
          )?.remapped(_skillIdMap),
        );
    await _sessions.upsertSession(session);
    for (final m in msgs) {
      final referenced = {...usedAttachmentIds};
      final parts = _partsFromExport(m, fileIdMap, usedAttachmentIds);
      // Staged files already own a lease; retained local files need a new one
      // before the replaced session releases its references after commit.
      for (final part in parts) {
        final fileId = switch (part) {
          ImagePart(:final fileId) => fileId,
          FilePart(:final fileId) => fileId,
          _ => null,
        };
        if (fileId != null &&
            (!fileIdMap.values.contains(fileId) || !referenced.add(fileId))) {
          await _attachments.incRef(fileId);
        }
      }
      await _sessions.insertMessage(
        StoredMessage(
          id: forkTitle || forkMessages
              ? '${id}_${m['id']}'
              : m['id'] as String,
          sessionId: id,
          incomplete: m['incomplete'] as bool? ?? false,
          createdAt: (m['createdAt'] as num?)?.toInt() ?? now,
          reasoning: m['reasoning'] as String? ?? '',
          searches: [
            for (final raw in m['searches'] as List? ?? const [])
              SearchEntry.fromJson(raw as Map<String, dynamic>),
          ],
          citations: {
            for (final raw in m['citations'] as List? ?? const [])
              (raw as Map<String, dynamic>)['n'] as int: Citation.fromJson(raw),
          },
          versions: (m['versions'] as List?)
              ?.map(
                (raw) => StoredMessageVersion.fromJson({
                  ...raw as Map<String, dynamic>,
                  // Every version's proposals, as the shown one's parts.
                  if (raw['proposals'] is List)
                    'proposals': [
                      for (final p in raw['proposals'] as List)
                        p is Map ? _remapProposal(p) : p,
                    ],
                }),
              )
              .toList(),
          selectedVersion: m['selectedVersion'] as int? ?? 0,
          hidden: m['hidden'] == true,
          message: Message(
            role: Role.values.firstWhere(
              (r) => r.name == m['role'],
              orElse: () => Role.user,
            ),
            parts: parts,
            modelRef: m['modelRef'] as String?,
          ),
        ),
      );
    }
    return session;
  }

  /// Reconstructs a message's content parts from exported JSON, re-pointing
  /// image/file attachment ids through [fileIdMap] and recording each one
  /// used into [usedAttachmentIds] by the chunked chat restore.
  List<ContentPart> _partsFromExport(
    Map<String, dynamic> m,
    Map<String, String> fileIdMap,
    Set<String> usedAttachmentIds,
  ) {
    final rawParts = m['parts'] as List;
    // Re-point image/file fileIds to the restored local ids before decoding,
    // and a Workshop proposal's skill ids to the restored skills.
    final remapped = [
      for (final p in rawParts)
        if (p is Map)
          {
            ...p.cast<String, dynamic>(),
            if ((p['t'] == 'image' || p['t'] == 'file') &&
                fileIdMap[p['fileId']] != null)
              'fileId': _use(fileIdMap[p['fileId']]!, usedAttachmentIds),
            if (p['t'] == 'proposal') ..._remapProposal(p),
            if (p['t'] == 'text' &&
                p['text'] is String &&
                (p['text'] as String).startsWith(kWorkshopUndoMarker))
              'text': _remapUndoData(p['text'] as String),
          },
    ];
    return _sessions.partsFromJson(remapped);
  }

  /// A Workshop Undo request's records (`kWorkshopUndoMarker` and JSON)
  /// with its skill ids moved to the restored skills, as a proposal's: a
  /// skill item's id, unless the round created it, and the skill links of
  /// the versions it holds. Records that can't be read pass through.
  String _remapUndoData(String part) {
    if (_skillIdMap.isEmpty) return part;
    final Object? items;
    try {
      items = jsonDecode(part.substring(kWorkshopUndoMarker.length));
    } on FormatException {
      return part;
    }
    if (items is! List) return part;
    Object? remapped(Object? doc) =>
        doc is Map ? _remapProposalSkills(doc.cast<String, Object?>()) : doc;
    return '$kWorkshopUndoMarker${jsonEncode([
      for (final e in items)
        if (e is Map) {...e.cast<String, Object?>(), if (e['type'] == 'skill' && e['action'] != 'created' && _skillIdMap[e['id']] != null) 'id': _skillIdMap[e['id']], if (e.containsKey('earlier')) 'earlier': remapped(e['earlier']), if (e.containsKey('afterApply')) 'afterApply': remapped(e['afterApply'])} else e,
    ])}';
  }

  /// A stored proposal with its skill ids moved to the restored skills: its
  /// document and base snapshot, and what its Apply changed, which Undo of
  /// its round tells the helper (owner, 2026-11-20, UNDO-AI A2): the version
  /// before it, what it saved, who linked its skills and the session's
  /// earlier target. A skill the Apply created keeps its backup id: a merge
  /// maps it to the user's own skill, which Undo must not offer to delete.
  /// Fields older builds wrote for Buddy's own revert pass through
  /// untouched; nothing reads them now.
  Map<String, dynamic> _remapProposal(Map<dynamic, dynamic> p) {
    final applied = p['applied'];
    final before = applied is Map ? applied['before'] : null;
    // A field of the wrong type is left for AppliedChange.fromJson to drop
    // (or, for `before`, to refuse the record), not fatal to the restore
    // (REG-303 line 4).
    final createdSkills = applied is Map ? applied['createdSkills'] : null;
    final created = createdSkills is List ? createdSkills : const <Object?>[];
    return {
      ...p.cast<String, dynamic>(),
      if (p['document'] is Map)
        'document': _remapProposalSkills(
          (p['document'] as Map).cast<String, Object?>(),
        ),
      if (p['baseSnapshot'] is Map)
        'baseSnapshot': _remapProposalSkills(
          (p['baseSnapshot'] as Map).cast<String, Object?>(),
        ),
      if (applied is Map)
        'applied': {
          ...applied.cast<String, dynamic>(),
          if (before is Map)
            'before': _remapProposalSkills(before.cast<String, Object?>()),
          if (before is Map &&
              applied['type'] == 'skill' &&
              _skillIdMap[applied['id']] != null)
            'id': _skillIdMap[applied['id']],
          if (applied['targetBefore'] is String)
            'targetBefore': _remapTarget(applied['targetBefore'] as String),
          if (applied['skillUsers'] is Map)
            'skillUsers': {
              for (final e in (applied['skillUsers'] as Map).entries)
                (created.contains(e.key) ||
                            (before == null &&
                                applied['type'] == 'skill' &&
                                e.key == applied['id'])
                        ? e.key
                        : _skillIdMap[e.key] ?? e.key):
                    e.value,
            },
          if (applied['savedContent'] is Map)
            'savedContent': {
              for (final e in (applied['savedContent'] as Map).entries)
                if (e.key is String && e.value is Map)
                  (() {
                    final key = e.key as String;
                    if (!key.startsWith('skill:')) return key;
                    final id = key.substring(6);
                    final made =
                        created.contains(id) ||
                        (before == null &&
                            applied['type'] == 'skill' &&
                            applied['id'] == id);
                    return 'skill:${made ? id : _skillIdMap[id] ?? id}';
                  })(): _remapProposalSkills(
                    (e.value as Map).cast<String, Object?>(),
                  ),
            },
        },
    };
  }

  /// Records [id] as used, returning it unchanged — lets [_partsFromExport]
  /// mark an attachment referenced inline inside the map-literal that builds
  /// the remapped part.
  static String _use(String id, Set<String> usedAttachmentIds) {
    usedAttachmentIds.add(id);
    return id;
  }

  /// Serializes a session and collects referenced attachment metadata.
  Future<Map<String, dynamic>> _sessionToJson(
    SessionRow s,
    Map<String, dynamic> attachments,
  ) async {
    final msgs = await _sessions.messagesFor(s.id);
    final outMsgs = <Map<String, dynamic>>[];
    for (final m in msgs) {
      final parts = _sessions.partsToJson(m.message.parts);
      // File metadata identifies the separate streamed attachment entries.
      for (final part in parts) {
        final t = part['t'];
        if (t == 'image' || t == 'file') {
          final fileId = part['fileId'] as String?;
          if (fileId != null &&
              fileId.isNotEmpty &&
              !attachments.containsKey(fileId)) {
            attachments[fileId] = {
              'mime':
                  (await _attachments.metadata(fileId))?.mime ??
                  'application/octet-stream',
            };
          }
        }
      }
      outMsgs.add({
        'id': m.id,
        'role': m.message.role.name,
        'modelRef': m.message.modelRef,
        'incomplete': m.incomplete,
        'createdAt': m.createdAt,
        'reasoning': m.reasoning,
        'searches': [for (final entry in m.searches) entry.toJson()],
        'citations': [
          for (final entry in m.citations.entries)
            {'n': entry.key, ...entry.value.toJson()},
        ],
        'versions': m.versions?.map((version) => version.toJson()).toList(),
        'selectedVersion': m.selectedVersion,
        if (m.hidden) 'hidden': true,
        'parts': parts,
      });
    }
    return {
      'id': s.id,
      'title': s.title,
      'agentId': s.agentId,
      'pinned': s.pinned,
      'defaultModelRef': s.defaultModelRef,
      'createdAt': s.createdAt,
      'updatedAt': s.updatedAt,
      if (s.kind != SessionKind.chat) 'kind': s.kind.name,
      if (s.target != null) 'target': s.target,
      if (s.skills != null) 'skills': s.skills!.toJson(),
      'messages': outMsgs,
    };
  }

  // ---- config serialization (providers omit keyRef/keyPreview) ------------

  /// Serializes web-search settings: the engine order plus, per engine, the
  /// override endpoint URL and whether the override is enabled. **API keys are
  /// deliberately excluded** — only non-secret routing config is exported.
  /// Returns null when no [SearchConfigRepo] is wired in.
  Future<Map<String, dynamic>?> _webSearchToJson() async {
    final search = _search;
    if (search == null) return null;
    final cfg = await search.load();
    final engines = <String, dynamic>{};
    for (final id in cfg.engineOrder) {
      final url = await search.baseUrlTextFor(id);
      final on = await search.overrideEnabledFor(id);
      // Explicit defaults bind exported keys to their actual official route.
      engines[id] = {
        if (url != null && url.isNotEmpty) 'baseUrl': url,
        'overrideOn': on,
      };
    }
    return {'engineOrder': cfg.engineOrder, 'engines': engines};
  }

  /// Restores web-search settings from an export. Applies the engine order and
  /// per-engine override URL + toggle. Never touches keys.
  Future<void> _webSearchFromJson(Map<String, dynamic> j) async {
    final search = _search;
    if (search == null) return;
    final order = (j['engineOrder'] as List?)?.cast<String>();
    if (order != null && order.isNotEmpty) {
      await search.setEngineOrder(order);
    }
    final engines = (j['engines'] as Map?)?.cast<String, dynamic>() ?? const {};
    for (final entry in engines.entries) {
      final v = (entry.value as Map?)?.cast<String, dynamic>() ?? const {};
      final url = v['baseUrl'] as String?;
      await search.setBaseUrl(entry.key, url);
      await search.setOverrideEnabled(
        entry.key,
        v['overrideOn'] as bool? ?? false,
      );
    }
  }

  Map<String, dynamic> _savedWordToJson(SavedWord w) => {
    'word': w.word,
    'direction': w.direction,
    'savedAt': w.savedAt.millisecondsSinceEpoch,
    // The AI Forms & Synonyms block travels WITH the word: the dictionary
    // cache that normally holds it is stripped from exports as regenerable,
    // and re-fetching costs another model call per word.
    if (w.enrichment != null) 'enrichment': w.enrichment,
  };

  Map<String, dynamic> _callSessionToJson(CallSessionRow s) => {
    'id': s.id,
    'language': s.language,
    'title': s.title,
    'createdAt': s.createdAt,
    'updatedAt': s.updatedAt,
  };

  /// Returns null for a row missing its identity (corrupt/hand-edited file);
  /// the caller skips it rather than failing the import.
  CallSessionRow? _callSessionFromJson(Map<String, dynamic> j) {
    final id = j['id'] as String?;
    if (id == null || id.isEmpty) return null;
    final now = DateTime.now().millisecondsSinceEpoch;
    return CallSessionRow(
      id: id,
      language: j['language'] as String? ?? 'en',
      title: j['title'] as String? ?? '',
      createdAt: (j['createdAt'] as num?)?.toInt() ?? now,
      updatedAt: (j['updatedAt'] as num?)?.toInt() ?? now,
    );
  }

  /// Serializes every call-turn column, including unscored nulls.
  Map<String, dynamic> _callTurnToJson(CallTurnRow t) => {
    'id': t.id,
    'sessionId': t.sessionId,
    'role': t.role,
    'text': t.content,
    'cancelled': t.cancelled,
    'grammarScore': t.grammarScore,
    'audioPath': t.audioPath,
    'correction': t.correction,
    'explanation': t.explanation,
    'pronCritique': t.pronCritique,
    'grammarAlternatives': t.grammarAlternatives,
    'modelRef': t.modelRef,
    if (t.hidden) 'hidden': true,
    'seq': t.seq,
    'createdAt': t.createdAt,
  };

  CallTurnRow? _callTurnFromJson(Map<String, dynamic> j) {
    final id = j['id'] as String?;
    final sessionId = j['sessionId'] as String?;
    if (id == null || id.isEmpty || sessionId == null || sessionId.isEmpty) {
      return null;
    }
    return CallTurnRow(
      id: id,
      sessionId: sessionId,
      role: j['role'] == 'assistant' ? 'assistant' : 'user',
      content: j['text'] as String? ?? '',
      cancelled: j['cancelled'] as bool? ?? false,
      // Absent and null both mean "not scored" — never coerce to 0.
      grammarScore: (j['grammarScore'] as num?)?.toInt(),
      audioPath: j['audioPath'] as String?,
      correction: j['correction'] as String?,
      explanation: j['explanation'] as String?,
      // Stored as JSON strings; a backup written before these existed simply
      // has neither, and the turn restores with its scores as it always did.
      pronCritique: j['pronCritique'] as String?,
      grammarAlternatives: j['grammarAlternatives'] as String?,
      modelRef: j['modelRef'] as String?,
      hidden: j['hidden'] == true,
      seq: (j['seq'] as num?)?.toInt() ?? 0,
      createdAt:
          (j['createdAt'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
    );
  }

  Map<String, dynamic> _providerToJson(Provider p) => {
    'id': p.id,
    'name': p.name,
    'kind': p.kind.name,
    'baseUrl': p.baseUrl,
    'extraHeaders': p.extraHeaders,
    'enabled': p.enabled,
    // Saved without a key, it restores without one, never asking for it.
    if (p.keyless) 'keyless': true,
  };

  /// A restore keeps this device's key: a provider it holds with a key slot
  /// keeps that slot, even when the backup saved it without a key
  /// ([Provider.keyless]); the key it holds would otherwise be left behind,
  /// and a request is checked with it (owner, 2026-11-29, LAN-HTTP C).
  Provider _withOwnKeySlot(Provider p, Provider? own) =>
      own == null || own.keyRef.isEmpty || own.keyRef == p.keyRef
      ? p
      : Provider(
          id: p.id,
          name: p.name,
          kind: p.kind,
          baseUrl: p.baseUrl,
          keyRef: own.keyRef,
          keyPreview: p.keyPreview,
          extraHeaders: p.extraHeaders,
          enabled: p.enabled,
        );

  /// Whether this device holds a key for [own], which a restore keeps
  /// ([_withOwnKeySlot]): its key slot has one. A key store that can't say
  /// counts as holding it, so the provider keeps the address its key was
  /// saved with. Only asks whether the key is there, never reads it.
  Future<bool> _holdsKey(Provider own) async {
    if (own.keyRef.isEmpty) return false;
    if (own.keyPreview.isNotEmpty) return true;
    final keys = _keys;
    if (keys == null) return false;
    try {
      return await keys.has(own.keyRef);
    } on Object {
      return true;
    }
  }

  Provider _withBaseUrl(Provider p, String baseUrl) => Provider(
    id: p.id,
    name: p.name,
    kind: p.kind,
    baseUrl: baseUrl,
    keyRef: p.keyRef,
    keyPreview: p.keyPreview,
    extraHeaders: p.extraHeaders,
    enabled: p.enabled,
  );

  Provider _withKeyPreview(Provider p, String preview) => Provider(
    id: p.id,
    name: p.name,
    kind: p.kind,
    baseUrl: p.baseUrl,
    keyRef: p.keyRef,
    keyPreview: preview,
    extraHeaders: p.extraHeaders,
    enabled: p.enabled,
  );

  /// Parses an imported provider entry, including the same endpoint check
  /// [ProvidersController.addProvider] runs on the UI path: a backup that
  /// carries (or was hand-edited to carry) an unsafe `baseUrl` — a non-HTTPS
  /// scheme, or plain HTTP to somewhere other than loopback or, for a
  /// provider with no key in the backup ([secrets]), the local network —
  /// must reject the whole import rather than silently write a provider
  /// request would go out on. Empty stays empty (the on-device /
  /// not-yet-configured provider). One saved without a key (`keyless`)
  /// comes back without a key slot ([Provider.keyless]).
  Provider _providerFromJson(Map<String, dynamic> j, {Object? secrets}) {
    final id = j['id'] as String;
    final keyless = j['keyless'] == true && id != kLocalProviderId;
    final rawBaseUrl = j['baseUrl'] as String? ?? '';
    final baseUrl = rawBaseUrl.isEmpty
        ? ''
        : requireSafeRemoteEndpoint(
            rawBaseUrl,
            withKey:
                !keyless &&
                _backupHasSecret(
                  secrets,
                  (ref) => ref == ConfigSecrets.providerKeyRef(id),
                ),
          );
    return Provider(
      id: id,
      name: j['name'] as String? ?? '',
      kind: ProviderKind.values.firstWhere(
        (k) => k.name == j['kind'],
        orElse: () => ProviderKind.openAiCompatible,
      ),
      baseUrl: baseUrl,
      keyRef: keyless ? '' : '$id.key',
      keyPreview: '',
      extraHeaders:
          (j['extraHeaders'] as Map?)?.map(
            (k, v) => MapEntry(k.toString(), v.toString()),
          ) ??
          const {},
      enabled: j['enabled'] as bool? ?? true,
    );
  }

  /// One MCP server as the providers scope carries it (MCP_PLAN §8): never
  /// its secret, and its URL without a query, so a `?token=` or `?apiKey=`
  /// typed into the address only travels as the `mcp.<id>.key` secret.
  /// Without [withKeys] a custom server's address that may itself be a
  /// secret ([mcpServerAddressMayHoldSecret], as Share without key) is left
  /// out, as a key is: a restore asks for it again (owner, 2026-11-16,
  /// DATA-50 A). So is the address of a server still waiting for its own.
  /// `readOnly` is not here either: it comes only from the code's reviewed
  /// list for the gallery entry.
  Map<String, dynamic> _mcpServerToJson(
    McpServerConfig s, {
    required bool withKeys,
  }) => {
    'id': s.id,
    'title': s.title,
    if (!s.needsAddress && (withKeys || !mcpServerAddressMayHoldSecret(s)))
      'url': McpServerConfig.withoutQuery(s.url),
    'authKind': s.authKind.name,
    if (s.authKind == McpAuthKind.header) 'headerName': s.headerName,
    'galleryId': s.galleryId,
    'toolPolicy': {
      for (final e in s.toolPolicy.entries) e.key: e.value.toJson(),
    },
    'createdAt': s.createdAt.millisecondsSinceEpoch,
  };

  static final _mcpServerId = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

  /// Parses an imported MCP server with the endpoint rule Settings applies:
  /// HTTPS (HTTP only to loopback, and to the local network for a server
  /// signed in with no key), no credentials in the address. An id that
  /// could not name its own `mcp.<id>.key` slot, or an unusable address,
  /// rejects the import before anything is written. So does a damaged row
  /// (UNC-313): a field of the wrong type, or a header name Settings would
  /// not accept ([mcpHeaderNamePattern]), which no backup Buddy writes has.
  /// A row without `url` is a custom server whose address a backup made
  /// without keys left out (DATA-50 A): it parses with no address
  /// ([McpServerConfig.needsAddress]); a gallery entry's never lacks one.
  McpServerConfig _mcpServerFromJson(Map<String, dynamic> j) {
    final id = j['id'];
    if (id is! String || !_mcpServerId.hasMatch(id)) {
      throw const FormatException('Invalid MCP server id');
    }
    final hasUrl = j.containsKey('url');
    final rawUrl = j['url'];
    final title = j['title'];
    final rawAuth = j['authKind'];
    final headerName = j['headerName'];
    final galleryId = j['galleryId'];
    // An older backup's server switch (before schema v9): read only to turn
    // a switched-off new server off in conversations and agents.
    final enabled = j['enabled'];
    final policy = j['toolPolicy'] ?? const <String, Object?>{};
    final createdAt = j['createdAt'];
    if ((hasUrl && rawUrl is! String) ||
        (title != null && title is! String) ||
        (rawAuth != null && rawAuth is! String) ||
        (galleryId != null && galleryId is! String) ||
        (enabled != null && enabled is! bool) ||
        policy is! Map ||
        policy.keys.any((key) => key is! String) ||
        (createdAt != null && createdAt is! num)) {
      throw const BackupCorruptException();
    }
    // Only a custom server's address is ever left out.
    if (!hasUrl && mcpGalleryEntry(galleryId as String?) != null) {
      throw const BackupCorruptException();
    }
    final authKind = McpAuthKind.parse(rawAuth as String?);
    if (authKind == McpAuthKind.header &&
        (headerName is! String || !mcpHeaderNamePattern.hasMatch(headerName))) {
      throw const BackupCorruptException();
    }
    final String url;
    if (rawUrl is String) {
      final raw = requireSafeRemoteEndpoint(
        rawUrl,
        withKey: authKind != McpAuthKind.none,
      );
      url = McpServerConfig.withoutQuery(raw);
      final uri = Uri.tryParse(url);
      if (uri == null ||
          uri.host.isEmpty ||
          (uri.scheme != 'https' && uri.scheme != 'http')) {
        throw const FormatException('Invalid MCP server address');
      }
    } else {
      url = '';
    }
    return McpServerConfig(
      id: id,
      title: title as String? ?? '',
      url: url,
      authKind: authKind,
      headerName: authKind == McpAuthKind.header ? headerName as String : null,
      galleryId: galleryId as String?,
      toolPolicy: {
        for (final MapEntry(:key, :value) in policy.entries)
          key as String: ?McpToolPolicy.fromJson(value),
      },
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        (createdAt as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  Map<String, dynamic> _modelToJson(Model m) => {
    'id': m.id,
    'providerId': m.providerId,
    'apiName': m.apiName,
    'displayName': m.displayName,
    'kind': m.kind.id,
    'caps': m.caps.toJson(),
    'tagIds': m.tagIds,
    'favorite': m.favorite,
    'lastUsedAt': m.lastUsedAt,
  };

  Model _modelFromJson(Map<String, dynamic> j) => Model(
    id: j['id'] as String,
    providerId: j['providerId'] as String,
    apiName: j['apiName'] as String? ?? '',
    displayName: j['displayName'] as String? ?? '',
    // Older exports predate voice/translate — default to chat.
    kind: ModelKindLabel.fromId(j['kind'] as String?),
    caps: ModelCapabilities.fromJson(
      (j['caps'] as Map?)?.cast<String, dynamic>() ?? const {},
    ),
    tagIds: [
      for (final id in (j['tagIds'] as List? ?? const []).cast<String>())
        if (!isRetiredVoiceTagId(id)) id,
    ],
    favorite: j['favorite'] as bool? ?? false,
    lastUsedAt: (j['lastUsedAt'] as num?)?.toInt() ?? 0,
  );

  Map<String, dynamic> _tagToJson(Tag t) => {
    'id': t.id,
    'label': t.label,
    'colorValue': t.colorValue,
    'sortOrder': t.sortOrder,
  };

  Tag _tagFromJson(Map<String, dynamic> j) => Tag(
    id: j['id'] as String,
    label: j['label'] as String? ?? '',
    colorValue: (j['colorValue'] as num?)?.toInt() ?? TagContentPalette.blue,
    sortOrder: (j['sortOrder'] as num?)?.toInt() ?? 0,
  );

  /// One backup or restore at a time: export and import share this lock.
  /// The screens' exclusive activity token keeps them apart before either
  /// reaches here; this keeps the service safe for every other caller.
  static Future<void> _backupWork = Future.value();

  /// Waits for the export or import ahead, then holds the lock until the
  /// returned release runs. A cancelled waiter ends at once, but its
  /// followers still wait for the work ahead of it, which may still be using
  /// the shared staging directory.
  static Future<void Function()> _lockBackupWork(
    BackupCancellation? cancellation,
  ) async {
    final previous = _backupWork;
    final released = Completer<void>();
    _backupWork = released.future;
    void release() => unawaited(
      previous.then((_) {
        if (!released.isCompleted) released.complete();
      }),
    );
    try {
      cancellation?.check();
      await (cancellation == null
          ? previous
          : Future.any([previous, cancellation.whenCancelled]));
      cancellation?.check();
    } catch (_) {
      release();
      rethrow;
    }
    return release;
  }

  /// Restores [file]. [copyTitle] names a chat or Workshop session that
  /// Merge keeps as a copy beside a different local one: the restore page
  /// passes [mergeCopyTitle] in the app's language; without it the copy is
  /// named in English.
  Future<ImportResult> importBackup(
    File file,
    String passphrase,
    AppDatabase database, {
    ImportMode mode = ImportMode.merge,
    bool restoreSecrets = true,
    Set<String>? scopes,
    Directory? supportDirectory,
    BackupKeyCache? keyCache,
    BackupCancellation? cancellation,
    void Function(BackupProgress)? onProgress,
    void Function(ImportResult)? onComplete,
    SkillConflictResolver? resolveSkillConflicts,
    BackupDestinationResolver? resolveDestinations,
    BackupDecodeObserver? onDecode,
    MergeCopyTitle? copyTitle,
  }) async {
    final release = await _lockBackupWork(cancellation);
    try {
      final support =
          supportDirectory ?? await getApplicationSupportDirectory();
      // An import that died after moving files into place but before it
      // committed left them named in the install log; remove the ones no row
      // refers to before this import starts.
      final installLog = importInstallLog(support);
      await BackupRestoreFiles(database, support).sweepInterrupted(installLog);
      if (await installLog.exists()) await installLog.delete();
      final staged = await BackupV3.stage(
        file,
        passphrase,
        support,
        scopes: scopes,
        restoreSecrets: restoreSecrets,
        keyCache: keyCache,
        cancellation: cancellation,
        onProgress: onProgress,
      );
      final files = BackupRestoreFiles(database, support);
      final cleanups = <Future<void> Function()>[];
      final results = <ImportResult>[];
      var committed = false;
      final restoredBefore = _settings?.restored ?? false;
      try {
        final version = staged.header['exportVersion'];
        if (version is int && version > ConfigService.exportVersion) {
          throw const BackupNewerVersionException();
        }
        if (version != ConfigService.exportVersion) {
          throw const BackupFormatException();
        }
        final previewEntries = <String, Map<String, dynamic>>{
          for (final raw
              in (staged.header['entries'] as List)
                  .cast<Map<String, dynamic>>())
            '${raw['kind']}:${raw['id']}': raw,
        };
        final context = await _prepareBackupChunks(
          this,
          staged,
          resolveDestinations,
          onDecode,
          cancellation,
        );
        final skillSnapshots = <String, String>{};
        // Ask before taking the write transaction, as destination consent does.
        if (mode == ImportMode.merge &&
            resolveSkillConflicts != null &&
            _agents != null) {
          final localSkills = await _agents.allSkills();
          final conflicts = <String, SkillConflict>{};
          for (final entry in staged.entries.where(
            (entry) => entry.kind == 'agents',
          )) {
            await _withBackupData(entry, onDecode, (data) async {
              final backup = AgentBackup.parse(data['agents']);
              for (final conflict
                  in backup?.conflictsWith(localSkills) ??
                      const <SkillConflict>[]) {
                conflicts[conflict.key] = conflict;
              }
            });
          }
          if (conflicts.isNotEmpty) {
            for (final conflict in conflicts.values) {
              skillSnapshots[conflict.mine.id] = jsonEncode(
                AgentSchema.emitSkill(conflict.mine),
              );
            }
            context.skillChoices.addAll(
              await resolveSkillConflicts(conflicts.values.toList()),
            );
          }
        }
        final keychain = <String, String>{};
        var keyDestinations = const <String, String>{};
        if (restoreSecrets &&
            (scopes == null || scopes.contains('providers')) &&
            staged.secrets.length != staged.header['secretCount']) {
          throw const BackupCorruptException();
        }
        if (restoreSecrets &&
            (scopes == null || scopes.contains('providers'))) {
          context.mcpKeys = {
            for (final MapEntry(:key, :value) in staged.secrets.entries)
              if (ConfigSecrets.mcpServerIdFromKeyRef(key) != null &&
                  value.isNotEmpty)
                key: value,
          };
          context.providerKeys = {
            for (final MapEntry(:key, :value) in staged.secrets.entries)
              if (ConfigSecrets.providerIdFromKeyRef(key) != null &&
                  value.isNotEmpty)
                key,
          };
        }
        _skillIdMap = const {};
        _restoredDrawSkills = null;
        final previousAudio = await _calls?.audioPaths() ?? const <String>{};
        final restoreEntries = staged.entries
            .where((entry) => entry.kind != 'attachment')
            .toList();
        final index = (staged.header['index'] as List)
            .cast<Map<String, dynamic>>();
        String entryScope(StagedBackupEntry entry) =>
            index[entry.chunk]['scope'] as String;
        BackupKind entryKind(StagedBackupEntry entry) =>
            backupKind(index[entry.chunk]['kind'] as String);
        final packetBytes = <String, int>{};
        for (final entry in restoreEntries) {
          final scope = entryScope(entry);
          packetBytes[scope] = (packetBytes[scope] ?? 0) + entry.size;
        }
        final scopeBytes = <String, int>{};
        for (final chunk in index) {
          final scope = chunk['scope'] as String;
          if (packetBytes.containsKey(scope)) {
            scopeBytes[scope] =
                (scopeBytes[scope] ?? 0) + (chunk['size'] as int);
          }
        }
        final restoreBytes = scopeBytes.values.fold<int>(
          0,
          (sum, size) => sum + size,
        );
        var restoredBytes = 0.0;
        final totalRestorePlaintext = staged.entries.fold<int>(
          0,
          (sum, entry) => sum + entry.size,
        );
        var restoredPlaintext = 0;
        final completedPackets = <String>{};
        final historyIds = <BackupKind, Map<String, int>>{};
        for (final entry in restoreEntries) {
          final ids = historyIds.putIfAbsent(entryKind(entry), () => {});
          ids.putIfAbsent(entry.id, () => ids.length + 1);
        }
        void restoreProgress(StagedBackupEntry entry, bool active, int bytes) {
          onDecode?.call(entry, active, bytes);
          if (!active && completedPackets.add(entry.file.path)) {
            restoredPlaintext += entry.size;
            final scope = entryScope(entry);
            // Files are already installed. Credit their plaintext work with
            // their owning scope, rather than letting tiny JSON packets hide it.
            restoredBytes +=
                entry.size * scopeBytes[scope]! / packetBytes[scope]!;
          }
          final kind = entryKind(entry);
          final ids = historyIds[kind]!;
          onProgress?.call(
            BackupProgress(
              phase: BackupPhase.restoring,
              kind: kind,
              current: ids[entry.id]!,
              total: ids.length,
              includesKeys: restoreSecrets && staged.header['secretCount'] != 0,
              completedBytes: restoredPlaintext,
              totalBytes: totalRestorePlaintext,
              fraction:
                  (.8 +
                          .17 *
                              (restoredBytes /
                                  (restoreBytes == 0 ? 1 : restoreBytes)))
                      .clamp(.8, .97),
            ),
          );
        }

        // From here this scope's notifiers hold pre-restore data until the
        // restart; back to as it was if nothing commits.
        _settings?.restored = true;
        await database.transaction(() async {
          for (final snapshot in skillSnapshots.entries) {
            final current = await _agents!.skillById(snapshot.key);
            if (current == null ||
                jsonEncode(AgentSchema.emitSkill(current)) != snapshot.value) {
              throw StateError('Skill changed during backup consent');
            }
          }
          final historyIndex = await _buildHistoryIndex();
          cancellation?.check();
          final ids = await files.install(
            staged.entries,
            installedFilesLog: installLog,
          );
          restoredPlaintext = staged.entries
              .where((entry) => entry.kind == 'attachment')
              .fold<int>(0, (sum, entry) => sum + entry.size);
          await _applyBackupMetadata(
            this,
            staged.entries,
            context,
            mode,
            ids,
            cleanups,
            results,
            cancellation,
            restoreProgress,
          );
          if (restoreSecrets &&
              (scopes == null || scopes.contains('providers'))) {
            final payload = <String, dynamic>{
              'secrets': Map<String, String>.from(staged.secrets),
            };
            await _filterBackupDestinations(
              this,
              payload,
              context.approved,
              context: context,
            );
            final values = payload['secrets'] as Map<String, String>;
            for (final entry in values.entries) {
              if (ConfigSecrets.isKeychainRef(entry.key)) {
                keychain[entry.key] = entry.value;
              }
            }
            values.removeWhere((key, _) => ConfigSecrets.isKeychainRef(key));
            results.add(
              await _importConfig(
                _backupEnvelope(payload),
                afterCommit: cleanups,
                stagedFileIds: ids,
                chunkContext: context,
              ),
            );
          }
          final restoredChats = <String>{};
          final restoredCalls = <String>{};
          for (final entry in staged.entries) {
            cancellation?.check();
            if (entry.kind == 'chat') {
              if (!restoredChats.add(entry.id)) continue;
              final packets = staged.entries
                  .where(
                    (packet) => packet.kind == 'chat' && packet.id == entry.id,
                  )
                  .toList();
              final scope = entry.id.startsWith('chat:')
                  ? entry.id
                  : 'chat:${entry.id}';
              results.add(
                await _restoreBackupChat(
                  this,
                  packets,
                  previewEntries[scope]!,
                  ids,
                  historyIndex,
                  cleanups,
                  cancellation,
                  restoreProgress,
                  copyTitle ?? _englishMergeCopyTitle,
                ),
              );
            } else if (entry.kind == 'call') {
              await _withBackupData(entry, restoreProgress, (data) async {
                if (data.keys.any(
                  (key) => !const {'callSessions', 'callTurns'}.contains(key),
                )) {
                  throw const BackupCorruptException();
                }
                final expected = entry.id.startsWith('call:')
                    ? entry.id.substring(5)
                    : entry.id;
                final sessions = (data['callSessions'] as List)
                    .cast<Map<String, dynamic>>();
                final turns = (data['callTurns'] as List? ?? const [])
                    .cast<Map<String, dynamic>>();
                if (sessions.length != 1 ||
                    sessions.single['id'] != expected ||
                    turns.any((turn) => turn['sessionId'] != expected)) {
                  throw const BackupCorruptException();
                }
                sessions.single['title'] =
                    previewEntries['call:$expected']!['title'];
                for (final turn in turns) {
                  turn['audioPath'] =
                      files.audioNames[turn.remove('audioAttachment')];
                }
                final counts = await _mergeCallHistory(sessions, turns);
                results.add(
                  ImportResult(
                    providers: 0,
                    models: 0,
                    tags: 0,
                    // One session spans several packets: it counts once,
                    // with the first packet that changes it.
                    callSessions: counts.$1 > 0 && restoredCalls.add(entry.id)
                        ? counts.$1
                        : 0,
                    callTurns: counts.$2,
                  ),
                );
              });
            } else if (entry.kind == 'drawing') {
              await _withBackupData(entry, restoreProgress, (data) async {
                if (data.keys.any((key) => key != 'drawings')) {
                  throw const BackupCorruptException();
                }
                final expectedId = entry.id.startsWith('drawing:')
                    ? entry.id.substring(8)
                    : entry.id;
                // Images written or hidden by this restore.
                final restored = <String>{};
                for (final raw in data['drawings'] as List? ?? const []) {
                  final drawing = raw as Map<String, dynamic>;
                  if (drawing['sessionId'] != expectedId) {
                    throw const BackupCorruptException();
                  }
                  drawing['sessionTitle'] =
                      previewEntries['drawing:$expectedId']!['title'];
                  final id = drawing['id'] as String;
                  final existing = await _drawings.getById(id);
                  // The drawing here keeps its pictures and takes only the
                  // result the backup brings back.
                  var resultOnly = false;
                  if (existing != null) {
                    final path = await _attachments.backingPath(
                      existing.attachmentId,
                    );
                    final resultHere =
                        path != null && await File(path).exists();
                    // Its result is here. So are its reference pictures
                    // and mask, or the backup's copy can't bring them back:
                    // it lacks its result or one of its pictures (a
                    // text-only backup, a picture lost there too), and the
                    // result here is never traded for less (DATA-55, REG-20).
                    // Or its result is lost here and the backup's copy
                    // lacks it too (a text-only backup, the result lost
                    // there as well): the reference pictures and mask here
                    // stay with it (DATA-57).
                    if (resultHere
                        ? !(await _picturesLost(existing.request) &&
                              _carriesPictures(drawing, ids))
                        : !ids.containsKey(drawing['attachmentId'])) {
                      final title = (drawing['sessionTitle'] as String? ?? '')
                          .trim();
                      if (title.isNotEmpty &&
                          (await _drawings.sessionTitle(
                            existing.sessionId,
                          )).isEmpty) {
                        await _drawings.setSessionTitle(
                          existing.sessionId,
                          title,
                        );
                      }
                      // A restore never shows an image hidden on either
                      // side: the backup's Hide carries over to the copy
                      // kept here.
                      final backupHidden =
                          (drawing['request'] as Map?)?[Drawing.hiddenKey] ==
                          true;
                      if (backupHidden && !existing.hidden) {
                        await _drawings.setHidden([id], true);
                        restored.add(id);
                      }
                      continue;
                    }
                    resultOnly = !resultHere;
                  }
                  if (existing != null) {
                    await _drawings.delete(id);
                    final replaced = [
                      ..._backupFileOccurrences(existing.request),
                      existing.attachmentId,
                    ];
                    cleanups.add(() async {
                      for (final id in replaced) {
                        await _attachments.decRef(id);
                      }
                    });
                  }
                  final request = resultOnly
                      ? await _keepingPicturesHere(
                          existing!.request,
                          drawing['request'],
                          ids,
                        )
                      // A reference picture the backup has no file for
                      // keeps its place, so the edit shows it missing and
                      // its Retry refuses (owner, 2026-11-27, DRAW-42 A).
                      : _remapBackupReferences(
                              Drawing.withPicturesUnstored(
                                drawing['request'] as Map<String, dynamic>,
                                ids.containsKey,
                              ),
                              ids,
                            )
                            as Map<String, dynamic>;
                  // A Hide made on either side outlives the row it
                  // replaces.
                  if ((existing != null && existing.hidden) ||
                      (drawing['request'] as Map?)?[Drawing.hiddenKey] ==
                          true) {
                    request[Drawing.hiddenKey] = true;
                  }
                  final used = _backupFileOccurrences(request);
                  final attachment =
                      ids[drawing['attachmentId']] ??
                      await files.missingAttachment();
                  used.add(attachment);
                  for (final id in used) {
                    await _attachments.incRef(id);
                  }
                  await _drawings.insert(
                    Drawing(
                      id: id,
                      sessionId: drawing['sessionId'] as String,
                      sessionTitle: existing?.sessionTitle.isNotEmpty == true
                          ? existing!.sessionTitle
                          : drawing['sessionTitle'] as String? ?? '',
                      prompt: drawing['prompt'] as String? ?? '',
                      modelRef: drawing['modelRef'] as String? ?? '',
                      attachmentId: attachment,
                      createdAt: drawing['createdAt'] as int,
                      size: drawing['size'] as String? ?? '',
                      request: request,
                      parentId: drawing['parentId'] as String?,
                    ),
                  );
                  restored.add(id);
                }
                // Hide works per card: a card hidden on either side hides
                // every image on it, a retry version the other side added
                // included.
                final session = await _drawings.forSession(expectedId);
                final hiddenCards = {
                  for (final d in session)
                    if (d.hidden) d.cardId,
                };
                final uncovered = [
                  for (final d in session)
                    if (!d.hidden && hiddenCards.contains(d.cardId)) d.id,
                ];
                await _drawings.setHidden(uncovered, true);
                restored.addAll(uncovered);
                results.add(
                  ImportResult(
                    providers: 0,
                    models: 0,
                    tags: 0,
                    drawings: restored.length,
                  ),
                );
              });
            }
          }
          cancellation?.check();
          for (final id in ids.values) {
            await _attachments.decRef(id);
          }
          if (keychain.isNotEmpty) {
            keyDestinations = await _backupKeyDestinations(this, keychain.keys);
          }
        });
        committed = true;
        onProgress?.call(
          BackupProgress(
            phase: BackupPhase.finishing,
            fraction: .97,
            completedBytes: restoredPlaintext,
            totalBytes: totalRestorePlaintext,
          ),
        );
        // The moved files are now referenced by committed rows: nothing for a
        // later import to sweep.
        await _afterBackupCommit(() async {
          if (await installLog.exists()) await installLog.delete();
        });
        for (final (number, cleanup) in cleanups.indexed) {
          await _afterBackupCommit(cleanup);
          onProgress?.call(
            BackupProgress(
              phase: BackupPhase.finishing,
              fraction: .97 + .02 * (number + 1) / cleanups.length,
              completedBytes: restoredPlaintext,
              totalBytes: totalRestorePlaintext,
            ),
          );
        }
        await _afterBackupCommit(() async {
          final retainedAudio = {
            for (final path in await _calls?.audioPaths() ?? const <String>{})
              path.replaceAll('\\', '/').split('/').last,
          };
          for (final path in {...previousAudio, ...files.audioNames.values}) {
            final name = path.replaceAll('\\', '/').split('/').last;
            if (!name.endsWith('.wav') || retainedAudio.contains(name)) {
              continue;
            }
            try {
              final audio = File('${support.path}/call_audio/$name');
              if (await audio.exists()) await audio.delete();
            } on FileSystemException catch (error) {
              AppLog.logLazy(
                'backup',
                () => 'call audio cleanup failed: $error',
              );
            }
          }
        });
        var keysRestored = (changed: 0, unchanged: 0);
        await _afterBackupCommit(() async {
          keysRestored = await _restoreDestinationBoundKeys(
            this,
            keychain,
            keyDestinations,
            pendingSignIns: context.pendingSignIns,
          );
          for (final provider in await _repo.allProviders()) {
            if (!keychain.containsKey(provider.keyRef)) continue;
            try {
              final keys = _keys;
              final stored = keys != null && await keys.has(provider.keyRef)
                  ? await keys.read(provider.keyRef)
                  : null;
              await _repo.upsertProvider(
                _withKeyPreview(provider, maskSecret(stored) ?? ''),
              );
            } on Object catch (error) {
              AppLog.logLazy(
                'backup',
                () => 'key preview unavailable after import: $error',
              );
            }
          }
        });
        final result = _sumBackupResults(results, keysRestored);
        // The owner's order: the whole import (rows, files, keys) first, then
        // the decrypted staging copy goes, and only then is the user told.
        await _afterBackupCommit(staged.dispose);
        onProgress?.call(
          BackupProgress(
            phase: BackupPhase.finishing,
            fraction: 1,
            completedBytes: restoredPlaintext,
            totalBytes: totalRestorePlaintext,
          ),
        );
        await _afterBackupCommit(() async {
          onComplete?.call(result);
        });
        return result;
      } catch (_) {
        if (!committed) {
          _settings?.restored = restoredBefore;
          await files.rollback();
          if (await installLog.exists()) await installLog.delete();
        }
        if (await staged.directory.exists()) await staged.dispose();
        rethrow;
      }
    } finally {
      release();
    }
  }
}

enum _Decision { add, skip, update, fork }
