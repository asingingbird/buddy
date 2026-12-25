import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent show Provider;
import 'package:buddy/domain/entities/provider.dart'
    show kLocalProviderId, Model;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('addProvider then addModel persists and shows in state', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    addTearDown(container.dispose);

    final ctl = container.read(providersControllerProvider.notifier);
    await container.read(providersControllerProvider.future);

    await ctl.addProvider(
      name: 'OpenAI',
      kind: ProviderKind.openai,
      apiKey: 'sk-x',
    );

    var state = await container.read(providersControllerProvider.future);
    final userProviders = state.providers
        .where((p) => p.id != kLocalProviderId)
        .toList();
    expect(userProviders.length, 1, reason: 'provider should persist');
    final providerId = userProviders.single.id;

    await ctl.addModel(
      providerId: providerId,
      apiName: 'gpt-4o',
      displayName: 'GPT-4o',
    );

    state = await container.read(providersControllerProvider.future);
    final userModels = state.models.toList();
    expect(userModels.length, 1, reason: 'model should persist');
    expect(state.modelsFor(providerId).single.apiName, 'gpt-4o');
  });

  test('stored keyPreview masks the key and updates on key change', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    addTearDown(container.dispose);

    final ctl = container.read(providersControllerProvider.notifier);
    await container.read(providersControllerProvider.future);

    await ctl.addProvider(
      name: 'OpenAI',
      kind: ProviderKind.openai,
      apiKey: 'sk-abcdEFGH1234wxyz',
    );
    var prov = (await container.read(
      providersControllerProvider.future,
    )).providers.firstWhere((x) => x.id != kLocalProviderId);
    expect(prov.keyPreview, 'sk-a…wxyz');

    await ctl.updateProvider(
      prov,
      name: prov.name,
      baseUrl: prov.baseUrl,
      newKey: 'sk-NEWkey00009999',
    );
    prov = (await container.read(
      providersControllerProvider.future,
    )).providers.firstWhere((x) => x.id != kLocalProviderId);
    expect(prov.keyPreview, 'sk-N…9999');
  });

  test('maskSecret fully masks short keys and handles null', () {
    expect(maskSecret(null), isNull);
    expect(maskSecret(''), isNull);
    expect(maskSecret('short'), '••••');
    expect(maskSecret('sk-1234567890'), '••••7890');
  });

  test(
    'updateProvider keeps key when blank, refreshes preview when changed',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
        ],
      );
      addTearDown(container.dispose);
      final ctl = container.read(providersControllerProvider.notifier);
      await container.read(providersControllerProvider.future);

      await ctl.addProvider(
        name: 'OpenAI',
        kind: ProviderKind.openai,
        apiKey: 'sk-original0000aaaa',
      );
      var p = (await container.read(
        providersControllerProvider.future,
      )).providers.firstWhere((x) => x.id != kLocalProviderId);
      final originalPreview = p.keyPreview;

      // Edit name + baseUrl, leave key blank -> preview unchanged.
      await ctl.updateProvider(
        p,
        name: 'OpenAI Prod',
        baseUrl: 'https://example.com',
        newKey: null,
      );
      p = (await container.read(
        providersControllerProvider.future,
      )).providers.firstWhere((x) => x.id != kLocalProviderId);
      expect(p.name, 'OpenAI Prod');
      expect(p.baseUrl, 'https://example.com');
      expect(p.keyPreview, originalPreview);

      // Now change the key -> preview updates.
      await ctl.updateProvider(
        p,
        name: p.name,
        baseUrl: p.baseUrl,
        newKey: 'sk-changed9999zzzz',
      );
      p = (await container.read(
        providersControllerProvider.future,
      )).providers.firstWhere((x) => x.id != kLocalProviderId);
      expect(p.keyPreview, 'sk-c…zzzz');
    },
  );

  test('updateModel changes apiName/displayName, preserves id', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    addTearDown(container.dispose);
    final ctl = container.read(providersControllerProvider.notifier);
    await container.read(providersControllerProvider.future);

    await ctl.addProvider(
      name: 'P',
      kind: ProviderKind.openai,
      apiKey: 'sk-xxxxxxxxxxxx',
    );
    final pid = (await container.read(
      providersControllerProvider.future,
    )).providers.firstWhere((x) => x.id != kLocalProviderId).id;
    await ctl.addModel(
      providerId: pid,
      apiName: 'gpt-4o',
      displayName: 'GPT-4o',
    );
    Model userModel(ProvidersState s) => s.models.single;
    var m = userModel(await container.read(providersControllerProvider.future));
    final originalId = m.id;

    final caps = m.caps.copyWith(
      learnedRejectedParameters: {'temperature': null},
      learnedUnsupportedReasoningLevels: ['minimal'],
    );
    await ctl.updateModel(
      m,
      apiName: m.apiName,
      displayName: m.displayName,
      caps: caps,
    );
    m = userModel(await container.read(providersControllerProvider.future));
    await ctl.updateModel(m, apiName: 'gpt-4o-mini', displayName: 'Mini');
    m = userModel(await container.read(providersControllerProvider.future));
    expect(m.id, originalId);
    expect(m.apiName, 'gpt-4o-mini');
    expect(m.displayName, 'Mini');
    expect(m.caps.learnedRejectedParameters, isEmpty);
    expect(m.caps.learnedUnsupportedReasoningLevels, isEmpty);
  });

  test('updateModel(clearLearnedOverrides: true) clears learned data for the '
      'SAME apiName — this is the "full Auto-detect then Save" path', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    addTearDown(container.dispose);
    final ctl = container.read(providersControllerProvider.notifier);
    await container.read(providersControllerProvider.future);

    await ctl.addProvider(
      name: 'P',
      kind: ProviderKind.openai,
      apiKey: 'sk-xxxxxxxxxxxx',
    );
    final pid = (await container.read(
      providersControllerProvider.future,
    )).providers.firstWhere((x) => x.id != kLocalProviderId).id;
    await ctl.addModel(
      providerId: pid,
      apiName: 'gpt-4o',
      displayName: 'GPT-4o',
    );
    Model userModel(ProvidersState s) => s.models.single;
    var m = userModel(await container.read(providersControllerProvider.future));

    // Seed learned rejections as if the runtime had learned them — via the
    // repo directly (learnRejectedParameter/learnRejectedReasoningLevel is
    // the real production path; a direct write here is the equivalent
    // fixture setup), NOT via the controller, whose updateModel always
    // routes through the "preserve latest for same apiName" branch and so
    // could never be used to seed a change to the learned fields.
    final repo = container.read(providerRepoProvider);
    final seeded = await repo.learnRejectedParameter(
      m.id,
      'temperature',
      null,
      m.caps.learnedOverrideGeneration,
    );
    expect(seeded, isTrue);
    final reasoningSeeded = await repo.learnRejectedReasoningLevel(
      m.id,
      'minimal',
      m.caps.learnedOverrideGeneration,
    );
    expect(reasoningSeeded, isTrue);
    m = (await repo.modelsFor(pid)).single;
    expect(m.caps.learnedRejectedParameters, isNotEmpty);
    expect(m.caps.learnedUnsupportedReasoningLevels, isNotEmpty);
    final generationBefore = m.caps.learnedOverrideGeneration;

    // CANCEL semantics: no updateModel call at all (this is what the Edit
    // Model dialog does now when Cancel/barrier-dismiss happens) — the
    // learned data must remain exactly as it was.
    m = (await repo.modelsFor(pid)).single;
    expect(m.caps.learnedRejectedParameters, isNotEmpty);
    expect(m.caps.learnedUnsupportedReasoningLevels, isNotEmpty);

    // SAVE semantics: same apiName, but the dialog now asks for an
    // explicit clear because the user ran full Auto-detect before saving.
    await ctl.updateModel(
      m,
      apiName: m.apiName,
      displayName: m.displayName,
      caps: m.caps.copyWith(vision: true),
      clearLearnedOverrides: true,
    );
    m = userModel(await container.read(providersControllerProvider.future));
    expect(m.caps.vision, isTrue);
    expect(m.caps.learnedRejectedParameters, isEmpty);
    expect(m.caps.learnedUnsupportedReasoningLevels, isEmpty);
    expect(m.caps.learnedOverrideGeneration, generationBefore + 1);
  });

  test('updateModel WITHOUT clearLearnedOverrides preserves learned data for '
      'the same apiName even when the passed caps carry none', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    addTearDown(container.dispose);
    final ctl = container.read(providersControllerProvider.notifier);
    await container.read(providersControllerProvider.future);

    await ctl.addProvider(
      name: 'P',
      kind: ProviderKind.openai,
      apiKey: 'sk-xxxxxxxxxxxx',
    );
    final pid = (await container.read(
      providersControllerProvider.future,
    )).providers.firstWhere((x) => x.id != kLocalProviderId).id;
    await ctl.addModel(
      providerId: pid,
      apiName: 'gpt-4o',
      displayName: 'GPT-4o',
    );
    Model userModel(ProvidersState s) => s.models.single;
    var m = userModel(await container.read(providersControllerProvider.future));

    // Seed learned rejections via the repo directly — see the sibling test
    // above for why this can't be done through the controller.
    final repo = container.read(providerRepoProvider);
    await repo.learnRejectedParameter(
      m.id,
      'temperature',
      null,
      m.caps.learnedOverrideGeneration,
    );
    await repo.learnRejectedReasoningLevel(
      m.id,
      'minimal',
      m.caps.learnedOverrideGeneration,
    );
    m = (await repo.modelsFor(pid)).single;

    // A plain edit (e.g. only the display name changed, no Auto-detect run
    // — clearLearnedOverrides defaults to false) must NOT wipe the learned
    // data, even though the passed caps here happen not to mention it.
    await ctl.updateModel(m, apiName: m.apiName, displayName: 'Renamed');
    m = userModel(await container.read(providersControllerProvider.future));
    expect(m.displayName, 'Renamed');
    expect(m.caps.learnedRejectedParameters, {'temperature': null});
    expect(m.caps.learnedUnsupportedReasoningLevels, ['minimal']);
  });

  test('default tags are seeded once on first load', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    addTearDown(container.dispose);
    container.read(providersControllerProvider.notifier);

    final state = await container.read(providersControllerProvider.future);
    expect(
      state.tags.map((t) => t.label),
      containsAll(['Daily', 'Coding', 'Vision']),
    );
    final seededCount = state.tags.length;
    expect(seededCount, greaterThanOrEqualTo(6));
  });

  test('custom tag: create, reuse across models, persist, delete', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    addTearDown(container.dispose);
    final ctl = container.read(providersControllerProvider.notifier);
    await container.read(providersControllerProvider.future);

    await ctl.addProvider(
      name: 'P',
      kind: ProviderKind.openai,
      apiKey: 'sk-xxxxxxxxxxxx',
    );
    final pid = (await container.read(
      providersControllerProvider.future,
    )).providers.firstWhere((x) => x.id != kLocalProviderId).id;
    await ctl.addModel(
      providerId: pid,
      apiName: 'gpt-4o',
      displayName: 'GPT-4o',
    );
    await ctl.addModel(
      providerId: pid,
      apiName: 'gpt-4o-mini',
      displayName: 'Mini',
    );

    // Create a custom tag (in addition to the seeded ones).
    await ctl.createTag('MyTag', 0xFF123456);
    var state = await container.read(providersControllerProvider.future);
    final myTag = state.tags.firstWhere((t) => t.label == 'MyTag');

    // Reuse the SAME tag id across two different models.
    final models = state.modelsFor(pid);
    await ctl.setModelTags(models[0], [myTag.id]);
    await ctl.setModelTags(models[1], [myTag.id]);
    state = await container.read(providersControllerProvider.future);
    expect(
      state.modelsFor(pid).where((m) => m.tagIds.contains(myTag.id)).length,
      2,
      reason: 'one tag reused by two models',
    );

    // Persists across a fresh controller instance (same db).
    container.invalidate(providersControllerProvider);
    state = await container.read(providersControllerProvider.future);
    expect(state.tags.any((t) => t.id == myTag.id), isTrue);

    // Delete the custom tag -> removed from tag list AND detached from models.
    await ctl.deleteTag(myTag.id);
    state = await container.read(providersControllerProvider.future);
    expect(state.tags.any((t) => t.id == myTag.id), isFalse);
    expect(
      state.modelsFor(pid).where((m) => m.tagIds.contains(myTag.id)),
      isEmpty,
    );
  });

  test(
    'markModelUsed sets lastUsedAt and drives recentlyUsedModels order',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
        ],
      );
      addTearDown(container.dispose);
      final ctl = container.read(providersControllerProvider.notifier);
      await container.read(providersControllerProvider.future);

      await ctl.addProvider(
        name: 'P',
        kind: ProviderKind.openai,
        apiKey: 'sk-xxxxxxxxxxxx',
      );
      final pid = (await container.read(
        providersControllerProvider.future,
      )).providers.firstWhere((x) => x.id != kLocalProviderId).id;
      await ctl.addModel(providerId: pid, apiName: 'a', displayName: 'A');
      await ctl.addModel(providerId: pid, apiName: 'b', displayName: 'B');

      var state = await container.read(providersControllerProvider.future);
      expect(state.recentlyUsedModels(), isEmpty);
      final a = state.models.firstWhere((m) => m.apiName == 'a');
      final b = state.models.firstWhere((m) => m.apiName == 'b');

      await ctl.markModelUsed('${a.providerId}/${a.id}');
      await ctl.markModelUsed('${b.providerId}/${b.id}');

      state = await container.read(providersControllerProvider.future);
      final recents = state.recentlyUsedModels();
      expect(recents.length, 2);
      expect(recents.first.apiName, 'b', reason: 'most recent first');

      // Re-using A bumps it to the top.
      await ctl.markModelUsed('${a.providerId}/${a.id}');
      state = await container.read(providersControllerProvider.future);
      expect(state.recentlyUsedModels().first.apiName, 'a');
    },
  );

  test('local provider is seeded, non-deletable, and never leaks into the '
      'chat picker filter', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    addTearDown(container.dispose);
    final ctl = container.read(providersControllerProvider.notifier);
    var state = await container.read(providersControllerProvider.future);

    // The synthetic on-device provider exists on first load.
    final local = state.providers.firstWhere((p) => p.id == kLocalProviderId);
    expect(local.name, 'On-device');

    // Add a real chat provider + model, and a fake on-device (stt) model.
    await ctl.addProvider(
      name: 'P',
      kind: ProviderKind.openai,
      apiKey: 'sk-xxxxxxxxxxxx',
    );
    final pid = (await container.read(
      providersControllerProvider.future,
    )).providers.firstWhere((x) => x.id != kLocalProviderId).id;
    await ctl.addModel(providerId: pid, apiName: 'gpt-4o', displayName: 'GPT');
    // An on-device STT model lives under the local provider.
    await ctl.addModel(
      providerId: kLocalProviderId,
      apiName: 'sensevoice',
      displayName: 'SenseVoice',
      kind: ModelKind.stt,
    );

    state = await container.read(providersControllerProvider.future);

    // The chat picker's filter must exclude the on-device STT model.
    bool chatFilter(Model m) => m.kind == ModelKind.chat;
    final userChatModels = state.models.where(chatFilter).toList();
    expect(userChatModels.length, 1);
    expect(userChatModels.single.apiName, 'gpt-4o');
    expect(
      userChatModels.any((m) => m.isLocal),
      isFalse,
      reason: 'no local/* (speech) model may appear in the chat picker',
    );

    // modelsOfKind + localModels partition correctly (speech local model).
    expect(state.modelsOfKind(ModelKind.stt).single.apiName, 'sensevoice');
    expect(state.localModels.single.apiName, 'sensevoice');
    expect(state.remoteModels.single.apiName, 'gpt-4o');

    // Deleting the local provider is a no-op (guarded).
    await ctl.deleteProvider(local);
    state = await container.read(providersControllerProvider.future);
    expect(
      state.providers.any((p) => p.id == kLocalProviderId),
      isTrue,
      reason: 'local provider must never be deletable',
    );
  });

  test(
    'addProvider with an insecure baseUrl rejects before writing any key',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final keys = _CountingKeys();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(keys),
        ],
      );
      addTearDown(container.dispose);
      final ctl = container.read(providersControllerProvider.notifier);
      await container.read(providersControllerProvider.future);

      await expectLater(
        ctl.addProvider(
          name: 'Bad',
          kind: ProviderKind.openAiCompatible,
          apiKey: 'sk-should-never-be-stored',
          baseUrl: 'http://not-safe.example.com',
        ),
        throwsA(isA<FormatException>()),
      );

      expect(
        keys.writes,
        isEmpty,
        reason:
            'an insecure URL must reject before the secure store is ever '
            'written to — no orphaned key',
      );
      final state = await container.read(providersControllerProvider.future);
      final userProviders = state.providers.where(
        (p) => p.id != kLocalProviderId,
      );
      expect(
        userProviders,
        isEmpty,
        reason: 'no provider row should be created either',
      );
    },
  );

  test(
    'addProvider deletes the just-written key when the repo insert fails',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final keys = _CountingKeys();
      final failingRepo = _FailingUpsertProviderRepo(db);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(keys),
          providerRepoProvider.overrideWithValue(failingRepo),
        ],
      );
      addTearDown(container.dispose);
      final ctl = container.read(providersControllerProvider.notifier);
      await container.read(providersControllerProvider.future);

      await expectLater(
        ctl.addProvider(
          name: 'Good URL, broken repo',
          kind: ProviderKind.openai,
          apiKey: 'sk-orphan-candidate',
        ),
        throwsA(isA<StateError>()),
      );

      expect(
        keys.currentValues.values,
        isEmpty,
        reason:
            'a failed insert must delete the key it just wrote — no '
            'orphaned secret with no owning provider row',
      );
    },
  );

  test(
    'addProvider preserves the repo failure when key cleanup also fails',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final keys = _CountingKeys()..failDeletes = true;
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(keys),
          providerRepoProvider.overrideWithValue(
            _FailingUpsertProviderRepo(db),
          ),
        ],
      );
      addTearDown(container.dispose);
      final ctl = container.read(providersControllerProvider.notifier);
      await container.read(providersControllerProvider.future);

      await expectLater(
        ctl.addProvider(
          name: 'Broken repo and keyring',
          kind: ProviderKind.openai,
          apiKey: 'sk-primary-error-test',
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'simulated repo insert/update failure',
          ),
        ),
      );
    },
  );

  test(
    'updateProvider with an insecure baseUrl leaves the stored key untouched',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final keys = _CountingKeys();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(keys),
        ],
      );
      addTearDown(container.dispose);
      final ctl = container.read(providersControllerProvider.notifier);
      await container.read(providersControllerProvider.future);

      await ctl.addProvider(
        name: 'OpenAI',
        kind: ProviderKind.openai,
        apiKey: 'sk-original-key-0000',
      );
      var p = (await container.read(
        providersControllerProvider.future,
      )).providers.firstWhere((x) => x.id != kLocalProviderId);
      keys.writes.clear();

      await expectLater(
        ctl.updateProvider(
          p,
          name: p.name,
          baseUrl: 'http://not-safe.example.com',
          newKey: 'sk-attempted-replacement',
        ),
        throwsA(isA<FormatException>()),
      );

      expect(
        keys.writes,
        isEmpty,
        reason:
            'an insecure URL must reject before the secure store is ever '
            'touched — the original key must be neither replaced nor '
            'mutated',
      );
      expect(await keys.read(p.keyRef), 'sk-original-key-0000');
      p = (await container.read(
        providersControllerProvider.future,
      )).providers.firstWhere((x) => x.id != kLocalProviderId);
      expect(p.keyPreview, 'sk-o…0000');
    },
  );

  test(
    'updateProvider restores the previous key when the repo update fails',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final keys = _CountingKeys();
      final repoOverride = providerRepoProvider.overrideWithValue(
        ProviderRepo(db),
      );
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(keys),
          repoOverride,
        ],
      );
      addTearDown(container.dispose);
      final ctl = container.read(providersControllerProvider.notifier);
      await container.read(providersControllerProvider.future);

      await ctl.addProvider(
        name: 'OpenAI',
        kind: ProviderKind.openai,
        apiKey: 'sk-original-key-1111',
      );
      final p = (await container.read(
        providersControllerProvider.future,
      )).providers.firstWhere((x) => x.id != kLocalProviderId);

      container.updateOverrides([
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(keys),
        providerRepoProvider.overrideWithValue(_FailingUpsertProviderRepo(db)),
      ]);

      await expectLater(
        ctl.updateProvider(
          p,
          name: p.name,
          baseUrl: p.baseUrl,
          newKey: 'sk-attempted-replacement',
        ),
        throwsA(isA<StateError>()),
      );

      expect(
        await keys.read(p.keyRef),
        'sk-original-key-1111',
        reason:
            'a failed update must restore the previous secret — the '
            'new (rejected) key must not linger',
      );
    },
  );

  test(
    'updateProvider preserves the repo failure when key restore also fails',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final keys = _CountingKeys();
      final repo = ProviderRepo(db);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(keys),
          providerRepoProvider.overrideWithValue(repo),
        ],
      );
      addTearDown(container.dispose);
      final ctl = container.read(providersControllerProvider.notifier);
      await container.read(providersControllerProvider.future);
      await ctl.addProvider(
        name: 'OpenAI',
        kind: ProviderKind.openai,
        apiKey: 'sk-original-key-2222',
      );
      final provider = (await container.read(
        providersControllerProvider.future,
      )).providers.firstWhere((item) => item.id != kLocalProviderId);
      container.updateOverrides([
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(keys),
        providerRepoProvider.overrideWithValue(_FailingUpsertProviderRepo(db)),
      ]);
      keys.failOnSecret = 'sk-original-key-2222';

      await expectLater(
        ctl.updateProvider(
          provider,
          name: provider.name,
          baseUrl: provider.baseUrl,
          newKey: 'sk-attempted-replacement',
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'simulated repo insert/update failure',
          ),
        ),
      );
    },
  );
}

