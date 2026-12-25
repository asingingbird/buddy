/// The canonical, typed readiness contract for a LOCAL model — one vocabulary
/// every local-model surface (OCR, speech) can be described in,
/// and every UI can render exhaustively.
///
/// Before this existed each subsystem invented its own words for the same
/// facts: OCR said `ready | needsModel | unsupported`, speech said
/// `notDownloaded | downloading | extracting | ready | failed`, and the install
/// pipeline said `downloading | verifying | extracting | installing`. Nothing
/// could be shared, so every screen re-derived "is this usable, what is it
/// doing, and what can the user do about it" by hand — and each derivation was
/// subtly different (one showed a download prompt on an OS that can never run
/// the engine, another held the last download percentage through verification
/// so a finished transfer looked stalled).
///
/// Three types carry the whole contract:
///   - [ModelReadiness] — WHAT state the local model is in.
///   - [DownloadProgress] — HOW FAR along, honestly (see [ModelReadinessState.
///     determinateFraction]: a percentage exists ONLY while bytes are moving).
///   - [ModelRemedy] — WHAT THE USER CAN DO about it, as a value rather than a
///     hardcoded button.
///
/// [ModelReadinessState] binds the three together, and derives the remedy from
/// the state so a screen can never offer "Download" for an OS-unsupported
/// engine or "Re-download" for a model that is merely absent.
library;

import '../../core/byte_size.dart';
import '../../l10n/app_localizations.dart';
import 'download_progress.dart';

export 'download_progress.dart' show DownloadPhase, DownloadProgress;

/// Where a local model stands right now, from the app's point of view.
///
/// Ordered as the lifecycle runs — absent, then the install pipeline's phases in
/// the order they occur, then usable — with the two failure states last. The
/// four in-flight values mirror [DownloadPhase] 1:1 so a manager's progress
/// callback maps onto readiness without inventing a state (see
/// [ModelReadinessState.installing]).
enum ModelReadiness {
  /// The app hasn't finished looking at the model yet (the disk probe is still
  /// running, and it hashes ~45 MB for OCR).
  ///
  /// Its own state rather than a stand-in, because every plausible stand-in
  /// lies: [missing] offers a download for a model that may already be
  /// installed, [ready] enables a feature that may not work, and the install
  /// pipeline's [verifying] claims an install is in flight — which offers a
  /// Cancel with nothing to abort, and draws a progress animation for work the
  /// user never started.
  checking,

  /// Not on disk, and nothing in flight. The user can fix it: download.
  missing,

  /// Bytes are moving. The ONLY state that can carry an honest percentage.
  downloading,

  /// Transfer done; checking sizes/hashes. No measurable fraction.
  verifying,

  /// Unpacking an archive. No measurable fraction.
  extracting,

  /// Files are being moved into their final place / registered. Nearly done,
  /// but not yet usable.
  installing,

  /// On disk, verified, and usable right now.
  ready,

  /// Present on disk but NOT trustworthy — a size or checksum mismatch, or a
  /// half-written install. Distinct from [missing] because the remedy differs:
  /// the bad copy must be discarded before re-downloading, and the user
  /// deserves to be told the files were damaged rather than silently re-offered
  /// a download they already completed.
  corrupt,

  /// This host can never run the model (e.g. the ONNX Runtime the OCR engine
  /// links against cannot load on this macOS — see `OrtSupport`). NOT
  /// user-fixable by downloading, so the UI must explain instead of prompting.
  unsupported,
}

/// What the user can DO about a [ModelReadiness] — a typed action, so screens
/// render an affordance from a value instead of each guessing which button
/// belongs to which state.
///
/// Deliberately does NOT include "wait": a busy state's remedy is [cancel],
/// which is the only thing the user can actually act on mid-install.
enum ModelRemedy {
  /// Start a fresh download ([ModelReadiness.missing]).
  download,

