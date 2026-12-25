import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/providers/ocr_models_section.dart';
import 'package:buddy/features/settings/voice_models_screen.dart';
import 'package:buddy/features/settings/widgets/local_model_widgets.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/durable_removal.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/download_indicator.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'support/tooltip_finder.dart';

class _Coordinator extends ModelDownloadCoordinator {
  _Coordinator(this.initial);
  final Map<String, ModelDownloadState> initial;
  @override
  Map<String, ModelDownloadState> build() {
    super.build();
    return initial;
  }

  @override
  void Function()? stopCallback(String modelId) => () {};
}

void main() {
  final sense = SpeechModelCatalog.byId('sherpa-sensevoice-int8')!;
  final old = UnusedSpeechModel(
    subpath: 'speech_models/Old model',
    sizeBytes: 1024,
    directory: Directory('/unused-r81-fixture'),
  );
  for (final language in ['en', 'zh']) {
    for (final state in ['missing', 'installed', 'paused', 'active']) {
      testWidgets('IMP-42 $language $state names model actions once', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        try {
          OrtSupport.debugOverride(true);
          addTearDown(() => OrtSupport.debugOverride(null));
          final db = AppDatabase(NativeDatabase.memory());
          addTearDown(db.close);
          final row = ModelDownload(
            modelId: sense.id,
            downloadUrl: '',
            status: state == 'installed'
                ? ModelDownloadStatus.ready
                : ModelDownloadStatus.failed,
          );
          final container = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              unusedSpeechModelsProvider.overrideWith((ref) async => const []),
              speechCatalogProvider.overrideWith(
                (ref) async => [
                  CatalogEntry(
                    model: sense,
                    download: state == 'missing' ? null : row,
                  ),
                ],
              ),
              modelDownloadCoordinatorProvider.overrideWith(
                () => _Coordinator(
                  state == 'active'
                      ? {
                          sense.id: ModelDownloadState(
                            displayName: sense.displayName,
                            progress: const DownloadProgress(
                              phase: DownloadPhase.downloading,
                              fraction: .2,
                            ),
                          ),
                        }
                      : {},
                ),
              ),
            ],
          );
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                locale: Locale(language),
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
          final l10n = await AppLocalizations.delegate.load(Locale(language));
          expect(
            find.bySemanticsLabel(l10n.modelNamedDetails(sense.displayName)),
            findsOneWidget,
          );
          final actions = switch (state) {
            'installed' => [l10n.modelNamedDelete(sense.displayName)],
            'paused' => [
              l10n.modelNamedResume(sense.displayName),
              l10n.modelNamedDiscard(sense.displayName),
            ],
            'active' => [
              l10n.modelNamedPause(sense.displayName),
              l10n.modelNamedStop(sense.displayName),
            ],
            _ => [l10n.modelNamedDownload(sense.displayName)],
          };
          for (final action in actions) {
            expect(find.bySemanticsLabel(action), findsOneWidget);
          }
          expect(findTooltip(l10n.modelActionViewDetails), findsOneWidget);
        } finally {
          semantics.dispose();
        }
      });
    }
    testWidgets(
      'SET-43.4 XC-66.7 $language hides last unused row and restores Undo; exact dialog',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          final db = AppDatabase(NativeDatabase.memory());
          addTearDown(db.close);
          final container = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              unusedSpeechModelsProvider.overrideWith((ref) async => [old]),
              speechCatalogProvider.overrideWith((ref) async => const []),
            ],
          );
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                locale: Locale(language),
                localizationsDelegates: appLocalizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: const Scaffold(
                  body: SingleChildScrollView(child: VoiceModelsSection()),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final l10n = await AppLocalizations.delegate.load(Locale(language));
          await tester.tap(findTooltip(l10n.modelActionDelete));
          await tester.pumpAndSettle();
          expect(
            find.text(l10n.confirmDestructiveTitle(old.name)),
            findsOneWidget,
          );
          expect(find.text(l10n.confirmDestructiveModel), findsOneWidget);
          expect(
            find.widgetWithText(FilledButton, l10n.actionDelete),
            findsOneWidget,
          );
          await tester.tap(find.text(l10n.actionCancel));
          await tester.pumpAndSettle();
          expect(
            find.bySemanticsLabel(l10n.modelNamedDelete(old.name)),
            findsOneWidget,
          );
          final removal = container.read(deferredItemRemovalsProvider.notifier);
          removal.remove(
            'unused-speech:${old.directory.path}',
            (_) async {},
            successMessage: l10n.historyItemDeleted,
            failureMessage: l10n.removalModelFilesFailed,
          );
          await tester.pumpAndSettle();
          expect(
            find.text(l10n.speechUnusedModelsTitle.toUpperCase()),
            findsNothing,
          );
          final cloudHeading = find.text(
            l10n.settingsVoiceCloudSpeechOptional.toUpperCase(),
          );
          final readAloudHeading = find.text(
            l10n.settingsVoiceReadAloudTts.toUpperCase(),
          );
          expect(
            tester.getTopLeft(cloudHeading).dy -
                tester.getBottomLeft(readAloudHeading).dy,
            AppSpacing.sm + AppSpacing.lg,
          );
          final toast = container
              .read(notificationServiceProvider.notifier)
              .pendingToast!;
          toast.action!.onPressed();
          toast.complete(ToastDismissReason.action);
          expect(container.read(deferredItemRemovalsProvider), isEmpty);
          await tester.pumpAndSettle();
          expect(
            find.text(l10n.speechUnusedModelsTitle.toUpperCase()),
            findsOneWidget,
          );
        } finally {
          semantics.dispose();
        }
      },
    );
    testWidgets(
      'SPEECH-38.6 $language Qwen summary and detail match binary size',
      (tester) async {
        final l10n = await AppLocalizations.delegate.load(Locale(language));
        final model = SpeechModelCatalog.all.singleWhere(
          (m) => m.displayName == 'Qwen3 ASR 1.7B',
        );
        final size = (model.sizeBytes / (1024 * 1024 * 1024)).toStringAsFixed(
          1,
        );
        expect(size, '2.2');
        expect(l10n.speechModelQwen3Asr17bSummary, contains('$size GB'));
        expect(l10n.speechModelQwen3Asr17bLimitation1, contains('$size GB'));
        expect(l10n.speechModelQwen3Asr17bLimitation1, contains('2.5 GB'));
      },
    );
    testWidgets(
      'SET-43.4 $language catalog error uses larger next-heading gap',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            unusedSpeechModelsProvider.overrideWith((ref) async => [old]),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: Locale(language),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: SingleChildScrollView(
                  child: VoiceModelsSection(
                    catalog: AsyncError<List<CatalogEntry>>(
                      StateError('fixture'),
                      StackTrace.empty,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final l10n = await AppLocalizations.delegate.load(Locale(language));
        final errorBottom = tester
            .getBottomLeft(find.byType(ModelCatalogLoadFailed).last)
            .dy;
        final headingTop = tester
            .getTopLeft(find.text(l10n.speechUnusedModelsTitle.toUpperCase()))
            .dy;
        expect(headingTop - errorBottom, AppSpacing.lg);
      },
    );
    testWidgets('IMP-42 $language paused indicator names Resume and Stop', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          MaterialApp(
            locale: Locale(language),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: DownloadIndicator(
                displayName: 'SenseVoice',
                paused: true,
                fraction: .2,
                onCancel: () {},
                onPauseResume: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final l10n = await AppLocalizations.delegate.load(Locale(language));
        expect(
          find.bySemanticsLabel(l10n.modelNamedResume('SenseVoice')),
          findsOneWidget,
        );
        expect(
          find.bySemanticsLabel(l10n.modelNamedStop('SenseVoice')),
          findsOneWidget,
        );
      } finally {
        semantics.dispose();
      }
    });
    for (final state in [
      'missing',
      'installed',
      'resumable',
      'active',
      'paused',
    ]) {
      testWidgets('IMP-42 $language OCR $state names each action', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        try {
          OrtSupport.debugOverride(true);
          addTearDown(() => OrtSupport.debugOverride(null));
          final db = AppDatabase(NativeDatabase.memory());
          addTearDown(db.close);
          const model = OcrModelCatalog.ppOcrV6;
          final container = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              ocrInstallReadinessProvider.overrideWith(
                (ref) async => state == 'installed'
                    ? const ModelReadinessState.ready()
                    : const ModelReadinessState.missing(),
              ),
              ocrCatalogProvider.overrideWith(
                (ref) async => [
                  OcrCatalogEntry(
                    model: model,
                    download: state == 'resumable'
                        ? ModelDownload(
                            modelId: model.id,
                            downloadUrl: '',
                            status: ModelDownloadStatus.failed,
                            downloadedBytes: 100,
                          )
                        : null,
                  ),
                ],
              ),
              modelDownloadCoordinatorProvider.overrideWith(
                () => _Coordinator(
                  state == 'active' || state == 'paused'
                      ? {
                          model.id: ModelDownloadState(
                            displayName: model.displayName,
                            isPaused: state == 'paused',
                            progress: const DownloadProgress(
                              phase: DownloadPhase.downloading,
                              fraction: .2,
                            ),
                          ),
                        }
                      : {},
                ),
              ),
            ],
          );
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                locale: Locale(language),
                localizationsDelegates: appLocalizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: const Scaffold(body: OcrModelsSection()),
              ),
            ),
          );
          for (var i = 0; i < 8; i++) {
            await tester.pump(const Duration(milliseconds: 50));
          }
          final l10n = await AppLocalizations.delegate.load(Locale(language));
          final actions = switch (state) {
            'installed' => [l10n.modelNamedDelete(model.displayName)],
            'resumable' => [
              l10n.modelNamedResume(model.displayName),
              l10n.modelNamedDiscard(model.displayName),
            ],
            'active' => [
              l10n.modelNamedPause(model.displayName),
              l10n.modelNamedStop(model.displayName),
            ],
            'paused' => [
              l10n.modelNamedResume(model.displayName),
              l10n.modelNamedStop(model.displayName),
            ],
            _ => [l10n.modelNamedDownload(model.displayName)],
          };
          expect(
            find.bySemanticsLabel(l10n.modelNamedDetails(model.displayName)),
            findsOneWidget,
          );
          for (final action in actions) {
            expect(find.bySemanticsLabel(action), findsOneWidget);
          }
        } finally {
          semantics.dispose();
        }
      });
    }
  }
}
