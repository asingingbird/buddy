import 'dart:convert';
import 'dart:io';

import 'package:buddy/core/remote_endpoint.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' hide Provider, Tag;
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/services/config/backup_container.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/backup_v3_frames.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart' show restoreFixture;
import 'support/import_staging_matchers.dart';

class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  @override
  Future<void> write(String keyRef, String secret) async =>
      values[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async => values[keyRef];
  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _RouteEditingCalls extends CallRepo {
  _RouteEditingCalls(super.db, this.change);
  final Future<void> Function() change;
  var reads = 0;
  @override
  Future<Set<String>> audioPaths() async {
    if (++reads == 2) await change();
    return super.audioPaths();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AppDatabase source;
  late AppDatabase target;
  late _Keys sourceKeys;
  late _Keys targetKeys;
  late PathProviderPlatform previous;
  Provider provider(String id, String url) => Provider(
    id: id,
    name: id,
    kind: ProviderKind.openAiCompatible,
    baseUrl: url,
    keyRef: '$id.key',
  );
  ConfigService config(AppDatabase db, _Keys keys, {CallRepo? calls}) =>
      ConfigService(
        ProviderRepo(db),
        SessionRepo(db),
        DrawingsRepo(db),
        AttachmentStore(db),
        SearchConfigRepo(SettingsRepo(db), keys),
        SettingsRepo(db),
        null,
        calls,
        keys,
      );
  SearchConfigRepo search(AppDatabase db, _Keys keys) =>
      SearchConfigRepo(SettingsRepo(db), keys);
  setUp(() async {
    root = await Directory.systemTemp.createTemp('backup-consent-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    source = AppDatabase(NativeDatabase.memory());
    target = AppDatabase(NativeDatabase.memory());
    sourceKeys = _Keys();
    targetKeys = _Keys();
    await ProviderRepo(
      source,
    ).upsertProvider(provider('keep', 'https://backup.example/v1'));
    await ProviderRepo(
      source,
    ).upsertProvider(provider('new', 'https://new.example/v1'));
    await ProviderRepo(
      target,
    ).upsertProvider(provider('keep', 'https://local.example/v1'));
    await source
        .into(source.models)
        .insert(
          ModelsCompanion.insert(
            id: 'new-model',
            providerId: 'new',
            apiName: 'model',
            displayName: 'Model',
          ),
        );
    await sourceKeys.write('keep.key', 'BACKUP_PROVIDER');
    await sourceKeys.write('new.key', 'BACKUP_NEW');
    await targetKeys.write('keep.key', 'LOCAL_PROVIDER');
    await search(
      source,
      sourceKeys,
    ).setBaseUrl('tavily', 'https://backup-search.example/search');
    await search(source, sourceKeys).setOverrideEnabled('tavily', true);
    await search(source, sourceKeys).addKey('tavily', 'BACKUP_SEARCH');
    await search(
      target,
      targetKeys,
    ).setBaseUrl('tavily', 'https://local-search.example/search');
    await search(target, targetKeys).setOverrideEnabled('tavily', true);
    await search(target, targetKeys).addKey('tavily', 'LOCAL_SEARCH');
    await SettingsRepo(source).setString('ui.theme', 'dark');
    await SettingsRepo(target).setString('ui.theme', 'light');
  });
  tearDown(() async {
    await source.close();
    await target.close();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });
  Future<File> backup() async {
    final plan = await config(source, sourceKeys).prepareBackup(
      const BackupSelection(
        secrets: true,
        chatIds: {},
        drawIds: {},
        callIds: {},
      ),
    );
    final file = File('${root.path}/backup.bbk');
    await BackupV3.write(
      file,
      passphrase: 'Tr0ubad0ur&3',
      header: plan.header,
      entries: Stream.fromIterable(plan.entries),
      secrets: plan.secrets,
      iterations: 100000,
    );
    return file;
  }

  for (final approved in [false, true]) {
    test(
      'restore counts only accepted providers (approved: $approved)',
      () async {
        final sourceRepo = ProviderRepo(source);
        final targetRepo = ProviderRepo(target);
        await sourceRepo.deleteProvider('keep');
        await targetRepo.deleteProvider('keep');
        await sourceRepo.ensureLocalProvider();
        await targetRepo.ensureLocalProvider();
        for (var i = 0; i < 10; i++) {
          await sourceRepo.upsertTag(
            Tag(id: 'tag-$i', label: 'Tag $i', colorValue: 0xff2196f3),
          );
        }
        final file = await backup();
        final result = await config(target, targetKeys).importBackup(
          file,
          'Tr0ubad0ur&3',
          target,
          restoreSecrets: false,
          resolveDestinations: (changes) async => approved
              ? changes.map((change) => change.token).toSet()
              : <String>{},
        );
        expect(result.providers, approved ? 1 : 0);
        expect(result.models, approved ? 1 : 0);
        // The ten new tags; the profile already has the eleventh as it is.
        expect(result.tags, 10);
        expect(
          (await targetRepo.allProviders())
              .map((provider) => provider.id)
              .toSet(),
          approved ? {'local', 'new'} : {'local'},
        );
        expect(
          (await targetRepo.allProviders())
              .singleWhere((provider) => provider.id == 'local')
              .keyRef,
          isEmpty,
        );
        expect(
          (await targetRepo.allModels()).map((model) => model.providerId),
          approved ? ['new'] : isEmpty,
        );
        expect(await targetRepo.allTags(), hasLength(11));
      },
    );
  }

  for (final mode in ImportMode.values) {
    test(
      '$mode defaults to keeping existing routes and rejecting new providers',
      () async {
        final file = await backup();
        await config(
          target,
          targetKeys,
        ).importBackup(file, 'Tr0ubad0ur&3', target, mode: mode);
        final providers = await ProviderRepo(target).allProviders();
        expect(providers.map((p) => p.id), ['keep']);
        expect(providers.single.baseUrl, 'https://local.example/v1');
        expect(await targetKeys.read('keep.key'), 'LOCAL_PROVIDER');
        expect(await targetKeys.read('new.key'), isNull);
        expect(await ProviderRepo(target).allModels(), isEmpty);
        expect(
          await search(target, targetKeys).baseUrlFor('tavily', withKey: true),
          'https://local-search.example/search',
        );
        expect(await targetKeys.read('search.tavily.0'), 'LOCAL_SEARCH');
        expect(await SettingsRepo(target).getString('ui.theme'), 'dark');
        expect(importStagingClean(root.path), isTrue);
      },
    );

    test(
      '$mode approves each route independently and binds restored keys to it',
      () async {
        final file = await backup();
        final shown = <BackupDestinationChange>[];
        final result = await config(target, targetKeys).importBackup(
          file,
          'Tr0ubad0ur&3',
          target,
          mode: mode,
          resolveDestinations: (changes) async {
            shown.addAll(changes);
            return {
              changes
                  .singleWhere(
                    (change) => change.kind == 'provider' && change.id == 'new',
                  )
                  .token,
            };
          },
        );
        expect(shown.map((change) => '${change.kind}:${change.id}').toSet(), {
          'provider:keep',
          'provider:new',
          'search:tavily',
        });
        final change = shown.singleWhere((change) => change.id == 'keep');
        expect(change.oldHost, 'local.example');
        expect(change.newHost, 'backup.example');
        final providers = {
          for (final p in await ProviderRepo(target).allProviders()) p.id: p,
        };
        expect(providers['keep']!.baseUrl, 'https://local.example/v1');
        expect(providers['new']!.baseUrl, 'https://new.example/v1');
        expect(await targetKeys.read('keep.key'), 'LOCAL_PROVIDER');
        expect(await targetKeys.read('new.key'), 'BACKUP_NEW');
        expect(await targetKeys.read('search.tavily.0'), 'LOCAL_SEARCH');
        expect(
          await search(target, targetKeys).baseUrlFor('tavily', withKey: true),
          'https://local-search.example/search',
        );
        expect(
          (await ProviderRepo(target).allModels()).single.providerId,
          'new',
        );
        expect(result.secrets, 1);
      },
    );

    test(
      '$mode applies approved provider and search changes in both replace and merge',
      () async {
        final file = await backup();
        await config(target, targetKeys).importBackup(
          file,
          'Tr0ubad0ur&3',
          target,
          mode: mode,
          resolveDestinations: (changes) async =>
              changes.map((change) => change.token).toSet(),
        );
        expect(
          (await ProviderRepo(
            target,
          ).allProviders()).singleWhere((p) => p.id == 'keep').baseUrl,
          'https://backup.example/v1',
        );
        expect(await targetKeys.read('keep.key'), 'BACKUP_PROVIDER');
        expect(await targetKeys.read('new.key'), 'BACKUP_NEW');
        expect(
          await search(target, targetKeys).baseUrlFor('tavily', withKey: true),
          'https://backup-search.example/search',
        );
        expect(await targetKeys.read('search.tavily.0'), 'BACKUP_SEARCH');
      },
    );
  }
  test(
    'a local route edited during consent does not inherit an earlier approval',
    () async {
      final file = await backup();
      await config(target, targetKeys).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: (changes) async {
          await ProviderRepo(
            target,
          ).upsertProvider(provider('keep', 'https://raced.example/v1'));
          return changes.map((change) => change.token).toSet();
        },
      );
      expect(
        (await ProviderRepo(
          target,
        ).allProviders()).singleWhere((p) => p.id == 'keep').baseUrl,
        'https://raced.example/v1',
      );
      expect(await targetKeys.read('keep.key'), 'LOCAL_PROVIDER');
    },
  );

  test('same-destination keys restore without a routing approval', () async {
    await ProviderRepo(
      source,
    ).upsertProvider(provider('keep', 'https://local.example/v1'));
    await config(
      target,
      targetKeys,
    ).importBackup(await backup(), 'Tr0ubad0ur&3', target);
    expect(await targetKeys.read('keep.key'), 'BACKUP_PROVIDER');
    expect(
      (await ProviderRepo(target).allProviders()).single.baseUrl,
      'https://local.example/v1',
    );
  });

  test('destination approval does not force restoring backup keys', () async {
    final result = await config(target, targetKeys).importBackup(
      await backup(),
      'Tr0ubad0ur&3',
      target,
      restoreSecrets: false,
      resolveDestinations: (changes) async =>
          changes.map((c) => c.token).toSet(),
    );
    expect(await targetKeys.read('keep.key'), 'LOCAL_PROVIDER');
    expect(await targetKeys.read('new.key'), isNull);
    expect(await targetKeys.read('search.tavily.0'), 'LOCAL_SEARCH');
    expect(result.secrets, 0);
    expect(
      (await ProviderRepo(
        target,
      ).allProviders()).singleWhere((p) => p.id == 'keep').baseUrl,
      'https://backup.example/v1',
    );
  });

  for (final mode in ImportMode.values) {
    test(
      'metadata import cannot bypass default-keep routing in $mode',
      () async {
        await restoreFixture(
          config(target, targetKeys),
          target,
          await config(source, sourceKeys).exportConfig(),
          mode: mode,
        );
        expect(
          (await ProviderRepo(target).allProviders()).single.baseUrl,
          'https://local.example/v1',
        );
        expect(
          await search(target, targetKeys).baseUrlFor('tavily', withKey: true),
          'https://local-search.example/search',
        );
        expect(await targetKeys.read('keep.key'), 'LOCAL_PROVIDER');
      },
    );
  }

  Future<void> mutateHeader(
    File file,
    void Function(Map<String, dynamic>) mutate,
  ) async {
    final handle = await file.open(mode: FileMode.append);
    await handle.setPosition(0);
    final frames = await BackupFrames.open(
      handle,
      'Tr0ubad0ur&3',
      useNativeCrypto: false,
    );
    try {
      final start = await handle.position();
      final (_, clear) = await frames.read();
      final header = backupJson(await frames.inflate(clear.sublist(4)));
      mutate(header);
      final body = await handle.read(
        await handle.length() - await handle.position(),
      );
      await handle.setPosition(start);
      frames.index = 0;
      await frames.write(1, [
        ...backupInteger(1, 4),
        ...await frames.compress(utf8.encode(jsonEncode(header))),
      ]);
      await handle.writeFrom(body);
      await handle.truncate(await handle.position());
    } finally {
      await frames.dispose();
      await handle.close();
    }
  }

  test(
    'authenticated index cannot hide a providers scope from the preview',
    () async {
      final file = await backup();
      await mutateHeader(
        file,
        (header) => header['sections']['providers'] = false,
      );
      await expectLater(
        BackupV3.preview(file, 'Tr0ubad0ur&3'),
        throwsA(isA<BackupCorruptException>()),
      );
      await expectLater(
        config(target, targetKeys).importBackup(file, 'Tr0ubad0ur&3', target),
        throwsA(isA<BackupCorruptException>()),
      );
      expect(
        (await ProviderRepo(target).allProviders()).single.baseUrl,
        'https://local.example/v1',
      );
      expect(await SettingsRepo(target).getString('ui.theme'), 'light');
      expect(importStagingClean(root.path), isTrue);
    },
  );

  test(
    'a history missing from the authenticated preview cannot be imported',
    () async {
      final file = File('${root.path}/hidden-history.bbk');
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: const {'exportVersion': 8},
        iterations: 100000,
        entries: Stream.value(
          BackupEntry.bytes(
            'chat:one',
            'chat',
            utf8.encode(
              jsonEncode({
                'sessions': [
                  {'id': 'one', 'title': 'One', 'messages': <Object?>[]},
                ],
              }),
            ),
          ),
        ),
      );
      await mutateHeader(file, (header) => header['entries'] = <Object?>[]);
      await expectLater(
        config(target, targetKeys).importBackup(file, 'Tr0ubad0ur&3', target),
        throwsA(isA<BackupCorruptException>()),
      );
      expect(await SessionRepo(target).allSessions(), isEmpty);
    },
  );

  test(
    'one declared chat cannot restore additional unseen histories',
    () async {
      final file = File('${root.path}/extra-history.bbk');
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: const {'exportVersion': 8},
        iterations: 100000,
        entries: Stream.value(
          BackupEntry.bytes(
            'chat:one',
            'chat',
            utf8.encode(
              jsonEncode({
                'sessions': [
                  {'id': 'one', 'messages': <Object?>[]},
                  {'id': 'hidden', 'messages': <Object?>[]},
                ],
              }),
            ),
          ),
        ),
      );
      await expectLater(
        config(target, targetKeys).importBackup(file, 'Tr0ubad0ur&3', target),
        throwsA(isA<BackupCorruptException>()),
      );
      expect(await SessionRepo(target).allSessions(), isEmpty);
      expect(importStagingClean(root.path), isTrue);
    },
  );

  test(
    'providers scope search preferences cannot smuggle unrelated settings',
    () async {
      final file = File('${root.path}/hidden-settings.bbk');
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: const {'exportVersion': 8},
        iterations: 100000,
        entries: Stream.value(
          BackupEntry.bytes(
            'section:settings',
            'settings',
            utf8.encode('{"settings":{"ui.theme":"hidden"}}'),
            meta: const {'scope': 'providers'},
          ),
        ),
      );
      await expectLater(
        config(target, targetKeys).importBackup(file, 'Tr0ubad0ur&3', target),
        throwsA(isA<BackupCorruptException>()),
      );
      expect(await SettingsRepo(target).getString('ui.theme'), 'light');
    },
  );

  test(
    'ordinary settings cannot bypass endpoint consent or restore unregistered credentials',
    () async {
      final file = File('${root.path}/smuggled-settings.bbk');
      await SettingsRepo(target).setString('weather.waqiToken', 'LOCAL_AIR');
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: const {'exportVersion': 8},
        iterations: 100000,
        entries: Stream.value(
          BackupEntry.bytes(
            'section:settings',
            'settings',
            utf8.encode(
              jsonEncode({
                'settings': {
                  'search.tavily.baseUrl': 'https://hidden.example/search',
                  'search.tavily.overrideOn': 'true',
                  'weather.waqiToken': 'HIDDEN_AIR',
                  'chat.outputLimit': '42',
                },
              }),
            ),
          ),
        ),
      );
      await config(
        target,
        targetKeys,
      ).importBackup(file, 'Tr0ubad0ur&3', target);
      expect(
        await search(target, targetKeys).baseUrlFor('tavily', withKey: true),
        'https://local-search.example/search',
      );
      expect(
        await SettingsRepo(target).getString('weather.waqiToken'),
        'LOCAL_AIR',
      );
      expect(await SettingsRepo(target).getString('chat.outputLimit'), '42');
    },
  );
  test(
    'activating a stored override shows the actual official old host and keeps it by default',
    () async {
      await search(
        target,
        targetKeys,
      ).setBaseUrl('tavily', 'https://inactive.example/search');
      await search(target, targetKeys).setOverrideEnabled('tavily', false);
      final shown = <BackupDestinationChange>[];
      await config(target, targetKeys).importBackup(
        await backup(),
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: (changes) async {
          shown.addAll(changes);
          return {};
        },
      );
      final change = shown.singleWhere((c) => c.kind == 'search');
      expect(change.oldHost, 'api.tavily.com');
      expect(change.newHost, 'backup-search.example');
      expect(change.oldOverride, 'https://inactive.example/search');
      expect(change.oldOverrideEnabled, isFalse);
      expect(change.newOverrideEnabled, isTrue);
      expect(
        await search(target, targetKeys).baseUrlFor('tavily', withKey: true),
        isNull,
      );
      expect(
        await search(target, targetKeys).baseUrlTextFor('tavily'),
        'https://inactive.example/search',
      );
      expect(await targetKeys.read('search.tavily.0'), 'LOCAL_SEARCH');
    },
  );

  // DATA-66 line 1: an Endpoint override is a draft saved as typed and
  // checked where it is used (LAN-OVERRIDE-CHECK A). This device's own text
  // is only compared with the backup's on a restore, so a text the HTTPS
  // rule refuses must not refuse the restore, whatever is approved.
  for (final on in [false, true]) {
    for (final approved in [true, false, null]) {
      test('this device\'s own override text the HTTPS rule refuses does not '
          'stop a restore (switch on: $on, approved: $approved)', () async {
        const draft = 'http://search.example.com/api';
        await search(target, targetKeys).setBaseUrl('tavily', draft);
        await search(target, targetKeys).setOverrideEnabled('tavily', on);
        final shown = <BackupDestinationChange>[];
        await config(target, targetKeys).importBackup(
          await backup(),
          'Tr0ubad0ur&3',
          target,
          resolveDestinations: approved == null
              ? null
              : (changes) async {
                  shown.addAll(changes);
                  return approved
                      ? changes.map((change) => change.token).toSet()
                      : <String>{};
                },
        );
        if (approved != null) {
          final change = shown.singleWhere((c) => c.kind == 'search');
          expect(change.oldOverride, draft);
          expect(change.oldOverrideEnabled, on);
        }
        final repo = search(target, targetKeys);
        expect(
          await repo.baseUrlTextFor('tavily'),
          approved == true ? 'https://backup-search.example/search' : draft,
        );
        expect(await repo.overrideEnabledFor('tavily'), approved == true || on);
        expect(
          await targetKeys.read('search.tavily.0'),
          approved == true ? 'BACKUP_SEARCH' : 'LOCAL_SEARCH',
        );
        expect(await SettingsRepo(target).getString('ui.theme'), 'dark');
      });
    }
  }

  // DATA-66 line 2: the backup's own override text the HTTPS rule refuses
  // (a plain-HTTP public address, or one with a user name) refused the whole
  // restore. It restores as it is, its switch off, so no key or query goes
  // to it, and the result says so when the backup had it on (owner,
  // 2026-11-30, DATA-66 A).
  for (final (text, reason) in [
    (
      'http://203.0.113.5:8080/search',
      EndpointSecurityReason.insecureTransport,
    ),
    (
      'https://me:pw@relay.example.com/search',
      EndpointSecurityReason.embeddedCredentials,
    ),
  ]) {
    for (final on in [true, false]) {
      for (final approved in [true, false, null]) {
        test(
          'a backup\'s override text the HTTPS rule refuses restores '
          'switched off ($text, switch on: $on, approved: $approved)',
          () async {
            await search(source, sourceKeys).setBaseUrl('tavily', text);
            await search(source, sourceKeys).setOverrideEnabled('tavily', on);
            final shown = <BackupDestinationChange>[];
            final result = await config(target, targetKeys).importBackup(
              await backup(),
              'Tr0ubad0ur&3',
              target,
              resolveDestinations: approved == null
                  ? null
                  : (changes) async {
                      shown.addAll(changes);
                      return approved
                          ? changes.map((change) => change.token).toSet()
                          : <String>{};
                    },
            );
            final repo = search(target, targetKeys);
            if (approved == true) {
              // The review shows what the restore writes: the text, off.
              final change = shown.singleWhere((c) => c.kind == 'search');
              expect(change.newOverride, text);
              expect(change.newOverrideEnabled, isFalse);
              expect(change.newHost, 'api.tavily.com');
              expect(await repo.baseUrlTextFor('tavily'), text);
              expect(await repo.overrideEnabledFor('tavily'), isFalse);
              expect(await repo.baseUrlFor('tavily', withKey: true), isNull);
              // Its key goes to the official endpoint, as the review said.
              expect(await targetKeys.read('search.tavily.0'), 'BACKUP_SEARCH');
              expect(
                result.searchOverridesOff,
                on ? [(engine: 'tavily', reason: reason)] : isEmpty,
              );
            } else {
              // Declined, or no review: this device keeps its own.
              expect(
                await repo.baseUrlTextFor('tavily'),
                'https://local-search.example/search',
              );
              expect(await repo.overrideEnabledFor('tavily'), isTrue);
              expect(await targetKeys.read('search.tavily.0'), 'LOCAL_SEARCH');
              expect(result.searchOverridesOff, isEmpty);
            }
            // Everything else is restored.
            expect(await SettingsRepo(target).getString('ui.theme'), 'dark');
          },
        );
      }
    }
  }

  test('a backup holding a refused override text restores on a fresh '
      'device, that override off and named', () async {
    await search(
      source,
      sourceKeys,
    ).setBaseUrl('exa', 'http://203.0.113.5:8080/search');
    await search(source, sourceKeys).setOverrideEnabled('exa', true);
    final fresh = AppDatabase(NativeDatabase.memory());
    addTearDown(fresh.close);
    final freshKeys = _Keys();
    final result = await config(fresh, freshKeys).importBackup(
      await backup(),
      'Tr0ubad0ur&3',
      fresh,
      resolveDestinations: (changes) async =>
          changes.map((change) => change.token).toSet(),
    );
    final repo = search(fresh, freshKeys);
    expect(await repo.baseUrlTextFor('exa'), 'http://203.0.113.5:8080/search');
    expect(await repo.overrideEnabledFor('exa'), isFalse);
    // The other engine's safe override comes back on, as it was.
    expect(
      await repo.baseUrlFor('tavily', withKey: true),
      'https://backup-search.example/search',
    );
    expect(result.searchOverridesOff, [
      (engine: 'exa', reason: EndpointSecurityReason.insecureTransport),
    ]);
    expect(
      (await ProviderRepo(fresh).allProviders()).map((p) => p.id).toSet(),
      {'keep', 'new'},
    );
    expect(await SettingsRepo(fresh).getString('ui.theme'), 'dark');
  });

  test(
    'cancelling destination consent removes staging and changes no rows or keys',
    () async {
      await expectLater(
        config(target, targetKeys).importBackup(
          await backup(),
          'Tr0ubad0ur&3',
          target,
          resolveDestinations: (_) async => throw const BackupCancelled(),
        ),
        throwsA(isA<BackupCancelled>()),
      );
      expect(
        (await ProviderRepo(target).allProviders()).single.baseUrl,
        'https://local.example/v1',
      );
      expect(await targetKeys.read('keep.key'), 'LOCAL_PROVIDER');
      expect(await SettingsRepo(target).getString('ui.theme'), 'light');
      expect(importStagingClean(root.path), isTrue);
    },
  );

  test(
    'a selected history does not request routing consent or restore unselected keys',
    () async {
      await SessionRepo(source).upsertSession(
        const SessionRow(id: 'one', title: 'One', createdAt: 1, updatedAt: 2),
      );
      final plan = await config(source, sourceKeys).prepareBackup(
        const BackupSelection(
          secrets: true,
          chatIds: {'one'},
          drawIds: {},
          callIds: {},
        ),
      );
      final file = File('${root.path}/selected.bbk');
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: plan.header,
        entries: Stream.fromIterable(plan.entries),
        secrets: plan.secrets,
        iterations: 100000,
      );
      final result = await config(target, targetKeys).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        scopes: {'chat:one'},
        resolveDestinations: (_) async =>
            fail('Unselected destinations were read'),
      );
      expect(result.sessionsNew, 1);
      expect((await SessionRepo(target).allSessions()).single.id, 'one');
      expect(await targetKeys.read('keep.key'), 'LOCAL_PROVIDER');
      expect(await targetKeys.read('new.key'), isNull);
      expect(
        (await ProviderRepo(target).allProviders()).single.baseUrl,
        'https://local.example/v1',
      );
    },
  );
  test(
    'the applied history title is the one shown in its authenticated preview',
    () async {
      final file = File('${root.path}/preview-title.bbk');
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        iterations: 100000,
        header: {
          'entries': [
            {'id': 'one', 'kind': 'chat', 'title': 'Visible title', 'bytes': 1},
          ],
          'exportVersion': 8,
        },
        entries: Stream.value(
          BackupEntry.bytes(
            'chat:one',
            'chat',
            utf8.encode(
              jsonEncode({
                'sessions': [
                  {
                    'id': 'one',
                    'title': 'Unseen body title',
                    'messages': <Object?>[],
                  },
                ],
              }),
            ),
          ),
        ),
      );
      await config(
        target,
        targetKeys,
      ).importBackup(file, 'Tr0ubad0ur&3', target, scopes: {'chat:one'});
      expect(
        (await SessionRepo(target).allSessions()).single.title,
        'Visible title',
      );
    },
  );
  test(
    'keys stay destination-bound when a route changes during postcommit cleanup',
    () async {
      final file = await backup();
      final calls = _RouteEditingCalls(target, () async {
        await ProviderRepo(
          target,
        ).upsertProvider(provider('keep', 'https://postcommit.example/v1'));
        await search(
          target,
          targetKeys,
        ).setBaseUrl('tavily', 'https://postcommit-search.example/search');
      });
      final result = await config(target, targetKeys, calls: calls)
          .importBackup(
            file,
            'Tr0ubad0ur&3',
            target,
            resolveDestinations: (changes) async =>
                changes.map((change) => change.token).toSet(),
          );
      expect(calls.reads, 2);
      expect(
        (await ProviderRepo(
          target,
        ).allProviders()).singleWhere((p) => p.id == 'keep').baseUrl,
        'https://postcommit.example/v1',
      );
      expect(await targetKeys.read('keep.key'), 'LOCAL_PROVIDER');
      expect(await targetKeys.read('search.tavily.0'), 'LOCAL_SEARCH');
      expect(await targetKeys.read('new.key'), 'BACKUP_NEW');
      expect(result.secrets, 1);
    },
  );
}