  /// Discard the damaged copy and download again ([ModelReadiness.corrupt]).
  /// Two steps, one intent — offering a bare "Download" here would re-download
  /// on top of files the app has already refused to trust.
  redownload,

  /// Abort the in-flight install (any busy state).
  cancel,

  /// Nothing to do: it already works ([ModelReadiness.ready]).
  none,

  /// Nothing the user can do HERE — explain the requirement instead
  /// ([ModelReadiness.unsupported]). Screens with a non-local alternative
  /// (the OCR tool's vision engine) can additionally offer that path.
  explainUnsupported,
}

/// A local model's readiness, its live progress (when installing), and the
/// typed remedy — the single value a screen needs to render the whole story.
///
/// Construct through the named constructors rather than the raw fields: they
/// keep the invariants that make progress HONEST, namely that a
/// [DownloadProgress] is attached only to a busy state, and that
/// [determinateFraction] surfaces a percentage only while bytes are moving.
class ModelReadinessState {
  const ModelReadinessState._(this.readiness, {this.progress, this.detail});

  /// Not downloaded, nothing in flight.
  const ModelReadinessState.missing() : this._(ModelReadiness.missing);

  /// Still determining what's on disk. Renders as a neutral, non-actionable
  /// state — see [ModelReadiness.checking] for why it isn't one of the others.
  const ModelReadinessState.checking() : this._(ModelReadiness.checking);

  /// Usable right now.
  const ModelReadinessState.ready() : this._(ModelReadiness.ready);

  /// Present but untrustworthy. [detail] names WHAT failed (e.g.
  /// `'ppocrv6_rec.onnx'`) for logs and diagnostics — never shown raw to the
  /// user, who gets a localized sentence via [message].
  const ModelReadinessState.corrupt({String? detail})
    : this._(ModelReadiness.corrupt, detail: detail);

  /// This host can't run it at all.
  const ModelReadinessState.unsupported({String? detail})
    : this._(ModelReadiness.unsupported, detail: detail);

  /// An in-flight install, described by the manager's own [DownloadProgress].
  ///
  /// The phase→readiness mapping lives HERE, once, so no screen has to decide
  /// what `DownloadPhase.verifying` means for readiness — and a new phase
  /// cannot silently fall through to "downloading" and resurrect a stale
  /// percentage.
  factory ModelReadinessState.installing(DownloadProgress progress) =>
      ModelReadinessState._(
        readinessForPhase(progress.phase),
        progress: progress,
      );

  /// The readiness a given install [phase] represents. Exhaustive by
  /// construction, and the ONLY place the two enums are related.
  static ModelReadiness readinessForPhase(DownloadPhase phase) =>
      switch (phase) {
        DownloadPhase.downloading => ModelReadiness.downloading,
        DownloadPhase.verifying => ModelReadiness.verifying,
        DownloadPhase.extracting => ModelReadiness.extracting,
        DownloadPhase.installing => ModelReadiness.installing,
      };

  /// An install that has been started but has not reported a phase yet.
  ///
  /// Deliberately [ModelReadiness.downloading] with NO progress rather than a
  /// separate "preparing" state: the user has asked for the download and it is
  /// starting, so the state is honest — and because [progress] is null,
  /// [determinateFraction] is null too, which is exactly what "we don't know
  /// how far along yet" should render as (an indeterminate spinner).
  const ModelReadinessState.preparing() : this._(ModelReadiness.downloading);

  final ModelReadiness readiness;

  /// Live progress, present ONLY while installing (null in every settled
  /// state). Its [DownloadProgress.fraction] is the manager's raw claim; read
  /// [determinateFraction] instead when driving a progress bar.
  final DownloadProgress? progress;

  /// Non-localized technical context (a failing file name, an OS version) for
  /// logs and diagnostics exports. Never rendered to the user as-is.
  final String? detail;

  /// Whether the model can be used right now.
  bool get isReady => readiness == ModelReadiness.ready;

