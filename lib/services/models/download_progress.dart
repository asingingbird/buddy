/// A phase in a local model install flow.
///
/// The values are ordered as the pipeline runs. Only [downloading] moves a
/// measurable number of bytes; the rest are opaque passes whose duration
/// nothing here can predict — see [DownloadProgress.determinateFraction].
enum DownloadPhase { downloading, verifying, extracting, installing }

/// Live progress of a model install: which [phase], a 0..1 [fraction] (null
/// when indeterminate), and byte counts for the download phase.
class DownloadProgress {
  const DownloadProgress({
    required this.phase,
    this.fraction,
    this.receivedBytes,
    this.totalBytes,
  });

  final DownloadPhase phase;

  /// The manager's RAW fraction claim, as reported. May be present outside the
  /// download phase, zero before a total size is known, or slightly out of
  /// range — read [determinateFraction] when driving a progress indicator.
  final double? fraction;

  final int? receivedBytes;
  final int? totalBytes;

  /// The fraction a progress bar may honestly show, or null when a number would
  /// be a lie.
  ///
  /// A percentage exists only while bytes are moving against a known total:
  /// verifying, extracting and installing have no denominator, and carrying the
  /// last download fraction into them renders as a stalled transfer. A fraction
  /// of 0 (or one outside 0..1) is rejected for the same reason — it is
  /// indistinguishable from "stuck at the start".
  ///
  /// Mirrors `ModelReadinessState.determinateFraction`, which is the canonical
  /// rule; this accessor exists so a call site holding only a
  /// [DownloadProgress] gets the same answer instead of re-deriving it.
  double? get determinateFraction {
    if (phase != DownloadPhase.downloading) return null;
    final value = fraction;
    if (value == null || !value.isFinite) return null;
    if (value <= 0 || value > 1) return null;
    return value;
  }
}