/// A [SecureKeyStore] wrapping an in-memory map, recording every [write] call
/// so a test can assert none happened.
class _CountingKeys implements SecureKeyStore {
  final _store = <String, String>{};
  final writes = <String>[];
  String? failOnSecret;
  bool failDeletes = false;

  Map<String, String> get currentValues => _store;

  @override
  Future<void> write(String keyRef, String secret) async {
    if (secret == failOnSecret) {
      throw StateError('simulated key write failure');
    }
    writes.add(keyRef);
    _store[keyRef] = secret;
  }

  @override
  Future<String?> read(String keyRef) async => _store[keyRef];

  @override
  Future<void> delete(String keyRef) async {
    if (failDeletes) throw StateError('simulated key delete failure');
    _store.remove(keyRef);
  }

  @override
  Future<bool> has(String keyRef) async => _store.containsKey(keyRef);
}

/// A [ProviderRepo] whose [upsertProvider] fails for any provider OTHER than
/// the synthetic seed providers (`local` / `on-device`) — simulating a
/// repository/DB failure on the user's own insert/update while still letting
/// first-load seeding succeed, so the controller's compensation path
/// (restore/delete the key) can be proven in isolation.
class _FailingUpsertProviderRepo extends ProviderRepo {
  _FailingUpsertProviderRepo(super.db);

  @override
  Future<void> upsertProvider(ent.Provider p) {
    if (p.id == kLocalProviderId) {
      return super.upsertProvider(p);
    }
    throw StateError('simulated repo insert/update failure');
  }
}
