import 'dart:async';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../../core/log.dart';
import '../../../data/repos/provider_repo.dart';
import '../../../data/repos/repos_provider.dart';
import '../../../domain/entities/provider.dart' as ent;
import '../../../domain/speech/speech_model.dart';
import '../../../features/providers/providers_controller.dart';
import '../../models/mirror/mirror_probe.dart';
import '../../models/mirror/mirror_resolver.dart';
import '../../models/mirror/mirror_selector.dart';
import '../../models/mirror/mirror_source.dart';
import '../../models/mirror/resumable_download.dart';
// Also re-exports DownloadProgress/DownloadPhase, which this manager reports
// through and re-exports below for its own consumers.
import '../../models/model_readiness.dart';
import '../../settings/model_host_provider.dart';
import 'speech_model_catalog.dart';

export '../../models/download_progress.dart';

/// Moves a directory into place, as an injectable dependency.
///
/// Injectable so archive activation can be tested for the case that matters —
/// the COMMIT move FAILING — which on a real filesystem needs a cross-device
/// rename, a revoked permission, or a lock this process cannot arrange for on
/// demand. Mirrors `OcrDirectoryRename`.
typedef SpeechDirectoryRename =
    Future<void> Function(Directory from, String toPath);

Future<void> speechRenameDirectory(Directory from, String toPath) async {
  await from.rename(toPath);
}

/// A catalog entry joined with its current on-device install state, for the
/// Model Manager UI.
class CatalogEntry {
  const CatalogEntry({required this.model, this.download});
  final SpeechModel model;

  /// Null when the model has never been downloaded (or its row was deleted).
  final ModelDownload? download;

  ModelDownloadStatus get status =>
      download?.status ?? ModelDownloadStatus.notDownloaded;
  bool get isInstalled => download?.isReady ?? false;
  bool get isBusy =>
      status == ModelDownloadStatus.downloading ||
      status == ModelDownloadStatus.extracting;
  double? get progress => download?.progress;

  /// This entry described in the canonical local-model vocabulary (see
  /// [ModelReadinessState]) — a COMPATIBILITY ADAPTER, not a migration.
  ///
  /// The speech screens keep reading [status]/[isBusy]/[progress]: they carry a
  /// resume/partial-bytes affordance the canonical contract doesn't model yet,
  /// so rewriting them here would touch flows unrelated to this change. This
  /// getter lets speech models be DESCRIBED in the shared vocabulary today —
  /// for a diagnostics export, or a future unified model list — and gives the
  /// eventual migration a tested mapping instead of a fresh guess.
  ///
  /// [inFlight] is the download coordinator's live progress when the caller has
  /// it; without it a `downloading` row still reports as downloading, just
  /// without a fraction (honest: the row's own byte counts are written at
  /// intervals and go stale).
  ModelReadinessState readiness({DownloadProgress? inFlight}) =>
      modelReadinessFromLegacyStatus(
        statusName: download?.status.name,
        // The DB row is the only install evidence here (unlike OCR, which
        // stats the files): the extracted tree is validated at download time.
        installedOnDisk: isInstalled,
        filesPresent: (download?.downloadedBytes ?? 0) > 0,
        progress: inFlight,
      );
}

