import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/settings/web_search_settings_screen.dart';
import 'package:buddy/features/settings/widgets/delete_all_data_section.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:buddy/ui/widgets/missing_key_banner.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// Owner decisions of the seventh review, batch 2, settings slice B: accent
/// and option ink on settings surfaces (XC-32), the model picker's no-match
/// state (XC-36.11), Remove wording for undoable model rows (REG-196.18), the
/// catalog list separator (XC-36.8) and the Delete all data confirmation with
/// the keyboard up (DATA-37).

class _TwoModels extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(
    providers: const [
      ent.Provider(
        id: 'p',
        name: 'OpenAI',
        kind: ProviderKind.openai,
        baseUrl: 'https://api.openai.com/v1',
        keyRef: 'k',
      ),
    ],
    // The picker sorts its list in place.
    models: [
      const ent.Model(
        id: 'a',
        providerId: 'p',
        apiName: 'a',
        displayName: 'GPT A',
      ),
      const ent.Model(
        id: 'b',
        providerId: 'p',
        apiName: 'b',
        displayName: 'GPT B',
      ),
    ],
  );
}

void main() {
  group('XC-32 settings-surface ink', () {
    for (final brightness in Brightness.values) {
      final theme = brightness == Brightness.dark
          ? AppTheme.dark()
          : AppTheme.light();
      testWidgets(
        'text and outlined buttons on a card use appAccentText; a dialog '
        'opened from the card keeps the app ink ($brightness)',
        (tester) async {
          late BuildContext inside;
          await tester.pumpWidget(
            l10nHost(
              SettingsCard(
                child: Column(
                  children: [
                    TextButton(onPressed: () {}, child: const Text('Text')),
                    OutlinedButton(
                      onPressed: () {},
                      child: const Text('Outlined'),
                    ),
                    TextButton.icon(
                      onPressed: () {},
                      icon: const Icon(Icons.add),
                      label: const Text('Icon'),
                    ),
                    Builder(
                      builder: (context) {
                        inside = context;
                        return const SizedBox();
                      },
                    ),
                  ],
                ),
              ),
              theme: theme,
              scaffold: true,
            ),
          );
          final ink = AppColors.accentText(brightness);
          for (final label in ['Text', 'Outlined', 'Icon']) {
            expect(
              DefaultTextStyle.of(tester.element(find.text(label))).style.color,
              ink,
              reason: label,
            );
          }
          expect(
            IconTheme.of(tester.element(find.byIcon(Icons.add))).color,
            ink,
          );

          unawaited(
            showDialog<void>(
              context: inside,
              builder: (_) => AlertDialog(
                actions: [
                  TextButton(onPressed: () {}, child: const Text('Dialog')),
                  OutlinedButton(onPressed: () {}, child: const Text('Other')),
                ],
              ),
            ),
          );
          await tester.pumpAndSettle();
          for (final label in ['Dialog', 'Other']) {
            expect(
              DefaultTextStyle.of(tester.element(find.text(label))).style.color,
              theme.colorScheme.primary,
              reason: label,
            );
          }
        },
      );

      testWidgets('Web search None and Off badges use appOptionText '
          '($brightness)', (tester) async {
        FlutterSecureStorage.setMockInitialValues({});
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        tester.view.physicalSize = const Size(1000, 2400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nProviderHost(c, const WebSearchSettingsScreen(), theme: theme),
        );
        await tester.pumpAndSettle();
        final badges = find.descendant(
          of: find.byType(SettingsHeaderBadge),
          matching: find.byType(Text),
        );
        final labels = <String>{};
        for (final e in badges.evaluate()) {
          final text = e.widget as Text;
          labels.add(text.data!);
          expect(
            text.style!.color,
            AppColors.optionText(brightness),
            reason: text.data,
          );
        }
        expect(labels, {'None', 'Off'});
      });
    }

    testWidgets('the agent editor size note uses appOptionText', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final agent = (await tester.runAsync(() async {
        await c
            .read(agentLoaderProvider)
            .saveAgent(
              const Agent(
                id: 'a1',
                name: 'Researcher',
                surface: AgentSurface.chat,
                systemPrompt: 'Hi.',
              ),
            );
        await c.read(agentRegistryProvider.notifier).refresh();
        await c.read(providersControllerProvider.future);
        return c.read(agentRepoProvider).byId('a1');
      }))!;
      await tester.pumpWidget(
        l10nProviderHost(c, AgentEditorScreen(agent: agent)),
      );
      await tester.pumpAndSettle();
      final note = tester.widget<Text>(
        find.text('Instructions plus all skills'),
      );
      expect(note.style!.color, AppColors.optionText(Brightness.light));
    });
  });

  group('XC-36.11 model picker search', () {
    for (final locale in [const Locale('en'), const Locale('zh')]) {
      testWidgets('a search that matches nothing says so, without the setup '
          'button ($locale)', (tester) async {
        final c = ProviderContainer(
          overrides: [providersControllerProvider.overrideWith(_TwoModels.new)],
        );
        addTearDown(c.dispose);
        await c.read(providersControllerProvider.future);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: c,
            child: l10nHost(
              Builder(
                builder: (context) => TextButton(
                  onPressed: () => showAppPickerSheet<void>(
                    context: context,
                    builder: (_) =>
                        ModelPickerSheet(currentRef: '', onSelected: (_) {}),
                  ),
                  child: const Text('open'),
                ),
              ),
              locale: locale,
              scaffold: true,
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        final l10n = await AppLocalizations.delegate.load(locale);
        await tester.enterText(find.byType(TextField), 'zzzz-no-such-model');
        await tester.pumpAndSettle();
        expect(
          find.text(
            locale.languageCode == 'zh' ? '没有匹配的模型' : 'No matching models',
          ),
          findsOneWidget,
        );
        expect(find.text(l10n.modelNone), findsNothing);
        expect(find.text(l10n.providerTitle), findsNothing);
        await tester.enterText(find.byType(TextField), 'GPT B');
        await tester.pumpAndSettle();
        expect(find.text('GPT B'), findsWidgets);
        expect(find.text(l10n.modelSearchNoMatches), findsNothing);
      });
    }
  });

  testWidgets('REG-196.18 a model row is removed with Remove model and its '
      'toast says Removed, with Undo', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
        ocrCatalogProvider.overrideWith((ref) async => const []),
        speechCatalogProvider.overrideWith((ref) async => const []),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    final repo = c.read(providerRepoProvider);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'OpenAI',
        kind: ProviderKind.openai,
        baseUrl: 'https://api.openai.com/v1',
        keyRef: 'k',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'gpt-x',
        displayName: 'GPT X',
      ),
    );
    await c.read(providersControllerProvider.future);
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(c, const ProvidersScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OpenAI'));
    await tester.pumpAndSettle();
    expect(findTooltip('Delete model'), findsNothing);
    await tester.tap(findTooltip('Remove model'));
    await tester.pumpAndSettle();
    expect(find.text('Removed'), findsOneWidget);
    expect(find.text('GPT X'), findsNothing);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    await tester.runAsync(() => c.read(providersControllerProvider.future));
    await tester.pumpAndSettle();
    expect(find.text('GPT X'), findsOneWidget);
  });

  group('XC-36.8 list separator', () {
    for (final (locale, joined) in [
      (const Locale('en'), 'OpenAI, DeepSeek'),
      (const Locale('zh'), 'OpenAI、DeepSeek'),
    ]) {
      testWidgets('the missing-key banner joins names with the catalog '
          'separator ($locale)', (tester) async {
        ent.Provider p(String id, String name) => ent.Provider(
          id: id,
          name: name,
          kind: ProviderKind.openai,
          baseUrl: 'https://example.test',
          keyRef: id,
        );
        await tester.pumpWidget(
          l10nHost(
            MissingKeyBanner(providers: [p('a', 'OpenAI'), p('b', 'DeepSeek')]),
            locale: locale,
            scaffold: true,
          ),
        );
        expect(find.textContaining(joined), findsOneWidget);
      });
    }
  });

  group('DATA-37 Delete all data confirmation with the keyboard up', () {
    Future<void> open(
      WidgetTester tester, {
      Locale locale = const Locale('en'),
      double textScale = 1,
    }) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      if (textScale != 1) {
        tester.platformDispatcher.textScaleFactorTestValue = textScale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      }
      await tester.pumpWidget(
        ProviderScope(
          child: l10nHost(
            const SingleChildScrollView(child: DeleteAllDataSection()),
            locale: locale,
            scaffold: true,
          ),
        ),
      );
      final l10n = await AppLocalizations.delegate.load(locale);
      await tester.tap(find.text(l10n.aboutDeleteAll));
      await tester.pumpAndSettle();
    }

    /// Raises a 260 px keyboard over a few frames, as a device animates it.
    Future<void> raiseKeyboard(WidgetTester tester) async {
      for (final bottom in [80.0, 180.0, 260.0]) {
        tester.view.viewInsets = FakeViewPadding(bottom: bottom);
        await tester.pump(const Duration(milliseconds: 16));
      }
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
    }

    void expectFieldShown(WidgetTester tester) {
      final scroll = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(Scrollable),
      );
      final viewport = tester.getRect(scroll.first);
      final field = tester.getRect(find.byType(TextField));
      expect(viewport.top, lessThanOrEqualTo(field.top + 0.5));
      expect(field.bottom, lessThanOrEqualTo(viewport.bottom + 0.5));
      final cancel = tester.getRect(find.byType(TextButton));
      expect(field.bottom, lessThanOrEqualTo(cancel.top));
      // Everything stays above the keyboard.
      expect(tester.getRect(find.byType(FilledButton)).bottom, lessThan(380));
    }

    for (final (name, locale, scale) in [
      ('English', const Locale('en'), 1.0),
      ('English at OS text 1.15x', const Locale('en'), 1.15),
      ('Chinese', const Locale('zh'), 1.0),
    ]) {
      testWidgets('$name: the field stays in view above the buttons', (
        tester,
      ) async {
        await open(tester, locale: locale, textScale: scale);
        await raiseKeyboard(tester);
        expect(tester.takeException(), isNull);
        expectFieldShown(tester);
        final l10n = await AppLocalizations.delegate.load(locale);
        await tester.enterText(
          find.byType(TextField),
          l10n.aboutDeleteAllConfirmWord,
        );
        await tester.pumpAndSettle();
        expectFieldShown(tester);
        expect(
          tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNotNull,
        );
      });
    }
  });
}
