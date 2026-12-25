import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/services/models/download_progress.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// The coordinator is the ONE place a model's install work is serialized, and
/// that has to cover DISCARD as well as download.
///
/// `redownload` is discard-then-download, and the order is the whole point: the
/// damaged copy must be gone before the transfer starts. But a discard that runs
/// outside the per-model gate is invisible to a concurrent `download` — nothing
/// is in `state` yet, and nothing is registered as an operation — so the two
/// interleave: the download starts writing while the discard is still deleting,
/// and the delete lands on files the new transfer has already staged. The user's
/// "Download again" then produces a package with pieces of two attempts in it,
/// which the install check rejects, leaving the model damaged for the same
/// reason the user pressed the button.
///
/// The fake manager records the ORDER of manager-level operations, so an overlap
/// is asserted directly rather than inferred from timing.
class _RecordingOcrManager extends OcrModelManager {
  _RecordingOcrManager(super.repo);

  /// Every manager entry/exit, in order (e.g. `delete:start`, `delete:end`).
  final events = <String>[];

  /// True while a download is inside the manager.
  var downloading = false;

  /// True while a delete is inside the manager.
  var deleting = false;

  /// Set when a delete was observed while a download was in flight, or vice
  /// versa — the overlap that corrupts the install.
  var sawOverlap = false;

  bool installed = false;

  /// Parks each operation so a test can interleave them deterministically.
  Completer<void>? deleteGate;
  Completer<void>? downloadGate;

  /// Queues of gates for tests that need to park more than one operation of
  /// the same kind (delete or download) in a row — a single [deleteGate] /
  /// [downloadGate] can only park ONE call, since the field is read once and
  /// left null for the next. Each entry parks the next matching call to enter
  /// the manager; a call finds none queued runs straight through.
  final deleteGates = <Completer<void>>[];
  final downloadGates = <Completer<void>>[];

  @override
  Future<OcrModelFiles?> resolve() async => installed
      ? const OcrModelFiles(detPath: 'det', recPath: 'rec', dict: [])
      : null;

  @override
  Future<OcrInstallReport> inspect(OcrModel model) async => installed
      ? const OcrInstallReport(OcrInstallState.installed)
      : const OcrInstallReport(OcrInstallState.absent);

  @override
  Future<List<OcrCatalogEntry>> catalog() async => [
    OcrCatalogEntry(model: OcrModelCatalog.ppOcrV6),
  ];

  @override
  Future<OcrDownloadOutcome> download(
    OcrModel model, {
    void Function(DownloadProgress progress)? onProgress,
    void Function()? beforeTransfer,
  }) async {
    events.add('download:start');
    if (downloading || deleting) sawOverlap = true;
    downloading = true;
    final gate = downloadGates.isNotEmpty
        ? downloadGates.removeAt(0)
        : downloadGate;
    if (gate != null) await gate.future;
    if (deleting) sawOverlap = true;
    downloading = false;
    installed = true;
    events.add('download:end');
    return OcrDownloadOutcome.installed;
  }

  @override
  Future<void> delete(OcrModel model) async {
    events.add('delete:start');
    if (downloading || deleting) sawOverlap = true;
    deleting = true;
    final gate = deleteGates.isNotEmpty ? deleteGates.removeAt(0) : deleteGate;
    if (gate != null) await gate.future;
    if (downloading) sawOverlap = true;
    deleting = false;
    installed = false;
    events.add('delete:end');
  }
}