  /// Whether an install is in flight (any of the four pipeline states).
  ///
  /// [ModelReadiness.checking] is deliberately NOT busy: nothing is installing,
  /// so a caller that draws a progress affordance for busy states must not draw
  /// one for work the user never started.
  bool get isBusy => switch (readiness) {
    ModelReadiness.downloading ||
    ModelReadiness.verifying ||
    ModelReadiness.extracting ||
    ModelReadiness.installing => true,
    ModelReadiness.checking ||
    ModelReadiness.missing ||
    ModelReadiness.ready ||
    ModelReadiness.corrupt ||
    ModelReadiness.unsupported => false,
  };

  /// Whether the model is unusable AND the user cannot fix it here.
  bool get isBlocked => readiness == ModelReadiness.unsupported;

  /// The 0..1 fraction a progress bar may show — and null whenever a number
  /// would be a lie.
  ///
  /// This is the honest-progress rule, in one place:
  ///   - Only [ModelReadiness.downloading] has a measurable denominator (bytes
  ///     received / total). Verifying, extracting and installing do not: they
  ///     are opaque passes over data whose duration nothing here can predict.
  ///   - Holding the last download fraction through those phases is worse than
  ///     showing nothing — a bar frozen at 100% reads as a stalled transfer,
  ///     and one frozen at 87% reads as a transfer that died mid-flight.
  ///   - A fraction outside (0, 1] is rejected too: a manager that hasn't
  ///     learned the total size yet reports 0 or a nonsense ratio, and 0%
  ///     renders identically to "stuck at the start".
  ///
  /// Callers pass this straight to a `LinearProgressIndicator`/
  /// `CircularProgressIndicator` `value`, where null already means
  /// indeterminate — so the honest answer is also the ergonomic one.
  double? get determinateFraction {
    if (readiness != ModelReadiness.downloading) return null;
    final fraction = progress?.fraction;
    if (fraction == null || !fraction.isFinite) return null;
    if (fraction <= 0 || fraction > 1) return null;
    return fraction;
  }

  /// [determinateFraction] as a whole-number percent, or null when
  /// indeterminate. Never rounds up to 100 while bytes are still moving — a
  /// "100%" that is still downloading is the same lie as a frozen bar.
  int? get determinatePercent {
    final fraction = determinateFraction;
    if (fraction == null) return null;
    final percent = (fraction * 100).round();
    return percent >= 100 ? 99 : percent;
  }

  /// What the user can do about this state. Derived, never stored, so a state
  /// and its affordance cannot drift apart.
  ModelRemedy get remedy => switch (readiness) {
    ModelReadiness.missing => ModelRemedy.download,
    ModelReadiness.corrupt => ModelRemedy.redownload,
    ModelReadiness.downloading ||
    ModelReadiness.verifying ||
    ModelReadiness.extracting ||
    ModelReadiness.installing => ModelRemedy.cancel,
    // Nothing to act on yet: offering Cancel would abort a download that does
    // not exist, and offering Download would pre-empt an answer we're about to
    // have.
    ModelReadiness.checking || ModelReadiness.ready => ModelRemedy.none,
    ModelReadiness.unsupported => ModelRemedy.explainUnsupported,
  };

  @override
  String toString() =>
      'ModelReadinessState(${readiness.name}'
      '${determinatePercent != null ? ' $determinatePercent%' : ''}'
      '${detail != null ? ' detail=$detail' : ''})';
}

