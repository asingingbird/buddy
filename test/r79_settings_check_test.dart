import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:buddy/core/support_config.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/settings/about_settings_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_server_detail_screen.dart';
import 'package:buddy/features/settings/navigation_settings_screen.dart';
import 'package:buddy/features/settings/notifications_screen.dart';
import 'package:buddy/features/settings/voice_models_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/features/weather/weather_aqi_sheet.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/nav/nav_config_provider.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/missing_key_banner.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

class _Keys implements SecureKeyStore {
  bool readable = false;
  bool throwOnRead = false;
  @override
  Future<bool> has(String ref) async => readable;
  @override
  Future<String?> read(String ref) async {
    if (throwOnRead) throw const KeyringLockedException();
    return readable ? '123456789' : null;
  }

  @override
  Future<void> write(String ref, String key) async {}
  @override
  Future<void> delete(String ref) async {}
}

Future<void> _shot(WidgetTester tester, String name) async {
  final path = Platform.environment['R79_SHOTS'];
  if (path == null) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('check-shot')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    final file = File('$path/$name.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes.buffer.asUint8List());
    image.dispose();
  });
}

void main() {
  setUpAll(() async {
    await loadRealFonts(materialIcons: true);
  });
  setUp(
    () => SupportConfig.debugRunAs(
      SupportConfig(
        privacyPolicy: PolicyUrl.tryParse('https://example.test/privacy'),
      ),
    ),
  );
  tearDown(SupportConfig.debugReset);
  test(
    'Check XC-61.2 all access tokens translated, AI token counts unchanged',
    () {
      final zh =
          jsonDecode(File('lib/l10n/app_zh.arb').readAsStringSync())
              as Map<String, dynamic>;
      for (final key in [
        'weatherAqiWaqiDesc',
        'weatherTokenLabel',
        'weatherTokenHint',
        'weatherGetFreeToken',
        'weatherShowToken',
        'weatherHideToken',
        'weatherAqiTooltipModelNoToken',
        'weatherAqiTooltipTokenRejected',
      ]) {
        expect(zh[key], contains('令牌'), reason: key);
        expect(zh[key], isNot(contains('Token')), reason: key);
      }
      for (final key in [
        'translateErrorOutputLimit',
        'modelMaxTokensOpt',
        'modelContextWindowOpt',
        'agentSizeEveryMessage',
        'agentSizeContext',
        'agentTokens',
        'chatReplyLimit',
        'chatThinkingUsedOutputLimit',
        'mcpAgentServerTokens',
        'drawSkillsSizeEveryPrompt',
        'chatSkillsTokens',
        'chatSkillsSizeEveryMessage',
      ]) {
        expect(zh[key], contains('Token'), reason: key);
      }
    },
  );
  for (final throwing in [false, true]) {
    test(
      'Check SET-42.5 unavailable startup hides preview then retries throwing=$throwing',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        final repo = ProviderRepo(db);
        final keys = _Keys()
          ..readable = throwing
          ..throwOnRead = throwing;
        await repo.upsertProvider(
          const ent.Provider(
            id: 'p',
            name: 'Gateway',
            kind: ProviderKind.openAiCompatible,
            baseUrl: 'https://example.test',
            keyRef: 'p.key',
            keyPreview: '1234…6789',
          ),
        );
        ProviderContainer device() => ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            secureKeyStoreProvider.overrideWithValue(keys),
          ],
        );
        var c = device();
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        await c.read(providersControllerProvider.future);
        expect(
          (await repo.allProviders())
              .singleWhere((p) => p.id == 'p')
              .keyPreview,
          '••••',
        );
        c.dispose();
        keys.readable = true;
        keys.throwOnRead = false;
        c = device();
        await c.read(providersControllerProvider.future);
        expect(
          (await repo.allProviders())
              .singleWhere((p) => p.id == 'p')
              .keyPreview,
          '••••6789',
        );
        expect(await keys.read('p.key'), '123456789');
      },
    );
  }
  for (final language in ['en', 'zh']) {
    for (final surface in [
      'notifications',
      'weather',
      'browse',
      'mcp',
      'speech',
      'providers',
    ]) {
      testWidgets('Check rendered $surface $language', (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            secureKeyStoreProvider.overrideWithValue(_Keys()),
            unusedSpeechModelsProvider.overrideWith((_) async => []),
            speechCatalogProvider.overrideWith((_) async => []),
            ocrCatalogProvider.overrideWith((_) async => []),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        if (surface == 'mcp') {
          await McpServerRepo(db).upsert(
            McpServerConfig(
              id: 's',
              title: 'Context7',
              url: 'https://mcp.context7.com/mcp',
              createdAt: DateTime(2026),
            ),
          );
        }
        if (surface == 'providers') {
          await ProviderRepo(db).upsertProvider(
            const ent.Provider(
              id: 'p',
              name: 'Gateway',
              kind: ProviderKind.openAiCompatible,
              baseUrl: 'https://example.test',
              keyRef: 'p.key',
            ),
          );
        }
        final l = lookupAppLocalizations(Locale(language));
        final Widget page = switch (surface) {
          'notifications' => const NotificationsScreen(),
          'providers' => const ProvidersScreen(),
          'weather' => Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => AqiSettingsSheet.show(context),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
          'browse' => Scaffold(
            body: BrowseModelsDialog.entries(
              provider: const ent.Provider(
                id: 'p',
                name: 'Gateway',
                kind: ProviderKind.openAiCompatible,
                baseUrl: 'https://example.test',
                keyRef: 'p.key',
              ),
              existing: const {},
              fetchEntries: (_) async => [
                BrowseModelEntry(apiName: 'nova-3', kind: ModelKind.stt),
                BrowseModelEntry(apiName: 'aura-2', kind: ModelKind.tts),
              ],
              onAddEntry: (_) async => true,
            ),
          ),
          'mcp' => const McpServerDetailScreen(serverId: 's'),
          _ => Scaffold(
            body: SingleChildScrollView(
              child: VoiceModelsSection(
                catalog: AsyncData([
                  for (final id in [
                    'sherpa-sensevoice-int8',
                    'sherpa-kokoro-multi-lang-v1_0',
                  ])
                    CatalogEntry(model: SpeechModelCatalog.byId(id)!),
                ]),
              ),
            ),
          ),
        };
        await tester.pumpWidget(
          RepaintBoundary(
            key: const ValueKey('check-shot'),
            child: l10nProviderHost(
              c,
              page,
              locale: Locale(language),
              theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
            ),
          ),
        );
        for (var i = 0; i < 5; i++) {
          await tester.runAsync(pumpEventQueue);
          await tester.pump();
        }
        await tester.pumpAndSettle();
        if (surface == 'weather') {
          await tester.tap(find.text('Open'));
          await tester.pumpAndSettle();
          expect(find.text(l.weatherTokenLabel), findsOneWidget);
        }
        if (surface == 'browse') {
          await tester.enterText(find.byType(TextField), 'whisper');
          await tester.pumpAndSettle();
        }
        await _shot(tester, '${surface}_390_$language');
        if (surface == 'notifications') {
          expect(find.text(l.notificationsBanner), findsOneWidget);
        }
        if (surface == 'browse') {
          final tab = tester.getRect(find.byType(TabBar));
          final field = tester.getRect(find.byType(TextField));
          final pad =
              (tester.widget<TabBar>(find.byType(TabBar)).padding ??
                      EdgeInsets.zero)
                  .resolve(TextDirection.ltr);
          expect(tab.left + pad.left, field.left);
          expect(tab.right - pad.right, field.right);
          expect(find.text(l.modelSearchNoMatches), findsWidgets);
        }
        if (surface == 'providers') {
          final label = find.byWidgetPredicate(
            (w) =>
                w is SettingsSectionLabel &&
                w.label == l.providerCategoryLanguageModels,
          );
          final banner = find
              .descendant(
                of: find.byType(MissingKeyBanner),
                matching: find.byType(DecoratedBox),
              )
              .first;
          expect(
            tester.getTopLeft(banner).dy - tester.getBottomLeft(label).dy,
            closeTo(8, 0.1),
          );
        }
        if (surface == 'mcp' || surface == 'speech') {
          final names = surface == 'mcp'
              ? [l.mcpSettingsToolsLabel]
              : [
                  l.settingsVoiceReadAloudTts,
                  l.settingsVoiceCloudSpeechOptional,
                ];
          for (final name in names) {
            final label = find.byWidgetPredicate(
              (w) => w is SettingsSectionLabel && w.label == name,
            );
            await tester.ensureVisible(label);
            await tester.pumpAndSettle();
            final top = tester.getTopLeft(label).dy;
            final bottoms = [
              for (final e in find.byType(SettingsCard).evaluate())
                tester.getBottomLeft(find.byElementPredicate((x) => x == e)).dy,
            ].where((b) => b < top).toList()..sort();
            expect(top - bottoms.last, closeTo(24, 0.1), reason: name);
          }
        }
        expect(tester.takeException(), isNull);
      });
    }
  }
  for (final language in ['en', 'zh']) {
    for (final width in [390.0, 1000.0]) {
      testWidgets(
        'Check SET-42.1 badge ring tap and named target $language $width',
        (tester) async {
          tester.view.physicalSize = Size(width, 900);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final db = AppDatabase(NativeDatabase.memory());
          await SettingsRepo(db).setString(
            'nav.bar.config',
            jsonEncode({
              'visible': ['chat', 'draw', 'settings'],
              'hidden': <String>[],
            }),
          );
          final c = ProviderContainer(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
          );
          addTearDown(() async {
            c.dispose();
            await db.close();
          });
          await tester.pumpWidget(
            RepaintBoundary(
              key: const ValueKey('check-shot'),
              child: l10nProviderHost(
                c,
                const NavigationSettingsScreen(),
                locale: Locale(language),
                theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
              ),
            ),
          );
          for (var i = 0; i < 5; i++) {
            await tester.runAsync(pumpEventQueue);
            await tester.pump();
          }
          await tester.pumpAndSettle();
          final l = AppLocalizations.of(
            tester.element(find.byType(NavigationSettingsScreen)),
          );
          final target = find.byWidgetPredicate(
            (w) =>
                w is Semantics &&
                w.properties.label == l.navigationRemoveTool(l.navDraw),
          );
          expect(target, findsOneWidget);
          final rect = tester.getRect(target);
          await _shot(tester, 'nav_${width.toInt()}_$language');
          expect(rect.size, const Size(32, 32));
          // The upper-left corner of the opaque square is outside the 22px circle.
          await tester.tapAt(rect.topLeft + const Offset(1, 1));
          await tester.pumpAndSettle();
          expect(c.read(navConfigProvider).visible, isNot(contains('draw')));
          expect(tester.takeException(), isNull);
        },
      );
    }
    testWidgets('Check SET-42.15 About card-to-heading gaps $language', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        RepaintBoundary(
          key: const ValueKey('check-shot'),
          child: l10nProviderHost(
            c,
            const AboutSettingsScreen(),
            locale: Locale(language),
            theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final l = AppLocalizations.of(
        tester.element(find.byType(AboutSettingsScreen)),
      );
      await _shot(tester, 'about_390_$language');
      // Application is About's first section since 2026-11-26 (Check for
      // updates and Help); the sections after a card are these.
      for (final name in [l.aboutSupportSection, l.aboutDeleteAllSection]) {
        final label = find.byWidgetPredicate(
          (w) => w is SettingsSectionLabel && w.label == name,
        );
        await tester.ensureVisible(label);
        await tester.pumpAndSettle();
        final top = tester.getTopLeft(label).dy;
        final bottoms = [
          for (final element in find.byType(SettingsCard).evaluate())
            tester
                .getBottomLeft(find.byElementPredicate((e) => e == element))
                .dy,
        ].where((bottom) => bottom < top).toList()..sort();
        expect(top - bottoms.last, closeTo(24, 0.1), reason: name);
      }
    });
  }
  test('Check SET-42.15 each other section has independently pinned spacing', () {
    final server = File(
      'lib/features/settings/mcp/mcp_server_detail_screen.dart',
    ).readAsStringSync();
    expect(
      server,
      contains(
        'const SizedBox(height: AppSpacing.lg),\n        SettingsSectionLabel(label: l10n.mcpSettingsToolsLabel)',
      ),
    );
    final voice = File(
      'lib/features/settings/voice_models_screen.dart',
    ).readAsStringSync();
    expect(voice, contains('? AppSpacing.md'));
    expect(voice, contains('cloudFollowsCard ? AppSpacing.md : AppSpacing.lg'));
    // The list's markup is shared with OCR's since 2026-11-24.
    final unused = File(
      'lib/features/settings/widgets/unused_model_cards.dart',
    ).readAsStringSync();
    // SET-43.4 A supersedes the fixed md gap: md after a real TTS card,
    // lg after loading/error/no card; pending unused rows do not create a heading.
    expect(
      unused,
      contains('SizedBox(height: followsCard ? AppSpacing.md : AppSpacing.lg)'),
    );
    expect(unused, contains('return visible.isEmpty'));
    expect(voice, contains("!pending.contains('speech:\${e.model.id}')"));
  });
}
