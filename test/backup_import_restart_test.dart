import 'dart:async';
import 'dart:io';

import 'package:buddy/app/app_restart_scope.dart';
import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_backup.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/config/config_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_ui_fixture.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

final _cachedSetting = FutureProvider<String?>((ref) {
  return ref.watch(settingsRepoProvider).getString('ui.theme');
});

class _HeldImport extends ConfigService {
  _HeldImport(AppDatabase db)
    : super(
        ProviderRepo(db),
        SessionRepo(db),
        DrawingsRepo(db),
        AttachmentStore(db),
        null,
        SettingsRepo(db),
      );
  final committed = Completer<void>();
  final release = Completer<void>();

  @override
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
    final result = await super.importBackup(
      file,
      passphrase,
      database,
      mode: mode,
      restoreSecrets: restoreSecrets,
      scopes: scopes,
      supportDirectory: supportDirectory,
      keyCache: keyCache,
      cancellation: cancellation,
      onProgress: onProgress,
      onComplete: onComplete,
      resolveSkillConflicts: resolveSkillConflicts,
      resolveDestinations: resolveDestinations,
      onDecode: onDecode,
      copyTitle: copyTitle,
    );
    committed.complete();
    await release.future;
    return result;
  }
}

void main() {
  for (final leaveAfterCommit in [false, true]) {
    testWidgets(
      'restored caches restart${leaveAfterCommit ? ' even after the initiating page disappears after commit' : ' from the done page'}',
      (tester) async {
        late Directory root;
        late AppDatabase source;
        late AppDatabase target;
        late ProviderContainer sourceScope;
        final previousPaths = PathProviderPlatform.instance;
        FlutterSecureStorage.setMockInitialValues({});
        await tester.runAsync(() async {
          root = await Directory.systemTemp.createTemp('backup-restart-');
          PathProviderPlatform.instance = _Paths(root.path);
          source = AppDatabase(NativeDatabase.memory());
          target = AppDatabase(NativeDatabase.memory());
          sourceScope = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(source),
              secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
            ],
          );
          await sourceScope
              .read(settingsRepoProvider)
              .setString('ui.theme', 'dark');
          final service = sourceScope.read(configServiceProvider);
          final plan = await service.prepareBackup(
            const BackupSelection(providers: false),
          );
          await service.exportBackup(
            File('${root.path}/import.bbk'),
            plan,
            'Tr0ubad0ur&3',
            iterations: 100000,
          );
          await SettingsRepo(target).setString('ui.theme', 'light');
        });
        final heldImport = _HeldImport(target);
        addTearDown(
          () => tester.runAsync(() async {
            await tester.pumpWidget(const SizedBox());
            sourceScope.dispose();
            await source.close();
            await target.close();
            PathProviderPlatform.instance = previousPaths;
            await root.delete(recursive: true);
          }),
        );
        await tester.pumpWidget(
          AppRestartScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(target),
              secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
              if (leaveAfterCommit)
                configServiceProvider.overrideWithValue(heldImport),
            ],
            child: Consumer(
              builder: (context, ref, _) {
                ref.watch(agentRegistryProvider);
                return MaterialApp(
                  localizationsDelegates: appLocalizationsDelegates,
                  supportedLocales: AppLocalizations.supportedLocales,
                  builder: (_, child) => AppRestartReady(child: child!),
                  home: Scaffold(
                    body: Consumer(
                      builder: (context, ref, _) => Column(
                        children: [
                          Text(ref.watch(_cachedSetting).value ?? 'loading'),
                          TextButton(
                            onPressed: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => BackupRestoreScreen(
                                  filePath: '${root.path}/import.bbk',
                                ),
                              ),
                            ),
                            child: const Text('Open restore'),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        );
        await backupWait(
          tester,
          () => find.text('light').evaluate().isNotEmpty,
        );
        await tester.tap(find.text('Open restore'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'Tr0ubad0ur&3');
        await tester.pump();
        await backupStart(
          tester,
          find.widgetWithText(FilledButton, 'Unlock backup'),
        );
        await backupWait(
          tester,
          () => backupSection('What to restore').evaluate().isNotEmpty,
        );
        await backupStart(tester, find.widgetWithText(FilledButton, 'Restore'));
        if (leaveAfterCommit) {
          await backupWait(tester, () => heldImport.committed.isCompleted);
          Navigator.of(tester.element(find.byType(BackupRestoreScreen))).pop();
          await tester.pumpAndSettle();
          heldImport.release.complete();
        } else {
          await backupWait(
            tester,
            () => find.text('Backup restored').evaluate().isNotEmpty,
          );
          expect(find.text('light'), findsNothing);
          await tester.tap(find.text('Done'));
        }
        await backupWait(tester, () => find.text('dark').evaluate().isNotEmpty);
        expect(find.text('light'), findsNothing);
      },
    );
  }
}
