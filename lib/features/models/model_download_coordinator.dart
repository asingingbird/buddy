import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/activity_registry.dart';
import '../../core/operation_owner.dart';
import '../../services/models/model_install_failure.dart';
import '../../services/models/model_readiness.dart';
import '../../services/notification/durable_removal.dart';
import '../../services/notification/notification_service.dart';
import '../../services/notification/report.dart';
import '../../services/ocr/ocr_model_catalog.dart';
import '../../services/ocr/ocr_model_manager.dart';
import '../../services/ocr/ocr_service.dart';
import '../../services/settings/app_localizations_provider.dart';
import '../../services/speech/models/speech_model_catalog.dart';
import '../../services/speech/models/speech_model_manager.dart';
import '../../ui/widgets/error_presenter.dart';

/// Which manager owns a given download, so the coordinator can route
/// download/cancel to the right service.
enum ModelDownloadKind { speech, ocr }

/// Live state of one in-flight (or just-finished) model download, kept in the
/// coordinator's own map so any screen can observe it — the download is NOT
/// owned by a screen's widget state, so it survives navigating away.
class ModelDownloadState {
  const ModelDownloadState({
    required this.displayName,
    this.progress,
    this.isPaused = false,
  });
  final String displayName;
  final bool isPaused;

  /// Latest progress event, or null while preparing. Absence of the whole entry
  /// (see [ModelDownloadCoordinator.progressFor]) means "not downloading".
  final DownloadProgress? progress;

  /// This download as the canonical typed contract: which install phase it is
  /// in, and (only while bytes are moving) an honest fraction.
  ///
  /// The mapping lives in [ModelReadinessState] rather than in each screen, so
  /// "no progress yet" renders as an indeterminate download rather than 0%, and
  /// a verify/extract/install phase can never carry a leftover percentage.
  ModelReadinessState get readiness {
    final p = progress;
    return p == null
        ? const ModelReadinessState.preparing()
        : ModelReadinessState.installing(p);
  }

  ModelDownloadState copyWith({DownloadProgress? progress, bool? isPaused}) =>
      ModelDownloadState(
        displayName: displayName,
        progress: progress ?? this.progress,
        isPaused: isPaused ?? this.isPaused,
      );
}

