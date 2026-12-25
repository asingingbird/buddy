import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../../core/ort_support.dart';
import '../models/model_readiness.dart';
import '../notification/durable_removal.dart';
import 'ocr_document.dart';
import 'ocr_errors.dart';
import 'ocr_frame.dart';
import 'ocr_isolate.dart';
import 'ocr_model_catalog.dart';
import 'ocr_model_manager.dart';
import 'ui_ocr_cleanup.dart';

export 'ocr_errors.dart';
export 'ocr_geometry.dart' show OcrScript;

/// Availability of the OCR capability: ready, needs the model downloaded, or
/// unsupported on this OS (the ONNX Runtime the engine needs can't load here —
/// see [OrtSupport]). The last is not user-fixable, so the UI must offer an
/// explanation rather than a download.
///
/// A COARSE view, kept for the call sites that only need "can I run OCR right
/// now": it cannot distinguish a model that was never downloaded from one whose
/// files are damaged, and it says nothing about an install in flight. Both
/// distinctions matter to the user, so surfaces that report readiness read
/// [OcrService.readiness] ([ModelReadinessState]) instead; this enum is derived
/// from it so the two can never disagree.
enum OcrStatus { ready, needsModel, unsupported }

/// Brings up a worker for one resolved set of model files.
///
/// The injection point [OcrService] uses instead of calling [OcrIsolate.spawn]
/// directly, so the service's worker lifecycle can be driven deterministically —
/// including a spawn that throws, and a spawn still in flight when the service is
/// disposed.
typedef OcrWorkerSpawn = Future<OcrWorker> Function(OcrModelFiles files);

/// The coarse [OcrStatus] for a typed [ModelReadinessState] — the ONE place the
/// two vocabularies are related, so the service and the provider can't drift.
///
/// Damaged files and an in-flight install both report [OcrStatus.needsModel]:
/// neither is usable, and from this enum's point of view the fix is still a
/// download. The finer distinction (and its remedy) is carried by
/// [ModelReadinessState] for the surfaces that render it.
OcrStatus ocrStatusForReadiness(
  ModelReadinessState state,
) => switch (state.readiness) {
  ModelReadiness.ready => OcrStatus.ready,
  ModelReadiness.unsupported => OcrStatus.unsupported,
  // "Still checking" collapses to needsModel like the rest: this enum has no
  // way to say "don't know yet", and reporting ready for an unverified model
  // would let a caller run OCR that has nothing loaded.
  ModelReadiness.checking ||
  ModelReadiness.missing ||
  ModelReadiness.corrupt ||
  ModelReadiness.downloading ||
  ModelReadiness.verifying ||
  ModelReadiness.extracting ||
  ModelReadiness.installing => OcrStatus.needsModel,
};

/// App-facing OCR API: image bytes → recognized text lines with boxes.
/// Recognition runs on a persistent background isolate ([OcrIsolate]) so it
/// never blocks the UI; the isolate loads the models once and is reused. Model
/// files come from the model manager; when absent, [status] reports needsModel.
class OcrService {
  OcrService({
    required this.resolveModel,
    this.inspectModel,
    OcrWorkerSpawn? spawnWorker,
    this.decodeFrame,
    this.idleTimeout = const Duration(minutes: 3),
  }) : _spawnWorker = spawnWorker ?? _spawnIsolate;

  /// Returns installed model file paths + dict, or null if not downloaded.
  final Future<OcrModelFiles?> Function() resolveModel;

  /// Classifies the model package on disk (absent / incomplete / damaged /
  /// installed) for [readiness].
  ///
  /// Optional so a caller that only needs recognition — or a test with a canned
  /// resolver — doesn't have to supply one: without it, readiness falls back to
  /// what [resolveModel] can tell us, which is presence but not integrity.
  final Future<OcrInstallReport> Function()? inspectModel;

  /// Brings up a worker for one set of model files. Injectable so the lifecycle
  /// around it — serialization, retry after a failure, teardown mid-spawn — is
  /// testable: the real worker links ONNX Runtime, and a FAILED spawn is exactly
  /// the case a real isolate cannot be asked to reproduce.
  final OcrWorkerSpawn _spawnWorker;

  /// Decodes a picture with the platform codec before it goes to the worker
  /// ([decodeOcrFrame] in the app). Without one, or when it gives no frame,
  /// the worker decodes the bytes itself.
  final OcrFrameDecoder? decodeFrame;
  final Duration idleTimeout;
  Timer? _idleTimer;
  int _active = 0;

