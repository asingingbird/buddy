import 'dart:async';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/settings/backup/backup_export_screen.dart';
import 'package:buddy/features/settings/backup/widgets/backup_history_scope_row.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/config/config_service_provider.dart';
import 'package:buddy/services/crypto/common_passwords.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'l10n_host.dart';

class BackupTestPaths extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  BackupTestPaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
  @override
  Future<String?> getTemporaryPath() async => path;
}

class BackupTestPicker extends FileSelectorPlatform
    with MockPlatformInterfaceMixin {
  String? savePath;
  String? openPath;
  Completer<FileSaveLocation?>? pendingSave;
  int saves = 0;
  int opens = 0;

  /// The folder each open dialog opened in.
  final openedIn = <String?>[];
  List<XTypeGroup>? types;

  /// The name the last save dialog offered.
  String? suggestedName;
  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    saves++;
    types = acceptedTypeGroups;
    suggestedName = options.suggestedName;
    if (pendingSave case final pending?) return pending.future;
    return savePath == null ? null : FileSaveLocation(savePath!);
  }

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    opens++;
    openedIn.add(initialDirectory);
    types = acceptedTypeGroups;
    return openPath == null ? null : XFile(openPath!);
  }
}

class _DelayedPreviewConfig extends ConfigService {
  _DelayedPreviewConfig(Ref ref, this.delay)
    : super(
        ref.read(providerRepoProvider),
        ref.read(sessionRepoProvider),
        ref.read(drawingsRepoProvider),
        ref.read(attachmentStoreProvider),
        null,
        ref.read(settingsRepoProvider),
      );
  final Duration delay;
  @override
  Future<String> exportConfig({
    bool includeProviders = true,
    bool includeSettings = true,
    bool withKeys = false,
  }) async {
    await Future<void>.delayed(delay);
    return super.exportConfig(
      includeProviders: includeProviders,
      includeSettings: includeSettings,
      withKeys: withKeys,
    );
  }
}

class BackupUiFixture {
  late Directory root;
  late AppDatabase db;
  late ProviderContainer container;
  late PathProviderPlatform previousPaths;
  late FileSelectorPlatform previousPicker;
  final picker = BackupTestPicker();

  Future<void> init(
    WidgetTester tester, {
    Duration previewDelay = Duration.zero,
    List<Override> overrides = const [],
  }) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('buddy-backup-ui-');
      previousPaths = PathProviderPlatform.instance;
      previousPicker = FileSelectorPlatform.instance;
      PathProviderPlatform.instance = BackupTestPaths(root.path);
      FileSelectorPlatform.instance = picker;
      FlutterSecureStorage.setMockInitialValues({});
      db = AppDatabase(NativeDatabase.memory());
      await db.customSelect('SELECT 1').get();
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
          if (previewDelay != Duration.zero)
            configServiceProvider.overrideWith(
              (ref) => _DelayedPreviewConfig(ref, previewDelay),
            ),
          ...overrides,
        ],
      );
      await CommonPasswords.load();
    });
    addTearDown(
      () => tester.runAsync(() async {
        await tester.pumpWidget(const SizedBox());
        container.dispose();
        await db.close();
        PathProviderPlatform.instance = previousPaths;
        FileSelectorPlatform.instance = previousPicker;
        await root.delete(recursive: true);
      }),
    );
  }

  Future<void> pump(
    WidgetTester tester,
    Widget widget, {
    Locale locale = const Locale('en'),
    Size size = const Size(1000, 1600),
    ThemeData? theme,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await tester.pumpWidget(
        l10nProviderHost(container, widget, locale: locale, theme: theme),
      );
      await tester.pump();
    });
    if (widget is BackupExportScreen) {
      await backupWait(
        tester,
        () => find.byType(LinearProgressIndicator).evaluate().isEmpty,
      );
    }
    await tester.pumpAndSettle();
  }

  Future<File> backup(
    WidgetTester tester, {
    bool keys = false,
    bool providers = false,
  }) async {
    late File file;
    await tester.runAsync(() async {
      file = File('${root.path}/restore.bbk');
      await container.read(settingsRepoProvider).setString('ui.theme', 'dark');
      if (keys) {
        await container
            .read(settingsRepoProvider)
            .setString('weather.waqiToken', 'secret');
      }
      final service = container.read(configServiceProvider);
      final plan = await service.prepareBackup(
        BackupSelection(
          providers: providers,
          secrets: keys,
          settings: true,
          chatIds: null,
        ),
      );
      await service.exportBackup(
        file,
        plan,
        'Tr0ubad0ur&3',
        iterations: 100000,
      );
    });
    return file;
  }
}

Future<void> backupWait(WidgetTester tester, bool Function() predicate) async {
  for (var attempt = 0; attempt < 1200 && !predicate(); attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(
    predicate(),
    isTrue,
    reason: 'Backup UI did not reach the expected state',
  );
}

Finder backupCheckbox(String label) => find
    .descendant(
      of: find
          .ancestor(
            of: find.text(label),
            matching: find.byWidgetPredicate(
              (w) =>
                  w is ListTile ||
                  w is CheckboxListTile ||
                  w is BackupHistoryScopeRow,
            ),
          )
          .first,
      matching: find.byType(Checkbox),
    )
    .first;

Future<void> backupTap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pump();
}

/// Real file/isolate work inherits the real zone from the initiating gesture.
Future<void> backupStart(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.runAsync(() async {
    await tester.tap(finder);
    await tester.pump();
  });
}

Finder backupSection(String label) => find.byWidgetPredicate(
  (w) => w is SettingsSectionLabel && w.label == label,
);

/// Flutter checks debug globals before ordinary tear-down callbacks run.
void backupTestWidgets(
  String description,
  Future<void> Function(WidgetTester) body, {
  bool skip = false,
}) {
  testWidgets(description, (tester) async {
    try {
      await body(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }, skip: skip);
}
