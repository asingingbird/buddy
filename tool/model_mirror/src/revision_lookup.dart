import 'dart:convert';
import 'dart:io';

import 'sources.dart';

/// Looks up the commit each site currently serves, so generated URLs can be
/// pinned to bytes that cannot change underneath a verified digest.
///
/// The two sites are independent repositories that received separate uploads,
/// so they hold DIFFERENT commit SHAs for identical content. Pinning both to
/// one revision would 404 on at least one of them.
abstract class RevisionLookup {
  /// The revision [site] currently serves, or null when it cannot be read.
  Future<String?> head(MirrorSite site, String repo);
}

/// Reads the revision from the public files API, which needs no token for a
/// public repository.
class HttpRevisionLookup implements RevisionLookup {
  HttpRevisionLookup({HttpClient? client}) : _client = client ?? HttpClient();

  final HttpClient _client;

  @override
  Future<String?> head(MirrorSite site, String repo) async {
    final uri = Uri.parse(
      '${site.endpoint}/api/v1/models/${site.repoId(repo)}'
      '/repo/files?Revision=master&Root=',
    );
    try {
      final request = await _client.getUrl(uri);
      request.followRedirects = true;
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode != HttpStatus.ok) return null;
      return _firstRevision(body);
    } on Object {
      return null;
    }
  }

  /// Every file in one upload carries the same commit, so the first is enough.
  static String? _firstRevision(String body) {
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) return null;
    final data = decoded['Data'];
    final files = data is Map<String, dynamic> ? data['Files'] : null;
    if (files is! List) return null;
    for (final file in files) {
      if (file is! Map<String, dynamic>) continue;
      final revision = file['Revision'];
      if (revision is String && RegExp(r'^[0-9a-f]{40}$').hasMatch(revision)) {
        return revision;
      }
    }
    return null;
  }
}

/// Resolves the revision to generate for each site.
///
/// A site whose revision cannot be read stays on the branch name rather than
/// being pinned to another site's commit — a wrong pin 404s every download.
Future<Map<String, String>> resolveRevisions({
  required MirrorSources sources,
  required RevisionLookup lookup,
  required String fallback,
  void Function(String message)? log,
}) async {
  final revisions = <String, String>{};
  for (final site in sources.sites) {
    final head = await lookup.head(site, sources.repo);
    if (head == null) {
      log?.call('${site.key}: could not read a revision, staying on $fallback');
      revisions[site.key] = fallback;
    } else {
      log?.call('${site.key}: pinned to $head');
      revisions[site.key] = head;
    }
  }
  return revisions;
}
