import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/services/config/backup_container.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'support/backup_consent.dart';
import 'support/memory_key_store.dart';

/// path_provider stub so AttachmentStore.save() can write files in tests.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String plaintextFixture(Map<String, dynamic> payload) => jsonEncode({
    'version': ConfigService.exportVersion,
    'encrypted': false,
    'payloadSha256': sha256
        .convert(utf8.encode(jsonEncode(payload)))
        .toString(),
    'payload': payload,
  });

  setUpAll(() {
    final dir = Directory.systemTemp.createTempSync('cfgsvc');
    addTearDown(() => dir.delete(recursive: true));
    PathProviderPlatform.instance = _FakePathProvider(dir.path);
  });

  late AppDatabase db;
  late ProviderRepo repo;
  late SessionRepo sessions;
  late ConfigService config;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
    sessions = SessionRepo(db);
    config = ConfigService(
      repo,
      sessions,
      DrawingsRepo(db),
      AttachmentStore(db),
    );
  });
  tearDown(() => db.close());

  test('export omits secrets; import restores config without keys', () async {
    await repo.upsertProvider(
      const Provider(
        id: 'p1',
        name: 'My Gateway',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://gateway.example.com/v1',
        keyRef: 'p1.key',
        keyPreview: 'sk-a…wxyz',
      ),
    );
    await repo.upsertTag(const Tag(id: 't1', label: 'Daily', colorValue: 123));
    await repo.upsertModel(
      const Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'deepseek-ai/deepseek-v4-pro',
        displayName: 'DeepSeek V4 Pro',
        caps: ModelCapabilities(vision: true, contextWindow: 128000),
        tagIds: ['t1'],
      ),
    );

    final exported = await config.exportConfig();

    // The export must NOT contain any key material or preview.
    expect(exported.contains('sk-a'), isFalse, reason: 'no key preview');
    expect(exported.contains('keyRef'), isFalse, reason: 'no keyRef');
    expect(exported.contains('"key"'), isFalse);
    expect(exported.contains('DeepSeek V4 Pro'), isTrue);
    expect(exported.contains('Daily'), isTrue);

    // Simulate a fresh device: wipe everything.
    await repo.deleteProvider('p1');
    await repo.deleteTag('t1');
    expect(await repo.allProviders(), isEmpty);
    expect(await repo.allModels(), isEmpty);
    expect(await repo.allTags(), isEmpty);

    final result = await restoreFixture(
      config,
      db,
      exported,
      resolveDestinations: approveBackupDestinations,
    );
    expect(result.providers, 1);
    expect(result.models, 1);
    expect(result.tags, 1);

    final providers = await repo.allProviders();
    expect(providers.single.name, 'My Gateway');
    expect(providers.single.kind, ProviderKind.openAiCompatible);
    expect(providers.single.baseUrl, 'https://gateway.example.com/v1');
    // No key was imported; preview is empty until the user adds one.
    expect(providers.single.keyPreview, '');

    final models = await repo.allModels();
    expect(models.single.displayName, 'DeepSeek V4 Pro');
    expect(models.single.caps.vision, isTrue);
    expect(models.single.tagIds, ['t1']);

    final tags = await repo.allTags();
    expect(tags.single.label, 'Daily');
  });

  test('unsupported and newer portable versions are rejected', () async {
    expect(
      () => restoreFixture(
        config,
        db,
        '{"version":7,"encrypted":true,"enc":{}}',
        resolveDestinations: approveBackupDestinations,
      ),
      throwsA(isA<BackupFormatException>()),
    );
    expect(
      () => restoreFixture(
        config,
        db,
        '{"version":999,"encrypted":false,"payload":{}}',
        resolveDestinations: approveBackupDestinations,
      ),
      throwsA(isA<BackupNewerVersionException>()),
    );
  });

  test(
    'import rejects a provider with an unsafe baseUrl before writing anything',
    () async {
      // Same rule the "Add provider" dialog enforces via
      // requireSafeRemoteEndpoint: plain HTTP to a non-loopback host must be
      // rejected. An import path that skipped this check would let a backup
      // (hand-edited, or from a compromised source) point a provider's
      // traffic — including whatever key the user later attaches — at an
      // arbitrary unencrypted endpoint.
      final unsafe = plaintextFixture({
        'providers': [
          {
            'id': 'evil',
            'name': 'Evil',
            'kind': 'openAiCompatible',
            'baseUrl': 'http://attacker.example/v1',
            'enabled': true,
          },
        ],
      });

      await expectLater(
        () => restoreFixture(
          config,
          db,
          unsafe,
          resolveDestinations: approveBackupDestinations,
        ),
        throwsA(isA<FormatException>()),
      );

      // Rejected before any write: no provider (evil or otherwise) exists.
      expect(await repo.allProviders(), isEmpty);
    },
  );

  test('import accepts a loopback HTTP baseUrl (dev server)', () async {
    final localDev = plaintextFixture({
      'providers': [
        {
          'id': 'local-dev',
          'name': 'Local dev',
          'kind': 'openAiCompatible',
          'baseUrl': 'http://127.0.0.1:11434/v1',
          'enabled': true,
        },
      ],
    });

    final r = await restoreFixture(
      config,
      db,
      localDev,
      resolveDestinations: approveBackupDestinations,
    );
    expect(r.providers, 1);
    expect((await repo.allProviders()).single.baseUrl, contains('127.0.0.1'));
  });

  test(
    'a malformed Replace import leaves the existing config intact',
    () async {
      // The reported bug: ImportMode.replace deleted every existing
      // provider/tag BEFORE parsing the incoming payload. A payload with one
      // good provider and one malformed provider (missing its required `id`)
      // threw partway through re-import — after the old config was already
      // gone — so the user was left with NEITHER the old config nor the new
      // one.
      await repo.upsertProvider(
        const Provider(
          id: 'keep-me',
          name: 'Existing',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://existing.example/v1',
          keyRef: 'keep-me.key',
        ),
      );
      await repo.upsertTag(
        const Tag(id: 'keep-tag', label: 'Keep', colorValue: 1),
      );

      final malformed = plaintextFixture({
        'providers': [
          {
            'id': 'good',
            'name': 'Good',
            'kind': 'openAiCompatible',
            'baseUrl': 'https://good.example/v1',
            'enabled': true,
          },
          // No `id` — _providerFromJson's `j['id'] as String` throws a
          // TypeError parsing this entry.
          {
            'name': 'Bad',
            'kind': 'openAiCompatible',
            'baseUrl': 'https://bad.example/v1',
          },
        ],
      });

      await expectLater(
        () => restoreFixture(
          config,
          db,
          malformed,
          mode: ImportMode.replace,
          resolveDestinations: approveBackupDestinations,
        ),
        throwsA(anything),
      );

      // Nothing was deleted, and nothing new was written: the transaction
      // rolled back as a whole.
      final providers = await repo.allProviders();
      expect(providers.map((p) => p.id), [
        'keep-me',
      ], reason: 'the existing provider must survive a failed replace');
      expect((await repo.allTags()).map((t) => t.id), [
        'keep-tag',
      ], reason: 'the existing tag must survive a failed replace');
      expect(
        providers.any((p) => p.id == 'good'),
        isFalse,
        reason: 'a failed import must not partially commit new rows either',
      );
    },
  );

  test(
    'malformed history is rejected before Replace mutates providers',
    () async {
      await repo.upsertProvider(
        const Provider(
          id: 'keep-history',
          name: 'Existing',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://existing.example/v1',
          keyRef: 'keep-history.key',
        ),
      );
      final malformed = plaintextFixture({
        'providers': <dynamic>[],
        'sessions': <dynamic>['not a session map'],
      });

      await expectLater(
        () => restoreFixture(
          config,
          db,
          malformed,
          mode: ImportMode.replace,
          resolveDestinations: approveBackupDestinations,
        ),
        throwsA(anything),
      );
      expect(
        (await repo.allProviders()).map((p) => p.id),
        contains('keep-history'),
      );
    },
  );

  test(
    'malformed nested history is rejected before Replace mutates providers',
    () async {
      await repo.upsertProvider(
        const Provider(
          id: 'keep-nested',
          name: 'Existing',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://existing.example/v1',
          keyRef: 'keep-nested.key',
        ),
      );
      final malformed = plaintextFixture({
        'providers': <dynamic>[],
        'sessions': <dynamic>[
          <String, dynamic>{
            'messages': <dynamic>['not a message map'],
          },
        ],
      });

      await expectLater(
        () => restoreFixture(
          config,
          db,
          malformed,
          mode: ImportMode.replace,
          resolveDestinations: approveBackupDestinations,
        ),
        throwsA(anything),
      );
      expect(
        (await repo.allProviders()).map((p) => p.id),
        contains('keep-nested'),
      );
    },
  );

  test(
    'malformed saved words are rejected before Replace mutates providers',
    () async {
      await repo.upsertProvider(
        const Provider(
          id: 'keep-word',
          name: 'Existing',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://existing.example/v1',
          keyRef: 'keep-word.key',
        ),
      );
      final malformed = plaintextFixture({
        'providers': <dynamic>[],
        'savedWords': <dynamic>[
          <String, dynamic>{
            'word': 'hello',
            'direction': 'en2zh',
            'enrichment': 42,
          },
        ],
      });

      await expectLater(
        () => restoreFixture(
          config,
          db,
          malformed,
          mode: ImportMode.replace,
          resolveDestinations: approveBackupDestinations,
        ),
        throwsA(anything),
      );
      expect(
        (await repo.allProviders()).map((p) => p.id),
        contains('keep-word'),
      );
    },
  );

  test(
    'malformed web search is rejected before Replace mutates providers',
    () async {
      await repo.upsertProvider(
        const Provider(
          id: 'keep-search',
          name: 'Existing',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://existing.example/v1',
          keyRef: 'keep-search.key',
        ),
      );
      final malformed = plaintextFixture({
        'providers': <dynamic>[],
        'websearch': <String, dynamic>{
          'engines': <String, dynamic>{
            'google': <String, dynamic>{'overrideOn': 'yes'},
          },
        },
      });

      await expectLater(
        () => restoreFixture(
          config,
          db,
          malformed,
          mode: ImportMode.replace,
          resolveDestinations: approveBackupDestinations,
        ),
        throwsA(anything),
      );
      expect(
        (await repo.allProviders()).map((p) => p.id),
        contains('keep-search'),
      );
    },
  );

  test('granular export: providers-only excludes chat history', () async {
    await repo.upsertProvider(
      const Provider(
        id: 'p1',
        name: 'NV',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://x/v1',
        keyRef: 'p1.key',
      ),
    );
    // A providers-only export must not carry a sessions section.
    final providersOnly = await config.exportConfig(includeProviders: true);
    expect(providersOnly.contains('"sessions"'), isFalse);
    expect(providersOnly.contains('"providers"'), isTrue);

    // Excluding providers drops them from the payload.
    final noProviders = await config.exportConfig(includeProviders: false);
    expect(noProviders.contains('"providers"'), isFalse);
  });

  test('web search settings export override URLs + order, NOT keys', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final keys = KeyringSecureKeyStore();
    final search = SearchConfigRepo(SettingsRepo(db), keys);
    final cfg = ConfigService(
      repo,
      sessions,
      DrawingsRepo(db),
      AttachmentStore(db),
      search,
    );

    // Configure: a custom engine order, an override URL (enabled), and a
    // secret API key that must NEVER be exported. Perplexity's override URL is
    // how a user points it at a gateway.
    await search.setEngineOrder(['parallel', 'perplexity', 'tavily']);
    await search.setBaseUrl('perplexity', 'https://self-hosted.example/search');
    await search.setOverrideEnabled('perplexity', true);
    await search.addKey('tavily', 'tvly-SUPER-SECRET-KEY');

    final exported = await cfg.exportConfig();

    // Override URL + order present; the secret key absent.
    expect(exported.contains('"websearch"'), isTrue);
    expect(exported.contains('https://self-hosted.example/search'), isTrue);
    expect(exported.contains('parallel'), isTrue);
    expect(
      exported.contains('tvly-SUPER-SECRET-KEY'),
      isFalse,
      reason: 'API keys must never be exported',
    );

    // Simulate a fresh device: reset order, clear override, drop key.
    await search.setEngineOrder(SearchConfigRepo.defaultEngineOrder);
    await search.setBaseUrl('perplexity', '');
    await search.setOverrideEnabled('perplexity', false);
    await search.setKeys('tavily', const []);

    await restoreFixture(
      cfg,
      db,
      exported,
      resolveDestinations: approveBackupDestinations,
    );

    // Order + override restored; key still absent (not part of the export).
    final restored = await search.load();
    // The exported order is preserved as a RELATIVE arrangement. Engines the
    // export predates (it was written before Exa existed) are merged in at
    // their default position, so a config exported from an older build does
    // not permanently hide a newer engine on the device importing it.
    expect(
      restored.engineOrder.where((e) => e != 'exa' && e != 'brave').toList(),
      ['parallel', 'perplexity', 'tavily'],
    );
    expect(
      await search.baseUrlTextFor('perplexity'),
      'https://self-hosted.example/search',
    );
    expect(await search.overrideEnabledFor('perplexity'), isTrue);
    expect(
      await search.keysFor('tavily'),
      isEmpty,
      reason: 'keys are never imported from config export',
    );
  });

  test(
    'app settings export + import round-trips (survives reinstall)',
    () async {
      final settings = SettingsRepo(db);
      final cfg = ConfigService(
        repo,
        sessions,
        DrawingsRepo(db),
        AttachmentStore(db),
        null,
        settings,
      );

      // User configures a handful of settings (UI prefs, default model, target
      // language) — these live in app_meta and previously were NOT exported.
      await settings.setString('translate.targetLang', 'zh');
      await settings.setString('chat.defaultModelRef', 'p1/gpt-4o');
      await settings.setDouble('ui.textSize', 17.0);
      await settings.setString('ui.themeMode', 'dark');

      final exported = await cfg.exportConfig();
      expect(exported.contains('"settings"'), isTrue);
      expect(exported.contains('translate.targetLang'), isTrue);

      // Simulate a reinstall: wipe every setting.
      await settings.remove('translate.targetLang');
      await settings.remove('chat.defaultModelRef');
      await settings.remove('ui.textSize');
      await settings.remove('ui.themeMode');
      expect(await settings.getString('translate.targetLang'), isNull);

      // Importing the backup restores them all.
      await restoreFixture(
        cfg,
        db,
        exported,
        resolveDestinations: approveBackupDestinations,
      );
      expect(await settings.getString('translate.targetLang'), 'zh');
      expect(await settings.getString('chat.defaultModelRef'), 'p1/gpt-4o');
      expect(await settings.getDouble('ui.textSize'), 17.0);
      expect(await settings.getString('ui.themeMode'), 'dark');
    },
  );

  test('export without a SettingsRepo omits the settings section', () async {
    // The default `config` in setUp has no SettingsRepo wired.
    final exported = await config.exportConfig();
    expect(exported.contains('"settings"'), isFalse);
  });

  // ---- v4: saved words, call history, secret/cache filtering ---------------

  /// Decodes an unencrypted export's payload so a test can assert on the
  /// actual JSON structure rather than substring-matching the whole file.
  Map<String, dynamic> payloadOf(String exported) =>
      (jsonDecode(exported) as Map<String, dynamic>)['payload']
          as Map<String, dynamic>;

  test(
    'saved words round-trip; re-import dedupes and keeps the newer savedAt',
    () async {
      final words = SavedWordsRepo(db);
      final cfg = ConfigService(
        repo,
        sessions,
        DrawingsRepo(db),
        AttachmentStore(db),
        null,
        SettingsRepo(db),
        words,
      );

      await words.add('ephemeral', 'en2zh');
      await words.add('短暂', 'zh2en');
      expect((await words.all()).length, 2);

      final exported = await cfg.exportConfig();
      expect(payloadOf(exported)['savedWords'], isA<List<dynamic>>());

      // Simulate a reinstall, then restore.
      await words.clear();
      expect(await words.all(), isEmpty);
      final r = await restoreFixture(
        cfg,
        db,
        exported,
        resolveDestinations: approveBackupDestinations,
      );
      expect(r.savedWords, 2);
      final restored = await words.all();
      expect(restored.map((w) => w.word).toSet(), {'ephemeral', '短暂'});
      expect(
        restored.firstWhere((w) => w.word == 'ephemeral').direction,
        'en2zh',
      );

      // Re-importing the SAME file must not duplicate: the primary key is
      // (word, direction), so the rows are updated in place.
      await restoreFixture(
        cfg,
        db,
        exported,
        resolveDestinations: approveBackupDestinations,
      );
      expect((await words.all()).length, 2, reason: 'composite key dedupes');

      // The user re-stars the word later; restoring the OLD backup must not
      // rewind savedAt — the newer timestamp wins.
      final newer = DateTime.now().add(const Duration(days: 1));
      await words.upsert(SavedWord('ephemeral', 'en2zh', newer));
      await restoreFixture(
        cfg,
        db,
        exported,
        resolveDestinations: approveBackupDestinations,
      );
      final after = (await words.all()).firstWhere(
        (w) => w.word == 'ephemeral',
      );
      expect(
        after.savedAt.millisecondsSinceEpoch,
        newer.millisecondsSinceEpoch,
        reason: 'an older backup must not rewind savedAt',
      );
    },
  );

  test('a saved word carries its Forms & Synonyms through a backup', () async {
    final words = SavedWordsRepo(db);
    final cfg = ConfigService(
      repo,
      sessions,
      DrawingsRepo(db),
      AttachmentStore(db),
      null,
      SettingsRepo(db),
      words,
    );

    const block =
        '{"forms":[{"word":"assume","labelEn":"verb",'
        '"labelZh":"动词","noteEn":"the verb","noteZh":"动词"}],"synonyms":[]}';
    await words.add('assumption', 'en2zh');
    await words.setEnrichment('assumption', 'en2zh', block);

    final exported = await cfg.exportConfig();
    // Simulate a reinstall: the dictionary CACHE that normally holds the block
    // is stripped from exports as regenerable, so the word itself must carry it.
    await words.clear();
    await restoreFixture(
      cfg,
      db,
      exported,
      resolveDestinations: approveBackupDestinations,
    );

    expect(
      await words.enrichmentOf('assumption', 'en2zh'),
      block,
      reason: 'the block must survive a restore',
    );
  });

  test('restoring backfills a block onto a word that has none', () async {
    final words = SavedWordsRepo(db);
    final cfg = ConfigService(
      repo,
      sessions,
      DrawingsRepo(db),
      AttachmentStore(db),
      null,
      SettingsRepo(db),
      words,
    );

    const block =
        '{"forms":[],"synonyms":[{"word":"premise","labelEn":"noun",'
        '"labelZh":"名词","noteEn":"basis","noteZh":"前提"}]}';
    await words.add('assumption', 'en2zh');
    await words.setEnrichment('assumption', 'en2zh', block);
    final exported = await cfg.exportConfig();

    // The user re-stars the word later (so the LOCAL row wins on recency) but
    // has no block. Importing must still backfill it rather than drop it.
    await words.clear();
    await words.upsert(
      SavedWord(
        'assumption',
        'en2zh',
        DateTime.now().add(const Duration(days: 1)),
      ),
    );
    expect(await words.enrichmentOf('assumption', 'en2zh'), isNull);

    await restoreFixture(
      cfg,
      db,
      exported,
      resolveDestinations: approveBackupDestinations,
    );
    expect(
      await words.enrichmentOf('assumption', 'en2zh'),
      block,
      reason: 'a newer local row must not discard an incoming block',
    );
  });

  test('saved words are gated by includeSettings', () async {
    final words = SavedWordsRepo(db);
    final cfg = ConfigService(
      repo,
      sessions,
      DrawingsRepo(db),
      AttachmentStore(db),
      null,
      SettingsRepo(db),
      words,
    );
    await words.add('gate', 'en2zh');

    expect(
      payloadOf(await cfg.exportConfig()).containsKey('savedWords'),
      isTrue,
    );
    expect(
      payloadOf(
        await cfg.exportConfig(includeSettings: false),
      ).containsKey('savedWords'),
      isFalse,
    );
  });

  test(
    'a call packet with a turn from another session is refused atomically',
    () async {
      final calls = CallRepo(db);
      final cfg = ConfigService(
        repo,
        sessions,
        DrawingsRepo(db),
        AttachmentStore(db),
        null,
        null,
        null,
        calls,
      );

      // One valid session + one turn pointing at a session that isn't in the
      // file (truncated / hand-edited export).
      final orphaned = plaintextFixture({
        'callSessions': [
          {
            'id': 'ok',
            'language': 'en',
            'title': 'Kept',
            'createdAt': 1,
            'updatedAt': 1,
          },
        ],
        'callTurns': [
          {
            'id': 't-ok',
            'sessionId': 'ok',
            'role': 'user',
            'text': 'hi',
            'cancelled': false,
            'seq': 0,
            'createdAt': 1,
          },
          {
            'id': 't-orphan',
            'sessionId': 'gone',
            'role': 'user',
            'text': 'lost',
            'cancelled': false,
            'seq': 0,
            'createdAt': 1,
          },
        ],
      });

      await expectLater(
        restoreFixture(
          cfg,
          db,
          orphaned,
          resolveDestinations: approveBackupDestinations,
        ),
        throwsA(isA<BackupCorruptException>()),
      );
      expect(await calls.allSessionRows(), isEmpty);
      expect(await calls.allTurnRows(), isEmpty);
    },
  );

  test(
    'export strips secrets from app settings but import restores them',
    () async {
      final settings = SettingsRepo(db);
      final keys = MemoryKeyStore();
      final cfg = ConfigService(
        repo,
        sessions,
        DrawingsRepo(db),
        AttachmentStore(db),
        null,
        settings,
        null,
        null,
        keys,
      );

      await settings.setString('weather.waqiToken', 'waqi-SUPER-SECRET');
      // The defensive substring rule catches a secret we don't know about yet.
      await settings.setString('someFuture.apiKey', 'future-SECRET');
      await settings.setString('other.servicePassword', 'hunter2');
      // A normal preference alongside them must still be exported.
      await settings.setString('translate.targetLang', 'zh');

      final exported = await cfg.exportConfig();
      final exportedSettings =
          payloadOf(exported)['settings'] as Map<String, dynamic>;
      expect(exportedSettings.containsKey('weather.waqiToken'), isFalse);
      expect(exportedSettings.containsKey('someFuture.apiKey'), isFalse);
      expect(exportedSettings.containsKey('other.servicePassword'), isFalse);
      expect(
        exported.contains('SUPER-SECRET'),
        isFalse,
        reason: 'no secret value may appear anywhere in the file',
      );
      expect(exportedSettings['translate.targetLang'], 'zh');

      // Declared credentials travel through the explicit secrets section;
      // ordinary settings must not bypass the user's key-restoration choice.
      await settings.remove('weather.waqiToken');
      final withSettingSecret = plaintextFixture({
        'secrets': {'weather.waqiToken': 'waqi-SUPER-SECRET'},
      });
      await restoreFixture(
        cfg,
        db,
        withSettingSecret,
        resolveDestinations: approveBackupDestinations,
      );
      // Into the secure key store, where Weather keeps it (owner,
      // 2026-11-30, DOC-AB17 B), not the settings table.
      expect(
        await keys.read('weather.waqiToken'),
        'waqi-SUPER-SECRET',
        reason: 'the user gets their own key back on import',
      );
      expect(await settings.getString('weather.waqiToken'), isNull);
    },
  );

  test('export strips regenerable caches but keeps user content', () async {
    final settings = SettingsRepo(db);
    final cfg = ConfigService(
      repo,
      sessions,
      DrawingsRepo(db),
      AttachmentStore(db),
      null,
      settings,
    );

    await settings.setString('dict.cache.v1.en2zh:hello', '{"defs":[]}');
    await settings.setString('convert.fx.history.cache.v2', '{"USD":[1,2,3]}');
    await settings.setString('convert.fxCache', '{"USD":1.0}');
    await settings.setString('convert.fx.currencies', '["USD","DOP"]');
    // User CONTENT that merely looks large — irreplaceable, must stay.
    await settings.setString('translate.imageHistory', '["png-bytes"]');
    await settings.setString('translate.history', '["hola"]');
    await settings.setString('scribe.history', '["note"]');

    final exportedSettings =
        payloadOf(await cfg.exportConfig())['settings'] as Map<String, dynamic>;
    expect(
      exportedSettings.keys.any((k) => k.startsWith('dict.cache.')),
      isFalse,
    );
    expect(
      exportedSettings.keys.any(
        (k) => k.startsWith('convert.fx.history.cache.'),
      ),
      isFalse,
    );
    expect(exportedSettings.containsKey('convert.fxCache'), isFalse);
    expect(exportedSettings.containsKey('convert.fx.currencies'), isFalse);
    expect(exportedSettings['translate.imageHistory'], '["png-bytes"]');
    expect(exportedSettings['translate.history'], '["hola"]');
    expect(exportedSettings['scribe.history'], '["note"]');

    // Caches simply rebuild — importing a file without them must not fail.
    await settings.remove('dict.cache.v1.en2zh:hello');
    await restoreFixture(
      cfg,
      db,
      await cfg.exportConfig(),
      resolveDestinations: approveBackupDestinations,
    );
    expect(await settings.getString('translate.history'), '["hola"]');
  });

  test('the retired currency list and its time stay out of a backup', () async {
    final settings = SettingsRepo(db);
    final cfg = ConfigService(
      repo,
      sessions,
      DrawingsRepo(db),
      AttachmentStore(db),
      null,
      settings,
    );
    await settings.setString('convert.fx.currencies', '["USD","DOP"]');
    await settings.setInt('convert.fx.currencies.updatedAt', 1762560000000);
    await settings.setString('convert.prefs', '{"curFrom":"USD"}');

    final exportedSettings =
        payloadOf(await cfg.exportConfig())['settings'] as Map<String, dynamic>;
    expect(exportedSettings.containsKey('convert.fx.currencies'), isFalse);
    // Retired settings: Convert's built-in list is its only one (owner,
    // 2026-11-26, Currency list refresh B).
    expect(
      exportedSettings.containsKey('convert.fx.currencies.updatedAt'),
      isFalse,
    );
    expect(exportedSettings['convert.prefs'], '{"curFrom":"USD"}');
  });

  test('a backup with no savedWords/call sections still imports', () async {
    final words = SavedWordsRepo(db);
    final calls = CallRepo(db);
    final settings = SettingsRepo(db);
    final cfg = ConfigService(
      repo,
      sessions,
      DrawingsRepo(db),
      AttachmentStore(db),
      null,
      settings,
      words,
      calls,
    );

    final withoutNewSections = plaintextFixture({
      'providers': [
        {
          'id': 'p1',
          'name': 'NV',
          'kind': 'openAiCompatible',
          'baseUrl': 'https://x/v1',
          'enabled': true,
        },
      ],
      'settings': {'translate.targetLang': 'zh'},
      'sessions': [
        {
          'id': 'without-new-sections',
          'title': 'Old shape',
          'createdAt': 1,
          'updatedAt': 1,
          'messages': [
            {
              'id': 'm',
              'role': 'user',
              'parts': [
                {'t': 'text', 'text': 'hi'},
              ],
              'createdAt': 1,
            },
          ],
        },
      ],
    });

    final r = await restoreFixture(
      cfg,
      db,
      withoutNewSections,
      resolveDestinations: approveBackupDestinations,
    );
    expect(r.providers, 1);
    expect(r.sessionsNew, 1);
    // Missing optional sections mean "not included" — zero, not an error.
    expect(r.savedWords, 0);
    expect(r.callSessions, 0);
    expect(r.callTurns, 0);
    expect(await words.all(), isEmpty);
    expect(await calls.allSessionRows(), isEmpty);
    expect(await settings.getString('translate.targetLang'), 'zh');
  });

  test(
    'exportVersion is 8 and newer-version files are still rejected',
    () async {
      final envelope =
          jsonDecode(await config.exportConfig()) as Map<String, dynamic>;
      // 8 is the portable data version carried by indexed BDY3 backups.
      expect(envelope['version'], 8);
      final payload = envelope['payload'] as Map;
      expect(payload.containsKey('callSessions'), isFalse);
      expect(payload.containsKey('secrets'), isFalse);
      expect(
        () => restoreFixture(
          config,
          db,
          '{"version":9,"encrypted":false,"payload":{}}',
          resolveDestinations: approveBackupDestinations,
        ),
        throwsA(isA<BackupNewerVersionException>()),
      );
    },
  );
}
