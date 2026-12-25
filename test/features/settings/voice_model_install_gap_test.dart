import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/settings/voice_models_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/l10n_host.dart';
import '../../support/tooltip_finder.dart';

/// The window between "the archive finished installing" and "the refreshed
/// catalog says so".
///
/// The coordinator drops its map entry in a `finally` the instant the download
/// future settles, and it invalidates [speechCatalogProvider] just before —
/// but that re-read is asynchronous (disk reconcile + DB), and `when` keeps the
/// PREVIOUS data during a refresh. A card derived from the coordinator plus its
/// widget snapshot therefore un-busied itself against a stale entry: the
/// progress panel vanished and the **Download button came back** on a model
/// whose files had just landed. These tests hold that window open and pin what
/// the card must show in it — an indeterminate "Installing…", never Download or
/// Resume.
void main() {
  late AppDatabase db;
  late _GatedSpeechManager mgr;
  late AppLocalizations en;

  /// A real catalog model (the coordinator resolves the id against
  /// [SpeechModelCatalog]), deliberately a TTS one: an installed TTS row shows a
  /// plain "Installed" label, whereas an installed STT row also resolves the
  /// active-model provider and would drag the whole speech service into a
  /// widget test.
  final target = SpeechModelCatalog.byId('sherpa-kokoro-multi-lang-v1_0')!;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    mgr = _GatedSpeechManager(ProviderRepo(db), models: [target]);
    en = await AppLocalizations.delegate.load(const Locale('en'));
  });
  tearDown(() => db.close());

  /// Pumps the Models screen with the fake manager behind the REAL
  /// [speechCatalogProvider], so the invalidate/refresh handoff under test is
  /// the production one.
  Future<void> pumpScreen(
    WidgetTester tester, {
    bool background = false,
  }) async {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechModelManagerProvider.overrideWithValue(mgr),
      ],
    );
    addTearDown(container.dispose);
    if (background) {
      unawaited(
        container
            .read(modelDownloadCoordinatorProvider.notifier)
            .download(
              kind: ModelDownloadKind.speech,
              modelId: target.id,
              displayName: target.displayName,
            ),
      );
    }
    await tester.binding.setSurfaceSize(const Size(900, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      l10nProviderHost(container, const Scaffold(body: VoiceModelsSection())),
    );
    // The catalog future resolves, then the cloud-speech section's own load.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> startDownload(WidgetTester tester) async {
    expect(findTooltip(en.modelActionDownload), findsOneWidget);
    await tester.tap(findTooltip(en.modelActionDownload));
    await tester.pump();
    await tester.pump();
  }

  testWidgets(
    'the card stays busy with an indeterminate Installing phase between the '
    'coordinator finishing and the refreshed catalog — Download never returns',
    (tester) async {
      await pumpScreen(tester);
      await startDownload(tester);

      // Mid-transfer: a determinate bar, byte counts, and a cancel affordance.
      mgr.emit(
        DownloadProgress(
          phase: DownloadPhase.downloading,
          fraction: 0.5,
          receivedBytes: target.sizeBytes ~/ 2,
          totalBytes: target.sizeBytes,
        ),
      );
      await tester.pump();
      expect(findTooltip(en.modelActionDownload), findsNothing);
      expect(findTooltip(en.actionStop), findsOneWidget);
      expect(find.byType(CircleStopButton), findsOneWidget);
      final half = target.sizeBytes ~/ 2;
      final mb = (half / (1024 * 1024)).round();
      final totalMb = (target.sizeBytes / (1024 * 1024)).round();
      expect(
        find.text(en.modelStatusDownloading('$mb MB', '$totalMb MB')),
        findsOneWidget,
      );

      // Shared Stop retains the download's meaningful-progress confirmation.
      await tester.tap(findTooltip(en.actionStop));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text(en.modelCancelDownloadConfirmBody), findsOneWidget);
      expect(mgr.transferInFlight, isTrue);
      expect(mgr.cancelled, isEmpty);
      await tester.tap(find.text(en.actionCancel));
      await tester.pump(const Duration(milliseconds: 300));
      expect(mgr.transferInFlight, isTrue);
      expect(mgr.cancelled, isEmpty);

      // The files land and the catalog re-read is held pending: exactly the gap
      // the Download button used to flash back in.
      mgr.holdCatalog();
      mgr.statuses[target.id] = ModelDownloadStatus.ready;
      mgr.finishTransfer();
      await tester.pump();
      await tester.pump();

      // The coordinator has let go of the model…
      expect(mgr.transferInFlight, isFalse);
      // …and the catalog still reports the pre-download state…
      expect(find.text(en.modelStatusInstalled), findsNothing);
      // …yet the card is busy, and it is busy as "Installing…".
      expect(findTooltip(en.modelActionDownload), findsNothing);
      expect(find.text(en.modelActionResume), findsNothing);
      expect(find.text(en.modelStatusInstalling), findsOneWidget);
      // Nothing left to cancel: the files are already installed.
      expect(findTooltip(en.actionStop), findsNothing);
      expect(find.byType(CircleStopButton), findsNothing);
      // Both indicators are indeterminate — a held download fraction would read
      // as a stalled transfer.
      final ring = tester.widget<CircularProgressIndicator>(
        find.descendant(
          of: findTooltip(en.modelStatusInstalling),
          matching: find.byType(CircularProgressIndicator),
        ),
      );
      expect(ring.value, isNull);
      final bar = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(bar.value, isNull);
      // The extract/verify phases are over; the card must not re-announce them,
      // and "Preparing…" would read as "hasn't started".
      expect(find.text(en.modelStatusExtracting), findsNothing);
      expect(find.text(en.modelStatusPreparing), findsNothing);

      // The refreshed catalog lands → Installed, and the busy panel is gone.
      mgr.releaseCatalog();
      await tester.pumpAndSettle();
      expect(find.text(en.modelStatusInstalling), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(findTooltip(en.modelActionDownload), findsNothing);
      expect(find.text(en.modelStatusInstalled), findsOneWidget);
      expect(findTooltip(en.modelActionDelete), findsOneWidget);
    },
  );

  testWidgets('cancelling drops the busy state back to Download', (
    tester,
  ) async {
    await pumpScreen(tester);
    await startDownload(tester);

    // The manager swallows a user cancel: the download future completes
    // normally and the row is deleted, so nothing is installed.
    expect(find.byType(CircleStopButton), findsOneWidget);
    await tester.tap(findTooltip(en.actionStop));
    await tester.pump();
    await tester.pump();
    expect(find.byType(AlertDialog), findsNothing);

    expect(mgr.cancelled, contains(target.id));
    expect(find.text(en.modelStatusInstalling), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.byType(CircleStopButton), findsNothing);
    expect(findTooltip(en.modelActionDownload), findsOneWidget);

    // …and it stays there once the catalog re-read confirms it.
    await tester.pumpAndSettle();
    expect(findTooltip(en.modelActionDownload), findsOneWidget);
    expect(find.text(en.modelStatusInstalled), findsNothing);
  });

  testWidgets(
    'a reopened card holds background completion through catalog refresh',
    (tester) async {
      await pumpScreen(tester, background: true);
      expect(find.text(en.modelActionResume), findsNothing);
      mgr.holdCatalog();
      mgr.statuses[target.id] = ModelDownloadStatus.ready;
      mgr.finishTransfer();
      await tester.pump();
      await tester.pump();
      expect(find.text(en.modelActionResume), findsNothing);
      expect(findTooltip(en.modelActionDownload), findsNothing);
      expect(find.text(en.modelStatusInstalling), findsOneWidget);
      mgr.releaseCatalog();
      await tester.pumpAndSettle();
      expect(find.text(en.modelStatusInstalled), findsOneWidget);
    },
  );

  for (final status in [
    ModelDownloadStatus.downloading,
    ModelDownloadStatus.extracting,
  ]) {
    testWidgets('orphaned $status offers Resume without discarding bytes', (
      tester,
    ) async {
      mgr.statuses[target.id] = status;
      await pumpScreen(tester);
      expect(find.text(en.modelActionResume), findsOneWidget);
      expect(findTooltip(en.modelActionDiscard), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.text(en.modelStatusPreparing), findsNothing);
      expect(mgr.statuses[target.id], status);

      await tester.tap(find.text(en.modelActionResume));
      await tester.pump();
      expect(mgr.transferInFlight, isTrue);
      expect(find.text(en.modelActionResume), findsNothing);
      expect(findTooltip(en.modelActionDiscard), findsNothing);
      mgr.statuses[target.id] = ModelDownloadStatus.ready;
      mgr.finishTransfer();
      await tester.pumpAndSettle();
      expect(find.text(en.modelStatusInstalled), findsOneWidget);
    });
  }

  testWidgets('a failed download returns the card to Resume', (tester) async {
    await pumpScreen(tester);
    await startDownload(tester);

    // A network drop: the manager marks the row failed and throws.
    mgr.statuses[target.id] = ModelDownloadStatus.failed;
    mgr.failTransfer(Exception('connection closed'));
    await tester.pumpAndSettle();

    expect(find.text(en.modelStatusInstalling), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text(en.modelActionResume), findsOneWidget);
    expect(findTooltip(en.modelActionDiscard), findsOneWidget);
  });
}

