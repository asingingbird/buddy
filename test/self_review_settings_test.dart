import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/draw_agent_settings_editor.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/settings/title_model_provider.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/ui/widgets/form_dialog.dart';
import 'package:buddy/ui/widgets/tts_voice_picker.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// Self-review (2026-11-07) of the settings slice: a pending speech model save
/// owns its dialog (SET-22), the voice picker outlives no await (SET-25), and
/// the agent Model and General Title model rows name the provider (XC-36).

/// A model store whose writes wait for [gate] while it is set.
class _GatedModels extends ProviderRepo {
  _GatedModels(super.db);

  Completer<void>? gate;

  @override
  Future<void> upsertModel(ent.Model m) async {
    await gate?.future;
    return super.upsertModel(m);
  }

  @override
  Future<void> updateModelPreservingLearned(
    ent.Model model, {
    bool clearLearnedOverrides = false,
  }) async {
    await gate?.future;
    return super.updateModelPreservingLearned(
      model,
      clearLearnedOverrides: clearLearnedOverrides,
    );
  }
}

/// Settings whose reads of a [held] key wait for its completer.
class _HeldSettings extends SettingsRepo {
  _HeldSettings(super.db);

  final held = <String, Completer<void>>{};

  @override
  Future<String?> getString(String key) async {
    await held[key]?.future;
    return super.getString(key);
  }
}

/// A model store whose model-kind lookups wait for [held] while it is set.
class _HeldModels extends ProviderRepo {
  _HeldModels(super.db);

  Completer<void>? held;
  var lookups = 0;

  @override
  Future<List<ent.Model>> modelsOfKind(ModelKind kind) async {
    lookups++;
    await held?.future;
    return super.modelsOfKind(kind);
  }
}

const _speech = ent.Provider(
  id: 'speech',
  name: 'OpenAI speech',
  kind: ProviderKind.openAiCompatible,
  baseUrl: 'https://api.openai.com',
  keyRef: 'speech.key',
  extraHeaders: {'x-voice-vendor': 'openai'},
);

/// The ways a user can try to close a form.
enum _Dismiss { cancel, barrier, back }