/// The localized status line for [state] — what the model is doing right now.
///
/// Bytes are named only when both counts are known, and the percentage only
/// when [ModelReadinessState.determinatePercent] allows it, so the sentence
/// never claims precision the state doesn't have. Every [ModelReadiness] is
/// matched exhaustively: a new state is a compile error here rather than a
/// silent blank label in the UI.
String modelReadinessMessage(
  AppLocalizations l10n,
  ModelReadinessState state, {
  required String displayName,
}) => switch (state.readiness) {
  ModelReadiness.checking => l10n.modelReadinessChecking(displayName),
  ModelReadiness.missing => l10n.modelReadinessMissing(displayName),
  ModelReadiness.downloading => _downloadingMessage(l10n, state),
  ModelReadiness.verifying => l10n.modelDownloadVerifying,
  ModelReadiness.extracting => l10n.modelDownloadExtracting,
  ModelReadiness.installing => l10n.modelDownloadInstalling,
  ModelReadiness.ready => l10n.modelStatusInstalled,
  ModelReadiness.corrupt => l10n.modelReadinessDamaged(displayName),
  ModelReadiness.unsupported => l10n.modelReadinessUnsupported(displayName),
};

/// "Downloading… 42 MB / 138 MB (30%)" when both are known, "Downloading…
/// (30%)" when only the fraction is, and a bare "Downloading…" otherwise.
String _downloadingMessage(AppLocalizations l10n, ModelReadinessState state) {
  final percent = state.determinatePercent;
  final got = _size(state.progress?.receivedBytes);
  final total = _size(state.progress?.totalBytes);
  if (got != null && total != null) {
    final sized = l10n.modelDownloadProgress(got, total);
    return percent == null ? sized : l10n.modelReadinessPercent(sized, percent);
  }
  if (percent == null) return l10n.modelDownloadActive;
  return l10n.modelReadinessPercent(l10n.modelDownloadActive, percent);
}

/// A size as the model pages write it (owner, 2026-11-25, XC-70.7 A).
String? _size(int? bytes) =>
    bytes == null ? null : formatByteSize(bytes, style: ByteSizeStyle.model);

// ===================== Compatibility adapters =====================
//
// Speech models keep their own state type for now (their screens carry
// resume/partial-byte affordances this contract doesn't model yet, and
// migrating them would touch flows unrelated to this change). This adapter lets
// that subsystem be DESCRIBED in the canonical vocabulary without being
// rewritten — so a shared surface (a diagnostics export, a future unified model
// list) can already speak one language, and the eventual migration has a tested
// mapping to lean on rather than a fresh guess.

/// The canonical readiness for a legacy `ModelDownloadStatus`-style row, given
/// what the manager knows.
///
/// Takes the facts rather than the row type, so this file stays free of the
/// speech domain:
///   - [installedOnDisk] — the manager's own file check. It OUTRANKS a stale
///     `ready` row, which is the bug this ordering prevents: a row can say
///     ready after the user deleted the files by hand.
///   - [statusName] — the row's `status` name (`notDownloaded`, `downloading`,
///     `extracting`, `ready`, `failed`).
///   - [progress] — the coordinator's live progress, when in flight.
///   - [supported] — false when the host can't run the model at all; checked
///     first, since no amount of downloading helps.
///
/// A `failed` row maps to [ModelReadiness.corrupt] only when files are present
/// (something half-written is on disk); with nothing on disk it is plain
/// [ModelReadiness.missing], because "download" — not "discard and
/// re-download" — is the honest next step.
ModelReadinessState modelReadinessFromLegacyStatus({
  required String? statusName,
  required bool installedOnDisk,
  bool filesPresent = false,
  bool supported = true,
  DownloadProgress? progress,
}) {
  if (!supported) return const ModelReadinessState.unsupported();
  if (installedOnDisk) return const ModelReadinessState.ready();
  if (progress != null) return ModelReadinessState.installing(progress);
  return switch (statusName) {
    'downloading' => const ModelReadinessState.preparing(),
    'extracting' => ModelReadinessState.installing(
      const DownloadProgress(phase: DownloadPhase.extracting),
    ),
    // A row that claims ready while the file check disagrees is exactly the
    // damaged case: the install completed once and the bytes no longer hold up.
    'ready' => const ModelReadinessState.corrupt(
      detail: 'row ready, files not',
    ),
    'failed' when filesPresent => const ModelReadinessState.corrupt(
      detail: 'failed install left files behind',
    ),
    _ => const ModelReadinessState.missing(),
  };
}
