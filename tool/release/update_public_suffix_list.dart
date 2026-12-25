// Refreshes the bundled Public Suffix List for a release (docs/RELEASE.md §3;
// owner, 2026-11-18, REG-272.psl A):
//
//   make psl        (or: dart run tool/run.dart psl)
//
// Downloads publicsuffix.org's list, checks that it is a whole copy no older
// than the bundled one, and writes it unmodified. The release-metadata gate
// fails while the bundled copy is more than two weeks older than the release
// being built. Review the diff, then commit it with the release.
import 'dart:convert';
import 'dart:io';

import '../check_release_metadata.dart';

/// The most a download may be: the list is about 350 KB.
const _maxBytes = 4 * 1024 * 1024;

Future<void> main(List<String> args) async {
  if (args.isNotEmpty) {
    stderr.writeln('usage: update_public_suffix_list.dart (no arguments)');
    exitCode = 2;
    return;
  }
  try {
    stdout.writeln(await updatePublicSuffixList(Directory.current));
  } on Object catch (error) {
    stderr.writeln('✗ $error');
    exitCode = 1;
  }
}

/// Writes [publicSuffixListUrl]'s list to [publicSuffixListPath] under
/// [root], unmodified, once it is a whole copy and no older than the one
/// there; otherwise throws and writes nothing. Fixture transport is for
/// tests, never for CLI callers.
Future<String> updatePublicSuffixList(
  Directory root, {
  Future<List<int>> Function(Uri uri)? fetch,
}) async {
  final bytes = await (fetch ?? _download)(Uri.parse(publicSuffixListUrl));
  final String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException {
    throw StateError(
      '$publicSuffixListUrl sent text that is not UTF-8; nothing written',
    );
  }
  final problems = publicSuffixListProblems(text);
  if (problems.isNotEmpty) {
    throw StateError(
      'the downloaded list ${problems.join('; ')}; nothing written',
    );
  }
  final file = File('${root.path}/$publicSuffixListPath');
  final next = publicSuffixListVersion(text)!;
  final previous = file.existsSync()
      ? publicSuffixListVersion(file.readAsStringSync())
      : null;
  String stamp(DateTime d) => d.toIso8601String().replaceFirst('.000', '');
  if (previous != null && next.isBefore(previous)) {
    throw StateError(
      'the downloaded list (${stamp(next)}) is older than the bundled one '
      '(${stamp(previous)}); nothing written',
    );
  }
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes, flush: true);
  return previous == null
      ? '✓ Wrote $publicSuffixListPath (${stamp(next)}). Commit it.'
      : previous == next
      ? '✓ $publicSuffixListPath is current (${stamp(next)}).'
      : '✓ Public Suffix List ${stamp(previous)} → ${stamp(next)}. Review '
            'the diff of $publicSuffixListPath and commit it '
            '(docs/RELEASE.md §3).';
}

/// GET over HTTPS only, following at most three redirects that stay on
/// HTTPS, with a size cap.
Future<List<int>> _download(Uri uri) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    for (var hop = 0; hop <= 3; hop++) {
      if (uri.scheme != 'https' || uri.host.isEmpty) {
        throw HttpException('refusing a non-HTTPS address: $uri');
      }
      final request = await client.getUrl(uri);
      request.followRedirects = false;
      final response = await request.close().timeout(
        const Duration(seconds: 30),
      );
      if ([301, 302, 303, 307, 308].contains(response.statusCode)) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await response.drain<void>();
        if (location == null) {
          throw const HttpException('redirect has no Location');
        }
        uri = uri.resolve(location);
        continue;
      }
      if (response.statusCode != 200) {
        await response.drain<void>();
        throw HttpException('$uri answered HTTP ${response.statusCode}');
      }
      final bytes = <int>[];
      await for (final chunk in response.timeout(const Duration(seconds: 60))) {
        if (bytes.length + chunk.length > _maxBytes) {
          throw HttpException('$uri sent more than $_maxBytes bytes');
        }
        bytes.addAll(chunk);
      }
      return bytes;
    }
    throw const HttpException('too many redirects');
  } finally {
    client.close(force: true);
  }
}
