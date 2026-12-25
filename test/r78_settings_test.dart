// Round 78, the seventeenth review's fix round: settings and providers.
// SET-42 line 2 (Detect buttons named), line 3 (Max output tokens takes digits
// only), line 6 (Edit's Test connection counts the models), line 7 (Voice &
// speech follows a download that lands later), line 8 (Web search's failed
// writes) and line 13 (the ten provider and speech dialogs dispose their text
// controllers).
import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speaker.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/providers/capability_check_row.dart';
import 'package:buddy/features/providers/capability_levels_row.dart';
import 'package:buddy/features/providers/probe_text_field.dart';
import 'package:buddy/features/providers/provider_test_button.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:buddy/features/settings/voice_settings_screen.dart';
import 'package:buddy/features/settings/web_search_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:buddy/services/search/search_service_provider.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

final _en = lookupAppLocalizations(const Locale('en'));
final _zh = lookupAppLocalizations(const Locale('zh'));

const _gateway = ent.Provider(
  id: 'p',
  name: 'Gateway',
  kind: ProviderKind.openAiCompatible,
  baseUrl: 'https://example.test',
  keyRef: 'key',
);

const _cloud = ent.Provider(
  id: 'cloud',
  name: 'Cloud voice',
  kind: ProviderKind.openAiCompatible,
  baseUrl: 'https://example.test',
  keyRef: 'cloud.key',
  extraHeaders: {'x-voice-vendor': 'openai'},
);

/// A connection test that lists three models, as an OpenAI-style gateway's
/// /models does.
class _ListingController extends ProvidersController {
  @override
  Future<ProviderProbeResult> probeEdit(
    ent.Provider provider, {
    required String apiKey,
    required String baseUrl,
    LlmCancelToken? cancelToken,
  }) async =>
      const ProviderProbeResult(ok: true, models: ['gpt-4o', 'gpt-4.1', 'o3']);
}

Future<({ProviderContainer container, ProviderRepo repo})> _providers({
  List<ent.Provider> providers = const [_gateway],
  List<ent.Model> models = const [],
}) async {
  final db = AppDatabase(NativeDatabase.memory());
  final repo = ProviderRepo(db);
  for (final p in providers) {
    await repo.upsertProvider(p);
  }
  for (final m in models) {
    await repo.upsertModel(m);
  }
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      providerRepoProvider.overrideWithValue(repo),
      providersControllerProvider.overrideWith(_ListingController.new),
      speechCatalogProvider.overrideWith((ref) async => const []),
      ocrCatalogProvider.overrideWith((ref) async => const []),
    ],
  );
  addTearDown(() async {
    container.dispose();
    await db.close();
  });
  await container.read(providersControllerProvider.future);
  return (container: container, repo: repo);
}

/// The text controllers made while [open] and [close] run that were not
/// disposed once the dialog has gone.
Future<Set<Object>> _leftUndisposed(
  WidgetTester tester,
  Future<void> Function() open,
  Future<void> Function() close,
) async {
  final made = <Object>{};
  final disposed = <Object>{};
  void track(ObjectEvent event) {
    if (event.object is! TextEditingController) return;
    if (event is ObjectCreated) made.add(event.object);
    if (event is ObjectDisposed) disposed.add(event.object);
  }

  FlutterMemoryAllocations.instance.addListener(track);
  try {
    await open();
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    await close();
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
  } finally {
    FlutterMemoryAllocations.instance.removeListener(track);
  }
  return made.difference(disposed);
}

// ------------------------------------------------------------- the speech fakes

const _sense = 'sherpa-sensevoice-int8';

class _Models extends SpeechModelManager {
  _Models(super.repo);

  final installed = <String>{};

  @override
  Future<List<CatalogEntry>> catalog() async => [
    for (final model in SpeechModelCatalog.all)
      CatalogEntry(
        model: model,
        download: installed.contains(model.id)
            ? ModelDownload(
                modelId: model.id,
                downloadUrl: 'https://example.invalid/model',
                extractSubpath: model.id,
                status: ModelDownloadStatus.ready,
                updatedAt: 0,
              )
            : null,
      ),
  ];

  @override
  Future<String?> installedDirFor(String id) async =>
      installed.contains(id) ? '/installed/$id' : null;
}

