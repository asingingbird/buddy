import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/call/call_voices.dart';
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:buddy/features/settings/voice_settings_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:buddy/ui/widgets/form_dialog.dart';
import 'package:buddy/ui/widgets/labeled_speed_slider.dart';
import 'package:buddy/ui/widgets/tag_color_swatch.dart';
import 'package:buddy/ui/widgets/tts_voice_picker.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// Owner decisions of 2026-11-06 (seventh review, batch 2): the speech model
/// dialogs keep a failed save open (SET-22), Manage tags scrolls (SET-23), a
/// deleted read-aloud model is no cloud choice (SET-25; for the rest of
/// Read-aloud too, SET-26) and an empty voice picker opens the speech section
/// (XC-36.2).

/// A model store whose writes fail until [failing] is cleared.
class _FlakyModels extends ProviderRepo {
  _FlakyModels(super.db);

  var failing = true;

  @override
  Future<void> upsertModel(ent.Model m) async {
    if (failing) throw StateError('database is locked');
    return super.upsertModel(m);
  }

  @override
  Future<void> updateModelPreservingLearned(
    ent.Model model, {
    bool clearLearnedOverrides = false,
  }) async {
    if (failing) throw StateError('database is locked');
    return super.updateModelPreservingLearned(
      model,
      clearLearnedOverrides: clearLearnedOverrides,
    );
  }
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

const _kokoro = 'sherpa-kokoro-multi-lang-v1_0';

/// The speech catalog with Kokoro installed or not, and nothing else.
class _Kokoro extends SpeechModelManager {
  _Kokoro(super.repo, {required this.installed});
  final bool installed;

  @override
  Future<List<CatalogEntry>> catalog() async => [
    for (final model in SpeechModelCatalog.all)
      CatalogEntry(
        model: model,
        download: installed && model.id == _kokoro
            ? ModelDownload(
                modelId: model.id,
                downloadUrl: 'https://example.invalid/model',
                extractSubpath: model.id,
                status: ModelDownloadStatus.ready,
              )
            : null,
      ),
  ];

  @override
  Future<String?> installedDirFor(String id) async =>
      installed && id == _kokoro ? '/installed/$id' : null;
}

class _EmptyModels extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(models: []);
}

const _speech = ent.Provider(
  id: 'speech',
  name: 'OpenAI speech',
  kind: ProviderKind.openAiCompatible,
  baseUrl: 'https://api.openai.com',
  keyRef: 'speech.key',
  extraHeaders: {'x-voice-vendor': 'openai'},
);

