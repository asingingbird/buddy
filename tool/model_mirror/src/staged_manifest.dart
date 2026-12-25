import 'dart:convert';
import 'dart:io';

import 'prepare.dart';
import 'sources.dart';

/// Reads the manifest `prepare` wrote, without re-hashing the staged files.
///
/// `prepare` already verified every byte and recorded the digests, so `upload`
/// and `verify-remote` read that record instead of re-reading 13 GB from disk.
/// Anything the manifest does not describe is not published.
StagedManifest readStagedManifest(Directory staging) {
  final file = File('${staging.path}/manifest.json');
  if (!file.existsSync()) {
    throw StateError('run "prepare" first: no ${file.path}');
  }

  final decoded = jsonDecode(file.readAsStringSync());
  if (decoded is! Map<String, dynamic>) {
    throw StateError('malformed staged manifest: ${file.path}');
  }
  final repo = decoded['repo'];
  final entries = decoded['files'];
  final only = decoded['only'] ?? const <Object?>[];
  if (repo is! String || entries is! List || only is! List) {
    throw StateError('malformed staged manifest: ${file.path}');
  }
  if (only.any((id) => id is! String)) {
    throw StateError('malformed staged manifest: ${file.path}');
  }

  final files = <StagedFile>[];
  for (final entry in entries) {
    if (entry is! Map<String, dynamic>) {
      throw StateError('malformed file entry in ${file.path}');
    }
    final path = entry['path'];
    final bytes = entry['bytes'];
    final sha = entry['sha256'];
    if (path is! String || bytes is! int || sha is! String) {
      throw StateError('malformed file entry in ${file.path}');
    }

    // The manifest describes the tree as `prepare` left it. A file that has
    // since been deleted or truncated must not be uploaded as if it were
    // whole.
    final staged = File('${staging.path}/$path');
    if (!staged.existsSync()) {
      throw StateError('$path is in the manifest but missing; re-run prepare');
    }
    if (staged.lengthSync() != bytes) {
      throw StateError('$path changed since prepare; re-run prepare');
    }

    files.add(StagedFile(repoPath: path, bytes: bytes, sha256: sha));
  }
  return StagedManifest(repo: repo, files: files, only: only.cast<String>());
}

/// The part of [manifest] that `--only` [ids] names; all of it when [ids] is
/// empty.
///
/// `upload` and `verify-remote` take the same `--only` as the `prepare` that
/// wrote the manifest. A manifest prepared with `--only` holds just those
/// artifacts, so acting on it without them would take a few artifacts for the
/// whole mirror, and a full upload would rewrite the receipt as if they were
/// all it holds.
StagedManifest selectStaged({
  required StagedManifest manifest,
  required MirrorSources sources,
  required List<String> ids,
}) {
  if (ids.isEmpty) {
    if (manifest.only.isNotEmpty) {
      throw StateError(
        'manifest.json holds only ${manifest.only.join(', ')}; pass the same '
        '--only, or run prepare without --only',
      );
    }
    return manifest;
  }

  final selected = sources.only(ids);
  final files = <StagedFile>[];
  for (final artifact in selected.artifacts) {
    final prefix = '${artifact.repoPath}/';
    final owned = manifest.files.where((f) => f.repoPath.startsWith(prefix));
    if (owned.isEmpty) {
      throw StateError(
        '${artifact.id} is not staged; run prepare --only ${artifact.id}',
      );
    }
    files.addAll(owned);
  }
  files.sort((a, b) => a.repoPath.compareTo(b.repoPath));
  return StagedManifest(
    repo: manifest.repo,
    files: files,
    only: [for (final artifact in selected.artifacts) artifact.id],
  );
}
