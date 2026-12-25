import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/settings/web_search_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:buddy/services/search/search_service_provider.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/missing_key_banner.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

class _Store implements SecureKeyStore {
  final Map<String, String> values = {};
  @override
  Future<String?> read(String ref) async => values[ref];
  @override
  Future<void> write(String ref, String secret) async {
    values[ref] = secret;
  }

  @override
  Future<void> delete(String ref) async {
    values.remove(ref);
  }

  @override
  Future<bool> has(String ref) async => values.containsKey(ref);
}

const _provider = ent.Provider(
  id: 'p',
  name: 'Gateway',
  kind: ProviderKind.openAiCompatible,
  baseUrl: 'https://example.test',
  keyRef: 'p.key',
  keyPreview: '1234…6789',
);
void main() {
  setUpAll(() async {
    await loadRealFonts(materialIcons: true);
    final font = FontLoader('monospace')
      ..addFont(
        Future.value(
          ByteData.sublistView(
            File(
              '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
            ).readAsBytesSync(),
          ),
        ),
      );
    await font.load();
  });
  test('SET-42.10 source catalog persists owner wording', () {
    final en =
        jsonDecode(File('lib/l10n/app_en.arb').readAsStringSync())
            as Map<String, dynamic>;
    expect(en['notificationsBanner'], contains("Clear them when you're done."));
  });
  test('XC-61.2 source catalog uses access token terminology', () {
    final zh =
        jsonDecode(File('lib/l10n/app_zh.arb').readAsStringSync())
            as Map<String, dynamic>;
    expect(zh['weatherTokenLabel'], 'WAQI 令牌');
  });
  for (final locale in ['en', 'zh']) {
    testWidgets('SET-42.5 actual Edit provider and Web search masks $locale', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final db = AppDatabase(NativeDatabase.memory());
      final repo = ProviderRepo(db);
      final store = _Store();
      final search = SearchConfigRepo(SettingsRepo(db), store);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providerRepoProvider.overrideWithValue(repo),
          secureKeyStoreProvider.overrideWithValue(store),
          searchConfigRepoProvider.overrideWithValue(search),
          speechCatalogProvider.overrideWith((ref) async => const []),
          ocrCatalogProvider.overrideWith((ref) async => const []),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      final l10n = lookupAppLocalizations(Locale(locale));
      const keys = [
        '1234567',
        '123456789',
        '123456789012',
        '1234567890123456789012345678901234567890',
      ];
      Future<void> shot(String name) async {
        final path = Platform.environment['R79_SHOTS'];
        if (path == null) return;
        await tester.pump();
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('shot')),
        );
        await tester.runAsync(() async {
          final image = await boundary.toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await Directory(path).create(recursive: true);
          await File(
            '$path/${name}_$locale.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }

      for (final key in keys) {
        final preview = maskSecret(key)!;
        await repo.upsertProvider(
          ent.Provider(
            id: 'p',
            name: 'Gateway',
            kind: ProviderKind.openAiCompatible,
            baseUrl: 'https://example.test',
            keyRef: 'p.key',
            keyPreview: preview,
          ),
        );
        store.values['p.key'] = key;
        container.invalidate(providersControllerProvider);
        await container.read(providersControllerProvider.future);
        await tester.pumpWidget(
          RepaintBoundary(
            key: const ValueKey('shot'),
            child: l10nProviderHost(
              container,
              const ProvidersScreen(),
              locale: Locale(locale),
              theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (find.text(l10n.providerEdit).evaluate().isEmpty) {
          await tester.tap(find.text('Gateway'));
          await tester.pumpAndSettle();
        }
        await tester.tap(find.text(l10n.providerEdit).first);
        await tester.pumpAndSettle();
        expect(
          find.byWidgetPredicate(
            (w) => w is TextField && w.decoration?.hintText == preview,
          ),
          findsOneWidget,
        );
        await shot('edit_${key.length}');
        await tester.tap(find.text(l10n.actionCancel));
        await tester.pumpAndSettle();
        await search.addKey('tavily', key);
      }
      await tester.pumpWidget(
        RepaintBoundary(
          key: const ValueKey('shot'),
          child: l10nProviderHost(
            container,
            const WebSearchSettingsScreen(),
            locale: Locale(locale),
            theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.webSearchApiKeys).first);
      await tester.pumpAndSettle();
      await shot('web_7_9_12_40');
      for (final key in keys) {
        expect(find.text(maskSecret(key)!), findsWidgets);
      }
    });
  }
  test('SET-42.5 owner mask boundaries and missing key', () {
    expect(maskSecret(null), isNull);
    expect(maskSecret(''), isNull);
    expect(maskSecret('1234567'), '••••');
    expect(maskSecret('12345678'), '••••5678');
    expect(maskSecret('123456789'), '••••6789');
    expect(maskSecret('123456789012'), '••••9012');
    expect(maskSecret('123456789012345'), '••••2345');
    expect(maskSecret('1234567890123456'), '1234…3456');
    expect(maskSecret('1234567890123456789012345678901234567890'), '1234…7890');
  });
  test(
    'SET-42.5 startup remasks stored previews and preserves credentials',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = ProviderRepo(db);
      final store = _Store()..values['p.key'] = '123456789';
      await repo.upsertProvider(_provider);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providerRepoProvider.overrideWithValue(repo),
          secureKeyStoreProvider.overrideWithValue(store),
        ],
      );
      await container.read(providersControllerProvider.future);
      expect(
        (await repo.allProviders()).firstWhere((p) => p.id == 'p').keyPreview,
        '••••6789',
      );
      expect(await store.read('p.key'), '123456789');
      expect(await repo.getMeta('provider_key_masks_v2'), 'true');
      container.dispose();
      await db.close();
    },
  );
  test('SET-42.10 and XC-61.2 use chosen catalog words', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final zh = lookupAppLocalizations(const Locale('zh'));
    expect(
      en.notificationsBanner,
      "Alerts about web-search limits, key issues, and system events appear here. Clear them when you're done.",
    );
    for (final text in [
      zh.weatherGetFreeToken,
      zh.weatherTokenLabel,
      zh.weatherTokenHint,
      zh.weatherShowToken,
      zh.weatherHideToken,
      zh.weatherAqiWaqiDesc,
      zh.weatherAqiTooltipModelNoToken,
      zh.weatherAqiTooltipTokenRejected,
    ]) {
      expect(text, contains('令牌'));
      expect(text, isNot(contains('Token')));
    }
    expect(zh.modelContextWindowOpt, contains('Token'));
  });
  testWidgets('SET-42.14 banner no longer adds obsolete top gap', (
    tester,
  ) async {
    await tester.pumpWidget(
      l10nHost(const Scaffold(body: MissingKeyBanner(providers: [_provider]))),
    );
    final padding = tester.widget<Padding>(
      find
          .ancestor(
            of: find.byType(DecoratedBox).first,
            matching: find.byType(Padding),
          )
          .first,
    );
    expect(padding.padding, const EdgeInsets.only(bottom: 8));
  });
  for (final locale in ['en', 'zh']) {
    for (final speech in [false, true]) {
      testWidgets(
        'SET-42.4 no matches $locale speech=$speech; SET-42.17 tab inset',
        (tester) async {
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final dialog = speech
              ? BrowseModelsDialog.entries(
                  provider: _provider,
                  existing: const {},
                  fetchEntries: (_) async => [
                    BrowseModelEntry(apiName: 'nova-3', kind: ModelKind.stt),
                    BrowseModelEntry(apiName: 'aura-2', kind: ModelKind.tts),
                  ],
                  onAddEntry: (_) async => true,
                )
              : BrowseModelsDialog(
                  provider: _provider,
                  existing: const {},
                  fetch: (_) async => ['gpt-4o', 'gpt-4.1', 'o3'],
                  onAdd: (_) async {},
                );
          await tester.pumpWidget(
            l10nHost(Scaffold(body: dialog), locale: Locale(locale)),
          );
          await tester.pumpAndSettle();
          if (speech) {
            expect(
              tester.widget<TabBar>(find.byType(TabBar)).padding,
              const EdgeInsets.symmetric(horizontal: 16),
            );
          }
          await tester.enterText(
            find.byType(TextField),
            speech ? 'whisper' : 'claude',
          );
          await tester.pumpAndSettle();
          final l10n = lookupAppLocalizations(Locale(locale));
          expect(find.text(l10n.modelSearchNoMatches), findsWidgets);
          if (speech) {
            await tester.tap(find.byType(Tab).last);
            await tester.pumpAndSettle();
            expect(find.text(l10n.modelSearchNoMatches), findsWidgets);
          }
        },
      );
    }
  }
  test('SET-42.1 keeps selected target rule', () {
    final navigation = File(
      'lib/features/settings/navigation_settings_screen.dart',
    ).readAsStringSync();
    expect(navigation, contains('static const double target = 32'));
    expect(navigation, contains('HitTestBehavior.opaque'));
  });
  test('SET-42.15 keeps selected section gap rules', () {
    final about = File(
      'lib/features/settings/about_settings_screen.dart',
    ).readAsStringSync();
    expect(
      about,
      contains(
        'const SizedBox(height: AppSpacing.lg),\n            const DeleteAllDataSection()',
      ),
    );
    final server = File(
      'lib/features/settings/mcp/mcp_server_detail_screen.dart',
    ).readAsStringSync();
    expect(
      server,
      contains(
        'const SizedBox(height: AppSpacing.lg),\n        SettingsSectionLabel(label: l10n.mcpSettingsToolsLabel)',
      ),
    );
  });
}
