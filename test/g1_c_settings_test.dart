import 'dart:ui' show Tristate;

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:buddy/ui/widgets/form_dialog.dart';
import 'package:buddy/ui/widgets/provider_connection_fields.dart';
import 'package:buddy/ui/widgets/tag_color_swatch.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _SaveController extends ProvidersController {
  int saves = 0;
  @override
  Future<ProvidersState> build() async => const ProvidersState();
  @override
  Future<void> addProvider({
    required String name,
    required ProviderKind kind,
    required String apiKey,
    String? baseUrl,
    Map<String, String> extraHeaders = const {},
  }) async => saves++;
}

void main() {
  testWidgets('tag swatch exposes selection and tap activation', (
    tester,
  ) async {
    var tapped = false;
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: TagColorSwatch(
            color: 0xff123456,
            selected: true,
            onTap: () => tapped = true,
          ),
        ),
      ),
    );
    final node = tester.getSemantics(find.byType(TagColorSwatch));
    expect(node.flagsCollection.isSelected, Tristate.isTrue);
    final swatch = find.byType(TagColorSwatch);
    expect(tester.getSize(swatch), const Size(48, 48));
    final paint = find.descendant(of: swatch, matching: find.byType(Material));
    expect(tester.getSize(paint), const Size(28, 28));
    final hit = tester.getRect(swatch);
    await tester.tapAt(Offset(hit.left + 1, hit.center.dy));
    expect(tapped, isTrue);
    tapped = false;
    await tester.tap(find.byType(TagColorSwatch));
    expect(tapped, isTrue);
    semantics.dispose();
  });
  testWidgets('cloud Add uses the controller save seam', (tester) async {
    final controller = _SaveController();
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providersControllerProvider.overrideWith(() => controller),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    addTearDown(container.dispose);
    FlutterSecureStorage.setMockInitialValues({});
    await container.read(providersControllerProvider.future);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const SingleChildScrollView(child: CloudSpeechModelsSection()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add cloud provider'));
    await tester.pumpAndSettle();
    final fields = tester.widget<ProviderConnectionFields>(
      find.byType(ProviderConnectionFields),
    );
    await tester.enterText(
      find.byWidgetPredicate(
        (w) => w is TextField && w.controller == fields.name,
      ),
      'Cloud',
    );
    await tester.enterText(
      find.byWidgetPredicate(
        (w) => w is TextField && w.controller == fields.apiKey,
      ),
      'key',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add').last);
    await tester.pumpAndSettle();
    expect(controller.saves, 1);
  });
  testWidgets('provider Edit offers a draft connection test', (tester) async {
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
    await container.read(providersControllerProvider.future);
    await container
        .read(providersControllerProvider.notifier)
        .addProvider(name: 'Account', kind: ProviderKind.openai, apiKey: 'key');
    await tester.pumpWidget(
      l10nProviderHost(container, const ProvidersScreen()),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Account').first);
    await tester.pump(const Duration(seconds: 1));
    await tester.ensureVisible(find.text('Edit').first);
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Edit').first);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Test connection'), findsOneWidget);
  });
  for (final cloud in [false, true]) {
    testWidgets(
      '${cloud ? 'cloud' : 'LLM'} Add requires a key and defaults the name',
      (tester) async {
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
        await container.read(providersControllerProvider.future);
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            cloud
                ? const SingleChildScrollView(child: CloudSpeechModelsSection())
                : const ProvidersScreen(),
          ),
        );
        await tester.pump(const Duration(seconds: 1));
        if (cloud) {
          await tester.tap(find.text('Add cloud provider'));
        } else {
          await tester.tap(find.byKey(const Key('addLanguageProvider')));
        }
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          tester.widget<FormDialog>(find.byType(FormDialog)).submitEnabled,
          isFalse,
        );
        final fields = tester.widget<ProviderConnectionFields>(
          find.byType(ProviderConnectionFields),
        );
        final keyField = find.byWidgetPredicate(
          (w) => w is TextField && w.controller == fields.apiKey,
        );
        await tester.enterText(keyField, '  sk-example-key  ');
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.text('Add').last);
        await tester.pump(const Duration(milliseconds: 400));
        final state = await container.read(providersControllerProvider.future);
        final provider = state.providers.firstWhere((p) => p.keyRef.isNotEmpty);
        expect(provider.name, cloud ? 'OpenAI-compatible' : 'OpenAI');
        expect(
          await container.read(secureKeyStoreProvider).read(provider.keyRef),
          'sk-example-key',
        );
        if (cloud) expect(provider.extraHeaders['x-voice-vendor'], 'openai');
      },
    );
  }
  testWidgets(
    'AppSwitch toggles throughout its 48px target with a compact visual',
    (tester) async {
      bool? result;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: AppSwitch(
                  label: 'Setting',
                  value: false,
                  onChanged: (v) => result = v,
                ),
              ),
            ),
          ),
        ),
      );
      final target = find.byType(AppSwitch);
      final size = tester.getSize(target);
      final painted = tester.getSize(
        find.descendant(of: target, matching: find.byType(FittedBox)),
      );
      // Extra whitespace belongs to the switch's accessible hit target.
      expect(size.width, greaterThanOrEqualTo(48));
      expect(size.height, greaterThanOrEqualTo(48));
      expect(painted.width, lessThan(size.width));
      await tester.tapAt(tester.getTopLeft(target) + const Offset(2, 2));
      expect(result, isTrue);
    },
  );
}
