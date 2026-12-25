import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/file_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/llm/llm_error.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/config/config_secrets.dart';
import 'package:buddy/services/credentials/provider_catalog_service.dart';
import 'package:buddy/services/credentials/provider_credentials_service.dart';
import 'package:buddy/services/llm/api_client.dart' show FailedProviderProbe;
import 'package:buddy/services/search/search_config.dart';
import 'package:buddy/services/speech/cloud/adapters/openai_speech_adapter.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/widgets/missing_key_banner.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AppDatabase db;
  late FileSecureKeyStore keys;
  late ProviderContainer scope;
  var missing = 0;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('optional-credentials-');
    db = AppDatabase(NativeDatabase.memory());
    missing = 0;
    keys = FileSecureKeyStore(
      resolvePath: () async => '${root.path}/secure_store.enc',
      onKeyMissing: () => missing++,
    );
    scope = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(keys),
        cloudSpeechAdaptersProvider.overrideWithValue({
          'openai': OpenAiSpeechAdapter(),
        }),
      ],
    );
  });
  tearDown(() async {
    scope.dispose();
    await db.close();
    await root.delete(recursive: true);
  });

  test(
    'owner-like provider startup and keyless search never request re-entry',
    () async {
      final repo = ProviderRepo(db);
      for (var i = 0; i < 5; i++) {
        await repo.upsertProvider(
          ent.Provider(
            id: 'p$i',
            name: 'Provider $i',
            kind: ProviderKind.openAiCompatible,
            baseUrl: 'https://provider$i.example/v1',
            keyRef: 'p$i.key',
            keyPreview: 'masked',
          ),
        );
        await keys.write('p$i.key', 'fixture-$i');
      }
      await repo.ensureLocalProvider();
      await SettingsRepo(db).setBool('chat.webSearch', true);
      await SettingsRepo(db).setBool('workshop.webSearch', true);
      final providers = await scope.read(providersControllerProvider.future);
      expect(MissingKeyBanner.keylessAmong(providers.providers), isEmpty);
      final search = SearchConfigRepo(SettingsRepo(db), keys);
      for (var launch = 0; launch < 2; launch++) {
        final config = await search.load();
        for (final engine in config.engineOrder) {
          expect(await search.keysFor(engine), isEmpty);
        }
      }
      expect(missing, 0);
    },
  );

  test('adding a first key does not ask for the key being entered', () async {
    final credentials = ProviderCredentialsService(keys);
    final change = await credentials.stageChange(
      'new-provider.key',
      'fixture-new',
    );
    expect(await keys.read('new-provider.key'), 'fixture-new');
    expect(missing, 0);
    await credentials.rollback(change);
    expect(await keys.has('new-provider.key'), isFalse);
  });

  test('static OpenAI voice catalogue needs no stored API key', () async {
    const provider = ent.Provider(
      id: 'keyless-voice',
      name: 'Voice',
      kind: ProviderKind.openAiCompatible,
      baseUrl: 'https://voice.example/v1',
      keyRef: 'keyless-voice.key',
      extraHeaders: {'x-voice-vendor': 'openai'},
    );
    final voices = await scope
        .read(providerCatalogServiceProvider)
        .speechVoices(provider);
    expect(voices, isNotEmpty);
    expect(missing, 0);
  });

  test('Test connection in an Add dialog with no key typed asks for a key, not '
      'for re-entry', () async {
    await scope.read(providersControllerProvider.future);
    final controller = scope.read(providersControllerProvider.notifier);
    // The Add cloud provider draft: nothing is saved yet, so it has no key
    // reference.
    final result = await controller.probeEdit(
      const ent.Provider(
        id: '',
        name: '',
        keyRef: '',
        baseUrl: '',
        kind: ProviderKind.openAiCompatible,
        extraHeaders: {'x-voice-vendor': 'openai'},
      ),
      apiKey: '',
      baseUrl: 'https://api.openai.com/v1',
    );
    expect(
      result,
      isA<FailedProviderProbe>().having(
        (r) => r.error.kind,
        'error kind',
        LlmErrorKind.authMissing,
      ),
    );
    expect(missing, 0);
    expect(await keys.read('restored.key'), isNull);
    expect(missing, 1, reason: 'a key that is really missing still prompts');
  });

  test('genuinely missing requested key still asks for re-entry', () async {
    expect(await keys.read('required.key'), isNull);
    expect(missing, 1);
  });

  test(
    'another store restoring a previously absent slot invalidates loaded metadata',
    () async {
      final path = '${root.path}/secure_store.enc';
      expect(await keys.has('restored.key'), isFalse);
      final writer = FileSecureKeyStore(resolvePath: () async => path);
      await writer.write('restored.key', 'fixture-restored');
      expect(await keys.has('restored.key'), isTrue);
      expect(await keys.read('restored.key'), 'fixture-restored');
      expect(missing, 0);
    },
  );

  test(
    'another store replacing a cached key invalidates cached plaintext',
    () async {
      final path = '${root.path}/secure_store.enc';
      await keys.write('restored.key', 'fixture-old');
      expect(await keys.read('restored.key'), 'fixture-old');
      final writer = FileSecureKeyStore(resolvePath: () async => path);
      await writer.write('restored.key', 'fixture-new');
      expect(await keys.read('restored.key'), 'fixture-new');
      expect(missing, 0);
    },
  );

  for (final keysFirst in [true, false]) {
    test(
      'secure keys restored before provider rows=$keysFirst remain usable',
      () async {
        const provider = ent.Provider(
          id: 'future-provider',
          name: 'Future',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://provider.example/v1',
          keyRef: 'future-provider.key',
        );
        final repo = ProviderRepo(db);
        if (!keysFirst) await repo.upsertProvider(provider);
        expect(
          await ConfigSecrets(keys, null).restore(
            {'future-provider.key': 'fixture-restored'},
            knownProviderIds: {provider.id},
          ),
          (changed: 1, unchanged: 0),
        );
        if (keysFirst) await repo.upsertProvider(provider);
        final stored = (await repo.allProviders()).single;
        expect(await keys.read(stored.keyRef), 'fixture-restored');
        expect(missing, 0);
      },
    );
  }

  test('overlapping store writers keep all restored keys', () async {
    final writer = FileSecureKeyStore(
      resolvePath: () async => '${root.path}/secure_store.enc',
    );
    await Future.wait([
      keys.write('first.key', 'fixture-first'),
      writer.write('second.key', 'fixture-second'),
    ]);
    expect(await keys.keyRefs(), {'first.key', 'second.key'});
    expect(await writer.read('first.key'), 'fixture-first');
    expect(await keys.read('second.key'), 'fixture-second');
    expect(missing, 0);
  });
}
