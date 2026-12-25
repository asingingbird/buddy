import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../data/repos/provider_repo.dart';
import '../../data/repos/repos_provider.dart';
import '../../domain/speech/speech_model.dart';
import '../models/download_progress.dart';
import '../models/mirror/mirror_manifest.dart';
import '../models/mirror/mirror_probe.dart';
import '../models/mirror/mirror_resolver.dart';
import '../models/mirror/mirror_selector.dart';
import '../models/mirror/mirror_source.dart';
import '../models/mirror/resumable_download.dart';
import '../settings/model_host_provider.dart';
import 'ocr_model_catalog.dart';
import 'ocr_service.dart';

class OcrCatalogEntry {
  const OcrCatalogEntry({required this.model, this.download});

  final OcrModel model;
  final ModelDownload? download;

  bool get isInstalled => download?.isReady ?? false;
  ModelDownloadStatus get status =>
      download?.status ?? ModelDownloadStatus.notDownloaded;
}

enum OcrDownloadOutcome { installed, cancelled }

/// What the OCR package's files on disk actually amount to.
///
/// [OcrModelManager.isInstalled] answers only yes/no, which collapses two very
/// different situations into one: nothing was ever downloaded, versus a
/// completed download whose bytes no longer hold up (a truncated file, an
/// interrupted write, a mirror that served the wrong artifact). Both read as
/// "not installed", so the UI offered the same bare "Download" for a model the
/// user had already downloaded — and never said the files were damaged.
///
/// [OcrModelManager.inspect] returns this so the readiness layer can map the
/// damaged case to `ModelReadiness.corrupt` and the honest remedy
/// ("Download again") instead of pretending the model was never there.
enum OcrInstallState {
  /// No file of the package is on disk. A fresh download is the whole fix.
  absent,

  /// Some — but not all — of the package's files are present. Treated as
  /// damaged rather than absent: the leftovers must go before a re-download,
  /// and the user should know the earlier attempt left something behind.
  incomplete,

  /// Every file is present but at least one fails its size or checksum check.
  damaged,

  /// Every file is present and verified.
  installed,
}

/// [OcrInstallState] plus the specific file that made it so, for logs and
/// diagnostics ([detail] is never shown to the user as-is).
class OcrInstallReport {
  const OcrInstallReport(this.state, {this.detail, this.fingerprint});

  final OcrInstallState state;
  final String? detail;

  /// Identifies the exact bytes that were verified, for an
  /// [OcrInstallState.installed] report (null for every other state — there is
  /// no trustworthy install to identify).
  ///
  /// Derived from the per-file digests rather than from the catalog's declared
  /// version and sizes, because those are equal for two DIFFERENT copies of the
  /// same version — a re-published artifact, or a damaged install repaired by
  /// Download-again. That is precisely when the OCR worker (keyed on
  /// [OcrModelFiles.artifactIdentity]) must be told to reload.
  final String? fingerprint;

  bool get isInstalled => state == OcrInstallState.installed;

  /// Whether files are present but untrustworthy — the two states whose remedy
  /// is "discard, then download again" rather than a plain download.
  bool get isDamaged =>
      state == OcrInstallState.damaged || state == OcrInstallState.incomplete;
}

/// A verified package, remembered so the next question is cheap.
///
/// [signature] is what the files looked like when they were verified (name, size
/// and modification time of each). The cached [fingerprint] is reused only while
/// the signature still matches — any install, repair, or tampering rewrites the
/// files and moves it, which forces a real re-hash.
class _VerifiedInstall {
  const _VerifiedInstall({required this.signature, required this.fingerprint});

  final String signature;
  final String fingerprint;
}

/// Computes a file's sha256, as an injectable dependency.
///
/// Injectable for two reasons, both about being able to test the install
/// lifecycle at all: the real package is ~45 MB, so a test that had to produce
/// bytes hashing to the shipped manifest could not exist, and the amount of
/// hashing done for a given sequence of calls is itself a property worth
/// asserting (see [OcrModelManager.inspect]).
typedef OcrFileDigest = Future<String> Function(File file);