/// A [SpeechModelManager] whose download and catalog read are driven by the
/// test, so the window between them can be held open and inspected.
class _GatedSpeechManager extends SpeechModelManager {
  _GatedSpeechManager(super.repo, {required this.models});

  /// The catalog this fake reports (the screen groups by `model.kind`).
  final List<SpeechModel> models;

  /// Per-model download status; absent = never downloaded.
  final Map<String, ModelDownloadStatus> statuses = {};

  /// Ids the UI asked to cancel.
  final Set<String> cancelled = {};

  Completer<void>? _transfer;
  Completer<void>? _catalogGate;
  void Function(DownloadProgress)? _onProgress;

  bool get transferInFlight => _transfer != null;

  void emit(DownloadProgress p) => _onProgress?.call(p);

  /// Makes every subsequent [catalog] read block until [releaseCatalog].
  void holdCatalog() => _catalogGate = Completer<void>();

  void releaseCatalog() {
    final gate = _catalogGate;
    _catalogGate = null;
    gate?.complete();
  }

  void finishTransfer() {
    final t = _transfer;
    _transfer = null;
    t?.complete();
  }

  void failTransfer(Object error) {
    final t = _transfer;
    _transfer = null;
    t?.completeError(error);
  }

  @override
  Future<List<CatalogEntry>> catalog() async {
    final gate = _catalogGate;
    if (gate != null) await gate.future;
    return [
      for (final m in models)
        CatalogEntry(
          model: m,
          download: statuses[m.id] == null
              ? null
              : ModelDownload(
                  modelId: m.id,
                  downloadUrl: m.downloadUrl,
                  status: statuses[m.id]!,
                ),
        ),
    ];
  }

  @override
  Future<void> download(
    SpeechModel m, {
    void Function(DownloadProgress progress)? onProgress,
    void Function()? beforeTransfer,
  }) {
    _onProgress = onProgress;
    statuses[m.id] = ModelDownloadStatus.downloading;
    final c = Completer<void>();
    _transfer = c;
    return c.future;
  }

  @override
  void cancel(String modelId) {
    cancelled.add(modelId);
    // Mirrors the real manager: a user cancel purges the row and the download
    // future completes normally rather than throwing.
    statuses.remove(modelId);
    finishTransfer();
  }

  @override
  Future<void> discardPartial(String modelId) async => statuses.remove(modelId);

  @override
  Future<void> delete(String modelId) async => statuses.remove(modelId);
}
