import 'dart:io';

import 'package:buddy/app/app_restart_scope.dart';
import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/file_secure_key_store.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/credentials/provider_catalog_service.dart';
import 'package:buddy/services/credentials/provider_credentials_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:buddy/services/speech/cloud/adapters/openai_speech_adapter.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/widgets/missing_key_banner.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';
import 'support/backup_ui_fixture.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// Real catalog/credential services and adapters; only the network is replaced.
class _Wire implements HttpClientAdapter {
  final seen = <String, String>{};
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    seen[options.uri.host] = options.headers['Authorization'] as String;
    if (options.uri.path.endsWith('/chat/completions')) {
      return ResponseBody.fromString(
        'data: {"choices":[{"delta":{"content":"Restored"},"finish_reason":null}]}\n\n'
        'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}\n\n'
        'data: [DONE]\n\n',
        200,
        headers: {
          Headers.contentTypeHeader: ['text/event-stream'],
        },
      );
    }
    return ResponseBody.fromString(
      '{"data":[{"id":"whisper-1"}]}',
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

ConfigService _config(AppDatabase db, SecureKeyStore keys) {
  final settings = SettingsRepo(db);
  return ConfigService(
    ProviderRepo(db),
    SessionRepo(db),
    DrawingsRepo(db),
    AttachmentStore(db),
    SearchConfigRepo(settings, keys),
    settings,
    null,
    null,
    keys,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pass = 'Tr0ubad0ur&3';
  const providers = [
    ent.Provider(
      id: 'llm',
      name: 'LLM',
      kind: ProviderKind.openAiCompatible,
      baseUrl: 'https://llm.example/v1',
      keyRef: 'llm.key',
    ),
    ent.Provider(
      id: 'speech',
      name: 'Speech',
      kind: ProviderKind.openAiCompatible,
      baseUrl: 'https://speech.example/v1',
      keyRef: 'speech.key',
      extraHeaders: {'x-voice-vendor': 'openai'},
    ),
  ];
  for (final mode in ImportMode.values) {
    for (final keysFirst in [true, false]) {
      test(
        '$mode keys before rows=$keysFirst survive BDY3 restore/reload',
        () async {
          final root = await Directory.systemTemp.createTemp(
            'backup-key-restart-',
          );
          final previous = PathProviderPlatform.instance;
          PathProviderPlatform.instance = _Paths(root.path);
          final source = AppDatabase(NativeDatabase.memory());
          final targetFile = File('${root.path}/target.sqlite');
          var target = AppDatabase(NativeDatabase(targetFile));
          addTearDown(() async {
            await source.close();
            await target.close();
            PathProviderPlatform.instance = previous;
            await root.delete(recursive: true);
          });
          var missing = 0;
          FileSecureKeyStore keyStore(String side) => FileSecureKeyStore(
            resolvePath: () async => '${root.path}/$side/secure_store.enc',
            onKeyMissing: () => missing++,
          );
          final sourceKeys = keyStore('source');
          final targetKeys = keyStore('target');
          ConfigService config(AppDatabase db, FileSecureKeyStore keys) =>
              _config(db, keys);
          Future<void> writeKeys() async {
            for (final provider in providers) {
              await sourceKeys.write(provider.keyRef, 'fixture-${provider.id}');
            }
          }

          Future<void> writeRows() async {
            for (final provider in providers) {
              await ProviderRepo(source).upsertProvider(provider);
            }
            await ProviderRepo(source).ensureLocalProvider();
            await ProviderRepo(source).upsertModel(
              const ent.Model(
                id: 'chat-model',
                providerId: 'llm',
                apiName: 'fixture-model',
                displayName: 'Fixture model',
                caps: ent.ModelCapabilities(),
              ),
            );
          }

          if (keysFirst) {
            await writeKeys();
            await writeRows();
          } else {
            await writeRows();
            await writeKeys();
          }
          final search = SearchConfigRepo(SettingsRepo(source), sourceKeys);
          for (final engine in SearchConfigRepo.defaultEngineOrder) {
            await search.addKey(engine, 'fixture-$engine');
          }
          final sourceConfig = config(source, sourceKeys);
          final plan = await sourceConfig.prepareBackup(
            const BackupSelection(
              secrets: true,
              chatIds: {},
              drawIds: {},
              callIds: {},
            ),
          );
          expect(plan.header['secretCount'], 7);
          expect(missing, 0);
          final backup = File('${root.path}/backup.bbk');
          await sourceConfig.exportBackup(
            backup,
            BackupPlan(
              keysFirst ? plan.entries.reversed.toList() : plan.entries,
              plan.header,
              plan.secrets,
            ),
            pass,
            iterations: 100000,
          );
          expect(await BackupV3.matches(backup), isTrue);
          // Exercise a store already loaded while the profile was empty.
          expect(await targetKeys.has('llm.key'), isFalse);
          if (!keysFirst) {
            // Merge matches providers by ID, not by display name. There is no
            // provider ID remapping (only histories/files/skills are remapped).
            await ProviderRepo(target).upsertProvider(
              const ent.Provider(
                id: 'same-name',
                name: 'LLM',
                kind: ProviderKind.openAiCompatible,
                baseUrl: 'https://own.example/v1',
                keyRef: 'same-name.key',
                keyPreview: 'masked',
              ),
            );
            await targetKeys.write('same-name.key', 'fixture-same-name');
            await ProviderRepo(target).upsertProvider(providers[1]);
            await targetKeys.write('speech.key', 'previous-speech');
          }
          // Import can own a different store instance from the old UI scope.
          // Both its previously absent slots and cached old secrets must refresh.
          final result = await config(target, keyStore('target')).importBackup(
            backup,
            pass,
            target,
            mode: mode,
            resolveDestinations: approveBackupDestinations,
          );
          expect(result.secrets, 7);
          for (final provider in providers) {
            expect(
              await targetKeys.read(provider.keyRef),
              'fixture-${provider.id}',
            );
          }
          expect(missing, 0);
          await target.close();
          target = AppDatabase(NativeDatabase(targetFile));
          // Restart/reload drops the write-through key cache, just as app restart does.
          final restartedKeys = keyStore('target');
          final wire = _Wire();
          final dio = Dio()..httpClientAdapter = wire;
          final scope = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(target),
              secureKeyStoreProvider.overrideWithValue(restartedKeys),
              cloudSpeechAdaptersProvider.overrideWithValue({
                'openai': OpenAiSpeechAdapter(dio: dio),
              }),
            ],
          );
          addTearDown(scope.dispose);
          final loaded = await scope.read(providersControllerProvider.future);
          expect(MissingKeyBanner.keylessAmong(loaded.providers), isEmpty);
          expect(
            loaded.providers.map((p) => p.id),
            containsAll(['llm', 'speech', 'local']),
          );
          for (final provider in loaded.providers.where(
            (p) => p.id != 'local',
          )) {
            expect(
              await restartedKeys.read(provider.keyRef),
              'fixture-${provider.id}',
            );
          }
          final llm = loaded.providers.singleWhere((p) => p.id == 'llm');
          final probe = await ProviderCredentialsService(
            restartedKeys,
          ).probe(OpenAiAdapter(kind: llm.kind, dio: dio), llm);
          expect(probe.ok, isTrue);
          final events =
              await LlmService(
                    adapters: {
                      llm.kind: OpenAiAdapter(kind: llm.kind, dio: dio),
                    },
                    providers: ProviderRepo(target),
                    keys: restartedKeys,
                    attachments: AttachmentStore(target),
                  )
                  .chat(
                    const ChatTurnRequest(
                      modelRef: 'llm/chat-model',
                      messages: [],
                    ),
                  )
                  .toList();
          expect(events.whereType<StreamError>(), isEmpty);
          expect(
            events.whereType<TextDelta>().map((e) => e.text).join(),
            'Restored',
          );
          final catalog = scope.read(providerCatalogServiceProvider);
          await catalog.speechModels(
            loaded.providers.singleWhere((p) => p.id == 'speech'),
          );
          expect(wire.seen, {
            'llm.example': 'Bearer fixture-llm',
            'speech.example': 'Bearer fixture-speech',
          });
          final restoredSearch = SearchConfigRepo(
            SettingsRepo(target),
            restartedKeys,
          );
          for (final engine in SearchConfigRepo.defaultEngineOrder) {
            expect(await restoredSearch.keysFor(engine), ['fixture-$engine']);
          }
          expect(missing, 0);
          if (!keysFirst) {
            expect(
              loaded.providers.any((p) => p.id == 'same-name'),
              mode == ImportMode.merge,
            );
            expect(
              await restartedKeys.has('same-name.key'),
              mode == ImportMode.merge,
            );
          }
          expect(await restartedKeys.keyRefs(), {
            'llm.key',
            'speech.key',
            for (final engine in SearchConfigRepo.defaultEngineOrder)
              'search.$engine.0',
            if (!keysFirst && mode == ImportMode.merge) 'same-name.key',
          });
        },
      );
    }
  }
  for (final mode in ImportMode.values) {
    testWidgets(
      'API keys checkbox restores usable keys after actual $mode app restart',
      (tester) async {
        late Directory root;
        late AppDatabase source;
        late AppDatabase target;
        late File backup;
        final previous = PathProviderPlatform.instance;
        var missing = 0;
        await tester.runAsync(() async {
          root = await Directory.systemTemp.createTemp(
            'backup-key-ui-restart-',
          );
          PathProviderPlatform.instance = _Paths(root.path);
          source = AppDatabase(NativeDatabase.memory());
          target = AppDatabase(NativeDatabase.memory());
          final sourceKeys = FileSecureKeyStore(
            resolvePath: () async => '${root.path}/source/secure_store.enc',
            onKeyMissing: () => missing++,
          );
          for (final provider in providers) {
            await sourceKeys.write(provider.keyRef, 'fixture-${provider.id}');
            await ProviderRepo(source).upsertProvider(provider);
          }
          await ProviderRepo(source).ensureLocalProvider();
          final settings = SettingsRepo(source);
          final search = SearchConfigRepo(settings, sourceKeys);
          for (final engine in SearchConfigRepo.defaultEngineOrder) {
            await search.addKey(engine, 'fixture-$engine');
          }
          final service = ConfigService(
            ProviderRepo(source),
            SessionRepo(source),
            DrawingsRepo(source),
            AttachmentStore(source),
            search,
            settings,
            null,
            null,
            sourceKeys,
          );
          backup = File('${root.path}/keys.bbk');
          await service.exportBackup(
            backup,
            await service.prepareBackup(
              const BackupSelection(
                secrets: true,
                chatIds: {},
                drawIds: {},
                callIds: {},
              ),
            ),
            pass,
            iterations: 100000,
          );
        });
        addTearDown(
          () => tester.runAsync(() async {
            await tester.pumpWidget(const SizedBox());
            await source.close();
            await target.close();
            PathProviderPlatform.instance = previous;
            await root.delete(recursive: true);
          }),
        );
        tester.view.physicalSize = const Size(1000, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          AppRestartScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(target),
              secureKeyStoreProvider.overrideWith(
                (ref) => FileSecureKeyStore(
                  resolvePath: () async =>
                      '${root.path}/target/secure_store.enc',
                  onKeyMissing: () => missing++,
                ),
              ),
            ],
            child: MaterialApp(
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (_, child) => AppRestartReady(child: child!),
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) {
                    final state = ref.watch(providersControllerProvider).value;
                    final remote =
                        state?.providers
                            .where((p) => p.id != 'local')
                            .toList() ??
                        <ent.Provider>[];
                    return Column(
                      children: [
                        Text('remote providers: ${remote.length}'),
                        MissingKeyBanner(
                          providers: MissingKeyBanner.keylessAmong(remote),
                        ),
                        TextButton(
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) =>
                                  BackupRestoreScreen(filePath: backup.path),
                            ),
                          ),
                          child: const Text('Open restore'),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await backupWait(
          tester,
          () => find.text('remote providers: 0').evaluate().isNotEmpty,
        );
        await tester.tap(find.text('Open restore'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), pass);
        await backupStart(
          tester,
          find.widgetWithText(FilledButton, 'Unlock backup'),
        );
        await backupWait(
          tester,
          () => backupSection('What to restore').evaluate().isNotEmpty,
        );
        await backupTap(tester, backupCheckbox('API keys'));
        if (mode == ImportMode.replace) {
          await backupTap(tester, find.text('Replace'));
        }
        await backupStart(
          tester,
          find.widgetWithText(
            FilledButton,
            mode == ImportMode.replace ? 'Replace & restore' : 'Restore',
          ),
        );
        if (mode == ImportMode.replace) {
          await backupTap(tester, find.widgetWithText(FilledButton, 'Replace'));
        }
        await backupWait(
          tester,
          () => find
              .text('Review provider and MCP server addresses before finishing')
              .evaluate()
              .isNotEmpty,
        );
        // Consent is separate from the secrets checkbox and binds each destination.
        for (final checkbox in find.byType(Checkbox).evaluate().toList()) {
          await backupTap(tester, find.byWidget(checkbox.widget));
        }
        await backupStart(
          tester,
          find.widgetWithText(FilledButton, 'Continue & finish restore'),
        );
        await backupWait(
          tester,
          () => find.text('Backup restored').evaluate().isNotEmpty,
        );
        expect(missing, 0);
        await tester.tap(find.text('Done'));
        await backupWait(
          tester,
          () => find.text('remote providers: 2').evaluate().isNotEmpty,
        );
        final scope = ProviderScope.containerOf(
          tester.element(find.text('remote providers: 2')),
        );
        await tester.runAsync(() async {
          final reloadedKeys = scope.read(secureKeyStoreProvider);
          final reloadedProviders = await ProviderRepo(target).allProviders();
          expect(MissingKeyBanner.keylessAmong(reloadedProviders), isEmpty);
          for (final provider in reloadedProviders.where(
            (p) => p.id != 'local',
          )) {
            expect(
              await reloadedKeys.read(provider.keyRef),
              'fixture-${provider.id}',
            );
          }
          final search = SearchConfigRepo(SettingsRepo(target), reloadedKeys);
          for (final engine in SearchConfigRepo.defaultEngineOrder) {
            expect(await search.keysFor(engine), ['fixture-$engine']);
          }
        });
        expect(missing, 0);
      },
    );
  }
  for (final mode in ImportMode.values) {
    test(
      'BDY3 $mode restores all credential families into the keyring namespace',
      () async {
        final root = await Directory.systemTemp.createTemp('backup-keyring-');
        final previous = PathProviderPlatform.instance;
        PathProviderPlatform.instance = _Paths(root.path);
        final source = AppDatabase(NativeDatabase.memory());
        final target = AppDatabase(NativeDatabase.memory());
        addTearDown(() async {
          await source.close();
          await target.close();
          PathProviderPlatform.instance = previous;
          await root.delete(recursive: true);
        });
        FlutterSecureStorage.setMockInitialValues({});
        final sourceKeys = KeyringSecureKeyStore();
        for (final provider in providers) {
          await ProviderRepo(source).upsertProvider(provider);
          await sourceKeys.write(provider.keyRef, 'fixture-${provider.id}');
        }
        final search = SearchConfigRepo(SettingsRepo(source), sourceKeys);
        for (final engine in SearchConfigRepo.defaultEngineOrder) {
          await search.addKey(engine, 'fixture-$engine');
        }
        final service = _config(source, sourceKeys);
        final backup = File('${root.path}/keys.bbk');
        await service.exportBackup(
          backup,
          await service.prepareBackup(
            const BackupSelection(
              secrets: true,
              chatIds: {},
              drawIds: {},
              callIds: {},
            ),
          ),
          pass,
          iterations: 100000,
        );
        // Fresh namespace, like restoring into a new installation/device.
        FlutterSecureStorage.setMockInitialValues({});
        final result = await _config(target, KeyringSecureKeyStore())
            .importBackup(
              backup,
              pass,
              target,
              mode: mode,
              resolveDestinations: approveBackupDestinations,
            );
        expect(result.secrets, 7);
        final restartedKeys = KeyringSecureKeyStore();
        final restored = await ProviderRepo(target).allProviders();
        expect(MissingKeyBanner.keylessAmong(restored), isEmpty);
        for (final provider in restored) {
          expect(
            await restartedKeys.read(provider.keyRef),
            'fixture-${provider.id}',
          );
        }
        final restoredSearch = SearchConfigRepo(
          SettingsRepo(target),
          restartedKeys,
        );
        for (final engine in SearchConfigRepo.defaultEngineOrder) {
          expect(await restoredSearch.keysFor(engine), ['fixture-$engine']);
        }
        expect(await restartedKeys.read('absent.key'), isNull);
      },
    );
  }
}
