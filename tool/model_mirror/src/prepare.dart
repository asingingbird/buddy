import 'dart:convert';
import 'dart:io';

import 'archive_member.dart';
import 'fetcher.dart';
import 'hashing.dart';
import 'sources.dart';

/// Where each artifact's license and provenance files live in this repository.
const licensesRoot = 'tool/model_mirror/licenses';

/// The staging folder that keeps the archives files are extracted from. No
/// manifest path is under it, so it is never published.
const archivesDir = 'archives';

/// One staged file, with the digest computed from the bytes on disk.
class StagedFile {
  const StagedFile({
    required this.repoPath,
    required this.bytes,
    required this.sha256,
  });

  /// Path inside the published repository.
  final String repoPath;
  final int bytes;
  final String sha256;

  Map<String, Object?> toJson() => {
    'path': repoPath,
    'bytes': bytes,
    'sha256': sha256,
  };
}

/// The result of staging every artifact: exactly what will be uploaded.
class StagedManifest {
  const StagedManifest({
    required this.repo,
    required this.files,
    this.only = const [],
  });

  final String repo;
  final List<StagedFile> files;

  /// The artifact ids `prepare --only` staged; empty when every artifact was.
  final List<String> only;

  Map<String, Object?> toJson() => {
    'schemaVersion': 1,
    'repo': repo,
    if (only.isNotEmpty) 'only': only,
    'files': [for (final f in files) f.toJson()],
  };

  /// Writes `manifest.json` into [staging] with stable ordering, so repeated
  /// preparation of unchanged sources produces an identical file.
  Future<File> write(Directory staging) async {
    final file = File('${staging.path}/manifest.json');
    await file.parent.create(recursive: true);
    const encoder = JsonEncoder.withIndent('  ');
    await file.writeAsString('${encoder.convert(toJson())}\n');
    return file;
  }
}

/// Stages every artifact into [staging], verifying each file before it is
/// allowed to leave the machine. With [only], just those artifacts, so one can
/// be added without fetching the rest; the manifest records the selection.
///
/// A file already present in the staging tree is reused ONLY when its size and
/// digest match; anything else is re-fetched. Repository assets are copied from
/// the working tree, never downloaded. A file published only inside an archive
/// is extracted from the archive once the whole archive is verified. A
/// converted file is copied from [convertedFrom], the folder its conversion
/// script wrote, and must match its pinned digest.
Future<StagedManifest> prepareAll({
  required MirrorSources sources,
  required Directory staging,
  required Fetcher fetcher,
  List<String> only = const [],
  String repoRoot = '.',
  String? convertedFrom,
  void Function(String message)? log,
}) async {
  final selected = only.isEmpty ? sources : sources.only(only);
  final staged = <StagedFile>[];
  for (final artifact in selected.artifacts) {
    for (final file in artifact.files) {
      final repoPath = '${artifact.repoPath}/${file.relPath}';
      final dest = File('${staging.path}/$repoPath');
      final size = _humanBytes(file.expectedBytes);

      if (await _isAlreadyStaged(dest, file)) {
        log?.call('ok       $repoPath ($size, already staged)');
      } else if (file.archive case final archive?) {
        // A member is extracted whole from its verified archive, so one that
        // does not match is replaced; it is the archive that resumes.
        if (dest.existsSync()) await dest.delete();
        final from = await _stageArchive(
          file: file,
          archive: archive,
          staging: staging,
          fetcher: fetcher,
          log: log,
        );
        log?.call('extract  $repoPath ($size, from ${archive.member})');
        await extractMember(from: from, archive: archive, dest: dest);
      } else {
        await _discardUnlessResumable(dest, file, repoPath, log);
        switch (artifact.origin) {
          case MirrorOrigin.download:
            await _download(dest, file, repoPath, fetcher, log);
          case MirrorOrigin.repoAsset:
            log?.call('copy     $repoPath ($size, from the repository)');
            await _copyAsset('$repoRoot/${file.assetPath!}', dest);
          case MirrorOrigin.converted:
            if (convertedFrom == null) {
              throw StateError(
                '$repoPath is made by ${file.convertedBy}; run it and name '
                'its output folder with --from',
              );
            }
            final source = '$convertedFrom/${file.relPath}';
            if (!File(source).existsSync()) {
              throw StateError(
                'missing $source, which ${file.convertedBy} makes',
              );
            }
            log?.call('copy     $repoPath ($size, from $convertedFrom)');
            await _copyAsset(source, dest);
        }
      }

      log?.call('hash     $repoPath ($size)');
      final digest = await _verify(dest, file, repoPath);
      staged.add(
        StagedFile(
          repoPath: repoPath,
          bytes: dest.lengthSync(),
          sha256: digest,
        ),
      );
    }
    staged.addAll(
      await _stageLicense(
        artifact: artifact,
        staging: staging,
        repoRoot: repoRoot,
        log: log,
      ),
    );
  }
  staged.sort((a, b) => a.repoPath.compareTo(b.repoPath));
  return StagedManifest(
    repo: sources.repo,
    files: staged,
    only: [
      if (only.isNotEmpty)
        for (final artifact in selected.artifacts) artifact.id,
    ],
  );
}