/// Manages on-device speech models: exposes the catalog joined with install
/// state, and downloads/deletes model files.
///
/// On-device models are represented in the unified catalog as `Model` rows
/// under the synthetic `local` provider (so they reuse the app's modelRef
/// format); their file/download state lives in the `model_downloads` table.
class SpeechModelManager {
  SpeechModelManager(
    this._repo, {
    MirrorResolver? resolver,
    Dio? dio,
    SpeechDirectoryRename? renameDirectory,
    this.onModelRegistered,
  }) : _explicitResolver = resolver,
       _renameDirectory = renameDirectory ?? speechRenameDirectory,
       _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 60),
               receiveTimeout: const Duration(minutes: 2),
             ),
           );

  final ProviderRepo _repo;

  /// Publishes newly registered model rows to retained catalog consumers.
  final VoidCallback? onModelRegistered;
  final Set<Future<void> Function()> beforeDelete = {};

  /// Moves a directory into place during archive activation. Injectable (like
  /// [OcrModelManager]'s) so the COMMIT rename — the step that must never run
  /// before the previous install is safely set aside — can be made to fail on
  /// demand, without needing a real cross-device filesystem to provoke it.
  final SpeechDirectoryRename _renameDirectory;

  /// Chooses which host to pull each file from, and what its bytes must hash
  /// to. An unmirrored model is refused rather than fetched upstream.
  final MirrorResolver? _explicitResolver;
  final MirrorSelector _selector = MirrorSelector(probe: probeMirror);
  MirrorHost? _pinnedHost;

  void usePinnedHost(MirrorHost? host) => _pinnedHost = host;

  MirrorResolver get _resolver =>
      _explicitResolver ??
      MirrorResolver(selector: _selector, pinnedHost: _pinnedHost);

  /// A bare `Dio()` has no timeouts, and dio reports that as an abort after
  /// "0:00:00.000000". receiveTimeout is the gap between bytes, so it bounds
  /// a stall rather than the whole transfer.
  ///
  /// 60s to connect: reaching a CDN from a phone can involve a DNS lookup, a
  /// carrier proxy or a distant origin, and takes far longer than the
  /// sub-millisecond handshake a desktop sees on the same network.
  ///
  /// Injectable (like [OcrModelManager]'s) so activation can be tested against
  /// a local fixture instead of the real network.
  final Dio _dio;

  /// In-flight downloads keyed by modelId, so [cancel] can abort one.
  final Map<String, CancelToken> _active = {};

  /// Model ids explicitly cancelled; partial bytes remain available for Resume.
  final Set<String> _cancelled = {};

  bool _retired = false;
  final Set<Future<void>> _pending = {};

  Future<T> _track<T>(Future<T> work) {
    final settled = work.then<void>((_) {}, onError: (_) {});
    _pending.add(settled);
    unawaited(settled.whenComplete(() => _pending.remove(settled)));
    return work;
  }

  /// A wipe must join extraction and activation, not just abort network I/O.
  /// Retirement is permanent: the restarted scope creates the next manager.
  Future<void> retireDownloads() async {
    _retired = true;
    for (final id in _active.keys.toList()) {
      cancel(id);
    }
    while (_pending.isNotEmpty) {
      await Future.wait(_pending.toList());
    }
  }

  /// Subdir under app-support where model archives are extracted.
  static const _subdirRoot = 'speech_models';

  /// Whether [modelId] has an in-flight download that [cancel] can stop.
  bool isDownloading(String modelId) => _active.containsKey(modelId);

  /// Registers a cancel token as though a transfer were running, so the orphan
  /// extract-dir sweep's "leave in-flight extractions alone" guard can be
  /// exercised without a network.
  @visibleForTesting
  void debugTrackDownload(String modelId) => _active[modelId] = CancelToken();

  /// Cancels an in-progress download, retaining its bytes for Resume.
  void cancel(String modelId) {
    final token = _active[modelId];
    if (token == null) return;
    _cancelled.add(modelId);
    token.cancel('cancelled by user');
  }

  /// Discards a leftover partial from an interrupted download: removes any
  /// partial archive/dir and the DB row so the model reads as never-downloaded.
  /// Used by the UI's "cancel" on a Resume-able (not active) entry.
  Future<void> discardPartial(String modelId) async {
    final base = await getApplicationSupportDirectory();
    final root = '${base.path}/$_subdirRoot';
    final dir = Directory(root);
    if (dir.existsSync()) {
      for (final e in dir.listSync()) {
        final name = e.uri.pathSegments.where((s) => s.isNotEmpty).last;
        if ((e is File && name.startsWith('$modelId.')) ||
            (e is Directory &&
                (name.startsWith('.$modelId.extract.') ||
                    name.startsWith('.$modelId.multifile.') ||
                    name == '.$modelId.partial'))) {
          await e.delete(recursive: true);
        }
      }
    }
    await _repo.deleteDownload(modelId);
  }

  /// The full catalog joined with each model's install state. On phones,
  /// `desktopOnly` models are filtered out entirely — the Qwen3-ASR 1.7B
  /// variant (too much on-disk/RAM footprint) — so the resolver and Model
  /// Manager UI never surface them there. The 0.6B is offered on phones too
  /// (owner, 2026-11-30, QWEN3-PHONES B).
  ///
  /// Reconciles against the FILES ON DISK first: the model files are the source
  /// of truth, and the `model_downloads` row is only a cache of that. They can
  /// disagree — a restored backup, or files copied into the app-support dir out
  /// of band, leaves the files present with no `ready` row, so the UI wrongly
  /// offers a re-download. [reconcileFromDisk] repairs that before we read.
  Future<List<CatalogEntry>> catalog() async {
    await reconcileFromDisk();
    final downloads = {
      for (final d in await _repo.allDownloads()) d.modelId: d,
    };
    return [
      for (final m in SpeechModelCatalog.all)
        if (!m.desktopOnly || isDesktopClass)
          CatalogEntry(model: m, download: downloads[m.id]),
    ];
  }

  /// The RELATIVE subpath a model extracts to, WITHOUT downloading it.
  ///
  /// Single-archive models extract to the archive's top-level dir, which is its
  /// URL basename minus `.tar.bz2` (verified against every catalog entry).
  /// Multi-file models are written into a dir named after the model id. This
  /// mirrors what [download]/[_downloadMultiFile] persist as `extractSubpath`.
  String expectedSubpath(SpeechModel m) {
    if (m.isMultiFile) return '$_subdirRoot/${m.id}';
    final name = Uri.parse(m.downloadUrl).pathSegments.last;
    final top = name.endsWith('.tar.bz2')
        ? name.substring(0, name.length - '.tar.bz2'.length)
        : name;
    return '$_subdirRoot/$top';
  }

  /// Removes leftover `.<modelId>.extract.*` directories (archive extraction
  /// staging) for models that are NOT currently downloading, and the
  /// `.<modelId>.multifile.*` staging directories older builds used for
  /// multi-file models.
  ///
  /// [download] extracts into one of these before renaming it into place, and
  /// cleans up after itself on every return path it controls — but a process
  /// kill (crash, OS-terminated background app, force-quit) never runs that
  /// cleanup, so the directory survives the crash AND every later restart:
  /// nothing else in the manager ever looked at `_subdirRoot` for entries that
  /// don't belong to any catalog model. Each one is a partially-extracted
  /// archive (tens to hundreds of MB), and they only ever accumulate. Nothing
  /// is lost by removing one: the verified archive stays beside it, so Resume
  /// extracts it again. Multi-file downloads keep their verified files in
  /// `.<modelId>.partial`, which this sweep never touches.
  ///
  /// Guarded by [_active]: a directory whose model id IS currently downloading
  /// is the staging this very call is in the middle of, not an orphan.
  Future<void> _sweepOrphanExtractDirs(Directory base) async {
    final dir = Directory('${base.path}/$_subdirRoot');
    if (!dir.existsSync()) return;
    try {
      for (final e in dir.listSync()) {
        if (e is! Directory) continue;
        final name = e.uri.pathSegments.where((s) => s.isNotEmpty).last;
        if (!name.startsWith('.')) continue;
        // name is `.<modelId>.extract.<timestamp>` or
        // `.<modelId>.multifile.<timestamp>` — modelId itself may contain
        // dots, so take everything between the leading '.' and the LAST
        // marker occurrence rather than splitting naively.
        String? modelId;
        for (final marker in const ['.extract.', '.multifile.']) {
          if (!name.contains(marker)) continue;
          final idx = name.lastIndexOf(marker);
          if (idx <= 1) continue;
          modelId = name.substring(1, idx);
          break;
        }
        if (modelId == null) continue;
        if (_active.containsKey(modelId)) continue; // in-flight staging
        try {
          await e.delete(recursive: true);
          AppLog.logLazy('modeldl', () => 'swept orphan staging dir ${e.path}');
        } catch (_) {
          /* best-effort; retried on the next reconcile */
        }
      }
    } catch (_) {
      /* best-effort */
    }
  }

  /// Repairs the `<folder>.replaced.<timestamp>` set-asides an install leaves
  /// when it is killed during activation. [_downloadArchive] and
  /// [_downloadMultiFile] rename the previous folder aside, rename the new one
  /// into place and only then delete the set-aside copy. If the folder is
  /// missing, the kill came before the commit, so the newest set-aside is put
  /// back (the state before the download; Resume then installs again). If
  /// the folder exists, the commit happened and the set-aside copies are only
  /// what it replaced, so they are removed.
  ///
  /// Guarded by [_active] like [_sweepOrphanExtractDirs]: a set-aside of a
  /// model that is downloading belongs to that activation.
  Future<void> _resolveSetAsideDirs(Directory base) async {
    final root = Directory('${base.path}/$_subdirRoot');
    if (!root.existsSync()) return;
    final pattern = RegExp(r'^([^.].*)\.replaced\.(\d+)$');
    try {
      final setAsides = <String, List<(int, Directory)>>{};
      for (final e in root.listSync()) {
        if (e is! Directory) continue;
        final name = e.uri.pathSegments.where((s) => s.isNotEmpty).last;
        final match = pattern.firstMatch(name);
        if (match == null) continue;
        (setAsides[match[1]!] ??= []).add((int.parse(match[2]!), e));
      }
      for (final MapEntry(key: folder, value: copies) in setAsides.entries) {
        if (_active.containsKey(folder) ||
            SpeechModelCatalog.all.any(
              (m) =>
                  expectedSubpath(m) == '$_subdirRoot/$folder' &&
                  _active.containsKey(m.id),
            )) {
          continue;
        }
        copies.sort((a, b) => b.$1.compareTo(a.$1));
        final target = '${root.path}/$folder';
        var restore =
            FileSystemEntity.typeSync(target, followLinks: false) ==
            FileSystemEntityType.notFound;
        for (final (_, copy) in copies) {
          try {
            if (restore) {
              await _renameDirectory(copy, target);
              AppLog.log('modeldl', 'restored set-aside ${copy.path}');
            } else {
              await copy.delete(recursive: true);
              AppLog.log('modeldl', 'removed replaced copy ${copy.path}');
            }
          } catch (_) {
            /* best-effort; retried on the next reconcile */
          }
          restore = false;
        }
      }
    } catch (_) {
      /* best-effort */
    }
  }

  /// sherpa-onnx 2.0 has no espeak-ng, so the [_unusedVoiceDataDir] folder an
  /// older install carries (17 MB in Kokoro) is never read. Reclaim it.
  ///
  /// Only from Buddy's own installs: a catalog model's folder, and only when
  /// that folder is a real directory. A folder linked in from elsewhere (one
  /// shared sherpa-onnx download) belongs to other tools too, which may still
  /// need the voice data; non-catalog folders are unused models, which stay
  /// as they are until the user deletes them.
  Future<void> _sweepUnusedVoiceData(Directory base) async {
    for (final m in SpeechModelCatalog.all) {
      final folder = '${base.path}/${expectedSubpath(m)}';
      if (FileSystemEntity.typeSync(folder, followLinks: false) !=
          FileSystemEntityType.directory) {
        continue;
      }
      // A linked data folder itself is unlinked, never followed.
      final data = Directory('$folder/$_unusedVoiceDataDir');
      if (FileSystemEntity.typeSync(data.path, followLinks: false) ==
          FileSystemEntityType.notFound) {
        continue;
      }
      try {
        await data.delete(recursive: true);
        AppLog.logLazy('modeldl', () => 'removed unused ${data.path}');
      } catch (_) {
        /* best-effort; retried on the next reconcile */
      }
    }
  }

  /// Registers models whose files are already on disk but have no `ready` row,
  /// so a restore or manual copy is recognised instead of prompting a
  /// re-download. Conservative: it only ADDS a ready row when the expected dir
  /// exists AND is non-empty, drops a ready row only when its folder is gone,
  /// and leaves every other row alone (a genuine in-progress download too).
  Future<void> reconcileFromDisk() {
    if (_retired) return Future.value();
    return _track(_reconcileFromDisk());
  }

  Future<void> _reconcileFromDisk() async {
    final Directory base;
    try {
      base = await getApplicationSupportDirectory();
    } catch (_) {
      // No app-support dir available; nothing to reconcile against, so skip
      // rather than propagate. (Widget tests that render the catalog stub the
      // path_provider channel; without a stub the channel would hang, so those
      // tests provide one rather than relying on this catch.)
      return;
    }
    await _sweepOrphanExtractDirs(base);
    await _resolveSetAsideDirs(base);
    await _sweepUnusedVoiceData(base);
    final existing = {for (final d in await _repo.allDownloads()) d.modelId: d};
    for (final m in SpeechModelCatalog.all) {
      final current = existing[m.id];
      if (current != null && current.isReady) {
        final installed = current.extractSubpath ?? expectedSubpath(m);
        if (_active.containsKey(m.id) ||
            Directory('${base.path}/$installed').existsSync()) {
          // Replace restores can remove local model rows without uninstalling
          // their ready download. Keep installed recognizers in shared pickers.
          await _ensureModelRow(m);
          continue;
        }
        // Its folder is gone (removed outside Buddy, or by a sync of the
        // app-support folder): Settings said Installed while dictation failed
        // with "Failed to locate STT model files" and Read asked for a
        // download. The row goes, as Delete leaves it and as OCR's catalog
        // drops such a row, so the card offers Download (SPEECH-57 line 4).
        await _repo.deleteDownload(m.id);
        AppLog.log('modeldl', 'dropped ready row id=${m.id}: folder gone');
      }
      final sub = expectedSubpath(m);
      final dir = Directory('${base.path}/$sub');
      if (!dir.existsSync()) continue;
      if (!_looksComplete(m, dir)) continue;

      await _ensureModelRow(m);
      await _repo.upsertDownload(
        ModelDownload(
          modelId: m.id,
          downloadUrl: m.downloadUrl,
          extractSubpath: sub,
          status: ModelDownloadStatus.ready,
          checksum: m.checksum,
          version: m.version,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      AppLog.log('modeldl', 'reconciled from disk id=${m.id} dir=$sub');
    }
  }

  /// Whether [dir] holds a COMPLETE install of [m].
  ///
  /// A non-empty directory is not enough. A cancelled or interrupted download
  /// leaves a partial file behind, and the cancel path deletes the directory
  /// asynchronously — so a reconcile running in that window used to see one
  /// half-written file, call it installed, and leave a model that can never
  /// load. That is what made a cancelled download show as downloaded.
  ///
  /// For a multi-file model every manifest entry must exist at its expected
  /// size (when the catalog declares one). For an archive model the old
  /// non-empty check is all we have, since the extracted layout is not
  /// enumerated anywhere.
  bool _looksComplete(SpeechModel m, Directory dir) {
    final files = m.files;
    if (files == null || files.isEmpty) {
      return dir.listSync().any((e) => e is File || e is Directory);
    }
    for (final f in files) {
      final file = File('${dir.path}/${f.relPath}');
      if (!file.existsSync()) return false;
      // A truncated download is the common case, so a short file is rejected.
      // Sizes are not checked for equality: some hosts serve a few trailing
      // bytes differently, and the download path already verifies sha256.
      if (f.sizeBytes > 0 && file.lengthSync() < f.sizeBytes) return false;
    }
    return true;
  }

  /// Absolute directory for an installed model, or null if not installed.
  /// Resolves the RELATIVE stored subpath against the CURRENT app-support dir
  /// (absolute paths go stale across reinstalls/backups).
  Future<String?> installedDirFor(String modelId) async {
    final d = await _repo.downloadFor(modelId);
    if (d == null || !d.isReady || d.extractSubpath == null) return null;
    final base = await getApplicationSupportDirectory();
    return '${base.path}/${d.extractSubpath}';
  }

  /// Ensures the on-device `Model` row exists for [m] (under the `local`
  /// provider) so it participates in the unified catalog + modelRef resolve.
  Future<void> _ensureModelRow(SpeechModel m) async {
    await _repo.ensureLocalProvider();
    final existing = await _repo.modelsOfKind(m.kind);
    if (existing.any((x) => x.id == m.id)) return;
    await _repo.upsertModel(
      ent.Model(
        id: m.id,
        providerId: ent.kLocalProviderId,
        apiName: m.family,
        displayName: m.displayName,
        kind: m.kind,
      ),
    );
    onModelRegistered?.call();
  }

  /// Downloads + extracts a catalog model, updating its [ModelDownload] row as
  /// it progresses. Steps: dio stream download (progress) → sha256 verify
  /// against the mirror manifest → decode .tar.bz2 and extract into
  /// `<app-support>/$_subdirRoot/<archive-top-dir>` (in an isolate) → mark
  /// `ready` with the RELATIVE subpath. On any failure the row is marked
  /// `failed` with the error. [beforeTransfer] runs before each file's bytes
  /// are requested (see [resumableDownload]).
  Future<void> download(
    SpeechModel m, {
    void Function(DownloadProgress progress)? onProgress,
    void Function()? beforeTransfer,
  }) {
    if (_retired) return Future.value();
    return _track(
      _runDownload(m, onProgress: onProgress, beforeTransfer: beforeTransfer),
    );
  }

  Future<void> _runDownload(
    SpeechModel m, {
    void Function(DownloadProgress progress)? onProgress,
    void Function()? beforeTransfer,
  }) async {
    if (_active.containsKey(m.id)) return;
    final token = CancelToken();
    _active[m.id] = token;
    _cancelled.remove(m.id);
    try {
      if (m.isMultiFile) {
        await _downloadMultiFile(
          m,
          onProgress: onProgress,
          beforeTransfer: beforeTransfer,
        );
      } else {
        await _downloadArchive(
          m,
          onProgress: onProgress,
          beforeTransfer: beforeTransfer,
        );
      }
    } finally {
      if (identical(_active[m.id], token)) _active.remove(m.id);
      _cancelled.remove(m.id);
    }
  }

  Future<void> _downloadArchive(
    SpeechModel m, {
    void Function(DownloadProgress progress)? onProgress,
    void Function()? beforeTransfer,
  }) async {
    final previousRow = await _repo.downloadFor(m.id);
    await _ensureModelRow(m);
    if (_cancelled.remove(m.id)) {
      await _restoreRowBeforeTransfer(m.id, previousRow);
      return;
    }
    final base = await getApplicationSupportDirectory();
    final rootDir = Directory('${base.path}/$_subdirRoot');
    await rootDir.create(recursive: true);
    final archivePath = '${rootDir.path}/${m.id}.${m.family}.tar.bz2';
    final stagingDir = Directory(
      '${rootDir.path}/.${m.id}.extract.${DateTime.now().microsecondsSinceEpoch}',
    );

    // Pull from the selected mirror; unmirrored models fail resolution.
    final resolved = await _resolver.resolveSingle(catalogId: m.id);
    AppLog.log(
      'modeldl',
      'download start id=${m.id} host=${mirrorHostLabel(resolved.primary)} '
          'url=${resolved.primary} -> $archivePath',
    );

    Future<void> mark(ModelDownload d) => _track(
      _repo.upsertDownload(
        d.copyWith(updatedAt: DateTime.now().millisecondsSinceEpoch),
      ),
    );

    // Seeded with what an interrupted attempt already has in `.part`, so while
    // this one connects (before its first progress) the record, Stop's
    // confirmation and a cancel keep those bytes (SPEECH-38 line 13).
    var record = ModelDownload(
      modelId: m.id,
      downloadUrl: m.downloadUrl,
      checksum: m.checksum,
      version: m.version,
      status: ModelDownloadStatus.downloading,
      downloadedBytes: previousRow?.downloadedBytes ?? 0,
      totalBytes: previousRow?.totalBytes,
    );
    await mark(record);

    final token = _active[m.id]!;
    if (_cancelled.remove(m.id)) {
      _active.remove(m.id);
      await _restoreRowBeforeTransfer(m.id, previousRow);
      return;
    }
    // Set by the transfer's first event: from then on a failure records the
    // bytes on disk, not the previous attempt's record (SPEECH-51 line 1).
    var started = false;
    try {
      // 1) Stream the archive to disk with progress. Persist to the DB only
      // every ~2% (chunk callbacks fire hundreds of times) to avoid a write
      // flood; the live UI progress uses the onProgress callback directly.
      var lastPersistPct = -1;
      await resumableDownload(
        dio: _dio,
        resolved: resolved,
        destPath: archivePath,
        token: token,
        beforeTransfer: beforeTransfer,
        onVerifying: () {
          started = true;
          onProgress?.call(
            const DownloadProgress(phase: DownloadPhase.verifying),
          );
        },
        onReceiveProgress: (received, total) {
          started = true;
          final t = total > 0 ? total : m.sizeBytes;
          final frac = t > 0 ? received / t : null;
          onProgress?.call(
            DownloadProgress(
              phase: DownloadPhase.downloading,
              fraction: frac,
              receivedBytes: received,
              totalBytes: t > 0 ? t : null,
            ),
          );
          final pct = frac == null ? -1 : (frac * 100).floor();
          if (pct < 0 || pct >= lastPersistPct + 2) {
            lastPersistPct = pct;
            record = record.copyWith(
              downloadedBytes: received,
              totalBytes: () => total > 0 ? total : null,
            );
            mark(record); // fire-and-forget; final state is written below
          }
        },
      );
      final dlBytes = await File(archivePath).length();
      AppLog.log('modeldl', 'downloaded id=${m.id} bytes=$dlBytes');

      // 3) Extract .tar.bz2 in an isolate → returns the top-level dir name.
      AppLog.log('modeldl', 'extracting id=${m.id}');
      onProgress?.call(const DownloadProgress(phase: DownloadPhase.extracting));
      record = record.copyWith(status: ModelDownloadStatus.extracting);
      await mark(record);
      await stagingDir.create(recursive: true);
      final topDir = await compute(
        _extractTarBz2,
        _ExtractArgs(archivePath: archivePath, destRoot: stagingDir.path),
      );
      if (_cancelled.contains(m.id) || token.isCancelled) {
        await mark(record.copyWith(status: ModelDownloadStatus.failed));
        if (await stagingDir.exists()) await stagingDir.delete(recursive: true);
        return;
      }
      final stagedModel = Directory('${stagingDir.path}/$topDir');
      final finalModel = Directory('${rootDir.path}/$topDir');
      final setAside = Directory(
        '${finalModel.path}.replaced.${DateTime.now().microsecondsSinceEpoch}',
      );
      final hadPrevious = await finalModel.exists();
      if (hadPrevious) await _renameDirectory(finalModel, setAside.path);
      if (_cancelled.contains(m.id) || token.isCancelled) {
        if (hadPrevious && await setAside.exists()) {
          await _renameDirectory(setAside, finalModel.path);
        }
        await mark(record.copyWith(status: ModelDownloadStatus.failed));
        if (await stagingDir.exists()) await stagingDir.delete(recursive: true);
        return;
      }
      try {
        await _renameDirectory(stagedModel, finalModel.path);
      } catch (_) {
        if (hadPrevious && await setAside.exists()) {
          await _renameDirectory(setAside, finalModel.path);
        }
        rethrow;
      }
      if (await setAside.exists()) {
        try {
          await setAside.delete(recursive: true);
        } catch (_) {
          /* committed; reclaim is best-effort */
        }
      }
      if (await stagingDir.exists()) await stagingDir.delete(recursive: true);

      // 4) Clean up the archive; mark ready with the RELATIVE subpath.
      onProgress?.call(const DownloadProgress(phase: DownloadPhase.installing));
      try {
        await File(archivePath).delete();
      } catch (_) {
        /* best-effort */
      }
      record = record.copyWith(
        status: ModelDownloadStatus.ready,
        extractSubpath: () => '$_subdirRoot/$topDir',
        errorMessage: () => null,
      );
      await mark(record);
      AppLog.log('modeldl', 'ready id=${m.id} dir=$_subdirRoot/$topDir');
    } catch (e, s) {
      final cancelled =
          _cancelled.contains(m.id) ||
          (e is DioException && CancelToken.isCancel(e));
      // The archive only exists once its sha256 has passed, so a disk or
      // permission failure while extracting or activating (a full disk, a
      // folder that can't be written) keeps it: Resume checks it again and
      // extracts without fetching it again. One that won't decode goes.
      final keepArchive = cancelled || e is FileSystemException;
      try {
        final f = File(archivePath);
        if (!keepArchive && await f.exists()) await f.delete();
        if (await stagingDir.exists()) await stagingDir.delete(recursive: true);
      } catch (_) {
        /* best-effort */
      }
      // Once the transfer started, the row says what is kept for the next
      // attempt: the archive, else what `.part` still holds. A part a failed
      // check threw away no longer counts, as on the multi-file path
      // (REG-303 line 16; SPEECH-51 line 1).
      if (started) {
        try {
          final archive = File(archivePath);
          final part = File('$archivePath.part');
          final left = await archive.exists()
              ? await archive.length()
              : await part.exists()
              ? await part.length()
              : 0;
          record = record.copyWith(downloadedBytes: left);
        } catch (_) {
          /* the last recorded count stands */
        }
      }
      if (cancelled) {
        AppLog.log('modeldl', 'download cancelled id=${m.id}');
        await mark(record.copyWith(status: ModelDownloadStatus.failed));
      } else {
        AppLog.error('modeldl', 'download failed id=${m.id}', e, s);
        record = record.copyWith(
          status: ModelDownloadStatus.failed,
          errorMessage: () => e.toString(),
        );
        await mark(record);
        rethrow;
      }
    } finally {
      _active.remove(m.id);
      _cancelled.remove(m.id);
    }
  }

  /// Downloads a multi-file model: each [ModelFile] is streamed raw into the
  /// retained `.<modelId>.partial` dir (sibling to the live install), never
  /// directly into `<app-support>/$_subdirRoot/<modelId>`. No archive, no
  /// in-memory extraction — required for large/loose ONNX layouts (Qwen3) with
  /// multi-GB `.onnx`/`.onnx.data` files. Progress is aggregated across files
  /// by byte count. A cancel, a failure or a kill keeps the verified files in
  /// `.partial`, so Resume re-verifies them instead of downloading them again.
  ///
  /// Activation mirrors the archive path's set-aside/rollback: once every file
  /// has verified, the previous folder (if any) is renamed aside — never
  /// deleted outright — and `.partial` is renamed straight into place; only
  /// then is the set-aside copy reclaimed. A cancel that lands before that
  /// commit (including during the tail-end checksum of the LAST file)
  /// restores the set-aside copy; a download that fails mid-way (network
  /// drop, a bad checksum) never touches the live folder at all. A kill
  /// between the renames is repaired by [reconcileFromDisk] (see
  /// [_resolveSetAsideDirs]).
  Future<void> _downloadMultiFile(
    SpeechModel m, {
    void Function(DownloadProgress progress)? onProgress,
    void Function()? beforeTransfer,
  }) async {
    final previousRow = await _repo.downloadFor(m.id);
    await _ensureModelRow(m);
    if (_cancelled.remove(m.id)) {
      await _restoreRowBeforeTransfer(m.id, previousRow);
      return;
    }
    final base = await getApplicationSupportDirectory();
    final rootDir = Directory('${base.path}/$_subdirRoot');
    await rootDir.create(recursive: true);
    final finalModel = Directory('${rootDir.path}/${m.id}');
    final partialDir = Directory('${rootDir.path}/.${m.id}.partial');
    final files = m.files!;
    final totalBytes = files.fold<int>(
      0,
      (sum, f) => sum + (f.sizeBytes > 0 ? f.sizeBytes : 0),
    );
    AppLog.log(
      'modeldl',
      'multi-file download start id=${m.id} files=${files.length} '
          '-> ${partialDir.path} (host chosen per file)',
    );

    Future<void> mark(ModelDownload d) => _track(
      _repo.upsertDownload(
        d.copyWith(updatedAt: DateTime.now().millisecondsSinceEpoch),
      ),
    );

    // What an interrupted attempt left in `.partial`, per file: a checked
    // file, else its part's bytes.
    Future<List<int>> partialBytes() async {
      final bytes = <int>[];
      for (final f in files) {
        final destination = File('${partialDir.path}/${f.relPath}');
        final part = File('${destination.path}.part');
        final retained = await destination.exists()
            ? await destination.length()
            : await part.exists()
            ? await part.length()
            : 0;
        bytes.add(f.sizeBytes > 0 ? retained.clamp(0, f.sizeBytes) : retained);
      }
      return bytes;
    }

    final retainedByFile = await partialBytes();
    var retainedBytes = retainedByFile.fold<int>(0, (sum, b) => sum + b);
    final recordedBytes = previousRow?.downloadedBytes ?? 0;
    if (recordedBytes > retainedBytes) retainedBytes = recordedBytes;
    // Seeded with what an interrupted attempt already has in `.partial`, so a
    // cancel before this attempt's first progress keeps those bytes on record.
    var record = ModelDownload(
      modelId: m.id,
      downloadUrl: files.first.url,
      status: ModelDownloadStatus.downloading,
      downloadedBytes: retainedBytes,
      totalBytes: totalBytes > 0 ? totalBytes : null,
    );
    await mark(record);

    final token = _active[m.id]!;
    if (_cancelled.remove(m.id)) {
      _active.remove(m.id);
      await _restoreRowBeforeTransfer(m.id, previousRow);
      return;
    }
    // Set by a file's first event: from then on progress and the row count
    // the bytes on disk, not the previous attempt's record (REG-303 line 16).
    var started = false;
    try {
      if (retainedBytes > 0) {
        onProgress?.call(
          DownloadProgress(
            phase: DownloadPhase.downloading,
            fraction: totalBytes > 0 ? retainedBytes / totalBytes : null,
            receivedBytes: retainedBytes,
            totalBytes: totalBytes > 0 ? totalBytes : null,
          ),
        );
      }
      var completedBytes = 0;
      var lastPersistPct = -1;
      for (final (index, f) in files.indexed) {
        final retainedPath = '${partialDir.path}/${f.relPath}';
        final fileStart = completedBytes;
        // Later files' parts stay on disk while this one downloads.
        final laterBytes = retainedByFile
            .skip(index + 1)
            .fold<int>(0, (sum, b) => sum + b);
        // Each file is resolved on its own: they are published as separate
        // objects, so one may come from a different host than the next.
        final resolved = await _resolver.resolveFile(
          catalogId: m.id,
          relPath: f.relPath,
        );
        AppLog.log(
          'modeldl',
          'file start id=${m.id} ${f.relPath} '
              'host=${mirrorHostLabel(resolved.primary)}',
        );
        await resumableDownload(
          dio: _dio,
          resolved: resolved,
          destPath: retainedPath,
          token: token,
          beforeTransfer: beforeTransfer,
          onVerifying: () {
            started = true;
            onProgress?.call(
              const DownloadProgress(phase: DownloadPhase.verifying),
            );
          },
          onReceiveProgress: (received, total) {
            started = true;
            // A part thrown away (a failed check, a host ignoring Range)
            // shows as gone, not as the old count.
            final overall = fileStart + received + laterBytes;
            final frac = totalBytes > 0 ? overall / totalBytes : null;
            onProgress?.call(
              DownloadProgress(
                phase: DownloadPhase.downloading,
                fraction: frac,
                receivedBytes: overall,
                totalBytes: totalBytes > 0 ? totalBytes : null,
              ),
            );
            final pct = frac == null ? -1 : (frac * 100).floor();
            if (pct < 0 || pct >= lastPersistPct + 2 || pct < lastPersistPct) {
              lastPersistPct = pct;
              record = record.copyWith(downloadedBytes: overall);
              mark(record); // fire-and-forget; final state written below
            }
          },
        );
        final onDisk = await File(retainedPath).length();
        verifyExpectedFileSize(
          label: f.relPath,
          expectedBytes: f.sizeBytes,
          actualBytes: onDisk,
        );
        completedBytes += onDisk;

        AppLog.log(
          'modeldl',
          'file done id=${m.id} ${f.relPath} bytes=$onDisk',
        );
      }

      onProgress?.call(const DownloadProgress(phase: DownloadPhase.installing));

      // Every file has downloaded AND verified at this point (the last file's
      // checksum just passed above) — the ONLY remaining question is whether
      // a cancel arrived somewhere in that window. Checked fresh, right
      // before the commit rename: a cancel pressed during the tail-end
      // checksum of the last file must still be honored, not raced past by a
      // check that only ran before the loop started.
      if (_cancelled.contains(m.id) || token.isCancelled) {
        await mark(record.copyWith(status: ModelDownloadStatus.failed));
        AppLog.log(
          'modeldl',
          'multi-file download cancelled before commit id=${m.id}',
        );
        return;
      }

      final setAside = Directory(
        '${finalModel.path}.replaced.${DateTime.now().microsecondsSinceEpoch}',
      );
      final hadPrevious = await finalModel.exists();
      if (hadPrevious) await _renameDirectory(finalModel, setAside.path);
      // Re-check right after setting the previous install aside: a cancel
      // that lands in that exact window must restore it rather than commit a
      // package the user just asked to abort.
      if (_cancelled.contains(m.id) || token.isCancelled) {
        if (hadPrevious && await setAside.exists()) {
          await _renameDirectory(setAside, finalModel.path);
        }
        await mark(record.copyWith(status: ModelDownloadStatus.failed));
        AppLog.log(
          'modeldl',
          'multi-file download cancelled during activation id=${m.id}',
        );
        return;
      }
      try {
        await _renameDirectory(partialDir, finalModel.path);
      } catch (_) {
        // Restore what we set aside — a failed commit must never leave the
        // user with no model at all.
        if (hadPrevious && await setAside.exists()) {
          await _renameDirectory(setAside, finalModel.path);
        }
        rethrow;
      }
      if (await setAside.exists()) {
        try {
          await setAside.delete(recursive: true);
        } catch (_) {
          /* committed; reclaim is best-effort */
        }
      }

      record = record.copyWith(
        status: ModelDownloadStatus.ready,
        extractSubpath: () => '$_subdirRoot/${m.id}',
        downloadedBytes: completedBytes,
        errorMessage: () => null,
      );
      await mark(record);
      AppLog.log('modeldl', 'ready id=${m.id} dir=$_subdirRoot/${m.id}');
    } catch (e, s) {
      // The verified files stay in `.partial` for Resume, whatever the cause,
      // and the row says how much that is: a part a failed check threw away
      // no longer counts.
      if (started) {
        final left = await partialBytes().then<int?>(
          (bytes) => bytes.fold<int>(0, (sum, b) => sum + b),
          onError: (Object _) => null,
        );
        if (left != null) record = record.copyWith(downloadedBytes: left);
      }
      final cancelled =
          _cancelled.contains(m.id) ||
          (e is DioException && CancelToken.isCancel(e));
      if (cancelled) {
        AppLog.log('modeldl', 'multi-file download cancelled id=${m.id}');
        await mark(record.copyWith(status: ModelDownloadStatus.failed));
      } else {
        AppLog.error('modeldl', 'multi-file download failed id=${m.id}', e, s);
        record = record.copyWith(
          status: ModelDownloadStatus.failed,
          errorMessage: () => e.toString(),
        );
        await mark(record);
        rethrow;
      }
    } finally {
      _active.remove(m.id);
      _cancelled.remove(m.id);
    }
  }

  /// Stops model-owned work without removing any downloaded files or rows.
  Future<void> detachForDeletion(String modelId) async {
    cancel(modelId);
    for (final release in beforeDelete.toList()) {
      await release();
    }
  }

  Future<void> delete(String modelId) async {
    await detachForDeletion(modelId);
    await deleteFiles(modelId);
  }

  /// Does not tear down newer work started during a removal's Undo window.
  ///
  /// A folder that can't be deleted throws before the row goes, as OCR's
  /// does: the removal then reports the failure and the row stays for a
  /// retry, instead of the leftover files reading as Installed again.
  Future<void> deleteFiles(String modelId) async {
    final dir = await installedDirFor(modelId);
    if (dir != null) {
      final folder = Directory(dir);
      if (await folder.exists()) await folder.delete(recursive: true);
    }
    await discardPartial(modelId);
  }

  /// Puts back the row an attempt found when it is cancelled before its
  /// transfer starts (Pause or Stop while it is still preparing). A resumed
  /// download keeps its Interrupted row and the bytes it names, as OCR's does;
  /// a first attempt leaves none. Stop's discard then removes the row itself.
  Future<void> _restoreRowBeforeTransfer(
    String modelId,
    ModelDownload? previousRow,
  ) => previousRow == null
      ? _repo.deleteDownload(modelId)
      : _repo.upsertDownload(previousRow);
}

/// Computes a file digest without materializing the whole file in memory.
///
/// Qwen model files are several gigabytes, so [File.readAsBytes] would create a
/// second multi-GB allocation during verification and can terminate the app on
/// otherwise-supported devices.
@visibleForTesting
Future<String> sha256OfFile(String path) async {
  final digest = await sha256.bind(File(path).openRead()).first;
  return digest.toString();
}

/// Rejects a truncated, expanded, or otherwise unexpected model artifact.
/// A non-positive expected size means the catalog has no exact size to enforce.
@visibleForTesting
void verifyExpectedFileSize({
  required String label,
  required int expectedBytes,
  required int actualBytes,
}) {
  if (expectedBytes > 0 && actualBytes != expectedBytes) {
    throw Exception(
      'Size mismatch for $label '
      '(expected $expectedBytes bytes, got $actualBytes)',
    );
  }
}

/// The espeak-ng voice data some sherpa archives bundle. sherpa-onnx 2.0 has no
/// espeak-ng, so it is never read: extraction skips it and reconcile removes it
/// from older installs.
const _unusedVoiceDataDir = 'espeak-ng-data';

/// Args for the isolate extractor (must be a simple value type for [compute]).
class _ExtractArgs {
  const _ExtractArgs({required this.archivePath, required this.destRoot});
  final String archivePath;
  final String destRoot;
}

/// Runs [extractSpeechArchive] in an isolate ([compute]) since bzip2 decode +
/// tar extraction of 100 MB–1 GB is CPU-heavy.
String _extractTarBz2(_ExtractArgs args) =>
    extractSpeechArchive(args.archivePath, args.destRoot);

/// Extracts a `.tar.bz2` at [archivePath] into [destRoot], returning the
/// archive's top-level directory name.
///
/// Streamed: the archive is decoded as it is read and each file is written
/// as its entry comes, so only a window of a few MB is in memory. Decoding
/// it whole held the archive, its tar and each file at once, about 1 GB more
/// at the peak for Kokoro's 349 MB, enough for a phone to end Buddy
/// (SPEECH-55).
///
/// [destRoot] is a staging folder: a refused entry or damaged data throws,
/// and the caller discards the folder with whatever was written before it,
/// so a bad archive leaves nothing installed.
@visibleForTesting
String extractSpeechArchive(String archivePath, String destRoot) {
  final input = InputFileStream(archivePath);
  try {
    // Decoders are lenient by default (archive >= 4.6.0) and would return the
    // partial data that survived damage. The archive already matched its
    // mirror's required sha256 before extraction (`resumableDownload`); this
    // check is a second guard, so a damaged archive is refused, not installed.
    final tar = BZip2Decoder().decodeLazy(input, verify: true);
    String? topDir;
    TarDecoder().decodeStream(
      tar,
      verify: true,
      keepEntries: false,
      callback: (entry) {
        // Each entry is checked before it is written, the second guard after
        // the sha256: no link, no absolute or '..' path, and one top-level
        // folder (e.g. sherpa-onnx-sense-voice-.../).
        if (entry.isSymbolicLink) {
          throw FormatException('Archive links are not allowed: ${entry.name}');
        }
        final name = validateSpeechArchiveEntry(entry.name);
        topDir = validateSpeechArchiveEntries([?topDir, name]);
        final parts = name.split('/');
        // sherpa-onnx 2.0 has no espeak-ng, so the voice data some archives
        // still bundle is never read; leave it out of the install.
        if (parts.length > 1 && parts[1] == _unusedVoiceDataDir) return;
        final outPath = '$destRoot/$name';
        if (!entry.isFile) {
          Directory(outPath).createSync(recursive: true);
          return;
        }
        File(outPath).parent.createSync(recursive: true);
        final output = OutputFileStream(outPath);
        try {
          entry.writeContent(output);
        } finally {
          output.closeSync();
        }
        // A lazily read tar has no length to check an entry against up
        // front: one cut short inside a sound bzip2 stream ends early here.
        if (output.length < entry.size) {
          throw FormatException('Unexpected end of tar data: ${entry.name}');
        }
      },
    );
    // The tar ends before the compressed data does, and the bzip2 checks
    // are only met as it is read: read it to its end, so a damaged tail is
    // refused too.
    while (!tar.isEOS) {
      tar.readBytes(1 << 16).toUint8List();
    }
    return topDir ?? (throw const FormatException('Archive is empty'));
  } finally {
    input.closeSync();
  }
}

@visibleForTesting
String validateSpeechArchiveEntry(String name) {
  final normalized = name.replaceAll('\\', '/');
  if (normalized.startsWith('/') ||
      RegExp(r'^[A-Za-z]:').hasMatch(normalized)) {
    throw FormatException('Absolute archive path: $name');
  }
  final parts = normalized.split('/').where((part) => part.isNotEmpty).toList();
  if (parts.isEmpty || parts.any((part) => part == '.' || part == '..')) {
    throw FormatException('Unsafe archive path: $name');
  }
  return parts.join('/');
}

/// Checks every entry name of a speech archive ([validateSpeechArchiveEntry])
/// and that they share one top-level folder, which it returns; an archive
/// with none is refused. [extractSpeechArchive] runs it on the folder so far
/// and each entry, before writing that entry.
@visibleForTesting
String validateSpeechArchiveEntries(Iterable<String> names) {
  String? root;
  for (final raw in names) {
    final name = validateSpeechArchiveEntry(raw);
    final current = name.split('/').first;
    root ??= current;
    if (root != current) {
      throw const FormatException('Archive has multiple top-level roots');
    }
  }
  if (root == null) throw const FormatException('Archive is empty');
  return root;
}

final speechModelManagerProvider = Provider<SpeechModelManager>((ref) {
  final manager = SpeechModelManager(
    ref.watch(providerRepoProvider),
    onModelRegistered: () {
      if (ref.mounted) ref.invalidate(providersControllerProvider);
    },
  );
  manager.usePinnedHost(ref.read(modelHostProvider).host);
  ref.listen<ModelHostPreference>(
    modelHostProvider,
    (_, next) => manager.usePinnedHost(next.host),
  );
  ref.onDispose(() => unawaited(manager.retireDownloads()));
  return manager;
});

/// The catalog joined with install state, for the Model Manager UI. Re-reads on
/// invalidation (after a download/delete).
final speechCatalogProvider = FutureProvider<List<CatalogEntry>>((ref) async {
  return ref.watch(speechModelManagerProvider).catalog();
});

/// Whether the current platform is desktop-class, where desktop-only models
/// (too heavy for phones) are offered.
bool get isDesktopClass =>
    defaultTargetPlatform == TargetPlatform.macOS ||
    defaultTargetPlatform == TargetPlatform.windows ||
    defaultTargetPlatform == TargetPlatform.linux;