  /// The recognition whose turn it is: one at a time, as the worker reads
  /// them, and each picture decoded only when its turn comes (review
  /// 2026-11-23): ten pictures picked at once held ten full frames, about
  /// 48 MB each at 12 MP, while they waited.
  Future<void> _turn = Future.value();

  /// Runs [job] when the recognitions before it are done; one [cancel]led
  /// while it waits is skipped, nothing decoded, with [skipped].
  Future<T> _inTurn<T>(
    Future<T> Function() job, {
    Future<void>? cancel,
    required T skipped,
  }) {
    var cancelled = false;
    cancel?.then((_) => cancelled = true);
    final done = Completer<void>();
    final previous = _turn;
    _turn = done.future;
    return previous
        .then((_) => cancelled ? Future.value(skipped) : job())
        .whenComplete(done.complete);
  }

  Future<T> _use<T>(Future<T> Function() work) async {
    _active++;
    _idleTimer?.cancel();
    try {
      return await work();
    } finally {
      _active--;
      if (_active == 0) _idleTimer = Timer(idleTimeout, dispose);
    }
  }

  static Future<OcrWorker> _spawnIsolate(OcrModelFiles files) =>
      OcrIsolate.spawn(
        detPath: files.detPath,
        recPath: files.recPath,
        dict: files.dict,
        layoutPath: files.layoutPath,
        koreanRecPath: files.koreanRecPath,
        koreanDict: files.koreanDict,
      );

  OcrWorker? _worker;
  Future<OcrWorker?>? _spawning;
  String? _spawningKey;
  String? _loadedKey;

  /// Bumped by [dispose], so a spawn that completes afterwards can tell that the
  /// service it was started for is gone and free the worker instead of adopting
  /// it. A plain "disposed" flag would be enough today, but a counter also keeps
  /// a spawn from an EARLIER lifecycle out of a later one.
  int _generation = 0;

  /// The typed readiness of the on-device OCR package: unsupported when this
  /// host can't load the engine, corrupt when the files are present but don't
  /// hold up, missing when they aren't there, ready when OCR can run now.
  ///
  /// The ORT gate is checked FIRST and short-circuits: on a host that can never
  /// load the engine, hashing ~45 MB of model files to decide between "missing"
  /// and "damaged" answers a question the user cannot act on either way.
  ///
  /// The single source of truth for OCR readiness — [status] is derived from it.
  Future<ModelReadinessState> readiness() async {
    if (!OrtSupport.isAvailable) {
      return ModelReadinessState.unsupported(
        detail:
            'macOS ${OrtSupport.currentMacOsVersion ?? 'unknown'} '
            '< ${OrtSupport.requiredMacOsVersion}',
      );
    }
    final inspect = inspectModel;
    if (inspect == null) {
      // No integrity source: presence is all we can honestly claim.
      return _presenceOnlyReadiness();
    }
    final OcrInstallReport report;
    try {
      report = await inspect();
    } catch (error, stack) {
      // The integrity check reads the model directory, so it can fail for
      // reasons that say nothing about the model (no app-support dir yet, a
      // permission error, a host without the path plugin). Falling back to
      // presence keeps a usable model usable: claiming "damaged" because we
      // could not LOOK would send the user to re-download files that are fine.
      AppLog.error('ocr', 'model inspection failed', error, stack);
      return _presenceOnlyReadiness();
    }
    if (report.isDamaged) {
      return ModelReadinessState.corrupt(detail: report.detail);
    }
    if (report.state == OcrInstallState.absent) {
      return const ModelReadinessState.missing();
    }
    // The package checks out, but recognition also needs the bundled layout
    // model and the dictionary, and [resolveModel] is what stages/validates
    // those. Reporting ready while it fails would promise OCR that then
    // silently returns nothing — the exact dishonesty this contract removes.
    if ((await resolveModel()) == null) {
      return const ModelReadinessState.corrupt(
        detail: 'package verified but model files could not be resolved',
      );
    }
    return const ModelReadinessState.ready();
  }

  /// Readiness from presence alone — ready when the model files resolve, missing
  /// when they don't. Used when no integrity check is available or it couldn't
  /// run; deliberately never reports [ModelReadiness.corrupt], since without an
  /// integrity answer "damaged" would be a guess.
  Future<ModelReadinessState> _presenceOnlyReadiness() async =>
      (await resolveModel()) == null
      ? const ModelReadinessState.missing()
      : const ModelReadinessState.ready();

  /// The coarse [OcrStatus] view of [readiness], for call sites that only need
  /// "can OCR run right now".
  Future<OcrStatus> status() async => ocrStatusForReadiness(await readiness());