/// A cloud vendor that is wired, so a cloud Dictation pick counts as a model.
class _CloudStt extends CloudSttAdapter {
  @override
  String get id => 'openai';
  @override
  bool get streaming => false;
  @override
  Stream<SttEvent> transcribe(
    Stream<Uint8List> pcm,
    CloudSpeechConfig cfg, {
    CancelSignal? cancel,
  }) => const Stream.empty();
}

class _Keys implements SecureKeyStore {
  @override
  Future<String?> read(String keyRef) async => 'test-key';
  @override
  Future<bool> has(String keyRef) async => true;
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<void> delete(String keyRef) async {}
}

class _Audio implements AudioSource {
  @override
  Stream<Uint8List> start({int sampleRate = 16000}) => const Stream.empty();
  @override
  Future<void> stop() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<bool> hasPermission() async => true;
  @override
  Future<bool> requestPermission() async => true;
}

// ------------------------------------------------------------ Web search fake

/// Stored settings that refuse the writes [failing] names.
class _FailingSearchConfig extends SearchConfigRepo {
  _FailingSearchConfig(super.settings, super.keys);

  final failing = <String>{};

  @override
  Future<void> setEngineOrder(List<String> order) async {
    if (failing.contains('order')) throw StateError('disk full');
    return super.setEngineOrder(order);
  }

  @override
  Future<void> setOverrideEnabled(String engineId, bool enabled) async {
    if (failing.contains('override')) throw StateError('disk full');
    return super.setOverrideEnabled(engineId, enabled);
  }

  @override
  Future<void> setBaseUrl(String engineId, String? url) async {
    if (failing.contains('url')) throw StateError('disk full');
    return super.setBaseUrl(engineId, url);
  }
}

