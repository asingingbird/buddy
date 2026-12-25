import 'dart:io';

import 'package:buddy/app/app_restart_scope.dart';
import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/settings/widgets/delete_all_data_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/notification_toast_scope.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
  @override
  Future<String?> getTemporaryPath() async => dir;
  @override
  Future<String?> getApplicationDocumentsPath() async => dir;
  @override
  Future<String?> getApplicationCachePath() async => dir;
}

class _Keys implements SecureKeyStore {
  final values = <String, String>{'p1.key': 'sk-secret'};

  @override
  Future<void> write(String keyRef, String secret) async =>
      values[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async => values[keyRef];
  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);
  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
}

/// Deleting all data cannot be undone, so it must take a deliberate action:
/// the destructive button stays disabled until the confirmation word is typed.
void main() {
  late AppDatabase db;
  late _Keys keys;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    keys = _Keys();
    await db
        .into(db.appMeta)
        .insert(AppMetaCompanion.insert(key: 'ui.theme', value: 'dark'));
  });
  tearDown(() => db.close());

  Future<void> pump(WidgetTester tester) async {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(keys),
      ],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const SingleChildScrollView(child: DeleteAllDataSection()),
      ),
    );
    await tester.pumpAndSettle();
  }

  FilledButton confirm(WidgetTester tester) => tester.widget<FilledButton>(
    find.widgetWithText(FilledButton, 'Delete everything'),
  );

  testWidgets('the delete button is disabled until DELETE is typed', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(find.text('Delete all data'));
    await tester.pumpAndSettle();

    expect(find.text('Delete all data?'), findsOneWidget);
    expect(confirm(tester).onPressed, isNull);

    await tester.enterText(find.byType(TextField), 'delete');
    await tester.pump();
    expect(confirm(tester).onPressed, isNull, reason: 'case matters');

    await tester.enterText(find.byType(TextField), 'DELETE');
    await tester.pump();
    expect(confirm(tester).onPressed, isNotNull);
  });

  testWidgets('the result message survives the restart after a wipe', (
    tester,
  ) async {
    await tester.pumpWidget(
      AppRestartScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(keys),
        ],
        child: Consumer(
          builder: (context, ref, _) => MaterialApp(
            locale: const Locale('en'),
            builder: (_, child) =>
                NotificationToastScope(child: AppRestartReady(child: child!)),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const Scaffold(
              body: SingleChildScrollView(child: DeleteAllDataSection()),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Delete all data'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'DELETE');
    await tester.pump();
    final root = Directory.systemTemp.createTempSync('wipe-ui');
    addTearDown(() => root.delete(recursive: true));
    PathProviderPlatform.instance = _FakePathProvider(root.path);
    await tester.tap(find.text('Delete everything'));
    // The wipe does real file and database I/O, which the fake test clock
    // never completes on its own: each step needs real time, then a pump.
    // Stop once the restarted app shows the result.
    for (var i = 0; i < 200; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      if (find.text('All data deleted.').evaluate().isNotEmpty) break;
    }

    expect(find.text('All data deleted.'), findsOneWidget);
    expect(await db.select(db.appMeta).get(), isEmpty);
  });

  testWidgets('cancelling leaves every key and row in place', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Delete all data'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(keys.values, isNotEmpty);
    expect(await db.select(db.appMeta).get(), isNotEmpty);
  });
}
