import 'dart:convert';
import 'dart:io';

import 'prepare.dart';
import 'sources.dart';

/// One file as the site reports it.
class RemoteFile {
  const RemoteFile({
    required this.path,
    required this.bytes,
    required this.sha256,
  });

  /// Path inside the repository.
  final String path;
  final int bytes;

  /// The digest the site records for the blob. Empty when it publishes none.
  final String sha256;
}

/// A mismatch between what we staged and what a site actually holds.
class RemoteMismatch {
  const RemoteMismatch({required this.path, required this.reason});

  final String path;
  final String reason;

  @override
  String toString() => '$path: $reason';
}

/// Lists the files a site holds. Injectable so verification is testable
/// without the network.
abstract class RemoteListing {
  Future<List<RemoteFile>> list(MirrorSite site, String repo);
}

/// Reads the public files API, which needs no token for a public repository.
class HttpRemoteListing implements RemoteListing {
  HttpRemoteListing({HttpClient? client}) : _client = client ?? HttpClient();

  final HttpClient _client;

  @override
  Future<List<RemoteFile>> list(MirrorSite site, String repo) async {
    final files = <RemoteFile>[];
    await _walk(site, repo, '', files);
    return files;
  }

  Future<void> _walk(
    MirrorSite site,
    String repo,
    String root,
    List<RemoteFile> out,
  ) async {
    final uri = Uri.parse(
      '${site.endpoint}/api/v1/models/${site.repoId(repo)}/repo/files'
      '?Revision=master&Root=$root',
    );
    final request = await _client.getUrl(uri);
    request.followRedirects = true;
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    if (response.statusCode != HttpStatus.ok) {
      throw StateError('${site.key}: HTTP ${response.statusCode} for $uri');
    }

    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      throw StateError('${site.key}: unexpected listing for $root');
    }
    final data = decoded['Data'];
    final entries = data is Map<String, dynamic> ? data['Files'] : null;
    if (entries is! List) return;

    for (final entry in entries) {
      if (entry is! Map<String, dynamic>) continue;
      final path = entry['Path'];
      if (path is! String) continue;
      if (entry['Type'] == 'tree') {
        await _walk(site, repo, path, out);
        continue;
      }
      out.add(
        RemoteFile(
          path: path,
          bytes: entry['Size'] is int ? entry['Size'] as int : -1,
          sha256: entry['Sha256'] is String ? entry['Sha256'] as String : '',
        ),
      );
    }
  }
}

/// Compares what a site holds against the staged manifest.
///
/// A missing file, a wrong size, or a published digest that disagrees with our
/// bytes is a mismatch — the mirror is not interchangeable until it matches.
List<RemoteMismatch> compareRemote({
  required StagedManifest manifest,
  required List<RemoteFile> remote,
}) {
  final byPath = {for (final file in remote) file.path: file};
  final mismatches = <RemoteMismatch>[];
  for (final staged in manifest.files) {
    final found = byPath[staged.repoPath];
    if (found == null) {
      mismatches.add(RemoteMismatch(path: staged.repoPath, reason: 'missing'));
      continue;
    }
    if (found.bytes != staged.bytes) {
      mismatches.add(
        RemoteMismatch(
          path: staged.repoPath,
          reason: 'is ${found.bytes} bytes, staged ${staged.bytes}',
        ),
      );
      continue;
    }
    if (found.sha256.isNotEmpty && found.sha256 != staged.sha256) {
      mismatches.add(
        RemoteMismatch(
          path: staged.repoPath,
          reason: 'hashes to ${found.sha256}, staged ${staged.sha256}',
        ),
      );
    }
  }
  return mismatches;
}

/// Verifies every site, returning the mismatches per site key.
Future<Map<String, List<RemoteMismatch>>> verifyRemote({
  required MirrorSources sources,
  required StagedManifest manifest,
  required RemoteListing listing,
  required List<String> siteKeys,
  void Function(String message)? log,
}) async {
  final result = <String, List<RemoteMismatch>>{};
  for (final key in siteKeys) {
    final site = sources.site(key);
    log?.call('$key: listing ${site.repoId(sources.repo)}');
    final remote = await listing.list(site, sources.repo);
    result[key] = compareRemote(manifest: manifest, remote: remote);
  }
  return result;
}
