import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/speech/speaker.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:buddy/features/weather/weather_location.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/ui/widgets/model_tags_dialog.dart';
import 'package:buddy/ui/widgets/rename_dialog.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// Every form's action is greyed until each required field holds more than
/// spaces, and Enter in a blank field does nothing: Weather's Add a city,
/// Rename (whose title must also differ from the current one), Manage tags'
/// Add tag, a model's Tags dialog's Add and the speaker form's Save (owner,
/// 2026-11-25, XC-70.5 A; the MCP server's key dialog is built apart).
/// Before, each kept its action live over a blank field, and pressing it did
/// nothing and said nothing.

class _Keys implements SecureKeyStore {
  @override
  Future<String?> read(String ref) async => null;
  @override
  Future<void> write(String ref, String secret) async {}
  @override
  Future<void> delete(String ref) async {}
  @override
  Future<bool> has(String ref) async => false;
}

/// Whether the filled button named [label] can be pressed.
bool enabled(WidgetTester tester, String label) => tester
    .widget<FilledButton>(find.widgetWithText(FilledButton, label).last)
    .enabled;

void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  void window(WidgetTester tester) {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    final lang = locale.languageCode;

    testWidgets("Weather's Add a city: Add greyed until a city is typed, "
        'Enter in a blank field keeps the dialog ($lang)', (tester) async {
      window(tester);
      tester.platformDispatcher.localesTestValue = [locale];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      FlutterSecureStorage.setMockInitialValues({});
      final db = await returningUserDatabase();
      addTearDown(db.close);
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
        ],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(container: c, child: const BuddyApp()),
      );
      await tester.pumpAndSettle();
      c.read(routerProvider).go('/tools/weather');
      await tester.pumpAndSettle();
      final before = c.read(savedCitiesProvider);
      await tester.ensureVisible(find.text(l10n.weatherAddCity));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.weatherAddCity));
      await tester.pumpAndSettle();
      final city = find.widgetWithText(TextField, l10n.weatherCity);

      expect(enabled(tester, l10n.actionAdd), isFalse, reason: 'empty');
      await tester.enterText(city, '   ');
      await tester.pump();
      expect(enabled(tester, l10n.actionAdd), isFalse, reason: 'spaces');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);

      await tester.enterText(city, 'L');
      await tester.pump();
      expect(enabled(tester, l10n.actionAdd), isTrue);
      await tester.enterText(city, 'Lyon');
      await tester.tap(find.widgetWithText(FilledButton, l10n.actionAdd));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(c.read(savedCitiesProvider).length, before.length + 1);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Rename: Save greyed while the title is blank or unchanged, '
        'Enter then keeps the dialog ($lang)', (tester) async {
      window(tester);
      Object? result = 'pending';
      await tester.pumpWidget(
        l10nHost(
          Builder(
            builder: (context) => TextButton(
              onPressed: () async =>
                  result = await showRenameDialog(context, current: 'Notes'),
              child: const Text('open'),
            ),
          ),
          locale: locale,
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final field = find.byType(TextField);

      expect(enabled(tester, l10n.actionSave), isFalse, reason: 'unchanged');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text(l10n.actionRename), findsOneWidget);
      await tester.enterText(field, '');
      await tester.pump();
      expect(enabled(tester, l10n.actionSave), isFalse, reason: 'empty');
      await tester.enterText(field, '  ');
      await tester.pump();
      expect(enabled(tester, l10n.actionSave), isFalse, reason: 'spaces');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text(l10n.actionRename), findsOneWidget);
      await tester.enterText(field, ' Notes ');
      await tester.pump();
      expect(
        enabled(tester, l10n.actionSave),
        isFalse,
        reason: 'the same title once trimmed',
      );
      expect(result, 'pending');

      await tester.enterText(field, 'Trip');
      await tester.pump();
      expect(enabled(tester, l10n.actionSave), isTrue);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text(l10n.actionRename), findsNothing);
      expect(result, 'Trip');
    });

    testWidgets("Manage tags' Add tag: greyed until a name is typed, then "
        'it adds the tag and greys again ($lang)', (tester) async {
      window(tester);
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(_Keys()),
          speechCatalogProvider.overrideWith((ref) async => const []),
          ocrCatalogProvider.overrideWith((ref) async => const []),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        l10nProviderHost(c, const ProvidersScreen(), locale: locale),
      );
      await tester.pumpAndSettle();
      await tester.tap(findTooltip(l10n.providerManageTags));
      await tester.pumpAndSettle();
      final count = c.read(providersControllerProvider).value!.tags.length;
      final field = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );

      expect(enabled(tester, l10n.providerActionAddTag), isFalse);
      await tester.enterText(field, '   ');
      await tester.pump();
      expect(enabled(tester, l10n.providerActionAddTag), isFalse);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(c.read(providersControllerProvider).value!.tags, hasLength(count));

      await tester.enterText(field, 'Travel');
      await tester.pump();
      expect(enabled(tester, l10n.providerActionAddTag), isTrue);
      await tester.tap(
        find.widgetWithText(FilledButton, l10n.providerActionAddTag),
      );
      await tester.pumpAndSettle();
      expect(
        c.read(providersControllerProvider).value!.tags,
        hasLength(count + 1),
      );
      expect(
        tester.widget<TextField>(field).controller!.text,
        isEmpty,
        reason: 'cleared for the next',
      );
      expect(enabled(tester, l10n.providerActionAddTag), isFalse);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets("a model's Tags dialog's Add: greyed until a name is typed "
        '($lang)', (tester) async {
      window(tester);
      final created = <String>[];
      final tags = <ent.Tag>[];
      await tester.pumpWidget(
        ProviderScope(
          child: l10nHost(
            Builder(
              builder: (context) => TextButton(
                onPressed: () => showModelTagsDialog(
                  context: context,
                  title: 'Tags',
                  initialSelected: const {},
                  tagsOf: (_) => List.of(tags),
                  onCreateTag: (_, label, _) async {
                    created.add(label);
                    tags.add(
                      ent.Tag(id: 't$label', label: label, colorValue: 0),
                    );
                  },
                ),
                child: const Text('open'),
              ),
            ),
            locale: locale,
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final field = find.byType(TextField);

      expect(enabled(tester, l10n.modelTagsAdd), isFalse, reason: 'empty');
      await tester.enterText(field, '  ');
      await tester.pump();
      expect(enabled(tester, l10n.modelTagsAdd), isFalse, reason: 'spaces');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(created, isEmpty);

      await tester.enterText(field, 'Fresh');
      await tester.pump();
      expect(enabled(tester, l10n.modelTagsAdd), isTrue);
      await tester.tap(find.widgetWithText(FilledButton, l10n.modelTagsAdd));
      await tester.pumpAndSettle();
      expect(created, ['Fresh']);
      expect(enabled(tester, l10n.modelTagsAdd), isFalse, reason: 'cleared');
    });

    testWidgets("the speaker form's Save: greyed until both the name and the "
        'voice ID hold text ($lang)', (tester) async {
      window(tester);
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      final reported = <List<Speaker>>[];
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          SingleChildScrollView(
            child: SpeakersBlock(
              modelId: 'voices',
              onChanged: (speakers, _) => reported.add(speakers),
            ),
          ),
          locale: locale,
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ActionChip, l10n.actionAdd));
      await tester.pumpAndSettle();
      final name = find.widgetWithText(TextField, l10n.settingsVoiceName);
      final voice = find.widgetWithText(TextField, l10n.settingsVoiceId);

      expect(enabled(tester, l10n.actionSave), isFalse, reason: 'both blank');
      await tester.enterText(name, 'Alice');
      await tester.pump();
      expect(enabled(tester, l10n.actionSave), isFalse, reason: 'no voice ID');
      await tester.enterText(voice, '   ');
      await tester.pump();
      expect(enabled(tester, l10n.actionSave), isFalse, reason: 'ID spaces');
      await tester.enterText(name, ' ');
      await tester.enterText(voice, 'v-1');
      await tester.pump();
      expect(enabled(tester, l10n.actionSave), isFalse, reason: 'name blank');

      await tester.enterText(name, 'Alice');
      await tester.pump();
      expect(enabled(tester, l10n.actionSave), isTrue);
      await tester.tap(find.widgetWithText(FilledButton, l10n.actionSave));
      await tester.pumpAndSettle();
      expect(reported.last.map((s) => s.name), ['Alice']);
    });
  }
}
