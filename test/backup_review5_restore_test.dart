import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' hide Provider, Message;
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/backup_v3_frames.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/dictionary/recent_lookup_retention.dart';
import 'package:buddy/services/weather/recent_city_retention.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AppDatabase source;
  late AppDatabase target;
  late PathProviderPlatform previous;
  ConfigService config(AppDatabase db) => ConfigService(
    ProviderRepo(db),
    SessionRepo(db),
    DrawingsRepo(db),
    AttachmentStore(db),
    null,
    SettingsRepo(db),
  );
  setUp(() async {
    root = await Directory.systemTemp.createTemp('restore-review5-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    source = AppDatabase(NativeDatabase.memory());
    target = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() async {
    await source.close();
    await target.close();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });

  Future<File> writePlan(
    BackupPlan plan, {
    int limit = 256 * 1024 * 1024,
  }) async {
    final file = File('${root.path}/backup.bbk');
    await BackupV3.write(
      file,
      passphrase: 'Tr0ubad0ur&3',
      header: plan.header,
      entries: Stream.fromIterable(plan.entries),
      secrets: plan.secrets,
      chunkLimit: limit,
      iterations: 100000,
    );
    return file;
  }

  test('same ID in another session kind forks without replacing it', () async {
    await SessionRepo(target).upsertSession(
      const SessionRow(
        id: 'collision',
        title: 'Workshop',
        createdAt: 1,
        updatedAt: 1,
        kind: SessionKind.workshop,
      ),
    );
    final incoming = SessionRepo(source);
    await incoming.upsertSession(
      const SessionRow(
        id: 'collision',
        title: 'Chat',
        createdAt: 1,
        updatedAt: 1,
      ),
    );
    await incoming.insertMessage(
      const StoredMessage(
        id: 'user',
        sessionId: 'collision',
        createdAt: 1,
        message: Message(role: Role.user, parts: [TextPart('Hello')]),
      ),
    );
    final file = await writePlan(
      await config(source).prepareBackup(
        const BackupSelection(settings: false, providers: false, chatIds: null),
      ),
    );
    final result = await config(
      target,
    ).importBackup(file, 'Tr0ubad0ur&3', target);
    expect(result.sessionsForked, 1);
    expect(
      (await SessionRepo(target).sessionById('collision'))!.kind,
      SessionKind.workshop,
    );
    expect(await SessionRepo(target).allSessions(kind: null), hasLength(2));
  });

  test('self restore checks every same-opener chat and skips both', () async {
    final sessions = SessionRepo(source);
    for (final id in ['a', 'b']) {
      await sessions.upsertSession(
        SessionRow(
          id: id,
          title: id,
          createdAt: 1,
          updatedAt: id == 'a' ? 2 : 1,
        ),
      );
      for (final (suffix, role, text) in [
        ('u', Role.user, 'Hello'),
        ('a', Role.assistant, 'Reply $id'),
      ]) {
        await sessions.insertMessage(
          StoredMessage(
            id: '$id-$suffix',
            sessionId: id,
            createdAt: suffix == 'u' ? 1 : 2,
            message: Message(role: role, parts: [TextPart(text)]),
          ),
        );
      }
    }
    final file = await writePlan(
      await config(source).prepareBackup(
        const BackupSelection(settings: false, providers: false, chatIds: null),
      ),
    );
    final result = await config(
      source,
    ).importBackup(file, 'Tr0ubad0ur&3', source);
    expect(result.sessionsSkipped, 2);
    expect(result.sessionsForked, 0);
    expect(await sessions.allSessions(), hasLength(2));
  });

  test('cross-ID photo prefix is never deleted or updated', () async {
    final ownStore = AttachmentStore(target),
        incomingStore = AttachmentStore(source);
    final own = await ownStore.saveReference(
      bytes: Uint8List.fromList([1, 2, 3]),
      mime: 'image/png',
    );
    final other = await incomingStore.saveReference(
      bytes: Uint8List.fromList([4, 5, 6]),
      mime: 'image/png',
    );
    for (final (db, id, image) in [
      (target, 'short', own),
      (source, 'long', other),
    ]) {
      final sessions = SessionRepo(db);
      await sessions.upsertSession(
        SessionRow(id: id, title: id, createdAt: 1, updatedAt: 1),
      );
      await sessions.insertMessage(
        StoredMessage(
          id: '$id-user',
          sessionId: id,
          createdAt: 1,
          message: Message(role: Role.user, parts: [ImagePart(image)]),
        ),
      );
      if (id == 'long') {
        await sessions.insertMessage(
          StoredMessage(
            id: '$id-answer',
            sessionId: id,
            createdAt: 2,
            message: const Message(
              role: Role.assistant,
              parts: [TextPart('Answer')],
            ),
          ),
        );
      }
    }
    final file = await writePlan(
      await config(source).prepareBackup(
        const BackupSelection(settings: false, providers: false, chatIds: null),
      ),
    );
    final result = await config(
      target,
    ).importBackup(file, 'Tr0ubad0ur&3', target);
    expect(result.sessionsUpdated, 0);
    expect(await SessionRepo(target).sessionById('short'), isNotNull);
    expect(await SessionRepo(target).allSessions(), hasLength(2));
    expect(await ownStore.bytesOf(own), [1, 2, 3]);
  });

  test(
    'Replace must remove models absent from a retained provider backup',
    () async {
      const provider = Provider(
        id: 'keep',
        name: 'Keep',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://same.example/v1',
        keyRef: 'keep.key',
      );
      await ProviderRepo(source).upsertProvider(provider);
      await ProviderRepo(target).upsertProvider(provider);
      await target
          .into(target.models)
          .insert(
            ModelsCompanion.insert(
              id: 'obsolete',
              providerId: 'keep',
              apiName: 'obsolete',
              displayName: 'Obsolete',
            ),
          );
      final plan = await config(source).prepareBackup(
        const BackupSelection(
          providers: true,
          settings: false,
          chatIds: {},
          drawIds: {},
          callIds: {},
        ),
      );
      await config(target).importBackup(
        await writePlan(plan),
        'Tr0ubad0ur&3',
        target,
        mode: ImportMode.replace,
      );
      expect((await ProviderRepo(target).allProviders()).single.id, 'keep');
      expect(await ProviderRepo(target).allModels(), isEmpty);
    },
  );

  test(
    'split settings must restore all incoming Weather pins in Merge',
    () async {
      final cities = [
        for (var i = 0; i < 8; i++)
          GeoCity(
            name: 'City $i',
            lat: i.toDouble(),
            lon: 1,
            countryCode: 'US',
          ),
      ];
      await SettingsRepo(source).setString(
        'weather.recentCities',
        jsonEncode([for (final city in cities) city.toJson()]),
      );
      await SettingsRepo(source).setString(
        'weather.recentCities.pinned',
        jsonEncode(cities.take(7).map(recentCityIdentity).toList()),
      );
      final plan = await config(source).prepareBackup(
        const BackupSelection(
          providers: false,
          settings: true,
          chatIds: {},
          drawIds: {},
          callIds: {},
        ),
      );
      final file = await writePlan(plan, limit: 200);
      final header = await BackupV3.preview(file, 'Tr0ubad0ur&3');
      expect(header['chunkCount'] as int, greaterThan(1));
      await config(target).importBackup(file, 'Tr0ubad0ur&3', target);
      final restored =
          jsonDecode(
                (await SettingsRepo(target).getString('weather.recentCities'))!,
              )
              as List;
      expect(restored, hasLength(8));
    },
  );

  for (final mode in ImportMode.values) {
    test(
      'shared-file dependency cannot apply aliased deselected settings ($mode)',
      () async {
        final file = File('${root.path}/alias.bbk');
        await BackupV3.write(
          file,
          passphrase: 'Tr0ubad0ur&3',
          header: const {'exportVersion': 8},
          iterations: 100000,
          entries: Stream.fromIterable([
            BackupEntry.bytes(
              'section:settings',
              'settings',
              utf8.encode('{"settings":{"ui.theme":"dark"}}'),
              meta: const {
                'files': ['shared'],
              },
            ),
            BackupEntry.bytes(
              'chat:chosen',
              'chat',
              utf8.encode(
                '{"sessions":[{"id":"chosen","title":"Chosen","messages":[]}]}',
              ),
              meta: const {
                'files': ['shared'],
              },
            ),
            BackupEntry.bytes('shared', 'attachment', [1, 2, 3]),
          ]),
        );
        // A shared-backup author knows the passphrase and can authenticate metadata.
        // Only header metadata changes; the authenticated body stays untouched.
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
          final index = (header['index'] as List).cast<Map<String, dynamic>>();
          final record =
              (index.first['records'] as List).single as Map<String, dynamic>;
          record['id'] = 'chat:chosen';
          (record['meta'] as Map)['packet'] = 999;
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
        final preview = await BackupV3.preview(file, 'Tr0ubad0ur&3');
        expect((preview['sections'] as Map)['settings'], isTrue);
        await SettingsRepo(target).setString('ui.theme', 'light');
        await config(target).importBackup(
          file,
          'Tr0ubad0ur&3',
          target,
          scopes: {'chat:chosen'},
          restoreSecrets: false,
          mode: mode,
        );
        expect((await SessionRepo(target).allSessions()).single.id, 'chosen');
        expect(await SettingsRepo(target).getString('ui.theme'), 'light');
      },
    );
  }
  for (final pinsFirst in [false, true]) {
    for (final localPins in [false, true]) {
      test(
        'Weather retention waits for both split fields (pinsFirst=$pinsFirst, local=$localPins)',
        () async {
          final cities = [
            for (var i = 0; i < 8; i++)
              GeoCity(
                name: 'City $i',
                lat: i.toDouble(),
                lon: 1,
                countryCode: 'US',
              ),
          ];
          final pins = jsonEncode(
            cities.take(7).map(recentCityIdentity).toList(),
          );
          final places = jsonEncode([for (final city in cities) city.toJson()]);
          final sourceSettings = SettingsRepo(source);
          if (pinsFirst) {
            await sourceSettings.setString('weather.recentCities.pinned', pins);
          }
          await sourceSettings.setString('weather.recentCities', places);
          if (!pinsFirst) {
            await sourceSettings.setString('weather.recentCities.pinned', pins);
          }
          final local = [
            for (var i = 0; i < 2; i++)
              GeoCity(
                name: 'Local $i',
                lat: 50.0 + i,
                lon: 1,
                countryCode: 'US',
              ),
          ];
          if (localPins) {
            await SettingsRepo(target).setString(
              'weather.recentCities',
              jsonEncode([for (final city in local) city.toJson()]),
            );
            await SettingsRepo(target).setString(
              'weather.recentCities.pinned',
              jsonEncode(local.map(recentCityIdentity).toList()),
            );
          }
          final plan = await config(source).prepareBackup(
            const BackupSelection(
              providers: false,
              chatIds: {},
              drawIds: {},
              callIds: {},
            ),
          );
          final file = await writePlan(plan, limit: 200);
          expect(
            (await BackupV3.preview(file, 'Tr0ubad0ur&3'))['chunkCount'] as int,
            greaterThan(1),
          );
          await config(target).importBackup(file, 'Tr0ubad0ur&3', target);
          final settings = SettingsRepo(target);
          final restored =
              (jsonDecode((await settings.getString('weather.recentCities'))!)
                      as List)
                  .map(GeoCity.fromJson)
                  .whereType<GeoCity>()
                  .toList();
          final effectivePins =
              (jsonDecode(
                        (await settings.getString(
                          'weather.recentCities.pinned',
                        ))!,
                      )
                      as List)
                  .cast<String>();
          expect(restored.map((city) => city.name).toSet(), {
            for (final city in cities) city.name,
            if (localPins) ...local.map((city) => city.name),
          });
          expect(effectivePins.toSet(), {
            for (final city in cities.take(7)) recentCityIdentity(city),
            if (localPins) ...local.map(recentCityIdentity),
          });
          expect(
            retainRecentCities(
              restored,
              effectivePins,
            ).$1.map((city) => city.name).toSet(),
            restored.map((city) => city.name).toSet(),
          );
        },
      );
    }
  }

  for (final limit in [200, 256 * 1024 * 1024]) {
    test('Lookup keeps its pinned recent words through a merge, past the '
        '12-word cap (limit=$limit)', () async {
      // Pinned words never lose a slot to the cap (owner, 2026-11-20): 13
      // pinned incoming words and a pinned local one all survive, with one
      // unpinned word, the newest, beside them.
      final words = [for (var i = 0; i < 14; i++) 'w$i'];
      final sourceSettings = SettingsRepo(source);
      await sourceSettings.setString(
        'dictionary.recentLookups',
        jsonEncode(words),
      );
      await sourceSettings.setString(
        'dictionary.recentLookups.pinned',
        jsonEncode(words.take(13).toList()),
      );
      await SettingsRepo(
        target,
      ).setString('dictionary.recentLookups', jsonEncode(['local0', 'Local1']));
      await SettingsRepo(
        target,
      ).setString('dictionary.recentLookups.pinned', jsonEncode(['local0']));
      final plan = await config(source).prepareBackup(
        const BackupSelection(
          providers: false,
          chatIds: {},
          drawIds: {},
          callIds: {},
        ),
      );
      final file = await writePlan(plan, limit: limit);
      await config(target).importBackup(file, 'Tr0ubad0ur&3', target);
      final settings = SettingsRepo(target);
      final restored =
          (jsonDecode((await settings.getString('dictionary.recentLookups'))!)
                  as List)
              .cast<String>();
      final pins =
          (jsonDecode(
                    (await settings.getString(
                      'dictionary.recentLookups.pinned',
                    ))!,
                  )
                  as List)
              .cast<String>();
      expect(pins, ['local0', ...words.take(13)]);
      expect(restored, [...pins, 'Local1']);
      expect(retainRecentLookups(restored, pins).$1, restored);
    });
  }
  for (final route in ['unchanged', 'declined', 'approved']) {
    for (final limit in [500, 256 * 1024 * 1024]) {
      test(
        'Replace clears obsolete retained models once ($route, limit=$limit)',
        () async {
          for (var i = 0; i < 4; i++) {
            final old = Provider(
              id: 'p$i',
              name: 'P$i',
              kind: ProviderKind.openAiCompatible,
              baseUrl: 'https://old-$i.example/v1',
              keyRef: 'p$i.key',
            );
            await ProviderRepo(target).upsertProvider(old);
            await ProviderRepo(source).upsertProvider(
              Provider(
                id: old.id,
                name: old.name,
                kind: old.kind,
                baseUrl: route == 'unchanged'
                    ? old.baseUrl
                    : 'https://new-$i.example/v1',
                keyRef: old.keyRef,
              ),
            );
            await target
                .into(target.models)
                .insert(
                  ModelsCompanion.insert(
                    id: 'obsolete-$i',
                    providerId: old.id,
                    apiName: 'old',
                    displayName: 'Old',
                  ),
                );
            await target
                .into(target.models)
                .insert(
                  ModelsCompanion.insert(
                    id: 'wanted-$i',
                    providerId: old.id,
                    apiName: 'previous',
                    displayName: 'Previous',
                  ),
                );
            await source
                .into(source.models)
                .insert(
                  ModelsCompanion.insert(
                    id: 'wanted-$i',
                    providerId: old.id,
                    apiName: 'incoming',
                    displayName: 'Incoming',
                  ),
                );
          }
          final plan = await config(source).prepareBackup(
            const BackupSelection(
              settings: false,
              chatIds: {},
              drawIds: {},
              callIds: {},
            ),
          );
          final file = await writePlan(plan, limit: limit);
          if (limit == 500) {
            expect(
              (await BackupV3.preview(file, 'Tr0ubad0ur&3'))['chunkCount']
                  as int,
              greaterThan(1),
            );
          }
          await config(target).importBackup(
            file,
            'Tr0ubad0ur&3',
            target,
            mode: ImportMode.replace,
            resolveDestinations: route == 'approved'
                ? (changes) async =>
                      changes.map((change) => change.token).toSet()
                : null,
          );
          final models = await ProviderRepo(target).allModels();
          expect(models.map((model) => model.id).toSet(), {
            for (var i = 0; i < 4; i++) 'wanted-$i',
          });
          expect(models.every((model) => model.apiName == 'incoming'), isTrue);
          final providers = await ProviderRepo(target).allProviders();
          for (var i = 0; i < 4; i++) {
            expect(
              providers.singleWhere((provider) => provider.id == 'p$i').baseUrl,
              route == 'approved'
                  ? 'https://new-$i.example/v1'
                  : 'https://old-$i.example/v1',
            );
          }
        },
      );
    }
  }

  test(
    'history-only Replace leaves the unselected provider model set intact',
    () async {
      await ProviderRepo(target).upsertProvider(
        const Provider(
          id: 'own',
          name: 'Own',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://own.example/v1',
          keyRef: 'own.key',
        ),
      );
      await target
          .into(target.models)
          .insert(
            ModelsCompanion.insert(
              id: 'keep-model',
              providerId: 'own',
              apiName: 'keep',
              displayName: 'Keep',
            ),
          );
      final file = File('${root.path}/history-only.bbk');
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: const {'exportVersion': 8},
        iterations: 100000,
        entries: Stream.value(
          BackupEntry.bytes(
            'chat:one',
            'chat',
            utf8.encode('{"sessions":[{"id":"one","messages":[]}]}'),
          ),
        ),
      );
      await config(
        target,
      ).importBackup(file, 'Tr0ubad0ur&3', target, mode: ImportMode.replace);
      expect((await ProviderRepo(target).allModels()).single.id, 'keep-model');
    },
  );
}
