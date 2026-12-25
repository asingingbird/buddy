import 'dart:async';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/core/byte_size.dart';
import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/settings/voice_models_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:buddy/ui/widgets/download_indicator.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Coordinator extends ModelDownloadCoordinator {
  _Coordinator([this.initial = const {}]);
  final Map<String, ModelDownloadState> initial;
  final held = Completer<void>();
  @override
  Map<String, ModelDownloadState> build() {
    super.build();
    return initial;
  }

  @override
  Future<void> download({
    required ModelDownloadKind kind,
    required String modelId,
    required String displayName,
  }) {
    state = {
      modelId: ModelDownloadState(
        displayName: displayName,
        progress: const DownloadProgress(
          phase: DownloadPhase.downloading,
          fraction: .01,
        ),
      ),
    };
    return held.future;
  }

  @override
  void Function()? stopCallback(String modelId) => () {};
}

String? _focusedTooltip() {
  String? tip;
  FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
    final w = e.widget;
    if (w is Tooltip && w.message != null) {
      tip = w.message;
      return false;
    }
    return true;
  });
  return tip;
}

void main() {
  final sense = SpeechModelCatalog.byId('sherpa-sensevoice-int8')!;
  final kokoro = SpeechModelCatalog.byId('sherpa-kokoro-multi-lang-v1_0')!;
  late AppDatabase db;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    OrtSupport.debugOverride(true);
  });
  tearDown(() async {
    OrtSupport.debugOverride(null);
    await db.close();
  });

  Future<ProviderContainer> mount(
    WidgetTester tester,
    _Coordinator coordinator,
    List<CatalogEntry> entries,
  ) async {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        modelDownloadCoordinatorProvider.overrideWith(() => coordinator),
        unusedSpeechModelsProvider.overrideWith((ref) async => const []),
        speechCatalogProvider.overrideWith((ref) async => entries),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(
            body: SingleChildScrollView(child: VoiceModelsSection()),
          ),
        ),
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    return container;
  }

  for (final phase in <DownloadPhase?>[null, DownloadPhase.extracting]) {
    testWidgets('SET-43.5: paused speech bar is still in $phase', (
      tester,
    ) async {
      final coordinator = _Coordinator({
        sense.id: ModelDownloadState(
          displayName: sense.displayName,
          isPaused: true,
          progress: phase == null ? null : DownloadProgress(phase: phase),
        ),
      });
      await mount(tester, coordinator, [
        CatalogEntry(
          model: sense,
          download: ModelDownload(
            modelId: sense.id,
            downloadUrl: '',
            status: ModelDownloadStatus.failed,
          ),
        ),
      ]);
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        0,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('XC-66.3: Enter on Download keeps focus on replacement Pause', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final coordinator = _Coordinator();
    await mount(tester, coordinator, [
      CatalogEntry(model: kokoro),
      CatalogEntry(model: sense),
    ]);
    final en = await AppLocalizations.delegate.load(const Locale('en'));
    var found = false;
    for (var i = 0; i < 40; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      if (_focusedTooltip() == en.modelActionDownload) {
        found = true;
        break;
      }
    }
    expect(found, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(DownloadIndicator), findsOneWidget);
    expect(_focusedTooltip(), en.modelPauseDownload);
    coordinator.held.complete();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  // SPEECH-38.6 A: Chinese writes sizes as English does, "155 MB" and
  // "2.2 GB"; one formatter writes them for every language (owner,
  // 2026-11-25, XC-70.7 A).
  test('SPEECH-38.6: a size is written with the owner\'s spacing', () {
    expect(formatByteSize(155 << 20, style: ByteSizeStyle.model), '155 MB');
    expect(
      formatByteSize((2.2 * (1 << 30)).round(), style: ByteSizeStyle.model),
      '2.2 GB',
    );
  });
}
