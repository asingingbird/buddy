import 'dart:convert';
import 'dart:io';

import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/voice_models_screen.dart';
import 'package:buddy/features/settings/voice_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/config/config_service_provider.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/sherpa_onnx_stt.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/services/speech/stt_backend.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import '../../support/l10n_host.dart';

const _sense = 'sherpa-sensevoice-int8';
const _qwen = 'sherpa-qwen3-asr-0.6b';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _InstalledModels extends SpeechModelManager {
  _InstalledModels(super.repo);

  Set<String> installed = {_sense, _qwen, 'sherpa-kokoro-multi-lang-v1_0'};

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

  /// Where the installed folders are; a test that needs real files sets it.
  String installedRoot = '/installed';

  @override
  Future<String?> installedDirFor(String id) async =>
      installed.contains(id) ? '$installedRoot/$id' : null;
}

/// Exercise the production resolver, replacing only native decoding after it
/// has picked and built the backend. No model binaries or microphone are needed.
class _RecordingResolver extends SpeechBackendResolver {
  _RecordingResolver({
    required super.settings,
    required super.manager,
    required super.providers,
    required super.keys,
  }) : super(cloudSttAdapters: {'openai': _CloudStt()});

  SttBackend? resolved;

  @override
  Future<SttBackend?> liveFallbackStt({String? language}) async {
    final backend = await super.liveFallbackStt(language: language);
    resolved = backend;
    if (backend == null) return null;
    return _RecordedStt(
      backend is SherpaOnnxStt ? backend.modelDir : backend.id,
    );
  }
}