/// Streams [file] through sha256 without materializing it: the recognition model
/// alone is 21 MB, and reading it into a list to hash it would double that.
/// Hashing the earlier 139 MB package took 1.4 s on a desktop (design §4.1),
/// so it runs in a background isolate rather than on the UI isolate.
Future<String> ocrSha256OfFile(File file) {
  final path = file.path;
  return Isolate.run(
    () async => (await sha256.bind(File(path).openRead()).first).toString(),
  );
}

/// Moves a directory into place, as an injectable dependency.
///
/// Injectable so activation can be tested for the case that matters — the move
/// FAILING — which on a real filesystem needs a cross-device rename, a revoked
/// permission, or a lock this process cannot arrange for on demand.
typedef OcrDirectoryRename =
    Future<void> Function(Directory from, String toPath);

Future<void> ocrRenameDirectory(Directory from, String toPath) async {
  await from.rename(toPath);
}

/// Recursively deletes a directory, as an injectable dependency.
///
/// Injectable so the call sites where a failed delete must be harmless can be
/// tested for it (a locked handle, a scanner holding the directory open, a
/// permission race): reclaiming the set-aside copy of a REPLACED install,
/// after the new copy has already been committed. Its failure must stay a
/// leftover directory, never a reported failure: the new install is already
/// live and correct.
typedef OcrDirectoryDelete = Future<void> Function(Directory dir);

Future<void> ocrDeleteDirectory(Directory dir) async {
  await dir.delete(recursive: true);
}

/// The bundled layout model's sha256, as tool/model_mirror/sources.json records
/// it for `ocr/picodet-layout`. The generated mirror manifest lists downloads
/// only, so the copy made on first use is checked against this (APP-27 line 4).
const _layoutSha256 =
    '25b1f27ec56aa932a48f30cbd6293c358a156280f4b20b0a973bab210c39f62c';