  Future<OcrImageInput> _input(Uint8List bytes) async =>
      await decodeFrame?.call(bytes) ?? OcrEncodedImage(bytes);

  /// Structured OCR, for image translation and the OCR tool. Preserves every
  /// recognized line, learned layout boundaries and reading order instead of
  /// collapsing geometry into paragraph rectangles. Conservative UI cleanup
  /// runs after assembly and before any structuring, so duplicate detections
  /// and isolated icon glyphs never reach translation.
  ///
  /// [script] says which recognizer reads first: Korean for a source the user
  /// set to Korean, otherwise the general one with Korean for unsure lines.
  Future<OcrDocument> recognizeDocument(
    Uint8List bytes, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  }) => _use(() async {
    final worker = await _workerOrThrow();
    return _inTurn(
      () async => UiOcrCleanup.clean(
        await worker.recognizeDocument(
          await _input(bytes),
          cancel: cancel,
          script: script,
        ),
      ),
      cancel: cancel,
      skipped: const OcrDocument.empty(),
    );
  });

  /// The worker for a request (review 2026-11-23), which before took none for
  /// a picture with no text: throws [OcrWorkerDisposedException] when the
  /// service was disposed while it came up, as a request in flight then
  /// gets, else [OcrUnavailableException] when there is none to start.
  Future<OcrWorker> _workerOrThrow() async {
    final generation = _generation;
    final worker = await _ensureWorker();
    if (worker != null) return worker;
    // None to start (a missing model disposes the service itself), or the
    // service disposed while one came up.
    if (_generation != generation &&
        OrtSupport.isAvailable &&
        await resolveModel() != null) {
      throw const OcrWorkerDisposedException();
    }
    throw const OcrUnavailableException();
  }

  /// Eagerly spawn the worker + load the models when the OCR tool opens or
  /// Translate starts an image pick, so the first recognition doesn't pay the
  /// model-load latency. No-op if the model isn't downloaded or a worker is
  /// already ready/spawning.
  Future<void> prewarm() async {
    // Checked here too, not just in [_ensureWorker]: prewarm runs before the
    // user has asked for any recognition, and resolving models (disk IO) to
    // then discard the result is pure waste on a host that can never run them.
    if (!OrtSupport.isAvailable) return;
    if ((await resolveModel()) == null) return;
    await _ensureWorker();
    if (_active == 0) {
      _idleTimer?.cancel();
      _idleTimer = Timer(idleTimeout, dispose);
    }
  }

  /// Lazily spawns (or reuses) the worker for the current model files.
  ///
  /// Three properties this has to hold at once, all of them lifecycle rather
  /// than recognition:
  ///
  ///   - ONE spawn for concurrent callers. Prewarm and a user's first recognize
  ///     routinely overlap, and two workers would load ~45 MB of models twice.
  ///   - A FAILED spawn is not remembered. The in-flight future is cleared on the
  ///     way out, so the next call tries again: an engine that lost a race with a
  ///     file being renamed into place, or a one-off session-creation failure,
  ///     must not leave OCR dead for the rest of the process with no affordance
  ///     to recover.
  ///   - A spawn that finishes after [dispose] is DISCARDED, not adopted. The
  ///     isolate is already starting by then and can't be unwound, so the only
  ///     honest outcome is to shut the late worker down — otherwise a disposed
  ///     service owns a live isolate holding ONNX sessions nothing will free.
  Future<OcrWorker?> _ensureWorker() async {
    // The single choke point for every recognize path AND [prewarm]. Retain
    // the current supported-host gate until capability-specific lower macOS
    // versions have passed device checks; library minimum metadata alone does
    // not establish that inference runs successfully (see [OrtSupport]).
    if (!OrtSupport.isAvailable) return null;
    final files = await resolveModel();
    if (files == null) {
      dispose();
      return null;
    }
    final key =
        '${files.detPath}|${files.recPath}|${files.layoutPath ?? ''}|'
        '${files.koreanRecPath ?? ''}|${files.dict.length}|'
        '${files.artifactIdentity}';
    // isAlive, not just presence: a worker whose isolate exited on its own
    // (a native crash mid-inference) is still sitting in [_worker] — nothing
    // clears that reference on death — so without this check every call
    // after the crash would keep handing work to a corpse and hang forever
    // waiting on a reply that will never come. Falling through respawns.
    if (_worker != null && _loadedKey == key && _worker!.isAlive) {
      return _worker;
    }

    // Model changed, first use, or the cached worker died: tear down the old
    // worker (a no-op if it's already dead) and spawn fresh. Guard against
    // concurrent spawns.
    final inFlight = _spawning;
    if (inFlight != null) {
      if (_spawningKey == key) return inFlight;
      try {
        await inFlight;
      } catch (_) {
        // This request targets a different artifact, so the old artifact's
        // startup failure must not poison the replacement attempt.
      }
      return _ensureWorker();
    }
    // The generation this spawn belongs to, read BEFORE any await: [dispose]
    // bumps it, which is how the closure below learns its result is unwanted.
    final generation = _generation;
    late final Future<OcrWorker?> spawn;
    spawn = () async {
      try {
        _worker?.dispose();
        _worker = null;
        final worker = await _spawnWorker(files);
        if (_generation != generation) {
          // Disposed (or reset) while we were coming up. Free the worker we
          // just created instead of installing it, and report "no worker" —
          // which is what a disposed service has.
          worker.dispose();
          return null;
        }
        _worker = worker;
        _loadedKey = key;
        return worker;
      } finally {
        // Only ours to clear: a newer spawn may already have replaced it.
        if (identical(_spawning, spawn)) {
          _spawning = null;
          _spawningKey = null;
        }
      }
    }();
    _spawning = spawn;
    _spawningKey = key;
    return spawn;
  }

  /// Tears the service down: the live worker is shut down, and a spawn still in
  /// flight is repudiated (see [_ensureWorker]) rather than left to install
  /// itself into a service nobody owns any more.
  void dispose() {
    _idleTimer?.cancel();
    _generation++;
    _worker?.dispose();
    _worker = null;
    _loadedKey = null;
    _spawning = null;
  }
}