void main() {
  // --------------------------------------------------------- SET-42 line 2

  group('SET-42 line 2: each Detect button names itself', () {
    for (final (locale, l10n) in [('en', _en), ('zh', _zh)]) {
      testWidgets('to a screen reader ($locale)', (tester) async {
        final semantics = tester.ensureSemantics();
        final maxOut = TextEditingController();
        addTearDown(maxOut.dispose);
        await tester.pumpWidget(
          l10nHost(
            ListView(
              children: [
                ProbeTextField(
                  controller: maxOut,
                  label: 'Max output tokens',
                  hint: '',
                  probeLabel: 'Max output tokens',
                  onProbe: () async {},
                ),
                CapabilityCheckRow(
                  label: 'Vision',
                  value: false,
                  onChanged: (_) {},
                  onProbe: () async {},
                ),
                CapabilityLevelsRow(
                  label: 'Thinking levels',
                  onView: () {},
                  onProbe: () async {},
                ),
              ],
            ),
            locale: Locale(locale),
            scaffold: true,
          ),
        );
        await tester.pumpAndSettle();
        final buttons = find.byIcon(AppIcons.connectivityOk);
        expect(buttons, findsNWidgets(3));
        final names = [
          for (final element in buttons.evaluate())
            () {
              final data = tester
                  .getSemantics(find.byWidget(element.widget))
                  .getSemanticsData();
              expect(data.flagsCollection.isButton, isTrue);
              expect(data.hasAction(SemanticsAction.tap), isTrue);
              // Android reads the label, or the tooltip when there is none,
              // as the button's content description.
              return data.label.isNotEmpty ? data.label : data.tooltip;
            }(),
        ];
        // Before: three empty names, the text on an ancestor node.
        expect(names, [
          l10n.modelAutoDetectOne('Max output tokens'),
          l10n.modelAutoDetectOne('Vision'),
          l10n.modelAutoDetectOne('Thinking levels'),
        ]);
        semantics.dispose();
      });
    }

    testWidgets('the rows keep their tooltips 12 px below', (tester) async {
      await tester.pumpWidget(
        l10nHost(
          CapabilityCheckRow(
            label: 'Vision',
            value: false,
            onChanged: (_) {},
            onProbe: () async {},
          ),
          scaffold: true,
        ),
      );
      final tooltip = tester.widget<Tooltip>(
        find.ancestor(
          of: find.byIcon(AppIcons.connectivityOk),
          matching: find.byType(Tooltip),
        ),
      );
      final theme = TooltipTheme.of(tester.element(find.byWidget(tooltip)));
      expect(tooltip.message, 'Detect Vision');
      expect(tooltip.verticalOffset ?? theme.verticalOffset, 12);
      expect(tooltip.preferBelow ?? theme.preferBelow, isTrue);
    });
  });

  // --------------------------------------------------------- SET-42 line 3

  testWidgets('SET-42 line 3: Max output tokens keeps 16,384 as 16384', (
    tester,
  ) async {
    final maxOut = TextEditingController();
    addTearDown(maxOut.dispose);
    await tester.pumpWidget(
      l10nHost(
        ProbeTextField(
          controller: maxOut,
          label: _en.modelMaxTokensOpt,
          hint: _en.modelMaxTokensHint,
          probeLabel: 'Max output tokens',
          onProbe: () async {},
        ),
        scaffold: true,
      ),
    );
    for (final (typed, saved) in const [
      ('16,384', 16384),
      ('16 384', 16384),
      ('16384', 16384),
    ]) {
      await tester.enterText(find.byType(TextField), typed);
      await tester.pump();
      // The dialogs save `int.tryParse(text) ?? 0`, where 0 is Buddy's
      // default. Before: "16,384" stayed as typed and saved 0.
      expect(int.tryParse(maxOut.text.trim()) ?? 0, saved, reason: typed);
    }
  });

  // --------------------------------------------------------- SET-42 line 6

  for (final (locale, l10n) in [('en', _en), ('zh', _zh)]) {
    testWidgets("SET-42 line 6: Edit's Test connection counts the models, "
        'as Add does ($locale)', (tester) async {
      final setup = await _providers();
      final key = TextEditingController(text: 'secret');
      final url = TextEditingController(text: _gateway.baseUrl);
      addTearDown(key.dispose);
      addTearDown(url.dispose);
      await tester.pumpWidget(
        l10nProviderHost(
          setup.container,
          ProviderTestButton(provider: _gateway, apiKey: key, baseUrl: url),
          locale: Locale(locale),
          scaffold: true,
        ),
      );
      await tester.tap(find.text(l10n.providerTestConnection));
      await tester.pumpAndSettle();
      // Before: "Connected" / "已连接".
      expect(find.text(l10n.providerTestConnectedModels(3)), findsOneWidget);
    });
  }

  // --------------------------------------------------------- SET-42 line 7

  group('SET-42 line 7: Voice & speech follows a change made elsewhere', () {
    late ProviderRepo providers;
    late SettingsRepo settings;
    late _Models manager;
    late ProviderContainer container;

    /// Voice & speech with no voice input model, open; [before] runs on the
    /// fresh storage first.
    Future<void> open(
      WidgetTester tester, {
      Future<void> Function()? before,
    }) async {
      OrtSupport.debugOverride(true);
      addTearDown(() => OrtSupport.debugOverride(null));
      await tester.binding.setSurfaceSize(const Size(900, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final db = AppDatabase(NativeDatabase.memory());
      providers = ProviderRepo(db);
      settings = SettingsRepo(db);
      manager = _Models(providers);
      final resolver = SpeechBackendResolver(
        settings: settings,
        manager: manager,
        providers: providers,
        keys: _Keys(),
        cloudSttAdapters: {'openai': _CloudStt()},
      );
      final service = SpeechService(
        resolver: resolver,
        settings: settings,
        audioSource: _Audio(),
        hasInputDevice: () async => true,
      );
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          speechServiceProvider.overrideWithValue(service),
          speechModelManagerProvider.overrideWithValue(manager),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await resolver.dispose();
        await db.close();
      });
      await before?.call();
      await tester.pumpWidget(
        l10nProviderHost(container, const VoiceSettingsScreen()),
      );
      await tester.pumpAndSettle();
      expect(find.text(_en.settingsVoiceNoInputModel), findsOneWidget);
    }

    testWidgets('a download that lands after the page was opened', (
      tester,
    ) async {
      await open(tester);
      // The download lands: its row is saved and the coordinator invalidates
      // the catalog, with no picker or page open in between.
      final sense = SpeechModelCatalog.byId(_sense)!;
      manager.installed.add(_sense);
      await providers.ensureLocalProvider();
      await providers.upsertModel(
        ent.Model(
          id: _sense,
          providerId: ent.kLocalProviderId,
          apiName: sense.family,
          displayName: sense.displayName,
          kind: sense.kind,
        ),
      );
      container.invalidate(speechCatalogProvider);
      await tester.pumpAndSettle();
      // Before: the no-model card stayed until the page was reopened.
      expect(find.text(_en.settingsVoiceNoInputModel), findsNothing);
      expect(find.textContaining(sense.displayName), findsWidgets);
    });

    testWidgets('a cloud model that comes back, as after a deletion’s Undo', (
      tester,
    ) async {
      // Dictation names a cloud model that is gone, as while its deletion's
      // Undo is still offered.
      await open(
        tester,
        before: () => settings.setString(
          SpeechBackendResolver.kDictationModel,
          'cloud/whisper',
        ),
      );
      await container.read(providersControllerProvider.future);
      // The model comes back through the providers, with no catalog change.
      await providers.upsertProvider(_cloud);
      await providers.upsertModel(
        const ent.Model(
          id: 'whisper',
          providerId: 'cloud',
          apiName: 'whisper-1',
          displayName: 'Whisper',
          kind: ModelKind.stt,
        ),
      );
      container.invalidate(providersControllerProvider);
      await tester.pumpAndSettle();
      // Before: the no-model card stayed and no row named Whisper.
      expect(find.text(_en.settingsVoiceNoInputModel), findsNothing);
      expect(find.textContaining('Whisper'), findsWidgets);
    });
  });

  // --------------------------------------------------------- SET-42 line 8

  group('SET-42 line 8: a failed Web search write', () {
    late AppDatabase db;
    late ProviderContainer container;
    late _FailingSearchConfig repo;

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      db = AppDatabase(NativeDatabase.memory());
      final keys = KeyringSecureKeyStore();
      repo = _FailingSearchConfig(SettingsRepo(db), keys);
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(keys),
          searchConfigRepoProvider.overrideWithValue(repo),
        ],
      );
    });
    tearDown(() async {
      container.dispose();
      await db.close();
    });

    Future<void> pump(WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 3000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        l10nProviderHost(container, const WebSearchSettingsScreen()),
      );
      await tester.pumpAndSettle();
    }

    List<String> notices() => [
      for (final n in container.read(notificationServiceProvider)) n.message,
    ];

    /// The engine cards from top to bottom.
    List<String> shownOrder(WidgetTester tester) {
      final cards = find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('engine-'),
      );
      final tops = {
        for (final e in cards.evaluate())
          (e.widget.key! as ValueKey<String>).value.substring('engine-'.length):
              tester.getTopLeft(find.byWidget(e.widget)).dy,
      };
      return tops.keys.toList()..sort((a, b) => tops[a]!.compareTo(tops[b]!));
    }

    testWidgets('puts the stored engine order back and says so', (
      tester,
    ) async {
      await pump(tester);
      final stored = (await repo.load()).engineOrder;
      expect(shownOrder(tester), stored);
      repo.failing.add('order');
      tester
          .widget<ReorderableListView>(find.byType(ReorderableListView))
          .onReorderItem!(0, 1);
      await tester.pumpAndSettle();
      // Before: the moved order stayed on screen, the error went uncaught and
      // nothing was said.
      expect(tester.takeException(), isNull);
      expect(shownOrder(tester), stored);
      expect((await repo.load()).engineOrder, stored);
      expect(notices(), [_en.settingSaveFailed]);

      // With writes working again a move is shown and stored.
      repo.failing.clear();
      tester
          .widget<ReorderableListView>(find.byType(ReorderableListView))
          .onReorderItem!(0, 1);
      await tester.pumpAndSettle();
      final moved = [stored[1], stored[0], ...stored.skip(2)];
      expect(shownOrder(tester), moved);
      expect((await repo.load()).engineOrder, moved);
    });

    testWidgets('keeps the stored override switch and says so', (tester) async {
      await pump(tester);
      final engine = (await repo.load()).engineOrder.first;
      await tester.tap(find.text(_en.webSearchEndpointOverride).first);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField).first,
        'https://proxy.example',
      );
      repo.failing.addAll(['override', 'url']);
      await tester.tap(find.byType(Switch).first);
      await tester.pumpAndSettle();
      // Before: an uncaught StateError and no notice.
      expect(tester.takeException(), isNull);
      expect(tester.widget<Switch>(find.byType(Switch).first).value, isFalse);
      expect(await repo.overrideEnabledFor(engine), isFalse);
      // The typed address wasn't stored either, so the field shows what is.
      expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        '',
      );
      expect(notices(), [_en.settingSaveFailed]);
    });
  });

  // -------------------------------------------------------- SET-42 line 13

  group('SET-42 line 13: each dialog disposes its text controllers', () {
    Future<void> cancel(WidgetTester tester) =>
        tester.tap(find.widgetWithText(TextButton, _en.actionCancel).last);

    testWidgets("Providers' five dialogs", (tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final setup = await _providers(
        models: const [
          ent.Model(
            id: 'm',
            providerId: 'p',
            apiName: 'model-x',
            displayName: 'Model X',
          ),
        ],
      );
      await tester.pumpWidget(
        l10nProviderHost(setup.container, const ProvidersScreen()),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(_gateway.name));
      await tester.pumpAndSettle();

      final left = <String, Set<Object>>{
        'Add provider': await _leftUndisposed(
          tester,
          () => tester.tap(find.text(_en.providerAdd)),
          () => cancel(tester),
        ),
        'Manage tags': await _leftUndisposed(
          tester,
          () => tester.tap(findTooltip(_en.providerManageTags)),
          () => tester.tap(
            find.widgetWithText(TextButton, _en.providerActionClose).last,
          ),
        ),
        'Edit provider': await _leftUndisposed(
          tester,
          () => tester.tap(
            find.widgetWithText(TextButton, _en.providerEdit).hitTestable(),
          ),
          () => cancel(tester),
        ),
        'Add model': await _leftUndisposed(
          tester,
          () => tester.tap(
            find.widgetWithText(TextButton, _en.providerModel).hitTestable(),
          ),
          () => cancel(tester),
        ),
        'Edit model': await _leftUndisposed(
          tester,
          () => tester.tap(findTooltip(_en.modelActionEdit)),
          () => cancel(tester),
        ),
      };
      // Before: 3, 1, 3, 3 and 3 left undisposed.
      expect(
        {for (final e in left.entries) e.key: e.value.length},
        {
          'Add provider': 0,
          'Manage tags': 0,
          'Edit provider': 0,
          'Add model': 0,
          'Edit model': 0,
        },
      );
    });

    testWidgets("Cloud speech's four dialogs", (tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final setup = await _providers(
        providers: const [_cloud],
        models: const [
          ent.Model(
            id: 'stt',
            providerId: 'cloud',
            apiName: 'whisper-1',
            displayName: 'Whisper',
            kind: ModelKind.stt,
          ),
        ],
      );
      await tester.pumpWidget(
        l10nProviderHost(
          setup.container,
          const SingleChildScrollView(child: CloudSpeechModelsSection()),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(_cloud.name));
      await tester.pumpAndSettle();

      final left = <String, Set<Object>>{
        'Add cloud provider': await _leftUndisposed(
          tester,
          () => tester.tap(find.text(_en.settingsVoiceAddCloudProvider)),
          () => cancel(tester),
        ),
        'Edit provider': await _leftUndisposed(
          tester,
          () => tester.tap(
            find.widgetWithText(TextButton, _en.providerEdit).hitTestable(),
          ),
          () => cancel(tester),
        ),
        'Add model': await _leftUndisposed(
          tester,
          () => tester.tap(
            find.widgetWithText(TextButton, _en.providerModel).hitTestable(),
          ),
          () => cancel(tester),
        ),
        'Edit model': await _leftUndisposed(
          tester,
          () => tester.tap(findTooltip(_en.modelActionEdit)),
          () => cancel(tester),
        ),
      };
      // Before: 3 each.
      expect(
        {for (final e in left.entries) e.key: e.value.length},
        {
          'Add cloud provider': 0,
          'Edit provider': 0,
          'Add model': 0,
          'Edit model': 0,
        },
      );
    });

    testWidgets('the speaker form', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const SingleChildScrollView(
            child: SpeakersBlock(
              modelId: 'voices',
              initialSpeakers: [
                Speaker(
                  name: 'Alice',
                  voiceId: 'a',
                  gender: SpeakerGender.unspecified,
                  description: '',
                ),
              ],
            ),
          ),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      final left = await _leftUndisposed(
        tester,
        () => tester.tap(find.widgetWithText(ActionChip, _en.actionAdd)),
        () => cancel(tester),
      );
      // Before: 3.
      expect(left, isEmpty);
    });
  });
}
