import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  testWidgets('Providers & Models owns all titled model categories', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('model-sections');
    addTearDown(() => dir.deleteSync(recursive: true));
    PathProviderPlatform.instance = _Paths(dir.path);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(ProviderRepo(db)),
        speechCatalogProvider.overrideWith((ref) => Future.value(const [])),
        ocrCatalogProvider.overrideWith(
          (ref) => Future.value([
            const OcrCatalogEntry(model: OcrModelCatalog.ppOcrV6),
          ]),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      l10nProviderHost(container, const ProvidersScreen()),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('LANGUAGE MODELS'), findsOneWidget);
    final addLanguageProvider = find.byKey(const Key('addLanguageProvider'));
    expect(addLanguageProvider, findsOneWidget);
    expect(find.text('VOICE & SPEECH MODELS'), findsNothing);
    await tester.ensureVisible(addLanguageProvider);
    await tester.tap(addLanguageProvider);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(Dialog), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.scrollUntilVisible(
      find.text('VOICE INPUT (SPEECH-TO-TEXT)'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('VOICE INPUT (SPEECH-TO-TEXT)'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('OCR MODELS'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('OCR MODELS'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('PP-OCRv6'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('PP-OCRv6'), findsOneWidget);
  });

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets(
      'language provider action creates additional providers ($locale)',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync('language-providers');
        addTearDown(() => dir.deleteSync(recursive: true));
        final priorPaths = PathProviderPlatform.instance;
        PathProviderPlatform.instance = _Paths(dir.path);
        addTearDown(() => PathProviderPlatform.instance = priorPaths);
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final keys = _Keys();
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            providerRepoProvider.overrideWithValue(ProviderRepo(db)),
            secureKeyStoreProvider.overrideWithValue(keys),
            speechCatalogProvider.overrideWith((ref) => Future.value(const [])),
            ocrCatalogProvider.overrideWith((ref) => Future.value(const [])),
          ],
        );
        addTearDown(container.dispose);
        final l10n = await AppLocalizations.delegate.load(locale);
        await container.read(providersControllerProvider.future);
        await tester.pumpWidget(
          l10nProviderHost(container, const ProvidersScreen(), locale: locale),
        );
        await tester.pump(const Duration(milliseconds: 300));
        for (final name in ['Account One', 'Account Two']) {
          final add = find.byKey(const Key('addLanguageProvider'));
          // Centred, not just visible: ensureVisible can park the row at the
          // list's top edge, under the app bar, where a tap hits the title.
          await tester.scrollUntilVisible(
            add,
            200,
            scrollable: find
                .descendant(
                  of: find.byType(ProvidersScreen),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          await tester.pump();
          await tester.tap(add);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          await tester.enterText(
            find.widgetWithText(TextField, l10n.providerName),
            name,
          );
          await tester.enterText(
            find.widgetWithText(TextField, l10n.providerApiKey),
            'test-provider-key',
          );
          await tester.pump();
          await tester.tap(
            find.widgetWithText(FilledButton, l10n.providerSubmitAdd),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        }
        final state = await container.read(providersControllerProvider.future);
        final added = state.providers.where(
          (p) => p.name.startsWith('Account '),
        );
        expect(added, hasLength(2));
        for (final provider in added) {
          expect(provider.extraHeaders, isEmpty);
          expect(provider.kind, ProviderKind.openai);
          expect(await keys.read(provider.keyRef), 'test-provider-key');
        }
      },
    );
  }
}

class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  @override
  Future<void> write(String keyRef, String value) async {
    values[keyRef] = value;
  }

  @override
  Future<String?> read(String keyRef) async => values[keyRef];
  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
  @override
  Future<void> delete(String keyRef) async {
    values.remove(keyRef);
  }
}
