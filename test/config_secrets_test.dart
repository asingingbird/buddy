import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/file_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/config_secrets.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/crypto/common_passwords.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderContainer;
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';

/// A restore that leaves every API key behind is a checklist, not a backup.
///
/// Keys travel only when asked for, only under a passphrase strong enough to
/// be worth the encryption, and only into places the app will actually read
/// them back from.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late ProviderRepo repo;
  late SettingsRepo settings;
  late SearchConfigRepo search;
  late _FakeKeys keys;
  late ConfigService config;
  late Directory root;
  late PathProviderPlatform previousPaths;

  const strong = r'Tr0ubad0ur&3';

  setUpAll(() async => CommonPasswords.load());

  setUp(() async {
    root = await Directory.systemTemp.createTemp('secret-backup-');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
    settings = SettingsRepo(db);
    keys = _FakeKeys();
    search = SearchConfigRepo(settings, keys);
    config = ConfigService(
      repo,
      SessionRepo(db),
      DrawingsRepo(db),
      AttachmentStore(db),
      search,
      settings,
      null,
      null,
      keys,
    );

    await repo.upsertProvider(
      Provider(
        id: 'p_openai',
        name: 'OpenAI',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://api.openai.com',
        keyRef: 'p_openai.key',
        keyPreview: '',
      ),
    );
    await keys.write('p_openai.key', 'sk-provider-secret');
  });

  tearDown(() async {
    await db.close();
    PathProviderPlatform.instance = previousPaths;
    await root.delete(recursive: true);
  });

  Future<BackupPlan> secretPlan() =>
      config.prepareBackup(const BackupSelection(secrets: true));
  Future<File> exportSecrets() async {
    final file = File('${root.path}/secrets.bbk');
    await config.exportBackup(
      file,
      await secretPlan(),
      strong,
      iterations: 100000,
    );
    return file;
  }

  Future<Map<String, dynamic>> envelopeOf(String text) async =>
      jsonDecode(text) as Map<String, dynamic>;

  String plaintextFixture(
    Map<String, dynamic> payload, {
    int version = ConfigService.exportVersion,
  }) => jsonEncode({
    'version': version,
    'encrypted': false,
    'payloadSha256': sha256
        .convert(utf8.encode(jsonEncode(payload)))
        .toString(),
    'payload': payload,
  });

  group('export', () {
    test(
      'optional keyless providers do not request API key re-entry during backup',
      () async {
        final path = '${root.path}/secure_store.enc';
        final writer = FileSecureKeyStore(resolvePath: () async => path);
        await writer.write('smoke-provider.key', 'sk-smoke-000');
        var missing = 0;
        final reader = FileSecureKeyStore(
          resolvePath: () async => path,
          onKeyMissing: () => missing++,
        );
        final collected = await ConfigSecrets(
          reader,
          null,
        ).collect(providerIds: ['local', 'smoke-provider']);
        expect(collected, {'smoke-provider.key': 'sk-smoke-000'});
        expect(missing, 0);
      },
    );

    test('keys stay behind unless they are asked for', () async {
      final env = await envelopeOf(await config.exportConfig());
      expect((env['payload'] as Map)['secrets'], isNull);
      // And nothing leaked into the provider rows.
      expect(jsonEncode(env), isNot(contains('sk-provider-secret')));
    });

    test('weak passwords cannot export selected API keys', () async {
      final plan = await secretPlan();
      for (final pass in ['', 'short', 'Password1!', 'Baseball123!']) {
        await expectLater(
          config.exportBackup(File('${root.path}/weak.bbk'), plan, pass),
          throwsArgumentError,
        );
      }
    });

    test(
      'encrypted backup preview declares secret count without exposing keys',
      () async {
        final plan = await secretPlan();
        expect(plan.header['secretCount'], 1);
        final file = await exportSecrets();
        expect(
          String.fromCharCodes(await file.readAsBytes()),
          isNot(contains('sk-provider-secret')),
        );
      },
    );
  });

  for (final mode in ImportMode.values) {
    test(
      'keys-included $mode restore into a keyless profile never requests missing-key re-entry',
      () async {
        final target = AppDatabase(NativeDatabase.memory());
        final scope = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(target)],
        );
        addTearDown(() async {
          scope.dispose();
          await target.close();
        });
        void missingKey() => scope
            .read(notificationServiceProvider.notifier)
            .push(
              scope.read(appLocalizationsProvider).keyStoreReenterKey,
              level: NotificationLevel.warning,
              dedupeKey: 'secure.local.reentry',
            );
        final sourceKeys = FileSecureKeyStore(
          resolvePath: () async => '${root.path}/source/secure_store.enc',
          onKeyMissing: missingKey,
        );
        final targetKeys = FileSecureKeyStore(
          resolvePath: () async => '${root.path}/target/secure_store.enc',
          onKeyMissing: missingKey,
        );
        const local = Provider(
          id: 'local',
          name: 'Local',
          kind: ProviderKind.openAiCompatible,
          baseUrl: '',
          keyRef: 'local.key',
        );
        await repo.upsertProvider(local);
        final targetRepo = ProviderRepo(target);
        final targetSettings = SettingsRepo(target);
        await targetRepo.upsertProvider(local);
        // Partial/stale key lists are also optional during metadata enumeration.
        await settings.setInt('search.exa.count', 2);
        await sourceKeys.write('search.exa.1', 'search-secret');
        await sourceKeys.write('p_openai.key', 'sk-smoke-000');
        await targetSettings.setInt('search.tavily.count', 1);
        final sourceConfig = ConfigService(
          repo,
          SessionRepo(db),
          DrawingsRepo(db),
          AttachmentStore(db),
          SearchConfigRepo(settings, sourceKeys),
          settings,
          null,
          null,
          sourceKeys,
        );
        final targetConfig = ConfigService(
          targetRepo,
          SessionRepo(target),
          DrawingsRepo(target),
          AttachmentStore(target),
          SearchConfigRepo(targetSettings, targetKeys),
          targetSettings,
          null,
          null,
          targetKeys,
        );
        final file = File('${root.path}/keyless-restore.bbk');
        final plan = await sourceConfig.prepareBackup(
          const BackupSelection(secrets: true),
        );
        await sourceConfig.exportBackup(file, plan, strong, iterations: 100000);
        final result = await targetConfig.importBackup(
          file,
          strong,
          target,
          mode: mode,
          restoreSecrets: true,
          resolveDestinations: approveBackupDestinations,
        );
        expect(result.secrets, 2);
        expect(await targetKeys.has('local.key'), isFalse);
        expect(await targetKeys.read('p_openai.key'), 'sk-smoke-000');
        expect(
          await SearchConfigRepo(targetSettings, targetKeys).keysFor('exa'),
          ['search-secret'],
        );
        expect(
          scope.read(notificationServiceProvider),
          isEmpty,
          reason:
              'Optional keyless providers and stale search slots are not missing requested credentials',
        );
      },
    );
  }

  group('what travels', () {
    test('every family of secret, not just provider keys', () async {
      await search.addKey('exa', 'exa-search-key');
      // Weather's WAQI token, in the key store (owner, 2026-11-30, DOC-AB17
      // B).
      await keys.write('weather.waqiToken', 'waqi-token-value');

      final file = await exportSecrets();

      // Wipe the device, then restore.
      keys.clear();
      await config.importBackup(
        file,
        strong,
        db,
        resolveDestinations: approveBackupDestinations,
      );

      expect(await keys.read('p_openai.key'), 'sk-provider-secret');
      expect(
        await keys.read(SearchConfigRepo.keyRef('exa', 0)),
        'exa-search-key',
      );
      // Back into the key store, never the settings table.
      expect(await keys.read('weather.waqiToken'), 'waqi-token-value');
      expect(await settings.getString('weather.waqiToken'), isNull);
    });

    test('a WAQI token an earlier build left in the settings table travels '
        'with the keys and restores into the key store', () async {
      await settings.setString('weather.waqiToken', 'waqi-token-value');

      final file = await exportSecrets();

      keys.clear();
      await settings.remove('weather.waqiToken');
      await config.importBackup(
        file,
        strong,
        db,
        resolveDestinations: approveBackupDestinations,
      );

      expect(await keys.read('weather.waqiToken'), 'waqi-token-value');
      expect(await settings.getString('weather.waqiToken'), isNull);
    });

    test('the key store\'s WAQI token travels over a copy the settings '
        'table still holds', () async {
      await keys.write('weather.waqiToken', 'waqi-new');
      await settings.setString('weather.waqiToken', 'waqi-old');

      final file = await exportSecrets();

      keys.clear();
      await settings.remove('weather.waqiToken');
      await config.importBackup(
        file,
        strong,
        db,
        resolveDestinations: approveBackupDestinations,
      );

      expect(await keys.read('weather.waqiToken'), 'waqi-new');
    });

    test('a restore counts the WAQI token the key store already holds as '
        'unchanged', () async {
      await keys.write('weather.waqiToken', 'waqi-token-value');
      final result = await config.importBackup(
        await exportSecrets(),
        strong,
        db,
        resolveDestinations: approveBackupDestinations,
      );
      expect(result.secrets, 0);
      expect(result.secretsUnchanged, 2, reason: 'the provider key and it');
    });

    test(
      'a settings secret still never rides in the settings section',
      () async {
        await settings.setString('weather.waqiToken', 'waqi-token-value');
        final env = await envelopeOf(await config.exportConfig());
        final section = (env['payload'] as Map)['settings'] as Map;
        expect(section.containsKey('weather.waqiToken'), isFalse);
      },
    );
  });

  // One predicate decides both what is withheld from the plaintext section and
  // what is collected as a credential, so a misclassification is wrong twice:
  // a credential read as a preference is written in the clear, and a
  // preference read as a credential is diverted into a section the user may
  // decline to restore -- losing a setting that was never secret.
  group('telling a credential from a preference', () {
    const lookalikes = {
      'chat.tokenLimit': '4096',
      'ui.passwordVisible': 'true',
      'convert.apikeyHintDismissed': 'true',
    };

    test('a preference that merely reads like one is not collected', () async {
      for (final e in lookalikes.entries) {
        await settings.setString(e.key, e.value);
      }

      final env = (await secretPlan()).header;

      // The count comes from the envelope, which is outside the ciphertext:
      // only the registered WAQI key and the provider key should be in there.
      expect(
        env['secretCount'],
        1,
        reason: 'a lookalike preference was collected as a credential',
      );
    });

    test('a registered credential is collected', () async {
      await settings.setString('weather.waqiToken', 'waqi-token-value');

      final env = (await secretPlan()).header;

      expect(env['secretCount'], 2);
    });

    test('a lookalike is still withheld from the plaintext section', () async {
      // Fails CLOSED: an unregistered credential must not reach a plaintext
      // file just because nobody remembered to declare it. The cost is that a
      // genuinely innocent setting is dropped from a backup -- which is why
      // the audit below exists to surface it.
      for (final e in lookalikes.entries) {
        await settings.setString(e.key, e.value);
      }

      final env = await envelopeOf(await config.exportConfig());
      final section = (env['payload'] as Map)['settings'] as Map;

      for (final key in lookalikes.keys) {
        expect(section.containsKey(key), isFalse, reason: key);
      }
    });

    test('the app ships no settings key that looks secret but is not', () async {
      // The gap this design leaves open, closed by inspection: a key caught by
      // the naming heuristic is neither exported nor restored, so if it is a
      // real credential it silently fails to travel, and if it is a plain
      // preference it silently fails to survive a restore. Either way it
      // belongs in kSecretSettingKeys or under a different name.
      for (final e in lookalikes.entries) {
        await settings.setString(e.key, e.value);
      }

      expect(
        await config.debugAuditSecretKeys(),
        lookalikes.keys.toList()..sort(),
        reason: 'the audit must see exactly the undeclared lookalikes',
      );
    });
  });

  group('payload integrity', () {
    test('a plaintext export records a digest of its payload', () async {
      final env = await envelopeOf(await config.exportConfig());
      expect(env['payloadSha256'], isA<String>());
    });

    test('an untouched export still imports', () async {
      // The digest must not be so brittle that a good backup is rejected --
      // the file is pretty-printed, so it is taken over the re-encoded payload
      // rather than the file text.
      final text = await config.exportConfig();
      // The summary counts what a restore adds or changes, so the provider
      // goes first and the restore brings it back.
      await repo.deleteProvider('p_openai');
      final result = await restoreFixture(
        config,
        db,
        text,
        resolveDestinations: approveBackupDestinations,
      );
      expect(result.providers, 1);
    });
  });

  group('import', () {
    test('configuration can be restored while the keys are declined', () async {
      final file = await exportSecrets();
      keys.clear();
      await repo.deleteProvider('p_openai');

      final result = await config.importBackup(
        file,
        strong,
        db,
        restoreSecrets: false,
        resolveDestinations: approveBackupDestinations,
      );

      expect(result.providers, 1);
      expect(result.secrets, 0);
      expect(await keys.read('p_openai.key'), isNull);
    });

    test('a key whose provider did not survive is dropped', () async {
      // Writing it would leave a keychain entry nothing points at: the app
      // never reads it and no screen can delete it.
      final text = plaintextFixture({
        'providers': <Map<String, dynamic>>[],
        'secrets': {'p_ghost.key': 'sk-orphan'},
      });

      final result = await restoreFixture(
        config,
        db,
        text,
        resolveDestinations: approveBackupDestinations,
      );

      expect(result.secrets, 0);
      expect(await keys.read('p_ghost.key'), isNull);
    });

    test('a file with no secrets section imports', () async {
      final text = plaintextFixture({
        'providers': [
          {
            'id': 'p_without_key',
            'name': 'No key',
            'kind': 'openAiCompatible',
            'baseUrl': 'https://example.com',
          },
        ],
      });

      final result = await restoreFixture(
        config,
        db,
        text,
        resolveDestinations: approveBackupDestinations,
      );

      expect(result.providers, 1);
      expect(result.secrets, 0);
    });

    test('an empty key is not written over a good one', () async {
      await keys.write('p_openai.key', 'sk-still-good');
      final text = plaintextFixture({
        'providers': [
          {
            'id': 'p_openai',
            'name': 'OpenAI',
            'kind': 'openAiCompatible',
            'baseUrl': 'https://api.openai.com',
          },
        ],
        'secrets': {'p_openai.key': ''},
      });

      await restoreFixture(
        config,
        db,
        text,
        resolveDestinations: approveBackupDestinations,
      );

      expect(await keys.read('p_openai.key'), 'sk-still-good');
    });
  });
}

class _FakeKeys implements SecureKeyStore {
  final _store = <String, String>{};

  void clear() => _store.clear();

  @override
  Future<void> write(String keyRef, String secret) async =>
      _store[keyRef] = secret;

  @override
  Future<String?> read(String keyRef) async => _store[keyRef];

  @override
  Future<void> delete(String keyRef) async => _store.remove(keyRef);

  @override
  Future<bool> has(String keyRef) async => _store.containsKey(keyRef);
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}