void main() {
  group('SET22 a failed speech model save keeps its dialog', () {
    late AppDatabase db;
    late _FlakyModels repo;
    late ProviderContainer scope;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      repo = _FlakyModels(db);
      scope = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providerRepoProvider.overrideWithValue(repo),
        ],
      );
      await repo.upsertProvider(_speech);
    });
    tearDown(() async {
      scope.dispose();
      await db.close();
    });

    Future<AppLocalizations> pumpSection(
      WidgetTester tester,
      String locale,
    ) async {
      await scope.read(providersControllerProvider.future);
      await tester.pumpWidget(
        l10nProviderHost(
          scope,
          const SingleChildScrollView(child: CloudSpeechModelsSection()),
          locale: Locale(locale),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(_speech.name));
      await tester.pumpAndSettle();
      return AppLocalizations.delegate.load(Locale(locale));
    }

    Finder field(String label) => find.descendant(
      of: find.byType(FormDialog),
      matching: find.widgetWithText(TextField, label),
    );

    Future<List<ent.Model>> stored() async => (await repo.allModels())
        .where((m) => m.providerId == _speech.id)
        .toList();

    for (final locale in ['en', 'zh']) {
      testWidgets('Add keeps everything typed and can be retried ($locale)', (
        tester,
      ) async {
        final l10n = await pumpSection(tester, locale);
        await tester.tap(find.text(l10n.providerModel));
        await tester.pumpAndSettle();
        // SET-24.3: like the other model dialogs, Display name has no hint.
        expect(
          tester
              .widget<TextField>(field(l10n.settingsVoiceDisplayName))
              .decoration
              ?.hintText,
          isNull,
        );
        await tester.enterText(field(l10n.settingsVoiceDisplayName), 'Whisper');
        await tester.enterText(field(l10n.modelApiName), 'whisper-1');
        await tester.enterText(field(l10n.settingsVoiceLanguageOptional), 'en');
        await tester.pump();
        await tester.tap(find.widgetWithText(FilledButton, l10n.actionAdd));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(FormDialog), findsOneWidget);
        expect(find.text(l10n.modelAddFailed), findsOneWidget);
        for (final typed in ['Whisper', 'whisper-1', 'en']) {
          expect(
            find.descendant(
              of: find.byType(FormDialog),
              matching: find.text(typed),
            ),
            findsOneWidget,
          );
        }
        expect(await stored(), isEmpty);

        repo.failing = false;
        await tester.tap(find.widgetWithText(FilledButton, l10n.actionAdd));
        await tester.pumpAndSettle();
        expect(find.byType(FormDialog), findsNothing);
        final added = (await stored()).single;
        expect(added.displayName, 'Whisper');
        expect(added.apiName, 'whisper-1');
        expect(added.tagIds, ['lang:en']);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    testWidgets('Edit keeps the change and can be retried', (tester) async {
      repo.failing = false;
      await repo.upsertModel(
        const ent.Model(
          id: 'whisper',
          providerId: 'speech',
          apiName: 'whisper-1',
          displayName: 'Whisper',
          kind: ModelKind.stt,
        ),
      );
      repo.failing = true;
      final l10n = await pumpSection(tester, 'en');
      await tester.tap(findTooltip(l10n.modelActionEdit));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(field(l10n.settingsVoiceDisplayName))
            .decoration
            ?.hintText,
        isNull,
      );
      await tester.enterText(
        field(l10n.settingsVoiceDisplayName),
        'Whisper large',
      );
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, l10n.actionSave));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(FormDialog), findsOneWidget);
      expect(find.text(l10n.modelUpdateFailed), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(FormDialog),
          matching: find.text('Whisper large'),
        ),
        findsOneWidget,
      );
      expect((await stored()).single.displayName, 'Whisper');

      repo.failing = false;
      await tester.tap(find.widgetWithText(FilledButton, l10n.actionSave));
      await tester.pumpAndSettle();
      expect(find.byType(FormDialog), findsNothing);
      expect((await stored()).single.displayName, 'Whisper large');
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  // A 260 px keyboard leaves room for the title, Close and Add tag and the
  // whole New tag name field: the title stays and the body scrolls. (With
  // the test's own font a 300 px one would not, and the whole dialog would
  // scroll, owner, 2026-11-19, SET-46.3 A; with the app's fonts that comes
  // on a 320×568 phone at text size 2.0, in r86_ui_test.dart.)
  for (final locale in ['en', 'zh']) {
    const keyboard = 260;
    testWidgets('SET23 Manage tags keeps New tag name above the keyboard '
        'on a 360 x 640 phone, $keyboard px keyboard ($locale)', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = ProviderRepo(db);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providerRepoProvider.overrideWithValue(repo),
          speechCatalogProvider.overrideWith((ref) => Future.value(const [])),
          ocrCatalogProvider.overrideWith((ref) => Future.value(const [])),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      await tester.runAsync(
        () => container.read(providersControllerProvider.future),
      );
      tester.view.physicalSize = const Size(720, 1280);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final l10n = await AppLocalizations.delegate.load(Locale(locale));
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const ProvidersScreen(),
          locale: Locale(locale),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(findTooltip(l10n.providerManageTags));
      await tester.pumpAndSettle();

      final field = find.widgetWithText(TextField, l10n.providerNewTagLabel);
      await tester.showKeyboard(field);
      // A keyboard comes up under the focused field, then the user types.
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard * 2);
      await tester.pumpAndSettle();
      await tester.enterText(field, locale == 'zh' ? '翻译' : 'Translation');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      const keyboardTop = 640 - keyboard;
      final body = tester.getRect(
        find.descendant(
          of: find.byType(FormDialog),
          matching: find.byType(SingleChildScrollView),
        ),
      );
      final title = tester.getRect(
        find.descendant(
          of: find.byType(FormDialog),
          matching: find.text(l10n.providerManageTags),
        ),
      );
      // What the user types is drawn inside the dialog's body, above the keys.
      final typed = tester.getRect(
        find.descendant(of: field, matching: find.byType(EditableText)),
      );
      expect(body.bottom, lessThanOrEqualTo(keyboardTop));
      expect(title.bottom, lessThanOrEqualTo(body.top));
      expect(typed.top, greaterThanOrEqualTo(body.top));
      expect(typed.bottom, lessThanOrEqualTo(body.bottom));
      // So does the whole field.
      expect(tester.getRect(field).bottom, lessThanOrEqualTo(body.bottom));

      // The colours are a scroll away, and the title stays where it was.
      final lastColour = find.byType(TagColorSwatch).last;
      await tester.ensureVisible(lastColour);
      await tester.pumpAndSettle();
      expect(
        tester
            .getRect(
              find.descendant(of: lastColour, matching: find.byType(Material)),
            )
            .bottom,
        lessThanOrEqualTo(body.bottom),
      );
      expect(
        tester.getRect(
          find.descendant(
            of: find.byType(FormDialog),
            matching: find.text(l10n.providerManageTags),
          ),
        ),
        title,
      );
      expect(
        find.widgetWithText(TextButton, l10n.providerActionClose),
        findsOneWidget,
      );
      expect(
        find.widgetWithText(FilledButton, l10n.providerActionAddTag),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  group('SET25 a deleted read-aloud model is no cloud choice', () {
    late AppDatabase db;
    late ProviderRepo repo;

    setUp(() {
      final dir = Directory.systemTemp.createTempSync('set25');
      addTearDown(() => dir.delete(recursive: true));
      PathProviderPlatform.instance = _Paths(dir.path);
      db = AppDatabase(NativeDatabase.memory());
      repo = ProviderRepo(db);
    });
    tearDown(() => db.close());

    /// Voice & speech with read-aloud still pointing at a model that was
    /// deleted from [vendor]'s provider, its imported voices left behind. A
    /// null [vendor] means the provider was deleted too; [live] keeps the
    /// model, as a control.
    Future<AppLocalizations> pump(
      WidgetTester tester, {
      required String? vendor,
      required bool kokoro,
      bool live = false,
      ModelKind kind = ModelKind.tts,
      String prefKey = SpeechBackendResolver.kReadAloudModel,
    }) async {
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providerRepoProvider.overrideWithValue(repo),
          speechModelManagerProvider.overrideWithValue(
            _Kokoro(repo, installed: kokoro),
          ),
        ],
      );
      addTearDown(container.dispose);
      if (vendor != null) {
        await repo.upsertProvider(
          ent.Provider(
            id: 'p-tts',
            name: 'Cloud voice',
            kind: ProviderKind.openAiCompatible,
            baseUrl: 'https://speech.example.com',
            keyRef: 'k-tts',
            extraHeaders: {'x-voice-vendor': vendor},
          ),
        );
      }
      if (live) {
        await repo.upsertModel(
          ent.Model(
            id: 'm-gone',
            providerId: 'p-tts',
            apiName: 'tts-1',
            displayName: 'Live voice',
            kind: kind,
          ),
        );
      }
      final settings = container.read(settingsRepoProvider);
      await settings.setString(prefKey, 'p-tts/m-gone');
      await settings.setString(
        'model.m-gone.speakers',
        '[{"voiceId":"v-stale","name":"Stale voice"}]',
      );
      await settings.setString('model.m-gone.speaker.selected', 'v-stale');
      await tester.binding.setSurfaceSize(const Size(900, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        l10nProviderHost(container, const VoiceSettingsScreen()),
      );
      await tester.pumpAndSettle();
      return AppLocalizations.delegate.load(const Locale('en'));
    }

    Finder voiceRow(AppLocalizations l10n) =>
        find.widgetWithText(ListTile, l10n.callVoice);

    for (final vendor in ['deepgram', 'openai']) {
      testWidgets('with Kokoro the Voice row picks an on-device voice '
          '($vendor)', (tester) async {
        final l10n = await pump(tester, vendor: vendor, kokoro: true);
        expect(
          find.descendant(
            of: voiceRow(l10n),
            matching: find.text(l10n.settingsVoiceChooseVoice),
          ),
          findsOneWidget,
        );
        expect(find.text(l10n.settingsVoiceSetByModel('')), findsNothing);
        expect(find.text('Stale voice'), findsNothing);

        await tester.tap(voiceRow(l10n));
        await tester.pumpAndSettle();
        final picker = find.byType(TtsVoicePicker);
        expect(picker, findsOneWidget);
        expect(
          find.descendant(
            of: picker,
            matching: find.textContaining(
              kCallVoicesEn.first.name,
              findRichText: true,
            ),
          ),
          findsWidgets,
        );
        expect(find.text('Stale voice'), findsNothing);
        expect(find.text(l10n.settingsVoiceNoVoicesImportedLong), findsNothing);
      });

      testWidgets('without Kokoro there is no Voice row ($vendor)', (
        tester,
      ) async {
        final l10n = await pump(tester, vendor: vendor, kokoro: false);
        expect(find.text(l10n.settingsVoiceReadAloudModel), findsOneWidget);
        expect(voiceRow(l10n), findsNothing);
      });
    }

    /// The Speaking speed slider's range, or null when the card is hidden.
    (double, double)? speedRange(WidgetTester tester) {
      final slider = find.byType(LabeledSpeedSlider);
      if (slider.evaluate().isEmpty) return null;
      final widget = tester.widget<LabeledSpeedSlider>(slider);
      return (widget.min, widget.max);
    }

    // The rest of Read-aloud follows the same rule (SET-26): Kokoro reads,
    // so its speed card shows; without Kokoro read-aloud has no voice.
    for (final vendor in ['deepgram', 'openai', 'elevenlabs', null]) {
      final what = vendor ?? 'provider deleted too';
      testWidgets('SET26 with Kokoro Speaking speed is Kokoro\'s ($what)', (
        tester,
      ) async {
        final l10n = await pump(tester, vendor: vendor, kokoro: true);
        expect(speedRange(tester), (0.5, 2.0));
        expect(find.text(l10n.settingsVoiceNoReadAloudVoice), findsNothing);
      });

      testWidgets('SET26 without Kokoro read-aloud needs a voice ($what)', (
        tester,
      ) async {
        final l10n = await pump(tester, vendor: vendor, kokoro: false);
        expect(find.text(l10n.settingsVoiceNoReadAloudVoice), findsOneWidget);
        expect(speedRange(tester), isNull);
      });
    }

    for (final (vendor, range) in [
      ('deepgram', null),
      ('openai', (0.5, 2.0)),
      ('elevenlabs', (0.7, 1.2)),
    ]) {
      testWidgets('SET26 a live cloud model keeps its own speed ($vendor)', (
        tester,
      ) async {
        final l10n = await pump(
          tester,
          vendor: vendor,
          kokoro: false,
          live: true,
        );
        expect(speedRange(tester), range);
        expect(find.text(l10n.settingsVoiceNoReadAloudVoice), findsNothing);
      });
    }

    // The read-aloud section's cards are 8 px apart whichever model reads:
    // a Deepgram model has no Speaking speed card, and its Voice card sat
    // 16 px under Read-aloud model (owner, 2026-11-30, SET-57.3 A).
    for (final (vendor, speed) in [
      ('deepgram', false),
      ('openai', true),
      ('elevenlabs', true),
    ]) {
      testWidgets('SET-57.3 the read-aloud cards are 8 px apart ($vendor)', (
        tester,
      ) async {
        final l10n = await pump(
          tester,
          vendor: vendor,
          kokoro: false,
          live: true,
        );
        Rect card(String text) => tester.getRect(
          find
              .ancestor(
                of: find.text(text),
                matching: find.byType(SettingsCard),
              )
              .first,
        );
        final model = card(l10n.settingsVoiceReadAloudModel);
        final voice = card(l10n.callVoice);
        if (speed) {
          final speedCard = card(l10n.settingsVoiceSpeakingSpeed);
          expect(speedCard.top - model.bottom, 8);
          expect(voice.top - speedCard.bottom, 8);
        } else {
          expect(find.text(l10n.settingsVoiceSpeakingSpeed), findsNothing);
          expect(voice.top - model.bottom, 8);
        }
      });
    }

    // SET-51 line 6: a cloud model whose Type was changed in Edit model is
    // no cloud choice for its old use, so speech falls back to on-device;
    // every row here does too, as for a deleted one.
    const cloudLabel = 'Live voice · Cloud voice';
    testWidgets('SET-51 a read-aloud model whose Type became STT reads as the '
        'on-device voice', (tester) async {
      final l10n = await pump(
        tester,
        vendor: 'openai',
        kokoro: true,
        live: true,
        kind: ModelKind.stt,
      );
      expect(find.text(cloudLabel), findsNothing);
      expect(speedRange(tester), (0.5, 2.0), reason: "Kokoro's speed");
      expect(
        find.descendant(
          of: voiceRow(l10n),
          matching: find.text(l10n.settingsVoiceChooseVoice),
        ),
        findsOneWidget,
      );
      expect(find.text('Stale voice'), findsNothing);

      await tester.tap(find.text(l10n.settingsVoiceReadAloudModel));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ModelPickerSheet>(find.byType(ModelPickerSheet))
            .currentRef,
        'on-device-read-aloud',
        reason: 'the picker ticks the on-device voice',
      );
    });

    testWidgets('SET-51 without Kokoro, read-aloud then needs a voice', (
      tester,
    ) async {
      final l10n = await pump(
        tester,
        vendor: 'openai',
        kokoro: false,
        live: true,
        kind: ModelKind.stt,
      );
      expect(find.text(cloudLabel), findsNothing);
      expect(find.text(l10n.settingsVoiceNoReadAloudVoice), findsOneWidget);
      expect(speedRange(tester), isNull);
    });

    for (final (use, prefKey) in [
      ('Dictation', SpeechBackendResolver.kDictationModel),
      ('Live', SpeechBackendResolver.kLiveModel),
    ]) {
      testWidgets('SET-51 a $use model whose Type became TTS is not named', (
        tester,
      ) async {
        final l10n = await pump(
          tester,
          vendor: 'openai',
          kokoro: false,
          live: true,
          prefKey: prefKey,
        );
        expect(find.text(cloudLabel), findsNothing);
        expect(
          find.text(
            prefKey == SpeechBackendResolver.kLiveModel
                ? l10n.settingsVoiceSameAsDictation
                : l10n.settingsVoiceOnDevice,
          ),
          findsWidgets,
        );
      });
    }
  });

  for (final voice in [true, false]) {
    testWidgets('XC36.2 an empty ${voice ? 'voice' : 'model'} picker sets up '
        '${voice ? 'speech' : 'language'} models', (tester) async {
      final scope = ProviderContainer(
        overrides: [providersControllerProvider.overrideWith(_EmptyModels.new)],
      );
      addTearDown(scope.dispose);
      await scope.read(providersControllerProvider.future);
      final router = GoRouter(
        initialLocation: '/settings/voice',
        routes: [
          GoRoute(
            path: '/settings/voice',
            builder: (context, state) => Scaffold(
              body: ElevatedButton(
                onPressed: () => showAppPickerSheet<void>(
                  context: context,
                  builder: (_) => ModelPickerSheet(
                    currentRef: '',
                    voice: voice,
                    onSelected: (_) {},
                  ),
                ),
                child: const Text('Open picker'),
              ),
            ),
          ),
          GoRoute(
            path: '/settings/providers',
            builder: (context, state) =>
                Scaffold(body: Text('Opened ${state.uri}')),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: scope,
          child: l10nRouterHost(router),
        ),
      );
      await tester.tap(find.text('Open picker'));
      await tester.pumpAndSettle();
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      await tester.tap(find.widgetWithText(FilledButton, l10n.providerTitle));
      await tester.pumpAndSettle();
      expect(
        find.text(
          voice
              ? 'Opened /settings/providers?section=speech'
              : 'Opened /settings/providers',
        ),
        findsOneWidget,
      );
    });
  }
}
