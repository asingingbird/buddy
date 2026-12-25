import '../llm/llm_enums.dart';

/// Lifecycle of an on-device model's local files. Mirrors the `model_downloads`
/// drift table's `status` column.
enum ModelDownloadStatus {
  notDownloaded,
  downloading,
  extracting,
  ready,
  failed,
}

extension ModelDownloadStatusId on ModelDownloadStatus {
  String get id => name;
  static ModelDownloadStatus fromId(String? id) =>
      ModelDownloadStatus.values.firstWhere(
        (s) => s.name == id,
        orElse: () => ModelDownloadStatus.notDownloaded,
      );
}

/// The download/file state of one on-device model (1:1 with a `local` Model row,
/// keyed by modelId). [extractSubpath] is RELATIVE to the app-support dir —
/// resolve it against the current app-support dir at read time (absolute paths
/// go stale on reinstall/backup restore).
class ModelDownload {
  const ModelDownload({
    required this.modelId,
    required this.downloadUrl,
    this.archiveFormat = 'tar.bz2',
    this.extractSubpath,
    this.status = ModelDownloadStatus.notDownloaded,
    this.downloadedBytes = 0,
    this.totalBytes,
    this.checksum,
    this.version,
    this.errorMessage,
    this.updatedAt = 0,
  });

  final String modelId;
  final String downloadUrl;
  final String archiveFormat;
  final String? extractSubpath;
  final ModelDownloadStatus status;
  final int downloadedBytes;
  final int? totalBytes;
  final String? checksum;
  final String? version;
  final String? errorMessage;
  final int updatedAt;

  bool get isReady => status == ModelDownloadStatus.ready;

  /// Progress in 0..1, or null when total size isn't known yet.
  double? get progress {
    final total = totalBytes;
    if (total == null || total <= 0) return null;
    return (downloadedBytes / total).clamp(0.0, 1.0);
  }

  ModelDownload copyWith({
    String? downloadUrl,
    String? archiveFormat,
    String? Function()? extractSubpath,
    ModelDownloadStatus? status,
    int? downloadedBytes,
    int? Function()? totalBytes,
    String? Function()? checksum,
    String? Function()? version,
    String? Function()? errorMessage,
    int? updatedAt,
  }) => ModelDownload(
    modelId: modelId,
    downloadUrl: downloadUrl ?? this.downloadUrl,
    archiveFormat: archiveFormat ?? this.archiveFormat,
    extractSubpath: extractSubpath != null
        ? extractSubpath()
        : this.extractSubpath,
    status: status ?? this.status,
    downloadedBytes: downloadedBytes ?? this.downloadedBytes,
    totalBytes: totalBytes != null ? totalBytes() : this.totalBytes,
    checksum: checksum != null ? checksum() : this.checksum,
    version: version != null ? version() : this.version,
    errorMessage: errorMessage != null ? errorMessage() : this.errorMessage,
    updatedAt: updatedAt ?? this.updatedAt,
  );
}

/// One file in a multi-file model download ([SpeechModel.files]). [relPath] is
/// the path (with optional subdirs, e.g. `tokenizer/vocab.json`) UNDER the
/// model's install dir; [url] is a direct file URL (HF `resolve/main/...` or a
/// ModelScope `api/v1/.../repo?...&FilePath=...` form). [sizeBytes] is used for
/// aggregate progress; [sha256] is an optional per-file integrity check.
class ModelFile {
  const ModelFile({
    required this.relPath,
    required this.url,
    this.sizeBytes = 0,
    this.sha256,
  });

  final String relPath;
  final String url;
  final int sizeBytes;
  final String? sha256;
}

/// A catalog entry for a downloadable on-device model (sherpa STT/TTS, and later
/// other local models). Authored by us in a static catalog so the descriptive
/// copy is curated and accurate rather than scraped. Rendered in the unified
/// Models section (Settings → Providers) with a "view details" peek sheet.
///
/// Two download shapes are supported:
///   - Single archive: set [downloadUrl] (a `.tar.bz2`); extracted in-memory.
///   - Multi-file: set [files] (a manifest); each file is streamed raw into the
///     model dir. Required for large/loose ONNX layouts (Qwen3 ASR/TTS) whose
///     multi-GB `.onnx`/`.onnx.data` files can't be extracted in memory.
class SpeechModel {
  const SpeechModel({
    required this.id,
    required this.kind,
    required this.family,
    required this.displayName,
    required this.summary,
    this.downloadUrl = '',
    required this.sizeBytes,
    this.files,
    this.desktopOnly = false,
    this.checksum,
    this.version,
    this.streaming = false,
    this.strengths = const [],
    this.limitations = const [],
    this.languages = const [],
    this.voices = const [],
    this.notes,
  });

  /// Multi-file download manifest. When non-null/non-empty, the model is
  /// downloaded file-by-file into its own dir (no archive); [downloadUrl] is
  /// then unused. Null/empty → legacy single-archive path via [downloadUrl].
  final List<ModelFile>? files;

  /// True = only offered on desktop (too heavy for phones — e.g. the 1.7B
  /// variants). Filtered out of the catalog/resolver on phone platforms.
  final bool desktopOnly;

  /// Whether this entry uses the multi-file download path.
  bool get isMultiFile => files != null && files!.isNotEmpty;

  /// Stable catalog id (also used as the on-device Model's stable identity).
  final String id;

  /// stt or tts, the supported on-device kinds.
  final ModelKind kind;

  /// Engine family: senseVoice | qwen3 | kokoro.
  final String family;

  /// The model's name, as model pickers and Providers & models show it: the
  /// engine and, where two builds share it, the size ("Qwen3 ASR 1.7B"). What
  /// it is good for belongs in [summary], which is translated.
  final String displayName;

  /// One-line tagline for the card row.
  final String summary;

  final String downloadUrl;
  final int sizeBytes;
  final String? checksum;
  final String? version;

  /// True for live/streaming STT (Zipformer); false for batch (SenseVoice).
  final bool streaming;

  /// Bulleted selling points shown in the details sheet.
  final List<String> strengths;

  /// Honest bulleted caveats shown in the details sheet.
  final List<String> limitations;

  /// Human-readable language coverage for the details sheet.
  final List<String> languages;

  /// Selectable named voices for multi-speaker TTS models, in speaker-id order
  /// (index 0 first). Empty for single-voice models. Each entry is a
  /// human-friendly label (e.g. "Bella (US, female)").
  final List<String> voices;

  /// Free-text (license, extra notes).
  final String? notes;
}