class OcrModelManager {
  OcrModelManager(
    this._repo, {
    MirrorResolver? resolver,
    Dio? dio,
    OcrFileDigest? digest,
    OcrDirectoryRename? renameDirectory,
    OcrDirectoryDelete? deleteDirectory,
    MirrorHost? pinnedHost,
  }) : _explicitResolver = resolver,
       _selector = MirrorSelector(probe: probeMirror),
       // Not an initializing formal: the field is deliberately mutable (see
       // [usePinnedHost]) while the parameter names only its INITIAL value.
       // ignore: prefer_initializing_formals
       _pinnedHost = pinnedHost,
       _digest = digest ?? ocrSha256OfFile,
       _renameDirectory = renameDirectory ?? ocrRenameDirectory,
       _deleteDirectory = deleteDirectory ?? ocrDeleteDirectory,
       _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 60),
               receiveTimeout: const Duration(minutes: 2),
             ),
           );

  static const _root = 'ocr_models';
  final ProviderRepo _repo;

  /// A resolver supplied by the caller (tests, and any wiring that wants full
  /// control). When set it is used as-is and [_pinnedHost] is not consulted.
  final MirrorResolver? _explicitResolver;
  final MirrorSelector _selector;
  final OcrFileDigest _digest;
  final OcrDirectoryRename _renameDirectory;
  final OcrDirectoryDelete _deleteDirectory;
  final Dio _dio;

  /// The host the user chose in Settings, or null to measure.
  ///
  /// MUTABLE, and read when a download starts, so a preference change does NOT
  /// require a new manager. This instance owns the cancel tokens of every
  /// in-flight transfer, and replacing it would leave those transfers running
  /// with nothing able to stop them: the user's Cancel would reach a fresh
  /// manager that has never heard of the download, silently doing nothing while
  /// the bytes keep coming and the package installs itself at the end.
  MirrorHost? _pinnedHost;

  /// Applies a newly chosen download host to this (long-lived) manager.
  void usePinnedHost(MirrorHost? host) => _pinnedHost = host;

  /// The resolver for one download, built against the CURRENT host preference.
  MirrorResolver get _resolver =>
      _explicitResolver ??
      MirrorResolver(selector: _selector, pinnedHost: _pinnedHost);
  final Map<String, CancelToken> _active = {};
  final Set<String> _cancelled = {};
  final Map<String, int> _operations = {};
  bool _retired = false;
  final Set<String> _runningDownloads = {};
  final Set<Future<void>> _pending = {};

  Future<T> _track<T>(Future<T> work) {
    final settled = work.then<void>((_) {}, onError: (_) {});
    _pending.add(settled);
    unawaited(settled.whenComplete(() => _pending.remove(settled)));
    return work;
  }

  /// Includes preparation and bundled-file installation, which have no token.
  /// No old manager may start another install after the wipe barrier closes.
  Future<void> retireDownloads() async {
    _retired = true;
    for (final id in {..._runningDownloads, ..._active.keys}) {
      cancel(id);
    }
    while (_pending.isNotEmpty) {
      await Future.wait(_pending.toList());
    }
  }

  /// The last verified package per model id, keyed by what its files looked like
  /// at the time. Purely a cache: every miss re-hashes.
  final Map<String, _VerifiedInstall> _verified = {};
  final _fileDigests = <String, (int, DateTime, String)>{};

  /// The bundled layout model's digest, kept while its copy stats the same.
  /// Always its real sha256: [_digest] stands in for the downloaded package,
  /// while the bundle's bytes are at hand wherever the app runs.
  Future<String> _cachedDigest(File file) async {
    final stat = await file.stat();
    final cached = _fileDigests[file.path];
    if (cached != null &&
        cached.$1 == stat.size &&
        cached.$2 == stat.modified) {
      return cached.$3;
    }
    final digest = await ocrSha256OfFile(file);
    _fileDigests[file.path] = (stat.size, stat.modified, digest);
    return digest;
  }

  /// The check of the layout model's copy while it runs, shared: readiness and
  /// a recognition resolve at the same time, and one must not delete a copy
  /// the other is still writing.
  Future<bool>? _layoutCheck;

  /// Copies the bundled layout model into place on first use and checks the
  /// copy against [_layoutSha256]. A copy cut short (a kill or a full disk
  /// during its write) would fail every OCR start, so it is copied again
  /// (APP-27 line 4).
  Future<bool> _checkLayout(File layout) => _layoutCheck ??= () async {
    try {
      for (var copy = 0; copy < 2; copy++) {
        if (!await layout.exists()) {
          final data = await rootBundle.load('assets/ocr/layout_cdla.onnx');
          await layout.parent.create(recursive: true);
          await layout.writeAsBytes(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
            flush: true,
          );
        }
        if (await _cachedDigest(layout) == _layoutSha256) return true;
        await layout.delete();
      }
      return false;
    } finally {
      _layoutCheck = null;
    }
  }();

  int _nextOperation = 0;

  Future<Directory> _modelDir(OcrModel model) async {
    final base = await getApplicationSupportDirectory();
    return Directory(p.join(base.path, _root, model.id));
  }

  Future<bool> isInstalled(OcrModel model) async =>
      (await inspect(model)).isInstalled;

  /// Classifies [model]'s files on disk: absent, incomplete, damaged, or
  /// installed (see [OcrInstallState]).
  ///
  /// Runs the same checks [isInstalled] always did — every declared file must
  /// exist, match its declared byte size, and hash to the manifest's sha256 —
  /// but REPORTS which check failed instead of collapsing everything to false.
  /// The distinction is the point: a package with nothing on disk needs a
  /// download, whereas one with a wrong-sized file needs the bad copy discarded
  /// and told to the user, and those were previously indistinguishable.
  ///
  /// Checks size before hash deliberately: a truncated file is the common
  /// failure and costs a stat, whereas hashing ~45 MB costs real time.
  ///
  /// A package that verified before is not re-hashed while its files still stat
  /// identically (see [_VerifiedInstall]). This is not an optimization detail:
  /// ONE completed download invalidates the catalog provider and the typed
  /// readiness provider, `resolve()` asks again on top of that, and each ask
  /// otherwise streamed ~45 MB through sha256 to reproduce an answer that could
  /// not have changed. The stat signature is the trust boundary — the moment any
  /// file's size or modification time moves, the digests are recomputed.
  Future<OcrInstallReport> inspect(OcrModel model) {
    if (_retired) return Future.value(OcrInstallReport(OcrInstallState.absent));
    return _track(_inspect(model));
  }

  Future<OcrInstallReport> _inspect(OcrModel model) async {
    final dir = await _modelDir(model);
    final manifest = kMirroredArtifacts[model.id];
    var present = 0;
    String? firstFailure;
    final signature = StringBuffer();
    final digests = <String>[];

    for (final spec in model.files) {
      final file = File(p.join(dir.path, spec.name));
      if (!await file.exists()) {
        firstFailure ??= '${spec.name} missing';
        continue;
      }
      present++;
      final stat = await file.stat();
      if (stat.size != spec.sizeBytes) {
        _verified.remove(model.id);
        return OcrInstallReport(
          OcrInstallState.damaged,
          detail: '${spec.name} wrong size',
        );
      }
      signature.write(
        '${spec.name}:${stat.size}:'
        '${stat.modified.microsecondsSinceEpoch};',
      );
      digests.add('');
    }

    if (firstFailure != null) {
      _verified.remove(model.id);
      // Nothing on disk is "never downloaded"; a partial set is a previous
      // attempt that left debris, which the user must be allowed to clear.
      return present == 0
          ? OcrInstallReport(OcrInstallState.absent, detail: firstFailure)
          : OcrInstallReport(OcrInstallState.incomplete, detail: firstFailure);
    }

    // Every file is present and the right size. Reuse the previous verdict only
    // if the files are the same ones it was reached about.
    final cached = _verified[model.id];
    if (cached != null && cached.signature == signature.toString()) {
      return OcrInstallReport(
        OcrInstallState.installed,
        fingerprint: cached.fingerprint,
      );
    }

    final persisted = await _repo.getMeta('ocr.verified.${model.id}');
    if (persisted != null) {
      try {
        final saved = jsonDecode(persisted);
        if (saved is Map &&
            saved['signature'] == signature.toString() &&
            saved['version'] == model.version &&
            saved['fingerprint'] is String) {
          final fingerprint = saved['fingerprint'] as String;
          _verified[model.id] = _VerifiedInstall(
            signature: signature.toString(),
            fingerprint: fingerprint,
          );
          return OcrInstallReport(
            OcrInstallState.installed,
            fingerprint: fingerprint,
          );
        }
      } on FormatException {
        // Recompute an invalid persisted cache rather than trusting it.
      }
    }

    for (var i = 0; i < model.files.length; i++) {
      final spec = model.files[i];
      final file = File(p.join(dir.path, spec.name));
      final digest = await _digest(file);
      final expected = manifest?.files
          .where((entry) => entry.relPath == spec.name)
          .firstOrNull;
      if (expected != null && digest != expected.sha256) {
        _verified.remove(model.id);
        return OcrInstallReport(
          OcrInstallState.damaged,
          detail: '${spec.name} checksum mismatch',
        );
      }
      digests[i] = '${spec.name}:$digest';
    }

    final fingerprint = '${model.version}|${digests.join('|')}';
    _verified[model.id] = _VerifiedInstall(
      signature: signature.toString(),
      fingerprint: fingerprint,
    );
    await _repo.setMeta(
      'ocr.verified.${model.id}',
      jsonEncode({
        'signature': signature.toString(),
        'version': model.version,
        'fingerprint': fingerprint,
      }),
    );
    return OcrInstallReport(
      OcrInstallState.installed,
      fingerprint: fingerprint,
    );
  }

  Future<List<OcrCatalogEntry>> catalog() {
    if (_retired) return Future.value(const []);
    return _track(_catalog());
  }

  Future<List<OcrCatalogEntry>> _catalog() async {
    final downloads = {
      for (final row in await _repo.allDownloads()) row.modelId: row,
    };
    for (final model in OcrModelCatalog.all) {
      final installed = await isInstalled(model);
      if (!installed && (downloads[model.id]?.isReady ?? false)) {
        await _repo.deleteDownload(model.id);
        downloads.remove(model.id);
      } else if (installed && !(downloads[model.id]?.isReady ?? false)) {
        await _repo.upsertDownload(
          ModelDownload(
            modelId: model.id,
            downloadUrl: '',
            archiveFormat: 'files',
            extractSubpath: p.join(_root, model.id),
            status: ModelDownloadStatus.ready,
            totalBytes: model.sizeBytes,
            downloadedBytes: model.sizeBytes,
            version: model.version,
            updatedAt: DateTime.now().millisecondsSinceEpoch,
          ),
        );
        downloads[model.id] = (await _repo.downloadFor(model.id))!;
      }
    }
    return [
      for (final model in OcrModelCatalog.all)
        OcrCatalogEntry(model: model, download: downloads[model.id]),
    ];
  }

  /// The installed model's file paths + dict, or null when the package is not
  /// trustworthy (see [inspect]) or the bundled layout model doesn't check out.
  ///
  /// [OcrModelFiles.artifactIdentity] carries the digest-derived fingerprint of
  /// the copy that was just verified, plus the layout model's, so the OCR worker
  /// reloads whenever the bytes underneath it change — including a replacement
  /// that reuses the same catalog version, which every path-, size- or
  /// version-based key reports as unchanged.
  Future<OcrModelFiles?> resolve() {
    if (_retired) return Future.value();
    return _track(_resolve());
  }

  Future<OcrModelFiles?> _resolve() async {
    final model = OcrModelCatalog.ppOcrV6;
    final report = await inspect(model);
    if (!report.isInstalled) return null;
    final dir = await _modelDir(model);
    final dict = await File(p.join(dir.path, 'ppocrv6_dict.txt')).readAsLines();
    final koreanDict = await File(
      p.join(dir.path, 'korean_dict.txt'),
    ).readAsLines();
    final base = await getApplicationSupportDirectory();
    final layout = File(p.join(base.path, _root, 'layout_cdla.onnx'));
    if (!await _checkLayout(layout)) return null;
    return OcrModelFiles(
      detPath: p.join(dir.path, 'ppocrv6_det.onnx'),
      recPath: p.join(dir.path, 'ppocrv6_rec.onnx'),
      dict: dict,
      koreanRecPath: p.join(dir.path, 'korean_rec.onnx'),
      koreanDict: koreanDict,
      layoutPath: await layout.exists() ? layout.path : null,
      artifactIdentity: '${report.fingerprint ?? model.version}|$_layoutSha256',
    );
  }

  /// [beforeTransfer] runs before each file's bytes are requested (see
  /// [resumableDownload]).
  Future<OcrDownloadOutcome> download(
    OcrModel model, {
    void Function(DownloadProgress progress)? onProgress,
    void Function()? beforeTransfer,
  }) {
    if (_retired) return Future.value(OcrDownloadOutcome.cancelled);
    if (!_runningDownloads.add(model.id)) {
      return Future.value(OcrDownloadOutcome.cancelled);
    }
    return _track(
      _runDownload(
        model,
        onProgress: onProgress,
        beforeTransfer: beforeTransfer,
      ).whenComplete(() => _runningDownloads.remove(model.id)),
    );
  }

  Future<OcrDownloadOutcome> _runDownload(
    OcrModel model, {
    void Function(DownloadProgress progress)? onProgress,
    void Function()? beforeTransfer,
  }) async {
    final previousRow = await _repo.downloadFor(model.id);
    if (_cancelled.remove(model.id)) {
      return OcrDownloadOutcome.cancelled;
    }
    final dir = await _modelDir(model);
    final operation = ++_nextOperation;
    _operations[model.id] = operation;
    final staging = Directory('${dir.path}.download.$operation');
    final partialDir = Directory('${dir.path}.partial');
    if (await staging.exists()) await staging.delete(recursive: true);
    final token = CancelToken();
    _active[model.id] = token;
    if (_cancelled.remove(model.id)) {
      _active.remove(model.id);
      _operations.remove(model.id);
      if (await staging.exists()) await staging.delete(recursive: true);
      return OcrDownloadOutcome.cancelled;
    }
    // What an interrupted attempt left in `.partial`, per file: a checked
    // file, else its part's bytes. It runs before the try below, whose
    // finally clears this attempt, so a file gone while read counts as none.
    Future<List<int>> partialBytes() async {
      final bytes = <int>[];
      for (final spec in model.files) {
        final file = File(p.join(partialDir.path, spec.name));
        final part = File('${file.path}.part');
        var retained = 0;
        try {
          retained = await file.exists()
              ? await file.length()
              : await part.exists()
              ? await part.length()
              : 0;
        } on FileSystemException {
          // Gone while it was read.
        }
        bytes.add(retained.clamp(0, spec.sizeBytes));
      }
      return bytes;
    }

    final retainedByFile = await partialBytes();
    final retainedBytes = retainedByFile.fold<int>(0, (sum, b) => sum + b);
    final recordedBytes = previousRow?.downloadedBytes ?? 0;
    var completed = 0;
    var row = ModelDownload(
      modelId: model.id,
      downloadUrl: '',
      archiveFormat: 'files',
      status: ModelDownloadStatus.downloading,
      downloadedBytes: recordedBytes > retainedBytes
          ? recordedBytes
          : retainedBytes,
      totalBytes: model.sizeBytes,
      version: model.version,
    );
    await _repo.upsertDownload(row);
    // Set by a file's first event: from then on progress and the row count
    // the bytes on disk, not the previous attempt's record (REG-303 line 16).
    var started = false;
    var lastSavedPercent = -1;
    try {
      for (final (index, spec) in model.files.indexed) {
        // Later files' parts stay on disk while this one downloads.
        final laterBytes = retainedByFile
            .skip(index + 1)
            .fold<int>(0, (sum, b) => sum + b);
        final resolved = await _resolver.resolveFile(
          catalogId: model.id,
          relPath: spec.name,
        );
        if (token.isCancelled) throw token.cancelError!;
        final retained = File(p.join(partialDir.path, spec.name));
        await resumableDownload(
          dio: _dio,
          resolved: resolved,
          destPath: retained.path,
          token: token,
          digest: _digest,
          beforeTransfer: beforeTransfer,
          onVerifying: () {
            started = true;
            onProgress?.call(
              const DownloadProgress(phase: DownloadPhase.verifying),
            );
          },
          onReceiveProgress: (received, _) {
            started = true;
            // A part thrown away (a failed check, a host ignoring Range)
            // shows as gone, not as the old count.
            final total = (completed + received + laterBytes).clamp(
              0,
              model.sizeBytes,
            );
            onProgress?.call(
              DownloadProgress(
                phase: DownloadPhase.downloading,
                fraction: total / model.sizeBytes,
                receivedBytes: total,
                totalBytes: model.sizeBytes,
              ),
            );
            row = row.copyWith(downloadedBytes: total);
            // Saved every 2%, as a speech download's row is, so after a quit
            // or a kill Resume's Stop still knows what it would discard
            // (APP-25). The final state is written below.
            final percent = total * 100 ~/ model.sizeBytes;
            if (percent >= lastSavedPercent + 2 || percent < lastSavedPercent) {
              lastSavedPercent = percent;
              unawaited(_track(_repo.upsertDownload(row)));
            }
          },
        );
        if (await retained.length() != spec.sizeBytes) {
          throw StateError('Unexpected size for ${spec.name}');
        }
        completed += spec.sizeBytes;
      }
      await partialDir.rename(staging.path);
      onProgress?.call(const DownloadProgress(phase: DownloadPhase.installing));
      // Read fresh each call: a Cancel pressed WHILE activation is under way
      // (renaming the old install aside, or waiting on a slow/network volume)
      // must still land, right up until the point the new copy is
      // irrevocably committed — see [_activate].
      bool cancelledNow() =>
          _retired ||
          _cancelled.contains(model.id) ||
          _operations[model.id] != operation;
      if (cancelledNow()) {
        if (await staging.exists()) await staging.rename(partialDir.path);
        if (previousRow == null) {
          await _repo.upsertDownload(
            row.copyWith(status: ModelDownloadStatus.failed),
          );
        } else {
          await _repo.upsertDownload(previousRow);
        }
        return OcrDownloadOutcome.cancelled;
      }
      final committed = await _activate(
        model,
        staging: staging,
        dir: dir,
        isCancelled: cancelledNow,
      );
      if (!committed) {
        if (await staging.exists()) await staging.rename(partialDir.path);
        if (previousRow == null) {
          await _repo.upsertDownload(
            row.copyWith(status: ModelDownloadStatus.failed),
          );
        } else {
          await _repo.upsertDownload(previousRow);
        }
        return OcrDownloadOutcome.cancelled;
      }
      // The package on disk is now a different copy, so any verified verdict
      // about the previous one is void — the stat signature would catch it, but
      // this states the invalidation at the point of the mutation.
      _verified.remove(model.id);
      row = row.copyWith(
        status: ModelDownloadStatus.ready,
        extractSubpath: () => p.join(_root, model.id),
        downloadedBytes: model.sizeBytes,
      );
      await _repo.upsertDownload(row);
      return OcrDownloadOutcome.installed;
    } catch (error) {
      if (await staging.exists()) {
        if (_cancelled.contains(model.id) || token.isCancelled) {
          await staging.rename(partialDir.path);
        } else {
          await staging.delete(recursive: true);
        }
      }
      if (_operations[model.id] == operation) {
        // The row says what `.partial` still holds: a part a failed check
        // threw away no longer counts.
        final left = started
            ? (await partialBytes()).fold<int>(0, (sum, b) => sum + b)
            : null;
        await _repo.upsertDownload(
          row.copyWith(
            status: ModelDownloadStatus.failed,
            downloadedBytes: left,
          ),
        );
      }
      if (_cancelled.contains(model.id) ||
          (error is DioException && CancelToken.isCancel(error))) {
        return OcrDownloadOutcome.cancelled;
      }
      rethrow;
    } finally {
      if (_operations[model.id] == operation) {
        _active.remove(model.id);
        _cancelled.remove(model.id);
        _operations.remove(model.id);
      }
    }
  }

  /// Puts the verified [staging] copy into place at [dir], REPLACING whatever is
  /// installed rather than removing it first.
  ///
  /// The previous install is set aside (a rename, so no bytes move) and only
  /// discarded once the new copy is committed. If the commit fails — a
  /// cross-device rename, a revoked permission, a directory held open by another
  /// process — the old copy is put back, so a failed re-download leaves the user
  /// with the working model they already had instead of nothing at all. The
  /// deleting-then-moving order had no such window to recover from: by the time
  /// the move was attempted, the only good copy was already gone.
  ///
  /// Ordinary case, with nothing installed, is a single rename.
  ///
  /// [isCancelled] is polled right before the COMMIT rename — the last point a
  /// user Cancel can still be honoured. Once that rename starts, the new copy
  /// is irrevocably becoming the install and a Cancel arriving after it can no
  /// longer mean anything: undoing it would throw away a package that just
  /// finished downloading and verifying, to hand the user back to "missing"
  /// for no benefit. Returns false when the cancel won that race (the previous
  /// install, if any, is restored/left in place); true once the new copy is
  /// committed.
  Future<bool> _activate(
    OcrModel model, {
    required Directory staging,
    required Directory dir,
    required bool Function() isCancelled,
  }) async {
    if (!await dir.exists()) {
      if (isCancelled()) return false;
      await _renameDirectory(staging, dir.path);
      await _reclaimSetAsides(dir);
      return true;
    }
    final setAside = Directory('${dir.path}.replaced.$_nextOperation');
    if (await setAside.exists()) await setAside.delete(recursive: true);
    await _renameDirectory(dir, setAside.path);
    if (isCancelled()) {
      // The old install is already set aside; put it straight back rather
      // than committing a package the user just asked to abort.
      try {
        await _renameDirectory(setAside, dir.path);
      } catch (_) {
        /* the set-aside copy stays on disk rather than being lost */
      }
      return false;
    }
    try {
      await _renameDirectory(staging, dir.path);
    } catch (_) {
      // Restore the install we set aside. Best-effort by necessity: if putting
      // it back also fails there is nothing further this layer can do, and the
      // original error is the one worth reporting.
      try {
        if (!await dir.exists()) await _renameDirectory(setAside, dir.path);
      } catch (_) {
        /* the set-aside copy stays on disk rather than being lost */
      }
      rethrow;
    }
    // Committed: the caller must be told success regardless of what happens
    // next. The old copy is now dead weight (~45 MB of it) and reclaiming it
    // is pure housekeeping — a locked handle, a slow/foreign filesystem, or a
    // scanner holding the directory open must NOT turn a successful activation
    // into a reported failure (which would then delete the DB row and the
    // brand-new install `catalog()` just wrote, over a stray directory that
    // costs nothing but disk space).
    await _reclaimSetAsides(dir);
    return true;
  }

  /// Deletes every `<id>.replaced.<n>` copy beside [dir] once a new install
  /// is committed there: the one this activation set aside, and any an
  /// earlier one left, whose delete failed or whose second rename a quit
  /// cut off (SET-49 line 5). Their numbers are per run, so looking only for
  /// this activation's left them on disk until Delete. Best-effort: a copy
  /// that can't go now (a locked handle, a scanner) goes with the next
  /// download, or with Delete.
  Future<void> _reclaimSetAsides(Directory dir) async {
    final prefix = '${p.basename(dir.path)}.replaced.';
    try {
      await for (final entry in dir.parent.list(followLinks: false)) {
        final name = p.basename(entry.path);
        if (entry is! Directory ||
            !name.startsWith(prefix) ||
            int.tryParse(name.substring(prefix.length)) == null) {
          continue;
        }
        try {
          await _deleteDirectory(entry);
        } catch (_) {
          /* reclaimed with the next download, or with Delete */
        }
      }
    } catch (_) {
      /* the folder can't be listed: nothing is reclaimed this time */
    }
  }

  /// Cancels an in-flight download, one still preparing included. With
  /// nothing running there is nothing to cancel, and a kept cancel would end
  /// the next download before it starts, as Delete, Discard and Stop's
  /// discard cancel first (REG-299; the speech manager's REG-72).
  void cancel(String modelId) {
    if (!_runningDownloads.contains(modelId) && !_active.containsKey(modelId)) {
      return;
    }
    _cancelled.add(modelId);
    _active.remove(modelId)?.cancel('cancelled by user');
  }

  /// Whether a transfer for [modelId] is in flight on THIS manager — the only
  /// instance able to cancel it.
  bool isDownloading(String modelId) => _active.containsKey(modelId);

  /// The host downloads are currently pinned to, or null when Buddy measures.
  @visibleForTesting
  MirrorHost? get debugPinnedHost => _resolver.pinnedHost;

  @visibleForTesting
  bool debugIsDownloading(String modelId) => isDownloading(modelId);

  /// Registers a cancel token as though a transfer were running, so the cancel
  /// path can be exercised without a network.
  @visibleForTesting
  void debugTrackDownload(String modelId) => _active[modelId] = CancelToken();

  void detachForDeletion(OcrModel model) {
    cancel(model.id);
    onModelRemoved?.call();
  }

  Future<void> delete(OcrModel model) async {
    detachForDeletion(model);
    await deleteFiles(model);
  }

  Future<void> deleteFiles(OcrModel model) async {
    // Dropped first: a verified verdict must never outlive the files it was
    // reached about, even if one of the deletes below fails.
    _verified.remove(model.id);
    final dir = await _modelDir(model);
    if (await dir.exists()) await dir.delete(recursive: true);
    final partialDir = Directory('${dir.path}.partial');
    if (await partialDir.exists()) await partialDir.delete(recursive: true);
    // A first download stopped before its first file has made no folder, and
    // its row must still go.
    if (await dir.parent.exists()) {
      for (final entry in dir.parent.listSync()) {
        if (entry is Directory &&
            (p.basename(entry.path).startsWith('${model.id}.download.') ||
                p.basename(entry.path).startsWith('${model.id}.replaced.'))) {
          await entry.delete(recursive: true);
        }
      }
    }
    await _repo.deleteDownload(model.id);
  }

  void Function()? onModelRemoved;
}

/// The app's ONE OCR model manager.
///
/// Deliberately NOT rebuilt when the download-host preference changes. The
/// manager owns the cancel token of every in-flight transfer, so a replacement
/// would strand them: the user's Cancel would be handed a fresh instance that
/// has never heard of the download, quietly stopping nothing while the transfer
/// runs to completion and installs a package the user asked to abort. A new host
/// only has to apply to the NEXT download, which [OcrModelManager.usePinnedHost]
/// delivers to the existing instance.
final ocrModelManagerProvider = Provider<OcrModelManager>((ref) {
  final manager = OcrModelManager(
    ref.watch(providerRepoProvider),
    pinnedHost: ref.read(modelHostProvider).host,
  );
  ref.listen<ModelHostPreference>(
    modelHostProvider,
    (_, next) => manager.usePinnedHost(next.host),
  );
  ref.onDispose(() => unawaited(manager.retireDownloads()));
  return manager;
});

final ocrCatalogProvider = FutureProvider<List<OcrCatalogEntry>>((ref) async {
  return ref.watch(ocrModelManagerProvider).catalog();
});
