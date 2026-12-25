import 'dart:async';

import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/models/ocr_readiness_notice.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/image_picker_buttons.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart' show StateProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// Both on-device OCR entry points — the OCR tool and Image Translate — must
/// make EVERY readiness state observable, with the remedy that actually fixes it
/// and a percentage only when one honestly exists.
///
/// Driven through the real `ocrReadinessProvider` composition: only the disk
/// answer ([ocrInstallReadinessProvider]) and the in-flight half (the download
/// coordinator) are seeded, so a regression in the composition, the message
/// mapping or the remedy wiring fails here.
class _NoticeCoordinator extends ModelDownloadCoordinator {
  int stops = 0;
  void stop() {
    stops++;
  }

  @override
  void Function()? stopCallback(String modelId) =>
      isDownloading(modelId) ? stop : null;
}

void main() {
  late AppDatabase db;
  late AppLocalizations en;

  setUpAll(() async {
    en = await AppLocalizations.delegate.load(const Locale('en'));
  });

  setUp(() {
    // Pin the ORT gate so the tests don't depend on the host's macOS version.
    OrtSupport.debugOverride(true);
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    OrtSupport.debugOverride(null);
    await db.close();
  });

  /// [started]: a download the coordinator has begun, before its first
  /// progress event (an entry with no progress).
  ProviderContainer containerFor(
    ModelReadinessState disk, {
    DownloadProgress? inFlight,
    bool started = false,
    bool translate = false,
  }) {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        modelDownloadCoordinatorProvider.overrideWith(_NoticeCoordinator.new),
        ocrInstallReadinessProvider.overrideWith((ref) => Future.value(disk)),
        // The coarse status still backs the controllers; keep it consistent with
        // the typed answer so nothing reads a contradiction.
        ocrStatusProvider.overrideWith(
          (ref) => Future.value(
            disk.isReady ? OcrStatus.ready : OcrStatus.needsModel,
          ),
        ),
        if (translate)
          translateControllerProvider.overrideWith(TranslateController.new),
      ],
    );
    if (inFlight != null || started) {
      // Seed the coordinator's real state map, so the overlay under test is the
      // production one rather than a stand-in.
      container.read(modelDownloadCoordinatorProvider.notifier).state = {
        OcrModelCatalog.ppOcrV6.id: ModelDownloadState(
          displayName: OcrModelCatalog.ppOcrV6.displayName,
          progress: inFlight,
        ),
      };
    }
    return container;
  }

  /// Pumps OCR or Translate's image menu in the given readiness.
  ///
  /// A busy state draws an INDETERMINATE progress indicator, which animates
  /// forever — `pumpAndSettle` never returns there, so those states are pumped a
  /// fixed number of frames instead. (That the bar animates at all is the point:
  /// it is what an unmeasurable phase must look like.)
  Future<ProviderContainer> pump(
    WidgetTester tester,
    ModelReadinessState disk, {
    DownloadProgress? inFlight,
    bool started = false,
    bool translate = false,
  }) async {
    final container = containerFor(
      disk,
      inFlight: inFlight,
      started: started,
      translate: translate,
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        translate ? const TranslateScreen() : const OcrScreen(),
      ),
    );
    Future<void> settle() async {
      if (inFlight == null && !started) {
        await tester.pumpAndSettle();
        return;
      }
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await settle();
    // Translate's Choose image opens the readiness notice until OCR is ready;
    // once ready it would open the picker instead.
    if (translate && !disk.isReady) {
      await tester.tap(findTooltip(en.ocrActionChooseImage));
      await settle();
    }
    return container;
  }

  /// The readiness states a user can land in, with what each must SAY.
  final observable =
      <
        String,
        ({
          ModelReadinessState disk,
          DownloadProgress? inFlight,
          String contains,
        })
      >{
        'missing': (
          disk: const ModelReadinessState.missing(),
          inFlight: null,
          contains: 'requires the PP-OCRv6 model.',
        ),
        'downloading': (
          disk: const ModelReadinessState.missing(),
          inFlight: const DownloadProgress(
            phase: DownloadPhase.downloading,
            fraction: 0.42,
            receivedBytes: 42 * 1024 * 1024,
            totalBytes: 100 * 1024 * 1024,
          ),
          contains: 'Downloading',
        ),
        'verifying': (
          disk: const ModelReadinessState.missing(),
          inFlight: const DownloadProgress(phase: DownloadPhase.verifying),
          contains: 'Verifying',
        ),
        'extracting': (
          disk: const ModelReadinessState.missing(),
          inFlight: const DownloadProgress(phase: DownloadPhase.extracting),
          contains: 'Extracting',
        ),
        'installing': (
          disk: const ModelReadinessState.missing(),
          inFlight: const DownloadProgress(phase: DownloadPhase.installing),
          contains: 'Installing',
        ),
        'corrupt': (
          disk: const ModelReadinessState.corrupt(detail: 'rec wrong size'),
          inFlight: null,
          contains: 'damaged',
        ),
      };

  for (final translate in [false, true]) {
    final surface = translate ? 'Image Translate' : 'the OCR tool';

    group('$surface makes every readiness state observable', () {
      for (final entry in observable.entries) {
        testWidgets('${entry.key} is named on screen', (tester) async {
          await pump(
            tester,
            entry.value.disk,
            inFlight: entry.value.inFlight,
            translate: translate,
          );

          expect(
            find.textContaining(entry.value.contains),
            findsOneWidget,
            reason: '$surface must say what state the model is in',
          );
          // Every non-ready state blocks picking an image: there is no engine
          // loaded, so enabling the picker would fail mid-recognition.
          // Translate's Choose image stays tappable and shows this notice.
          if (!translate) {
            expect(
              tester
                  .widget<FilledButton>(
                    find.descendant(
                      of: find.byType(ChooseImageButton),
                      matching: find.byType(FilledButton),
                    ),
                  )
                  .onPressed,
              isNull,
            );
          }
        });
      }

      testWidgets('the initial check stays quiet until a picker is requested', (
        tester,
      ) async {
        // The disk answer is still coming (it hashes ~45 MB in production).
        // Anything rendered here would flash for a frame and be replaced, and a
        // busy-looking indicator would depict an install the user never started
        // — which also left `pumpAndSettle` spinning forever.
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            ocrInstallReadinessProvider.overrideWith(
              (ref) => Completer<ModelReadinessState>().future,
            ),
            if (translate)
              translateControllerProvider.overrideWith(TranslateController.new),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            translate ? const TranslateScreen() : const OcrScreen(),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(CircularProgressIndicator), findsNothing);
        await tester.tap(
          translate
              ? findTooltip(en.ocrActionChooseImage)
              : find.text(en.ocrActionChooseImage),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text(en.ocrChecking), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        expect(find.text(en.ocrActionDownloadModel), findsNothing);
        expect(find.text(en.modelActionRedownload), findsNothing);
        expect(
          find.text(en.actionStop),
          findsNothing,
          reason: 'there is no download to cancel',
        );
        expect(
          find.descendant(
            of: find.byType(OcrReadinessNotice),
            matching: find.byType(LinearProgressIndicator),
          ),
          findsNothing,
        );
        // The action remains available so the user can request the check overlay.
        if (!translate) {
          expect(
            tester
                .widget<FilledButton>(
                  find.descendant(
                    of: find.byType(ChooseImageButton),
                    matching: find.byType(FilledButton),
                  ),
                )
                .onPressed,
            isNotNull,
          );
        }
      });

      testWidgets('ready says nothing and enables the picker', (tester) async {
        await pump(
          tester,
          const ModelReadinessState.ready(),
          translate: translate,
        );

        expect(find.text(en.ocrActionDownloadModel), findsNothing);
        expect(find.textContaining('damaged'), findsNothing);
        if (translate) {
          // Ready: Choose image picks directly, with no notice in the way.
          expect(find.byType(OcrReadinessNotice), findsNothing);
          expect(
            tester
                .widget<IconButton>(
                  find.widgetWithIcon(IconButton, AppIcons.attachPhoto),
                )
                .onPressed,
            isNotNull,
          );
        } else {
          expect(find.byType(OcrReadinessNotice), findsOneWidget);
          expect(
            tester
                .widget<FilledButton>(
                  find.descendant(
                    of: find.byType(ChooseImageButton),
                    matching: find.byType(FilledButton),
                  ),
                )
                .onPressed,
            isNotNull,
          );
        }
      });

      testWidgets('unsupported explains the OS and offers no download', (
        tester,
      ) async {
        await pump(
          tester,
          const ModelReadinessState.unsupported(),
          translate: translate,
        );

        expect(find.text(en.ocrActionDownloadModel), findsNothing);
        expect(find.text(en.modelActionRedownload), findsNothing);
        expect(find.textContaining('macOS'), findsOneWidget);
      });
    });

    group('$surface shows a percentage only when one exists', () {
      testWidgets('a moving transfer drives a determinate bar', (tester) async {
        await pump(
          tester,
          const ModelReadinessState.missing(),
          inFlight: const DownloadProgress(
            phase: DownloadPhase.downloading,
            fraction: 0.42,
            receivedBytes: 42,
            totalBytes: 100,
          ),
          translate: translate,
        );

        final bar = tester.widget<LinearProgressIndicator>(
          find.descendant(
            of: find.byType(OcrReadinessNotice),
            matching: find.byType(LinearProgressIndicator),
          ),
        );
        expect(bar.value, closeTo(0.42, 0.001));
      });

      for (final phase in [
        DownloadPhase.verifying,
        DownloadPhase.extracting,
        DownloadPhase.installing,
      ]) {
        testWidgets('${phase.name} is indeterminate and shows no percent', (
          tester,
        ) async {
          // The manager keeps handing a fraction along after the transfer; a bar
          // frozen at 100% reads as a stalled download, so it must be dropped.
          await pump(
            tester,
            const ModelReadinessState.missing(),
            inFlight: DownloadProgress(
              phase: phase,
              fraction: 1,
              receivedBytes: 100,
              totalBytes: 100,
            ),
            translate: translate,
          );

          final bar = tester.widget<LinearProgressIndicator>(
            find.descendant(
              of: find.byType(OcrReadinessNotice),
              matching: find.byType(LinearProgressIndicator),
            ),
          );
          expect(bar.value, isNull, reason: phase.name);
          expect(find.textContaining('%'), findsNothing, reason: phase.name);
          expect(find.textContaining('100 MB'), findsNothing);
        });
      }

      testWidgets('a started download with no phase yet shows no percent', (
        tester,
      ) async {
        // The coordinator's entry before the first progress event: preparing,
        // an indeterminate bar with no number.
        await pump(
          tester,
          const ModelReadinessState.missing(),
          started: true,
          translate: translate,
        );
        final bar = tester.widget<LinearProgressIndicator>(
          find.descendant(
            of: find.byType(OcrReadinessNotice),
            matching: find.byType(LinearProgressIndicator),
          ),
        );
        expect(bar.value, isNull);
        expect(find.textContaining('%'), findsNothing);
      });
    });

    for (final remedy in ['missing', 'corrupt', 'downloading']) {
      testWidgets(
        '$surface $remedy remedy opens OCR settings without cancellation',
        (tester) async {
          final inFlight = remedy == 'downloading'
              ? const DownloadProgress(
                  phase: DownloadPhase.downloading,
                  fraction: 0.42,
                )
              : null;
          final container = containerFor(
            remedy == 'corrupt'
                ? const ModelReadinessState.corrupt()
                : const ModelReadinessState.missing(),
            translate: translate,
            inFlight: inFlight,
          );
          addTearDown(container.dispose);
          final router = GoRouter(
            routes: [
              GoRoute(
                path: '/',
                builder: (_, _) =>
                    translate ? const TranslateScreen() : const OcrScreen(),
              ),
              GoRoute(
                path: '/settings/providers',
                builder: (_, state) => Scaffold(
                  body: Text(
                    'settings section=${state.uri.queryParameters['section']}',
                  ),
                ),
              ),
            ],
          );
          addTearDown(router.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: l10nRouterHost(router),
            ),
          );
          for (var i = 0; i < 10; i++) {
            await tester.pump(const Duration(milliseconds: 50));
          }
          if (translate) {
            await tester.tap(findTooltip(en.ocrActionChooseImage));
            for (var i = 0; i < 10; i++) {
              await tester.pump(const Duration(milliseconds: 50));
            }
          }
          await tester.tap(
            find.text(switch (remedy) {
              'corrupt' => en.modelActionRedownload,
              'downloading' => en.actionOpenSettings,
              _ => en.ocrActionDownloadModel,
            }),
          );
          await tester.pumpAndSettle();
          expect(find.text('settings section=ocr'), findsOneWidget);
          expect(
            (container.read(modelDownloadCoordinatorProvider.notifier)
                    as _NoticeCoordinator)
                .stops,
            0,
          );
          if (inFlight != null) {
            expect(
              container
                  .read(
                    modelDownloadCoordinatorProvider,
                  )[OcrModelCatalog.ppOcrV6.id]
                  ?.progress,
              inFlight,
            );
          }
        },
      );
    }

    group('$surface offers the remedy that matches the state', () {
      testWidgets('missing offers a plain download', (tester) async {
        await pump(
          tester,
          const ModelReadinessState.missing(),
          translate: translate,
        );

        expect(find.text(en.ocrActionDownloadModel), findsOneWidget);
        expect(find.text(en.modelActionRedownload), findsNothing);
      });

      testWidgets('damaged offers a re-download, not a plain download', (
        tester,
      ) async {
        await pump(
          tester,
          const ModelReadinessState.corrupt(),
          translate: translate,
        );

        expect(find.text(en.modelActionRedownload), findsOneWidget);
        expect(
          find.text(en.ocrActionDownloadModel),
          findsNothing,
          reason:
              'downloading on top of files the app refused to trust fails '
              'the install check for the same reason',
        );
      });

      testWidgets('in-flight install is read-only and offers Open settings', (
        tester,
      ) async {
        await pump(
          tester,
          const ModelReadinessState.missing(),
          inFlight: const DownloadProgress(phase: DownloadPhase.downloading),
          translate: translate,
        );

        expect(find.text(en.actionStop), findsNothing);
        expect(find.text(en.actionOpenSettings), findsOneWidget);
        expect(find.text(en.ocrActionDownloadModel), findsNothing);
      });
    });
  }

  testWidgets('both tools describe the same state identically', (tester) async {
    Future<Set<String>> sentences({required bool translate}) async {
      await pump(
        tester,
        const ModelReadinessState.missing(),
        inFlight: const DownloadProgress(phase: DownloadPhase.extracting),
        translate: translate,
      );
      final texts = tester
          .widgetList<Text>(
            find.descendant(
              of: find.byType(OcrReadinessNotice),
              matching: find.byType(Text),
            ),
          )
          .map((t) => t.data ?? '')
          .where((s) => s.isNotEmpty)
          .toSet();
      await tester.pumpWidget(const SizedBox.shrink());
      return texts;
    }

    final ocr = await sentences(translate: false);
    final image = await sentences(translate: true);

    expect(ocr, isNotEmpty);
    expect(
      image,
      ocr,
      reason:
          'the two entry points used to re-derive their own copy from a '
          'coarse enum, so the same condition read differently in each',
    );
  });

  testWidgets('a damaged-model translation failure offers the repair', (
    tester,
  ) async {
    // The card's error panel must carry the typed remedy too, not an
    // unconditional download button.
    final container = containerFor(
      const ModelReadinessState.ready(),
      translate: true,
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen()),
    );
    await tester.pumpAndSettle();

    final controller = container.read(translateControllerProvider.notifier);
    controller.addImageEntry();
    await tester.pumpAndSettle();
    final id = container.read(translateControllerProvider).imageEntries.last.id;
    controller.state = container
        .read(translateControllerProvider)
        .copyWith(
          imageEntries: [
            for (final e
                in container.read(translateControllerProvider).imageEntries)
              if (e.id == id)
                e.copyWith(
                  attachmentId: 'missing-image',
                  phase: TranslatePhase.error,
                  error: 'The PP-OCRv6 files are damaged.',
                  ocrReadiness: const ModelReadinessState.corrupt(),
                )
              else
                e,
          ],
        );
    await tester.pumpAndSettle();

    expect(find.text(en.modelActionRedownload), findsWidgets);
    // The install checked again, still ready: the repair stays, as only a
    // change to ready (a download done) lets the image go again.
    container.invalidate(ocrInstallReadinessProvider);
    await tester.pumpAndSettle();
    expect(find.text(en.modelActionRedownload), findsWidgets);
  });

  // Owner, 2026-11-22: after the model was downloaded from an image card's
  // notice, the card still said the model was missing and offered the
  // download. Its progress shows there while it downloads; once the model is
  // ready the image is idle again, its error and notice gone.
  testWidgets('an image the missing model stopped is ready again once the '
      'model is downloaded from its card', (tester) async {
    final disk = StateProvider<ModelReadinessState>(
      (ref) => const ModelReadinessState.missing(),
    );
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        modelDownloadCoordinatorProvider.overrideWith(_NoticeCoordinator.new),
        ocrInstallReadinessProvider.overrideWith(
          (ref) => Future.value(ref.watch(disk)),
        ),
        ocrStatusProvider.overrideWith(
          (ref) => Future.value(
            ref.watch(disk).isReady ? OcrStatus.ready : OcrStatus.needsModel,
          ),
        ),
        translateControllerProvider.overrideWith(TranslateController.new),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen()),
    );
    await tester.pumpAndSettle();
    final controller = container.read(translateControllerProvider.notifier);
    controller.addImageEntry();
    await tester.pumpAndSettle();
    ImageEntry image() =>
        container.read(translateControllerProvider).imageEntries.last;
    final id = image().id;
    controller.state = container
        .read(translateControllerProvider)
        .copyWith(
          imageEntries: [
            for (final e
                in container.read(translateControllerProvider).imageEntries)
              if (e.id == id)
                e.copyWith(
                  attachmentId: 'missing-image',
                  phase: TranslatePhase.error,
                  error: en.translateErrorOcrUnavailable,
                  ocrReadiness: const ModelReadinessState.missing(),
                )
              else
                e,
          ],
        );
    await tester.pumpAndSettle();
    expect(find.text(en.translateErrorOcrUnavailable), findsOneWidget);
    expect(find.text(en.ocrActionDownloadModel), findsWidgets);

    // Downloading: the card shows its progress, not the offer.
    container.read(modelDownloadCoordinatorProvider.notifier).state = {
      OcrModelCatalog.ppOcrV6.id: ModelDownloadState(
        displayName: OcrModelCatalog.ppOcrV6.displayName,
        progress: const DownloadProgress(
          phase: DownloadPhase.downloading,
          fraction: 0.4,
        ),
      ),
    };
    await tester.pump();
    await tester.pump();
    expect(find.text(en.ocrActionDownloadModel), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsWidgets);

    // Done: ready again.
    container.read(modelDownloadCoordinatorProvider.notifier).state = {};
    container.read(disk.notifier).state = const ModelReadinessState.ready();
    await tester.pumpAndSettle();
    expect(image().phase, TranslatePhase.idle);
    expect(image().error, isNull);
    expect(image().ocrReadiness, isNull);
    expect(find.text(en.translateErrorOcrUnavailable), findsNothing);
    expect(find.text(en.ocrActionDownloadModel), findsNothing);
  });
}
