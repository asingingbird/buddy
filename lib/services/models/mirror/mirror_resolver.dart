import 'dart:io';

import 'package:crypto/crypto.dart';

import 'mirror_manifest.dart';
import 'mirror_selector.dart';
import 'mirror_source.dart';

/// Verified download bytes differ from the published checksum.
class ChecksumMismatch implements Exception {
  const ChecksumMismatch();

  @override
  String toString() => 'Download checksum mismatch';
}

/// A download of another size than the mirror manifest published: a cut
/// body, one too long, or a page of the network's own (a proxy's, a captive
/// portal's) answered with 200. Said as a damaged download, as a
/// [ChecksumMismatch] is (owner, 2026-11-25, SPEECH-50 line 2 A): it read
/// "Something went wrong." as a bare [StateError].
class DownloadSizeMismatch implements Exception {
  const DownloadSizeMismatch(this.detail);

  /// What was received against what was published, for the log; never
  /// shown, as it names a local path.
  final String detail;

  @override
  String toString() => 'Download size mismatch: $detail';
}

/// A model that is not published to Buddy's mirrors.
///
/// Thrown rather than quietly reaching for the original publisher: those
/// repositories can rename, relicense, or delete a file at any time, so a
/// download that "worked" from one is bytes nobody verified. This is a
/// packaging mistake — the model needs uploading — and it should say so.
class ModelNotMirroredException implements Exception {
  const ModelNotMirroredException(this.catalogId, {this.relPath});

  final String catalogId;

  /// Set when a specific file of a multi-file model is missing.
  final String? relPath;

  @override
  String toString() => relPath == null
      ? 'Model "$catalogId" is not available for download yet.'
      : 'Model "$catalogId" is missing "$relPath" and cannot be downloaded.';
}

/// The ordered URLs to try for one file.
class ResolvedDownload {
  const ResolvedDownload({
    required this.urls,
    required this.expectedBytes,
    required this.sha256,
  });

  /// Non-empty, in the order they should be attempted.
  final List<String> urls;

  /// The size recorded when the file was published.
  final int expectedBytes;

  /// The digest recorded when the file was published. Every mirrored file has
  /// one, so a download can always be proven correct before it is installed.
  final String sha256;

  String get primary => urls.first;
}

/// Turns a catalog id into the places its files can be downloaded from.
///
/// The manifest is generated from the tree that was actually uploaded, so a
/// file is only ever offered from a mirror known to hold those exact bytes.
class MirrorResolver {
  const MirrorResolver({this.selector, this.pinnedHost});

  /// Measures hosts and picks the fastest. When null, the manifest's own order
  /// is used.
  final MirrorSelector? selector;

  /// Set when the user has chosen a host in Settings, which overrides
  /// measurement. The other mirror stays available as a fallback, so a pinned
  /// host that is down does not block the download entirely.
  final MirrorHost? pinnedHost;

  /// Resolves a single-file artifact, e.g. a speech model's archive.
  Future<ResolvedDownload> resolveSingle({required String catalogId}) async {
    final artifact = mirroredArtifactFor(catalogId);
    if (artifact == null || artifact.files.length != 1) {
      throw ModelNotMirroredException(catalogId);
    }
    return _resolveFile(artifact.files.single);
  }

  /// Resolves one file of a multi-file artifact, keyed by its path inside the
  /// artifact (e.g. `tokenizer/vocab.json`).
  Future<ResolvedDownload> resolveFile({
    required String catalogId,
    required String relPath,
  }) async {
    final artifact = mirroredArtifactFor(catalogId);
    final matches =
        artifact?.files.where((f) => f.relPath == relPath).toList() ?? const [];
    if (matches.isEmpty) {
      throw ModelNotMirroredException(catalogId, relPath: relPath);
    }
    return _resolveFile(matches.single);
  }

  Future<ResolvedDownload> _resolveFile(MirroredFile file) async {
    final ordered = <String>[];

    // A chosen host goes first, without measuring: the user picked it because
    // they know something a probe cannot, usually that only one site is
    // reachable for them.
    final pinned = pinnedHost;
    if (pinned != null) {
      for (final source in file.sources) {
        if (source.host == pinned) ordered.add(source.url);
      }
    } else {
      final chosen = await selector?.select(file);
      if (chosen != null) ordered.add(chosen.source.url);
    }

    // The rest stay as fallbacks: a pinned or measured host that goes down
    // should not strand a download the other mirror could finish.
    for (final source in file.sources) {
      if (!ordered.contains(source.url)) ordered.add(source.url);
    }

    return ResolvedDownload(
      urls: ordered,
      expectedBytes: file.sizeBytes,
      sha256: file.sha256,
    );
  }
}

/// A short name for the host a URL points at, for logs.
///
/// Which mirror a download actually used is the first thing worth knowing when
/// one is slow or failing, and a full URL buries it.
String mirrorHostLabel(String url) {
  if (url.contains('modelscope.cn')) return 'modelscope.cn';
  if (url.contains('modelscope.ai')) return 'modelscope.ai';
  // A relative or malformed URL parses without a host, which would log an
  // empty string where the answer should be.
  final host = Uri.tryParse(url)?.host ?? '';
  return host.isEmpty ? 'unknown' : host;
}

/// Verifies a downloaded file against what the mirror manifest promised.
///
/// A mirror is only interchangeable if its bytes are identical, so this runs
/// before a `.part` is renamed into place. A file that fails is deleted: a
/// wrong file kept on disk would read as installed forever.
Future<void> verifyDownload({
  required File file,
  required ResolvedDownload resolved,
  Future<String> Function(File file)? digest,
}) async {
  if (!file.existsSync()) {
    throw StateError('${file.path} is missing after download');
  }

  final actualBytes = file.lengthSync();
  if (actualBytes != resolved.expectedBytes) {
    await file.delete();
    throw DownloadSizeMismatch(
      '${file.path} is $actualBytes bytes, expected ${resolved.expectedBytes}',
    );
  }

  final actualDigest = digest == null
      ? (await sha256.bind(file.openRead()).first).toString()
      : await digest(file);
  if (actualDigest.toLowerCase() != resolved.sha256.toLowerCase()) {
    await file.delete();
    throw const ChecksumMismatch();
  }
}