void main() {
  group('SET22 a pending speech model save owns its dialog', () {
    late AppDatabase db;
    late _GatedModels repo;
    late ProviderContainer scope;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      repo = _GatedModels(db);
      scope = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providerRepoProvider.overrideWithValue(repo),
        ],
      );
      await repo.upsertProvider(_speech);
      await repo.upsertModel(
        const ent.Model(
          id: 'whisper',
          providerId: 'speech',
          apiName: 'whisper-1',
          displayName: 'Whisper',
          kind: ModelKind.stt,
        ),
      );
    });
    tearDown(() async {
      scope.dispose();
      await db.close();
    });

    /// The section on a route of its own above another, as Voice & speech
    /// sits above Settings: a stray pop would close it.
    Future<AppLocalizations> pumpSection(WidgetTester tester) async {
      await scope.read(providersControllerProvider.future);
      await tester.pumpWidget(l10nProviderHost(scope, const Text('Settings')));
      unawaited(
        Navigator.of(tester.element(find.text('Settings'))).push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(
              body: SingleChildScrollView(child: CloudSpeechModelsSection()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(_speech.name));
      await tester.pumpAndSettle();
      return AppLocalizations.delegate.load(const Locale('en'));
    }

    Finder field(String label) => find.descendant(
      of: find.byType(FormDialog),
      matching: find.widgetWithText(TextField, label),
    );

    /// Opens Add or Edit, changes the name and submits with the write held.
    /// Returns the name the save stores.
    Future<String> submit(
      WidgetTester tester,
      AppLocalizations l10n, {
      required bool add,
    }) async {
      await tester.tap(
        add ? find.text(l10n.providerModel) : findTooltip(l10n.modelActionEdit),
      );
      await tester.pumpAndSettle();
      final name = add ? 'Nova' : 'Whisper large';
      await tester.enterText(field(l10n.settingsVoiceDisplayName), name);
      if (add) await tester.enterText(field(l10n.modelApiName), 'nova-1');
      await tester.pump();
      repo.gate = Completer<void>();
      await tester.tap(
        find.widgetWithText(
          FilledButton,
          add ? l10n.actionAdd : l10n.actionSave,
        ),
      );
      await tester.pump();
      return name;
    }

    /// Lets the held write finish and the dialog settle.
    Future<void> finishSave(WidgetTester tester) async {
      repo.gate!.complete();
      repo.gate = null;
      await tester.pumpAndSettle();
    }

    /// The section is still on screen and lists [name], read from the shared
    /// model list the rest of the app reads.
    Future<void> expectListed(WidgetTester tester, String name) async {
      expect(find.byType(CloudSpeechModelsSection), findsOneWidget);
      expect(find.byType(FormDialog), findsNothing);
      final models = (await scope.read(
        providersControllerProvider.future,
      )).modelsFor(_speech.id);
      expect(models.map((m) => m.displayName), contains(name));
      expect(
        find.descendant(
          of: find.byType(CloudSpeechModelsSection),
          matching: find.text(name),
        ),
        findsOneWidget,
      );
    }

    for (final add in [true, false]) {
      final action = add ? 'Add' : 'Edit';
      for (final how in _Dismiss.values) {
        testWidgets('$action ignores ${how.name} while saving', (tester) async {
          final l10n = await pumpSection(tester);
          final name = await submit(tester, l10n, add: add);

          switch (how) {
            case _Dismiss.cancel:
              await tester.tap(
                find.widgetWithText(TextButton, l10n.actionCancel),
              );
            case _Dismiss.barrier:
              await tester.tapAt(const Offset(8, 8));
            case _Dismiss.back:
              await tester.binding.handlePopRoute();
          }
          // Part-way through any closing animation.
          await tester.pump(const Duration(milliseconds: 50));
          expect(find.byType(FormDialog), findsOneWidget);

          await finishSave(tester);
          await expectListed(tester, name);
          await tester.pumpWidget(const SizedBox.shrink());
        });
      }

      for (final afterClose in [true, false]) {
        testWidgets('$action closed by the app while saving refreshes the list '
            'and pops nothing else (${afterClose ? 'after' : 'during'} the '
            'close)', (tester) async {
          final l10n = await pumpSection(tester);
          final name = await submit(tester, l10n, add: add);
          // Navigator.pop ignores PopScope, as app navigation would.
          Navigator.of(tester.element(find.byType(FormDialog))).pop();
          if (afterClose) {
            await tester.pumpAndSettle();
            expect(find.byType(FormDialog), findsNothing);
          } else {
            await tester.pump(const Duration(milliseconds: 50));
            expect(find.byType(FormDialog), findsOneWidget);
          }

          await finishSave(tester);
          await expectListed(tester, name);
          await tester.pumpWidget(const SizedBox.shrink());
        });
      }
    }
  });

  group('SET25 the voice picker outlives no await', () {
    late AppDatabase db;
    late _HeldSettings settings;
    late _HeldModels models;
    late ProviderContainer scope;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      settings = _HeldSettings(db);
      models = _HeldModels(db);
      scope = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          settingsRepoProvider.overrideWithValue(settings),
          providerRepoProvider.overrideWithValue(models),
        ],
      );
      await models.upsertProvider(_speech);
      // A read-aloud choice whose model was deleted.
      await settings.setString(
        SpeechBackendResolver.kReadAloudModel,
        '${_speech.id}/m-gone',
      );
    });
    tearDown(() async {
      scope.dispose();
      await db.close();
    });

    testWidgets('closed during the read-aloud preference read', (tester) async {
      final held = settings.held[SpeechBackendResolver.kReadAloudModel] =
          Completer<void>();
      await tester.pumpWidget(
        l10nProviderHost(scope, const TtsVoicePicker(), scaffold: true),
      );
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());

      held.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(models.lookups, 0);
    });

    testWidgets('closed during the model lookup', (tester) async {
      final held = models.held = Completer<void>();
      await tester.pumpWidget(
        l10nProviderHost(scope, const TtsVoicePicker(), scaffold: true),
      );
      // The picker spins while it loads, so it never settles.
      await tester.pump();
      await tester.pump();
      expect(models.lookups, 1);
      await tester.pumpWidget(const SizedBox.shrink());

      held.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('XC36 a selected model reads Model · Provider', () {
    late AppDatabase db;
    late ProviderContainer scope;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      scope = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      final repo = scope.read(providerRepoProvider);
      await repo.ensureLocalProvider();
      // Two providers offering a model under the same name.
      for (final (id, name) in [('p1', 'OpenAI'), ('p2', 'Azure')]) {
        await repo.upsertProvider(
          ent.Provider(
            id: id,
            name: name,
            kind: ProviderKind.openAiCompatible,
            baseUrl: 'https://$id.example.test',
            keyRef: 'key-$id',
          ),
        );
        await repo.upsertModel(
          ent.Model(
            id: 'gpt-$id',
            providerId: id,
            apiName: 'gpt-4o',
            displayName: 'GPT-4o',
          ),
        );
        await repo.upsertModel(
          ent.Model(
            id: 'img-$id',
            providerId: id,
            apiName: 'gpt-image-1',
            displayName: 'GPT Image 1',
            kind: ModelKind.image,
            caps: const ent.ModelCapabilities(imageGen: true),
          ),
        );
      }
      await repo.upsertModel(
        const ent.Model(
          id: 'gemma',
          providerId: ent.kLocalProviderId,
          apiName: 'gemma',
          displayName: 'Gemma',
        ),
      );
      await scope.read(providersControllerProvider.future);
    });
    tearDown(() async {
      scope.dispose();
      await db.close();
    });

    const onDevice = {'en': 'On-device', 'zh': '本地'};
    final rows = <String, String Function(String locale)>{
      'p2/gpt-p2': (_) => 'GPT-4o · Azure',
      '${ent.kLocalProviderId}/gemma': (String locale) =>
          'Gemma · ${onDevice[locale]}',
    };

    Future<void> pump(WidgetTester tester, Widget screen, String locale) async {
      tester.view.physicalSize = const Size(900, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(scope, screen, locale: Locale(locale)),
      );
      await tester.pumpAndSettle();
    }

    for (final locale in ['en', 'zh']) {
      for (final MapEntry(key: modelRef, value: label) in rows.entries) {
        testWidgets('the agent Model row ($locale, $modelRef)', (tester) async {
          await pump(
            tester,
            AgentEditorScreen(
              draft: Agent(
                id: 'a1',
                name: 'Tutor',
                surface: AgentSurface.chat,
                modelRef: modelRef,
              ),
            ),
            locale,
          );
          expect(find.text(label(locale)), findsOneWidget);
          expect(find.text('GPT-4o · OpenAI'), findsNothing);
          await tester.pumpWidget(const SizedBox.shrink());
        });

        testWidgets('the General Title model row ($locale, $modelRef)', (
          tester,
        ) async {
          await scope
              .read(settingsRepoProvider)
              .setString(titleModelSettingKey, modelRef);
          await pump(tester, const GeneralSettingsScreen(), locale);
          expect(scope.read(titleModelRefProvider), modelRef);
          expect(find.text(label(locale)), findsOneWidget);
          expect(find.text('GPT-4o · OpenAI'), findsNothing);
          await tester.pumpWidget(const SizedBox.shrink());
        });
      }

      testWidgets('the Draw agent Image model row ($locale)', (tester) async {
        await tester.pumpWidget(
          l10nProviderHost(
            scope,
            SingleChildScrollView(
              child: DrawAgentSettingsEditor(
                settings: const AgentSettings(),
                modelRef: 'p2/img-p2',
                onChanged: (_) {},
                onModelChanged: (_) {},
              ),
            ),
            locale: Locale(locale),
            scaffold: true,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('GPT Image 1 · Azure'), findsOneWidget);
        expect(find.text('GPT Image 1'), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  });
}
