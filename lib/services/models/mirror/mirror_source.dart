/// A place one model artifact can be downloaded from.
///
/// Buddy publishes every downloadable model to both ModelScope sites, so a
/// model stays installable when one of them is slow, blocked, or has removed
/// the file. There is no upstream fallback: a model missing from both mirrors
/// fails (see [MirrorHost] and `ModelNotMirroredException`).
class MirrorSource {
  const MirrorSource({required this.host, required this.url});

  /// Which host this URL belongs to, for logging and preference caching.
  final MirrorHost host;

  final String url;
}

/// The hosts Buddy can fetch a model from.
///
/// Only Buddy's own mirrors. The original publisher is deliberately not a
/// source: those repositories can rename, relicense, or delete a file at any
/// time, and silently falling back to one means a download can succeed with
/// bytes nobody verified. A model missing from the mirrors is a packaging
/// mistake, and should fail loudly rather than quietly reaching elsewhere.
enum MirrorHost {
  /// ModelScope's domestic site.
  modelScopeCn,

  /// ModelScope's international site.
  modelScopeAi,
}

/// One downloadable file, with every place it can come from.
///
/// [sizeBytes] and [sha256] are what make the mirrors interchangeable: a
/// download may switch hosts mid-flight only because every source is required
/// to serve byte-identical content, and the digest is checked before the file
/// is installed.
class MirroredFile {
  const MirroredFile({
    required this.relPath,
    required this.sizeBytes,
    required this.sha256,
    required this.sources,
  });

  /// Path of this file inside the artifact, e.g. `tokenizer/vocab.json`.
  final String relPath;

  final int sizeBytes;
  final String sha256;

  /// Non-empty, ordered by default preference.
  final List<MirrorSource> sources;
}

/// A mirrored model artifact: the files that make up one catalog entry.
class MirroredArtifact {
  const MirroredArtifact({
    required this.catalogId,
    required this.version,
    required this.files,
  });

  /// The Buddy catalog id this artifact serves, e.g. `sherpa-sensevoice-int8`.
  final String catalogId;

  /// Immutable version segment, e.g. `v1`.
  final String version;

  final List<MirroredFile> files;

  int get totalBytes => files.fold(0, (sum, f) => sum + f.sizeBytes);
}