class _RecordedStt extends SttBackend {
  _RecordedStt(this.id);
  @override
  final String id;
  @override
  String get label => id;
  @override
  bool get capturesOwnAudio => false;
  @override
  Future<bool> isSupported() async => true;
  @override
  Future<bool> hasPermission() async => true;
  @override
  Future<bool> requestPermission() async => true;
  @override
  Future<List<SttLocale>> locales() async => [];
  @override
  Stream<SttEvent> listen({String? localeId, AudioSource? audioSource}) =>
      Stream.value(SttFinal(id));
  @override
  Future<void> stop() async {}
  @override
  Future<void> cancel() async {}
}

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
  String? key = 'test-key';
  @override
  Future<String?> read(String keyRef) async => key;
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ProviderRepo providers;
  late SettingsRepo settings;
  late _InstalledModels manager;
  late _RecordingResolver resolver;
  late SpeechService service;
  late ProviderContainer container;

  setUp(() async {
    OrtSupport.debugOverride(true);
    db = AppDatabase(NativeDatabase.memory());
    providers = ProviderRepo(db);
    settings = SettingsRepo(db);
    manager = _InstalledModels(providers);
    resolver = _RecordingResolver(
      settings: settings,
      manager: manager,
      providers: providers,
      keys: _Keys(),
    );
    service = SpeechService(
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
    await providers.upsertProvider(
      const ent.Provider(
        id: 'cloud',
        name: 'Cloud speech',
        kind: ProviderKind.openai,
        baseUrl: 'https://example.invalid',
        keyRef: 'key',
        extraHeaders: {'x-voice-vendor': 'openai'},
      ),
    );
    await providers.upsertModel(
      const ent.Model(
        id: 'whisper',
        providerId: 'cloud',
        apiName: 'whisper-1',
        displayName: 'Whisper',
        kind: ModelKind.stt,
      ),
    );
    // Installed on-device models have their rows, as after a download. These
    // were saved under an earlier build's name; pickers show the catalog's.
    await providers.ensureLocalProvider();
    for (final id in manager.installed) {
      final model = SpeechModelCatalog.byId(id)!;
      await providers.upsertModel(
        ent.Model(
          id: id,
          providerId: ent.kLocalProviderId,
          apiName: model.family,
          displayName: '${model.displayName} — earlier name',
          kind: model.kind,
        ),
      );
    }
  });

  tearDown(() async {
    container.dispose();
    await resolver.dispose();
    await db.close();
    OrtSupport.debugOverride(null);
  });

  test(
    'Live same-as-dictation reports missing cloud key instead of on-device',
    () async {
      await settings.setString(
        SpeechBackendResolver.kDictationModel,
        'cloud/whisper',
      );
      final keys = _Keys()..key = null;
      final resolver = _RecordingResolver(
        settings: settings,
        manager: manager,
        providers: providers,
        keys: keys,
      );
      final service = SpeechService(
        resolver: resolver,
        settings: settings,
        audioSource: _Audio(),
        hasInputDevice: () async => true,
      );
      expect(
        (await service.sttAvailability(live: true)).remedy,
        SpeechRemedy.addCloudKey,
      );
    },
  );

  test('switching to cloud retires the cached on-device recognizer', () async {
    await settings.setString(SpeechBackendResolver.kDictationModel, _sense);
    final old = await resolver.dictationStt(language: 'en');
    await settings.setString(
      SpeechBackendResolver.kDictationModel,
      'cloud/whisper',
    );

    await resolver.dictationStt(language: 'en');

    await settings.setString(SpeechBackendResolver.kDictationModel, _sense);
    expect(await resolver.dictationStt(language: 'en'), isNot(same(old)));
  });

  test(
    'deleting a model releases cached recognizers before files are removed',
    () async {
      final root = Directory.systemTemp.createTempSync('buddy-delete-speech-');
      final paths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
      addTearDown(() async {
        PathProviderPlatform.instance = paths;
        await root.delete(recursive: true);
      });
      // A real installed folder, so the order can be seen (SPEECH-57 line 8).
      manager.installedRoot = '${root.path}/installed';
      final folder = Directory('${root.path}/installed/$_sense')
        ..createSync(recursive: true);
      File('${folder.path}/model.int8.onnx').writeAsBytesSync([0]);
      await settings.setString(SpeechBackendResolver.kDictationModel, _sense);
      final old = await resolver.dictationStt(language: 'en');
      // Runs after the resolver's own release hook, added when it was built.
      bool? filesAtRelease;
      manager.beforeDelete.add(() async {
        filesAtRelease = folder.existsSync();
      });

      await manager.delete(_sense);

      expect(filesAtRelease, isTrue, reason: 'released before files went');
      expect(folder.existsSync(), isFalse, reason: 'then the files went');
      expect(await resolver.dictationStt(language: 'en'), isNot(same(old)));
    },
  );

  test(
    'Live installed pick bypasses Dictation cloud; empty Live preserves it',
    () async {
      await settings.setString(
        SpeechBackendResolver.kDictationModel,
        'cloud/whisper',
      );
      await settings.setString(SpeechBackendResolver.kLiveModel, _qwen);
      expect(
        (await service.sttAvailability(live: true, language: 'en')).backendId,
        'sherpa',
      );
      final local = await service.listen(live: true, localeId: 'en').toList();
      expect((local.single as SttFinal).text, '/installed/$_qwen');
      expect(
        (resolver.resolved as SherpaOnnxStt).family,
        SherpaSttFamily.qwen3,
      );
      expect(await service.effectiveOnDeviceSttModelId(live: true), _qwen);

      await settings.remove(SpeechBackendResolver.kLiveModel);
      expect(
        (await service.sttAvailability(live: true, language: 'en')).backendId,
        'cloud',
      );
      final fallback = await service
          .listen(live: true, localeId: 'en')
          .toList();
      expect((fallback.single as SttFinal).text, 'cloud:openai/whisper');
    },
  );

  test(
    'empty or uninstalled Live keeps Dictation on-device preference',
    () async {
      await settings.setString(SpeechBackendResolver.kDictationModel, _qwen);
      for (final pref in ['', 'uninstalled-model']) {
        await settings.setString(SpeechBackendResolver.kLiveModel, pref);
        final events = await service
            .listen(live: true, localeId: 'en')
            .toList();
        expect((events.single as SttFinal).text, '/installed/$_qwen');
        expect(await service.effectiveOnDeviceSttModelId(live: true), _qwen);
      }
    },
  );

  test(
    'broad-language rule overrides SenseVoice for Dictation and Live',
    () async {
      await settings.setString(SpeechBackendResolver.kDictationModel, _sense);
      await settings.setString(SpeechBackendResolver.kLiveModel, _sense);
      await service.setSttLocalePref('es');
      expect(await service.effectiveOnDeviceSttModelId(), _qwen);
      expect(await service.effectiveOnDeviceSttModelId(live: true), _qwen);
      final events = await service.listen(live: true).toList();
      expect((events.single as SttFinal).text, '/installed/$_qwen');
      final backend = await resolver.dictationStt(language: 'es');
      expect((backend as SherpaOnnxStt).modelDir, '/installed/$_qwen');
    },
  );

  for (final includesLocal in [false, true]) {
    testWidgets(
      'Replace restore refreshes cached STT picker rows (local=$includesLocal)',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('speech-restore-'),
        ))!;
        final oldPaths = PathProviderPlatform.instance;
        PathProviderPlatform.instance = _Paths(root.path);
        addTearDown(() async {
          PathProviderPlatform.instance = oldPaths;
          await root.delete(recursive: true);
        });
        await tester.runAsync(() async {
          for (final id in [_sense, _qwen]) {
            // Installed: the folder is on disk, which the reconcile checks
            // before it keeps a ready row (SPEECH-57 line 4).
            await Directory('${root.path}/$id').create(recursive: true);
            await File('${root.path}/$id/tokens.txt').writeAsString('a 0\n');
            await providers.upsertDownload(
              ModelDownload(
                modelId: id,
                downloadUrl: 'https://example.invalid/model',
                extractSubpath: id,
                status: ModelDownloadStatus.ready,
                updatedAt: 0,
              ),
            );
          }
          final file = File('${root.path}/providers.bbk');
          await BackupV3.write(
            file,
            passphrase: 'Tr0ubad0ur&3',
            header: const {'exportVersion': 8},
            entries: Stream.value(
              BackupEntry.bytes(
                'providers',
                'providers',
                utf8.encode(
                  jsonEncode({
                    'providers': [
                      if (includesLocal)
                        {
                          'id': 'local',
                          'name': 'On-device',
                          'kind': 'openAiCompatible',
                          'baseUrl': '',
                        },
                    ],
                  }),
                ),
              ),
            ),
            iterations: 100000,
          );
          await container
              .read(configServiceProvider)
              .importBackup(
                file,
                'Tr0ubad0ur&3',
                db,
                mode: ImportMode.replace,
                supportDirectory: root,
                resolveDestinations: (changes) async => {},
              );
          expect(
            (await providers.modelsOfKind(
              ModelKind.stt,
            )).where((m) => m.providerId == 'local'),
            isEmpty,
          );
          // A restarted scope can load Chat's picker before Voice reconciles.
          // Use the production manager/provider wiring for this repair.
          container.dispose();
          container = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              speechServiceProvider.overrideWithValue(service),
            ],
          );
          final cached = await container.read(
            providersControllerProvider.future,
          );
          expect(cached.localModels, isEmpty);
          await container.read(speechModelManagerProvider).reconcileFromDisk();
          final deadline = DateTime.now().add(const Duration(seconds: 8));
          while (DateTime.now().isBefore(deadline)) {
            final refreshed = await container.read(
              providersControllerProvider.future,
            );
            if ([_sense, _qwen].every(
              (id) => refreshed.localModels.any((model) => model.id == id),
            )) {
              break;
            }
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          expect(
            container
                .read(providersControllerProvider)
                .requireValue
                .localModels
                .map((model) => model.id),
            containsAll([_sense, _qwen]),
          );
        });
        await tester.binding.setSurfaceSize(const Size(900, 1600));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          l10nProviderHost(container, const VoiceSettingsScreen()),
        );
        await tester.pumpAndSettle();
        final l10n = await AppLocalizations.delegate.load(const Locale('en'));
        for (final title in [
          l10n.settingsVoiceDictationModel,
          l10n.settingsVoiceLiveSttModel,
        ]) {
          await tester.tap(find.text(title).first);
          await tester.pumpAndSettle();
          for (final id in [_sense, _qwen]) {
            expect(
              find.descendant(
                of: find.byType(ModelPickerSheet),
                matching: find.text(
                  SpeechModelCatalog.byId(id)!.displayName,
                  skipOffstage: false,
                ),
                skipOffstage: false,
              ),
              findsOneWidget,
            );
          }
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        }
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  for (final locale in ['en', 'zh']) {
    testWidgets('installed STT choices persist in each row ($locale)', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(320, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final l10n = await AppLocalizations.delegate.load(Locale(locale));
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const VoiceSettingsScreen(),
          locale: Locale(locale),
        ),
      );
      await tester.pumpAndSettle();
      final sense = SpeechModelCatalog.byId(_sense)!.displayName;
      final qwen = SpeechModelCatalog.byId(_qwen)!.displayName;
      expect(
        find.text('$sense · ${l10n.settingsVoiceOnDevice}'),
        findsOneWidget,
      );
      // The sheet is shorter than its list, so rows below the fold are built
      // but offstage: look at all of them.
      Finder row(String name) => find.ancestor(
        of: find.descendant(
          of: find.byType(ModelPickerSheet),
          matching: find.text(name, skipOffstage: false),
          skipOffstage: false,
        ),
        matching: find.byType(ListTile, skipOffstage: false),
      );
      for (final (title, key) in [
        (
          l10n.settingsVoiceDictationModel,
          SpeechBackendResolver.kDictationModel,
        ),
        (l10n.settingsVoiceLiveSttModel, SpeechBackendResolver.kLiveModel),
      ]) {
        // The row comes first; the note below repeats the name as its key.
        await tester.tap(find.text(title).first);
        await tester.pumpAndSettle();
        // One list: on-device and cloud models together, no tabs.
        expect(find.byType(TabBar), findsNothing);
        expect(row('Whisper'), findsOneWidget);
        expect(
          tester.widget<ListTile>(row(sense)).selected,
          key == SpeechBackendResolver.kDictationModel,
        );
        // An on-device row names the On-device provider and its tags.
        for (final text in [
          l10n.settingsVoiceOnDevice,
          l10n.tagLabelLocal,
          'STT',
          l10n.tagLabelBatch,
        ]) {
          expect(
            find.descendant(
              of: row(qwen),
              matching: find.textContaining(text, skipOffstage: false),
              skipOffstage: false,
            ),
            findsWidgets,
          );
        }
        await tester.ensureVisible(
          find.descendant(
            of: find.byType(ModelPickerSheet),
            matching: find.text(qwen, skipOffstage: false),
            skipOffstage: false,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(qwen));
        await tester.pumpAndSettle();
        expect(await settings.getString(key), _qwen);
        expect(
          find.text('$qwen · ${l10n.settingsVoiceOnDevice}'),
          findsWidgets,
        );
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('read-aloud pins installed Kokoro as its on-device choice', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await settings.setString(
      SpeechBackendResolver.kReadAloudModel,
      'cloud/tts',
    );
    await tester.pumpWidget(
      l10nProviderHost(container, const VoiceSettingsScreen()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Read-aloud model'));
    await tester.pumpAndSettle();
    expect(find.byType(TabBar), findsNothing);
    // Pinned once above the cloud models, never also listed as a model.
    final onDevice = find.ancestor(
      of: find.text('Kokoro'),
      matching: find.byType(ListTile),
    );
    expect(onDevice, findsOneWidget);
    for (final text in ['On-device', 'Local', 'TTS']) {
      expect(
        find.descendant(of: onDevice, matching: find.textContaining(text)),
        findsWidgets,
      );
    }
    await tester.tap(find.text('Kokoro'));
    await tester.pumpAndSettle();
    expect(
      await settings.getString(SpeechBackendResolver.kReadAloudModel),
      isNull,
    );
    expect(find.text('Kokoro · On-device'), findsOneWidget);
  });

  // SET-29.1: with its cloud model (or that model's provider) deleted, a row
  // names what is used instead, and its picker ticks that same choice.
  group('SET-29.1 a deleted cloud model', () {
    /// Opens [title]'s picker and returns how many rows it ticks, and whether
    /// the row named [name] is one of them.
    Future<(int, bool)> ticks(
      WidgetTester tester,
      String title,
      String name,
    ) async {
      await tester.binding.setSurfaceSize(const Size(900, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        l10nProviderHost(container, const VoiceSettingsScreen()),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(title).first);
      await tester.pumpAndSettle();
      final rows = find.descendant(
        of: find.byType(ModelPickerSheet),
        matching: find.byType(ListTile, skipOffstage: false),
        skipOffstage: false,
      );
      final named = find.ancestor(
        of: find.descendant(
          of: find.byType(ModelPickerSheet),
          matching: find.text(name, skipOffstage: false),
          skipOffstage: false,
        ),
        matching: find.byType(ListTile, skipOffstage: false),
      );
      return (
        tester.widgetList<ListTile>(rows).where((row) => row.selected).length,
        tester.widget<ListTile>(named).selected,
      );
    }

    for (final ref in ['cloud/tts', 'gone/tts']) {
      testWidgets('Read-aloud ticks Kokoro ($ref)', (tester) async {
        await settings.setString(SpeechBackendResolver.kReadAloudModel, ref);
        final (count, kokoro) = await ticks(
          tester,
          'Read-aloud model',
          'Kokoro',
        );
        expect(find.text('Kokoro · On-device'), findsOneWidget);
        expect((count, kokoro), (1, true));
      });
    }

    for (final ref in ['cloud/live', 'gone/live']) {
      testWidgets('Live STT ticks Same as dictation ($ref)', (tester) async {
        await settings.setString(SpeechBackendResolver.kLiveModel, ref);
        final (count, same) = await ticks(
          tester,
          'Live STT model',
          'Same as dictation',
        );
        expect(find.text('Same as dictation'), findsWidgets);
        expect((count, same), (1, true));
      });
    }

    for (final ref in ['cloud/batch', 'gone/whisper']) {
      testWidgets('Dictation ticks its on-device fallback ($ref)', (
        tester,
      ) async {
        await settings.setString(SpeechBackendResolver.kDictationModel, ref);
        final fallback = SpeechModelCatalog.byId(
          (await service.effectiveOnDeviceSttModelId())!,
        )!.displayName;
        final (count, used) = await ticks(tester, 'Dictation model', fallback);
        expect(find.text('$fallback · On-device'), findsOneWidget);
        expect((count, used), (1, true));
      });
    }
  });

  testWidgets(
    'downloads mark installed STT as Installed without selection actions',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final entries = (await manager.catalog())
          .where((e) => e.model.kind == ModelKind.stt)
          .toList();
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          Scaffold(body: VoiceModelsSection(catalog: AsyncData(entries))),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Installed'), findsNWidgets(2));
      expect(find.text('Use'), findsNothing);
      expect(find.text('In use'), findsNothing);
    },
  );
}