/// Installed OCR model file paths + the recognition dictionary.
class OcrModelFiles {
  const OcrModelFiles({
    required this.detPath,
    required this.recPath,
    required this.dict,
    this.layoutPath,
    this.koreanRecPath,
    this.koreanDict,
    this.artifactIdentity = '',
  });
  final String detPath;
  final String recPath;
  final List<String> dict;

  /// The Korean recognizer and its dictionary, when the package has them.
  final String? koreanRecPath;
  final List<String>? koreanDict;

  /// PicoDet-S document-layout model used by the OCR tool and structured image
  /// translation.
  final String? layoutPath;
  final String artifactIdentity;
}

/// The OCR service, wired to the model manager's file resolver + integrity
/// check.
final ocrServiceProvider = Provider<OcrService>((ref) {
  final manager = ref.watch(ocrModelManagerProvider);
  final service = OcrService(
    decodeFrame: decodeOcrFrame,
    resolveModel: () async =>
        ref
            .read(deferredItemRemovalsProvider)
            .contains('ocr:${OcrModelCatalog.ppOcrV6.id}')
        ? null
        : await manager.resolve(),
    inspectModel: () async =>
        ref
            .read(deferredItemRemovalsProvider)
            .contains('ocr:${OcrModelCatalog.ppOcrV6.id}')
        ? const OcrInstallReport(OcrInstallState.absent)
        : await manager.inspect(OcrModelCatalog.ppOcrV6),
  );
  manager.onModelRemoved = service.dispose;
  ref.onDispose(() {
    manager.onModelRemoved = null;
    service.dispose();
  });
  return service;
});

/// Shared readiness source for every PP-OCRv6 entry surface.
///
/// The coarse view, DERIVED from [ocrInstallReadinessProvider] so the two can
/// never disagree — and so a test (or a future consumer) that overrides the typed
/// source also moves this one. Surfaces that render WHAT is happening, and what
/// the user can do about it, watch `ocrReadinessProvider` instead, which
/// additionally reports damaged files and an install in flight.
final ocrStatusProvider = FutureProvider<OcrStatus>((ref) async {
  return ocrStatusForReadiness(
    await ref.watch(ocrInstallReadinessProvider.future),
  );
});

/// The typed, canonical readiness of the on-device OCR package as it stands ON
/// DISK — missing, corrupt, unsupported, or ready.
///
/// Deliberately blind to an install in flight: this provider is a disk fact, and
/// the in-flight half lives in the app-scoped download coordinator (whose state
/// changes many times a second). `ocrReadinessProvider` in
/// `features/models/ocr_readiness.dart` composes the two, so a screen watches
/// ONE value and this one is not rebuilt on every progress tick.
final ocrInstallReadinessProvider = FutureProvider<ModelReadinessState>((ref) {
  if (ref
      .watch(deferredItemRemovalsProvider)
      .contains('ocr:${OcrModelCatalog.ppOcrV6.id}')) {
    return Future.value(const ModelReadinessState.missing());
  }
  return ref.watch(ocrServiceProvider).readiness();
});