void main() {
  late AppDatabase db;
  late _RecordingOcrManager manager;

  final modelId = OcrModelCatalog.ppOcrV6.id;
  final displayName = OcrModelCatalog.ppOcrV6.displayName;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    manager = _RecordingOcrManager(ProviderRepo(db));
  });

  tearDown(() async => db.close());

  ProviderContainer buildContainer() {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ocrModelManagerProvider.overrideWithValue(manager),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('a download requested during a redownload\'s discard does not overlap '
      'it', () async {
    final container = buildContainer();
    final coordinator = container.read(
      modelDownloadCoordinatorProvider.notifier,
    );
    manager.installed = true;

    // Park the discard, so the window between "files are being deleted" and
    // "the transfer starts" is held open — the window a second tap lands in.
    manager.deleteGate = Completer<void>();

    final repair = coordinator.redownload(
      kind: ModelDownloadKind.ocr,
      modelId: modelId,
      displayName: displayName,
    );
    await pumpEventQueue();
    expect(manager.events, [
      'delete:start',
    ], reason: 'the discard is in flight');

    // The user taps Download (or a retry fires) while the discard is running.
    final concurrent = coordinator.download(
      kind: ModelDownloadKind.ocr,
      modelId: modelId,
      displayName: displayName,
    );
    await pumpEventQueue();

    expect(
      manager.events,
      ['delete:start'],
      reason:
          'a download must not enter the manager while a discard for the same '
          'model is still deleting its files',
    );

    manager.deleteGate!.complete();
    await repair;
    await concurrent;

    expect(
      manager.sawOverlap,
      isFalse,
      reason:
          'discard and download for one model must never run at the same '
          'time: the delete would remove files the transfer already staged',
    );
  });

  test('a discard requested during a download waits for it', () async {
    final container = buildContainer();
    final coordinator = container.read(
      modelDownloadCoordinatorProvider.notifier,
    );

    manager.downloadGate = Completer<void>();
    final download = coordinator.download(
      kind: ModelDownloadKind.ocr,
      modelId: modelId,
      displayName: displayName,
    );
    await pumpEventQueue();
    expect(manager.events, ['download:start']);

    // Discarding under a running download would delete files it is writing.
    final discard = coordinator.discard(ModelDownloadKind.ocr, modelId);
    await pumpEventQueue();
    expect(manager.events, [
      'download:start',
    ], reason: 'the discard must wait for the transfer to unwind');

    manager.downloadGate!.complete();
    await download;
    await discard;

    expect(manager.sawOverlap, isFalse);
    expect(manager.events, [
      'download:start',
      'download:end',
      'delete:start',
      'delete:end',
    ]);
  });

  test('redownload still discards BEFORE it downloads', () async {
    // Serialization must not reorder the repair: starting a transfer on top of
    // files the app has already refused to trust is the bug redownload exists
    // to avoid.
    final container = buildContainer();
    manager.installed = true;

    await container
        .read(modelDownloadCoordinatorProvider.notifier)
        .redownload(
          kind: ModelDownloadKind.ocr,
          modelId: modelId,
          displayName: displayName,
        );

    expect(manager.events, [
      'delete:start',
      'delete:end',
      'download:start',
      'download:end',
    ]);
    expect(manager.installed, isTrue);
  });

  test('two redownloads in a row do not interleave', () async {
    final container = buildContainer();
    final coordinator = container.read(
      modelDownloadCoordinatorProvider.notifier,
    );
    manager.installed = true;

    await Future.wait([
      coordinator.redownload(
        kind: ModelDownloadKind.ocr,
        modelId: modelId,
        displayName: displayName,
      ),
      coordinator.redownload(
        kind: ModelDownloadKind.ocr,
        modelId: modelId,
        displayName: displayName,
      ),
    ]);

    expect(manager.sawOverlap, isFalse);
    // Whatever the second call decides to do (repair again, or no-op because the
    // first already did), it must not run inside the first.
    for (var i = 0; i + 1 < manager.events.length; i += 2) {
      expect(
        manager.events[i].endsWith(':start'),
        isTrue,
        reason: 'events must pair up as start/end: ${manager.events}',
      );
      expect(manager.events[i + 1].endsWith(':end'), isTrue);
      expect(
        manager.events[i].split(':').first,
        manager.events[i + 1].split(':').first,
      );
    }
  });

  test('a second and third operation queued behind an active one run in order, '
      'never overlapping each other or the first', () async {
    // Reproduces the bug found in review: `_serialize` read the current
    // queue tail and installed its OWN tail as two separate steps with an
    // `await` between them. Two calls (B, C) placed behind the SAME active
    // operation (A) both read that stale tail before either had written
    // its own, so both ended up chained onto A alone instead of onto each
    // other — B and C then entered the manager back-to-back with nothing
    // serializing them from one another.
    final container = buildContainer();
    final coordinator = container.read(
      modelDownloadCoordinatorProvider.notifier,
    );
    manager.installed = true;

    // A: an active discard, parked so it stays "in flight" while B and C
    // are queued behind it.
    final gateA = Completer<void>();
    manager.deleteGates.add(gateA);
    final opA = coordinator.discard(ModelDownloadKind.ocr, modelId);
    await pumpEventQueue();
    expect(manager.events, ['delete:start'], reason: 'A is in flight');

    // B and C are queued behind A back-to-back, with NO await between the
    // two calls — the exact synchronous-adjacency that exposes the race:
    // both must observe A as their predecessor, but they must still end up
    // chained onto each OTHER, not both onto A.
    final gateB = Completer<void>();
    manager.downloadGates.add(gateB);
    final gateC = Completer<void>();
    manager.deleteGates.add(gateC);
    final opB = coordinator.download(
      kind: ModelDownloadKind.ocr,
      modelId: modelId,
      displayName: displayName,
    );
    final opC = coordinator.discard(ModelDownloadKind.ocr, modelId);

    await pumpEventQueue();
    expect(manager.events, [
      'delete:start',
    ], reason: 'B and C must both still be waiting behind active A');

    // Let A finish. Exactly one of B/C may now enter the manager — never
    // both.
    gateA.complete();
    await opA;
    await pumpEventQueue();
    expect(
      manager.events,
      ['delete:start', 'delete:end', 'download:start'],
      reason:
          'B was queued first behind A and must be the only one to enter '
          'the manager once A is done; C must still be waiting on B',
    );

    // Let B finish. Only now may C enter.
    gateB.complete();
    await opB;
    await pumpEventQueue();
    expect(manager.events, [
      'delete:start',
      'delete:end',
      'download:start',
      'download:end',
      'delete:start',
    ], reason: 'C must not enter the manager until B has fully finished');

    gateC.complete();
    await opC;

    expect(manager.events, [
      'delete:start',
      'delete:end',
      'download:start',
      'download:end',
      'delete:start',
      'delete:end',
    ], reason: 'A, B, C must run strictly one after another, in order');
    expect(
      manager.sawOverlap,
      isFalse,
      reason:
          'no two of the three operations for this model may ever be '
          'in flight at the same time',
    );
  });

  test('the readiness sources are still invalidated after a repair', () async {
    // The serialization must not cost the invalidation a completed repair owes
    // every retained OCR surface.
    final container = buildContainer();
    manager.installed = false;

    expect(
      await container.read(ocrStatusProvider.future),
      OcrStatus.needsModel,
    );

    await container
        .read(modelDownloadCoordinatorProvider.notifier)
        .redownload(
          kind: ModelDownloadKind.ocr,
          modelId: modelId,
          displayName: displayName,
        );

    expect(await container.read(ocrStatusProvider.future), OcrStatus.ready);
  });
}
