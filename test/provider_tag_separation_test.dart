import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';

class _SupportPath extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _SupportPath(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// Tags share one table but are TWO vocabularies: general model tags (Coding,
/// Vision …) and voice/speech ones (STT, TTS, Live, Batch). Neither list may show
/// the other's, or a label present in both — "Fast" was seeded into each — reads
/// as a duplicate.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ProviderRepo repo;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
  });
  tearDown(() => db.close());

  test(
    'startup prunes handmade voice tags and persisted model references',
    () async {
      await repo.upsertTag(
        const ent.Tag(
          id: 'vseed_123456',
          label: 'Handmade',
          colorValue: 1,
          sortOrder: 0,
        ),
      );
      await repo.upsertModel(
        ent.Model(
          id: 'legacy',
          providerId: ent.kLocalProviderId,
          apiName: 'legacy',
          displayName: 'Legacy',
          kind: ModelKind.tts,
          tagIds: ['vseed_123456', ent.kTtsTagId, 'custom'],
        ),
      );
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providerRepoProvider.overrideWithValue(repo),
        ],
      );
      addTearDown(c.dispose);
      await c.read(providersControllerProvider.future);
      expect(
        (await repo.allTags()).any((tag) => tag.id == 'vseed_123456'),
        isFalse,
      );
      expect((await repo.allModels()).single.tagIds, [ent.kTtsTagId, 'custom']);
      expect(
        (await repo.allTags()).any((tag) => tag.id == ent.kTtsTagId),
        isTrue,
      );
    },
  );
  for (final mode in ImportMode.values) {
    test(
      'a pre-prune backup cannot restore handmade voice tags (${mode.name})',
      () async {
        const handmade = 'vseed_1700000000000';
        await repo.upsertProvider(
          const ent.Provider(
            id: 'p1',
            name: 'Speech',
            kind: ProviderKind.openAiCompatible,
            baseUrl: 'https://speech.example.com/v1',
            keyRef: 'p1.key',
          ),
        );
        await repo.upsertTag(
          const ent.Tag(id: handmade, label: 'Handmade', colorValue: 1),
        );
        await repo.upsertTag(
          const ent.Tag(id: 'custom', label: 'Mine', colorValue: 2),
        );
        await repo.upsertModel(
          const ent.Model(
            id: 'voice',
            providerId: 'p1',
            apiName: 'voice',
            displayName: 'Voice',
            kind: ModelKind.tts,
            tagIds: [handmade, ent.kTtsTagId, 'custom'],
          ),
        );
        final config = ConfigService(
          repo,
          SessionRepo(db),
          DrawingsRepo(db),
          AttachmentStore(db),
        );
        final exported = await config.exportConfig();
        expect(exported, contains(handmade));
        // This device has already run its one-time prune.
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            providerRepoProvider.overrideWithValue(repo),
          ],
        );
        addTearDown(c.dispose);
        await c.read(providersControllerProvider.future);
        expect(
          (await repo.allTags()).map((t) => t.id),
          isNot(contains(handmade)),
        );
        final support = Directory.systemTemp.createTempSync('tag-restore');
        addTearDown(() => support.delete(recursive: true));
        final previousPaths = PathProviderPlatform.instance;
        PathProviderPlatform.instance = _SupportPath(support.path);
        addTearDown(() => PathProviderPlatform.instance = previousPaths);
        await restoreFixture(
          config,
          db,
          exported,
          mode: mode,
          resolveDestinations: approveBackupDestinations,
        );
        expect(
          (await repo.allTags()).map((t) => t.id),
          allOf(contains('custom'), isNot(contains(handmade))),
        );
        expect((await repo.allModels()).single.tagIds, [
          ent.kTtsTagId,
          'custom',
        ]);
      },
    );
  }
  test('the general tag list excludes voice tags', () async {
    // A voice tag and a general one, as the two seeders would leave them.
    await repo.upsertTag(
      const ent.Tag(
        id: '${ent.kVoiceTagIdPrefix}stt',
        label: 'STT',
        colorValue: 1,
        sortOrder: 0,
      ),
    );
    await repo.upsertTag(
      const ent.Tag(
        id: 'seed_coding',
        label: 'Coding',
        colorValue: 2,
        sortOrder: 1,
      ),
    );

    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
      ],
    );
    addTearDown(c.dispose);

    final state = await c.read(providersControllerProvider.future);
    final ids = state.tags.map((t) => t.id).toSet();
    expect(ids, contains('seed_coding'));
    expect(
      ids.any((id) => id.startsWith(ent.kVoiceTagIdPrefix)),
      isFalse,
      reason: 'voice tags must not reach the general list',
    );
  });

  test('a label in both vocabularies is not listed twice', () async {
    // The exact collision that shipped: Fast existed as seed_fast AND vseed_fast.
    await repo.upsertTag(
      const ent.Tag(
        id: 'seed_fast',
        label: 'Fast',
        colorValue: 1,
        sortOrder: 0,
      ),
    );
    await repo.upsertTag(
      const ent.Tag(
        id: '${ent.kVoiceTagIdPrefix}fast',
        label: 'Fast',
        colorValue: 2,
        sortOrder: 1,
      ),
    );

    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
      ],
    );
    addTearDown(c.dispose);

    final state = await c.read(providersControllerProvider.future);
    final fast = state.tags.where((t) => t.label == 'Fast').toList();
    expect(fast, hasLength(1), reason: 'one "Fast" in the general list');
    expect(fast.single.id, 'seed_fast');
  });

  test('the prefix is what marks a voice tag', () {
    // Both filters key off this, so it must not drift.
    expect(ent.kVoiceTagIdPrefix, 'vseed_');
    expect(
      '${ent.kVoiceTagIdPrefix}stt'.startsWith(ent.kVoiceTagIdPrefix),
      isTrue,
    );
    expect('seed_fast'.startsWith(ent.kVoiceTagIdPrefix), isFalse);
  });
}