/// Clears a staged file that cannot be the start of [file], so it is fetched
/// again.
Future<void> _discardUnlessResumable(
  File dest,
  MirrorSourceFile file,
  String path,
  void Function(String message)? log,
) async {
  // A staged file at least as long as expected that failed the check
  // is discarded and fetched again. A shorter one is taken as an
  // interrupted download and resumed with a range request, whatever
  // its bytes are; only the file's knownSha256 catches a resume onto
  // bytes that were never its start, so a download entry without one
  // could publish a corrupt file of exactly the right length.
  if (dest.existsSync() && !await _isResumablePrefix(dest, file)) {
    log?.call('discard  $path (does not match; re-fetching)');
    await dest.delete();
  }
}

/// Downloads [file] into [dest], resuming from what is already there.
Future<void> _download(
  File dest,
  MirrorSourceFile file,
  String path,
  Fetcher fetcher,
  void Function(String message)? log,
) async {
  final size = _humanBytes(file.expectedBytes);
  final resumeFrom = dest.existsSync() ? dest.lengthSync() : 0;
  log?.call(
    resumeFrom > 0
        ? 'resume   $path ($size, from ${_humanBytes(resumeFrom)})'
        : 'download $path ($size)',
  );
  await fetcher.download(file.url!, dest);
}

/// Stages the archive [file] is a member of under [archivesDir], checked like
/// any download (its exact size, then its digest) before anything is taken out
/// of it. Kept there, so an interrupted download resumes and another member
/// of the same archive is not fetched again.
Future<File> _stageArchive({
  required MirrorSourceFile file,
  required MirrorSourceArchive archive,
  required Directory staging,
  required Fetcher fetcher,
  void Function(String message)? log,
}) async {
  final url = file.url!;
  final path = '$archivesDir/${Uri.parse(url).pathSegments.last}';
  final dest = File('${staging.path}/$path');
  final whole = MirrorSourceFile(
    relPath: path,
    expectedBytes: archive.bytes,
    url: url,
    knownSha256: archive.sha256,
  );
  final size = _humanBytes(archive.bytes);

  if (await _isAlreadyStaged(dest, whole)) {
    log?.call('ok       $path ($size, already staged)');
    return dest;
  }
  await _discardUnlessResumable(dest, whole, path, log);
  await _download(dest, whole, path, fetcher, log);
  log?.call('hash     $path ($size)');
  await _verify(dest, whole, path);
  return dest;
}

/// Copies an artifact's license and provenance files in beside its weights, so
/// a mirrored model never ships as a bare copy of someone else's work.
Future<List<StagedFile>> _stageLicense({
  required MirrorArtifact artifact,
  required Directory staging,
  required String repoRoot,
  void Function(String message)? log,
}) async {
  final source = Directory('$repoRoot/$licensesRoot/${artifact.licenseDir}');
  if (!source.existsSync()) return const [];

  final staged = <StagedFile>[];
  for (final entry in source.listSync().whereType<File>()) {
    final name = entry.uri.pathSegments.last;
    final repoPath = '${artifact.repoPath}/$name';
    final dest = File('${staging.path}/$repoPath');
    log?.call('license  $repoPath');
    await dest.parent.create(recursive: true);
    await entry.copy(dest.path);
    staged.add(
      StagedFile(
        repoPath: repoPath,
        bytes: dest.lengthSync(),
        sha256: await sha256OfFile(dest),
      ),
    );
  }
  return staged;
}

/// A size a person can read at a glance, so a long pause is explicable.
String _humanBytes(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final digits = value >= 100 || unit == 0 ? 0 : 1;
  return '${value.toStringAsFixed(digits)} ${units[unit]}';
}

/// Whether the bytes on disk can be treated as the START of [file].
///
/// Only a short file qualifies: one that is already the full length but failed
/// verification holds the wrong bytes, not a prefix.
Future<bool> _isResumablePrefix(File dest, MirrorSourceFile file) async =>
    dest.lengthSync() < file.expectedBytes;

Future<bool> _isAlreadyStaged(File dest, MirrorSourceFile file) async {
  if (!dest.existsSync()) return false;
  if (dest.lengthSync() != file.expectedBytes) return false;
  final known = file.knownSha256;
  if (known == null) return true;
  return await sha256OfFile(dest) == known;
}

Future<void> _copyAsset(String assetPath, File dest) async {
  final asset = File(assetPath);
  if (!asset.existsSync()) {
    throw StateError('missing repository asset: $assetPath');
  }
  await dest.parent.create(recursive: true);
  await asset.copy(dest.path);
}

Future<String> _verify(
  File dest,
  MirrorSourceFile file,
  String repoPath,
) async {
  if (!dest.existsSync()) {
    throw StateError('$repoPath was not staged');
  }
  final bytes = dest.lengthSync();
  if (bytes != file.expectedBytes) {
    throw StateError(
      '$repoPath is $bytes bytes, expected ${file.expectedBytes}',
    );
  }
  final digest = await sha256OfFile(dest);
  final known = file.knownSha256;
  if (known != null && digest != known) {
    throw StateError('$repoPath hashes to $digest, expected $known');
  }
  return digest;
}