/// App-scoped owner of model downloads (speech and OCR).
///
/// The whole point is decoupling a download from the screen that started it:
/// the coordinator lives at app scope, so leaving Providers & Models does NOT
/// cancel or lose the download. Screens observe
/// [state] for live progress and call [download]/[cancel]; on completion the
/// coordinator fires a [NotificationService] toast so the user is told even if
/// they've navigated elsewhere.
class ModelDownloadCoordinator
    extends Notifier<Map<String, ModelDownloadState>> {
  @override
  Map<String, ModelDownloadState> build() {
    ref.onDispose(() {
      _retired = true;
      _downloads.cancelAll();
      _activity.releaseAll();
    });
    return const {};
  }

  /// Progress for [modelId], or null if it isn't currently downloading.
  DownloadProgress? progressFor(String modelId) => state[modelId]?.progress;

  /// Whether [modelId] has an active (not paused) download tracked here.
  bool isDownloading(String modelId) =>
      state[modelId] != null && !state[modelId]!.isPaused;

  /// The in-flight install work per model id — download AND discard alike.
  ///
  /// One gate for both, because both MUTATE the same files: a discard deleting a
  /// model's directory while a transfer stages into it removes files the
  /// download has already written, and the install check then rejects a package
  /// assembled from two attempts. Serializing only downloads left that pairing
  /// unguarded, which is exactly the pairing `redownload` performs.
  final Map<String, Future<void>> _operations = {};
  final _downloads = KeyedOperationOwner<String, void Function()>(
    cancel: (cancel) => cancel(),
  );
  final Map<String, void Function()> _stopCallbacks = {};
  bool _retired = false;

  /// Downloads, installs and discards, queued ones included, registered so
  /// quitting asks while one runs. Model files and download rows are in no
  /// backup, so they leave Back up and Restore available; a paused download
  /// has ended its transfer and holds nothing (owner, 2026-11-08, DATA-42.4).
  final _activity = ActivityOwner(Activity.modelDownload);

  /// Stop new starts before joining old transfers, extraction and activation.
  Future<void> retireDownloads() async {
    _retired = true;
    _downloads.cancelAll();
    await Future.wait([
      ref.read(speechModelManagerProvider).retireDownloads(),
      ref.read(ocrModelManagerProvider).retireDownloads(),
    ]);
    await Future.wait(_operations.values.toList());
  }

  /// Stable destructive Stop, including while the same attempt is paused.
  void Function()? stopCallback(String modelId) => _stopCallbacks[modelId];

  void _set(String id, ModelDownloadState s) {
    if (!_retired && ref.mounted) state = {...state, id: s};
  }

  void _remove(String id) {
    if (_retired || !ref.mounted) return;
    final next = {...state}..remove(id);
    state = next;
  }

  /// Runs [action] as THE install operation for [modelId], after whatever was
  /// already queued for it has finished.
  ///
  /// Every mutation of a model's files goes through here, so "what is happening
  /// to this model" has one answer at a time. The queued future is the operation
  /// itself, so a caller that awaits [download] or [discard] also waits out the
  /// work it queued behind.
  ///
  /// This is deliberately NOT `async`. Reading the current tail and installing
  /// this call's own tail in its place must happen in one synchronous step: an
  /// `async` version suspends at its first `await` (on the previous tail)
  /// BEFORE writing its own entry into [_operations], so a second call arriving
  /// while the first op is still active reads the same stale predecessor the
  /// first call read, and both chain onto IT instead of onto each other — two
  /// operations for one model then run concurrently once that predecessor
  /// finishes, which is precisely the overlap this map exists to prevent. With
  /// no `await` here, the whole read-chain-install sequence below completes
  /// before this function returns to its caller, so a call issued immediately
  /// after always observes the tail the previous call just installed.
  Future<void> _serialize(String modelId, Future<void> Function() action) {
    if (_retired) return Future.value();
    Future<void> run() => _retired ? Future.value() : action();
    final previous = _operations[modelId];
    // A failure in the previous operation is reported to ITS caller; here it
    // only means the gate is free again — `previous`, once installed below, is
    // always already normalized to never throw, so chaining onto it never
    // swallows OUR action's own error.
    final chained = _activity.run(
      () => previous == null ? run() : previous.then((_) => run()),
    );
    final tracked = chained.then<void>((_) {}, onError: (_) {});
    _operations[modelId] = tracked;
    unawaited(
      tracked.whenComplete(() {
        if (identical(_operations[modelId], tracked)) {
          // Already settled (and its error already routed to `chained`'s
          // awaiter); this only drops the bookkeeping entry.
          _operations.remove(modelId)?.ignore();
        }
      }),
    );
    return chained;
  }

  /// Starts a download (no-op if [modelId] is already in flight). Routes to the
  /// right manager by [kind]. Progress is stored in [state]; a completion or
  /// failure toast is pushed on finish. Cancels finish silently.
  Future<void> download({
    required ModelDownloadKind kind,
    required String modelId,
    required String displayName,
  }) {
    if (_retired || !ref.mounted) return Future.value();
    final resumeAttempt = state[modelId]?.isPaused == true
        ? _stopCallbacks[modelId]
        : null;
    return _serialize(modelId, () async {
      // A queued resume belongs to its paused attempt, not a later Stop or
      // replacement. Repeated clicks must not queue another full download.
      if (resumeAttempt != null && _stopCallbacks[modelId] != resumeAttempt) {
        return;
      }
      if (isDownloading(modelId)) return;
      await _runDownload(
        kind: kind,
        modelId: modelId,
        displayName: displayName,
      );
    });
  }

  Future<void> _runDownload({
    required ModelDownloadKind kind,
    required String modelId,
    required String displayName,
  }) async {
    final ticket = _downloads.begin(modelId);
    final cancelTransport = switch (kind) {
      ModelDownloadKind.speech => ref.read(speechModelManagerProvider).cancel,
      ModelDownloadKind.ocr => ref.read(ocrModelManagerProvider).cancel,
    };
    _downloads.attach(modelId, ticket, () => cancelTransport(modelId));
    late final void Function() stopThisAttempt;
    stopThisAttempt = () {
      if (_stopCallbacks[modelId] != stopThisAttempt) return;
      cancel(kind, modelId);
      unawaited(discard(kind, modelId));
    };
    _stopCallbacks[modelId] = stopThisAttempt;
    _set(modelId, ModelDownloadState(displayName: displayName));

    var failed = false;
    // An OCR install whose refreshed readiness and list have answered: the
    // `finally` need not read them again.
    var settled = false;
    try {
      switch (kind) {
        case ModelDownloadKind.speech:
          final model = SpeechModelCatalog.all.firstWhere(
            (m) => m.id == modelId,
          );
          await ref
              .read(speechModelManagerProvider)
              .download(
                model,
                onProgress: (p) => _onProgress(modelId, p, ticket),
                beforeTransfer: () => _beforeTransfer(modelId, ticket),
              );
          if (!_retired &&
              ref.mounted &&
              state[modelId]?.isPaused == true &&
              await ref
                      .read(speechModelManagerProvider)
                      .installedDirFor(modelId) !=
                  null &&
              !_retired &&
              ref.mounted &&
              state[modelId]?.isPaused == true) {
            // The commit already won a late pause; don't strand a ready model
            // behind a Play button for work that no longer exists.
            _set(modelId, state[modelId]!.copyWith(isPaused: false));
            _refreshCatalog(kind);
          }
        case ModelDownloadKind.ocr:
          final model = OcrModelCatalog.all.firstWhere((m) => m.id == modelId);
          final outcome = await ref
              .read(ocrModelManagerProvider)
              .download(
                model,
                onProgress: (p) => _onProgress(modelId, p, ticket),
                beforeTransfer: () => _beforeTransfer(modelId, ticket),
              );
          if (outcome == OcrDownloadOutcome.cancelled) return;
          if (!_retired && ref.mounted && state[modelId]?.isPaused == true) {
            _set(modelId, state[modelId]!.copyWith(isPaused: false));
            _refreshCatalog(kind);
          }
      }
      // The managers swallow a user cancel (no throw) but leave the row/file
      // absent, so treat "still tracked at the end" as success only when the
      // download wasn't cancelled out from under us.
      if (!_retired &&
          ref.mounted &&
          state.containsKey(modelId) &&
          ticket.isCurrent) {
        // Refresh the catalog HERE (app-scoped ref, survives navigation) rather
        // than in the screen that started the download — that widget may be
        // disposed by the time the download finishes, so its invalidate would
        // throw on an unmounted ref and silently no-op, leaving the list stuck
        // on "Download" after a completed background download.
        if (kind == ModelDownloadKind.ocr) {
          settled = await _settleOcrInstall(modelId, ticket);
          if (!settled) return;
        } else {
          _refreshCatalog(kind);
        }
        // Transient confirmation, NOT a notification: there's nothing to act
        // on, so it shouldn't pile up in the notification centre.
        Report.info(
          'models',
          ref.read(appLocalizationsProvider).modelDownloadReady(displayName),
          ref: ref,
        );
      }
    } catch (e, stack) {
      failed = true;
      if (_retired || !ref.mounted || ticket.isStale) return;
      final l10n = ref.read(appLocalizationsProvider);
      final notice = describeErrorNotice(
        l10n,
        e is FileSystemException ? ModelInstallFailure(e) : e,
        context: ErrorContext.tool,
      );
      // The shared presenter uses an empty message for cancellation control flow.
      if (notice.message.isEmpty) return;
      // A cause with a short text gives the toast that one, Notifications
      // the whole: a damaged download's names the mirror setting there
      // (owner, 2026-12-01, BD-SPEECH-57.1 C).
      final summary = notice.summary;
      Report.error(
        ref,
        'models',
        l10n.modelDownloadFailed(displayName, notice.message),
        summary: summary == null
            ? null
            : l10n.modelDownloadFailed(displayName, summary),
        error: e,
        stack: stack,
        dedupeKey: 'model.download.failed.$modelId',
      );
    } finally {
      _downloads.release(modelId, ticket);
      // Paused entries survive only while the coordinator is alive. Reading
      // state after disposal itself accesses Ref, even on a caught failure.
      final paused =
          !_retired && ref.mounted && state[modelId]?.isPaused == true;
      if (!paused) {
        _stopCallbacks.remove(modelId);
        _remove(modelId);
      }
      // A failed or paused attempt rewrote the row too: read the list again,
      // so the row offers Resume and Discard and Stop knows what it would
      // throw away (APP-27 line 3, APP-25), whichever screen is open. The
      // speech card's own re-read runs only while it is on screen
      // (SET-52 line 6); a Stop's discard reads the list itself.
      if ((kind == ModelDownloadKind.ocr && !settled) || failed || paused) {
        _refreshCatalog(kind);
      }
    }
  }

  /// Keeps a finished OCR download's entry, as Installing… with nothing to
  /// cancel, until the refreshed OCR readiness and list have answered.
  ///
  /// The manager checks the new files again before it answers ready (about a
  /// second on a computer, likely longer on a phone), and a refreshing
  /// provider keeps its previous answer, the pre-download "missing": without
  /// the entry over it, the OCR row offered Download again (Resume and
  /// Discard after a resumed download) and the OCR tool and Translate said
  /// the model was needed, beside the "ready" toast. The toast now follows
  /// the answer (owner, 2026-11-30, SET-57.6 A), as the speech card's
  /// `_finishing` keeps its card busy. False when the coordinator retired or
  /// the attempt went stale meanwhile.
  Future<bool> _settleOcrInstall(String modelId, OperationTicket ticket) async {
    // The files are in place: there is no transfer left to stop.
    _stopCallbacks.remove(modelId);
    final current = state[modelId];
    if (current != null) {
      _set(
        modelId,
        current.copyWith(
          progress: const DownloadProgress(phase: DownloadPhase.installing),
        ),
      );
    }
    _refreshCatalog(ModelDownloadKind.ocr);
    try {
      await Future.wait([
        ref.read(ocrInstallReadinessProvider.future),
        ref.read(ocrCatalogProvider.future),
      ]);
    } on Object {
      // A failed check or list shows as its own state once the entry goes.
    }
    return !_retired && ref.mounted && ticket.isCurrent;
  }

  /// Invalidates the installed-state source the list screens watch, so a
  /// completed download flips rows to "installed" regardless of which screen
  /// (if any) is mounted.
  ///
  /// Every kind needs this, and for the same reason: each caches installed state
  /// in an app-scoped FutureProvider that never re-runs on its own, so a
  /// completed download leaves every watcher stale.
  void _refreshCatalog(ModelDownloadKind kind) {
    if (_retired || !ref.mounted) return;
    switch (kind) {
      case ModelDownloadKind.speech:
        ref.invalidate(speechCatalogProvider);
      case ModelDownloadKind.ocr:
        ref.invalidate(ocrCatalogProvider);
        ref.invalidate(ocrStatusProvider);
        // The typed readiness source too: it is a separate cached
        // FutureProvider, so a screen watching the typed contract would
        // otherwise keep the pre-mutation answer that the two invalidates above
        // exist precisely to clear.
        ref.invalidate(ocrInstallReadinessProvider);
    }
  }

  void _onProgress(String modelId, DownloadProgress p, OperationTicket ticket) {
    if (_retired || !ref.mounted || ticket.isStale) return;
    final cur = state[modelId];
    if (cur != null) _set(modelId, cur.copyWith(progress: p));
  }

  /// A paused attempt asks for no more bytes: Pause lets a check finish (owner,
  /// 2026-11-18, SPEECH-39.4 A), but one between a model's files must not let
  /// the next file download behind a row that says paused (REG-298).
  void _beforeTransfer(String modelId, OperationTicket ticket) {
    if (_retired || !ref.mounted || ticket.isStale) return;
    if (state[modelId]?.isPaused == true) _downloads.cancel(modelId);
  }

  /// Pauses transport, retaining bytes. Verification, extraction and installation
  /// finish and commit even while the progress control shows paused; a check
  /// with files still to fetch keeps its file and the attempt stops before the
  /// next one ([_beforeTransfer]).
  void pause(ModelDownloadKind kind, String modelId) {
    if (_retired || !ref.mounted) return;
    final current = state[modelId];
    if (current == null || current.isPaused) return;
    _set(modelId, current.copyWith(isPaused: true));
    final phase = current.progress?.phase;
    if (phase != DownloadPhase.verifying &&
        phase != DownloadPhase.extracting &&
        phase != DownloadPhase.installing) {
      _downloads.cancel(modelId);
    }
  }

  /// Cancels an in-flight download. The manager aborts the transfer; the
  /// download future returns without a completion toast, and the entry is
  /// removed so screens drop back to the "Download" affordance.
  void cancel(ModelDownloadKind kind, String modelId) {
    if (_retired || !ref.mounted) return;
    if (!state.containsKey(modelId)) return;
    _downloads.cancel(modelId);
    if (state[modelId]?.isPaused == true) {
      _stopCallbacks.remove(modelId);
      _remove(modelId);
    }
    // Keep the entry until the manager future unwinds. A restart requested in
    // this window waits for [_operations] instead of colliding with old state.
  }

  /// Discards a leftover partial from an INTERRUPTED (not active) download, so a
  /// Resume-able entry reverts to "Download". Deletes the partial file(s) and
  /// clears any DB row.
  ///
  /// Serialized with downloads for the same model: deleting a model's files
  /// under a running transfer removes what that transfer has already staged.
  Future<void> discard(ModelDownloadKind kind, String modelId) =>
      _serialize(modelId, () => _runDiscard(kind, modelId));

  Future<void> deferDiscard(ModelDownloadKind kind, String modelId) async {
    cancel(kind, modelId);
    switch (kind) {
      case ModelDownloadKind.speech:
        ref.read(speechModelManagerProvider).cancel(modelId);
      case ModelDownloadKind.ocr:
        final model = OcrModelCatalog.all.firstWhere((m) => m.id == modelId);
        ref.read(ocrModelManagerProvider).detachForDeletion(model);
    }
    ref
        .read(deferredItemRemovalsProvider.notifier)
        .remove(
          '${kind.name}:$modelId',
          (_) async {
            await _serialize(
              modelId,
              () => _runDiscard(kind, modelId, teardown: false),
            );
          },
          successMessage: ref
              .read(appLocalizationsProvider)
              .removalPartialDiscarded,
          failureMessage: ref
              .read(appLocalizationsProvider)
              .removalPartialFailed,
        );
  }

  Future<void> _runDiscard(
    ModelDownloadKind kind,
    String modelId, {
    bool teardown = true,
  }) async {
    _stopCallbacks.remove(modelId);
    _remove(modelId);
    switch (kind) {
      case ModelDownloadKind.speech:
        await ref.read(speechModelManagerProvider).discardPartial(modelId);
      case ModelDownloadKind.ocr:
        final model = OcrModelCatalog.all.firstWhere((m) => m.id == modelId);
        final manager = ref.read(ocrModelManagerProvider);
        if (teardown) {
          await manager.delete(model);
        } else {
          await manager.deleteFiles(model);
        }
    }
    _refreshCatalog(kind);
  }

  /// Discards the model's current (damaged) copy and downloads it again — the
  /// action [ModelRemedy.redownload] names.
  ///
  /// One method rather than two calls at each site because the ORDER is the
  /// whole point: leaving the bad files in place and starting a download would
  /// hand the manager a directory it has already refused to trust, and the
  /// install check would fail again for the same reason. Discarding first makes
  /// the retry a clean install.
  ///
  /// Both halves run inside ONE turn of the per-model gate, so the repair is
  /// atomic with respect to any other download or discard for that model: a tap
  /// arriving in the window between the delete and the transfer waits, instead
  /// of starting a second transfer into the directory being emptied.
  Future<void> redownload({
    required ModelDownloadKind kind,
    required String modelId,
    required String displayName,
  }) => _serialize(modelId, () async {
    // Nothing to repair mid-flight, and discarding under a running download
    // would delete files it is still writing.
    if (state.containsKey(modelId)) return;
    await _runDiscard(kind, modelId);
    if (_retired || !ref.mounted) return;
    await _runDownload(kind: kind, modelId: modelId, displayName: displayName);
  });
}

final modelDownloadCoordinatorProvider =
    NotifierProvider<ModelDownloadCoordinator, Map<String, ModelDownloadState>>(
      ModelDownloadCoordinator.new,
    );
