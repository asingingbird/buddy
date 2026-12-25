import 'dart:io';

/// Fetches bytes for one mirrored file. Injectable so tests can drive the
/// preparation flow against a local fixture instead of the real network.
abstract class Fetcher {
  /// Downloads [url] into [dest], resuming when [dest] already holds a
  /// prefix of the file. Returns the number of bytes on disk when done.
  Future<int> download(String url, File dest);
}

/// A real HTTP fetcher with Range-based resume.
///
/// Accepts BOTH shapes of a valid partial response: `206` with a matching
/// `Content-Range`, and `200` with a matching `Content-Range` — ModelScope
/// answers small non-LFS files that way. A `200` WITHOUT a `Content-Range`
/// is a full body, so the partial is discarded and the file restarts rather
/// than being appended to (which would corrupt it).
class HttpFetcher implements Fetcher {
  HttpFetcher({HttpClient? client}) : _client = client ?? HttpClient();

  final HttpClient _client;

  @override
  Future<int> download(String url, File dest) async {
    await dest.parent.create(recursive: true);
    var offset = dest.existsSync() ? dest.lengthSync() : 0;

    final request = await _client.getUrl(Uri.parse(url));
    request.followRedirects = true;
    if (offset > 0) {
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=$offset-');
    }
    final response = await request.close();

    final resumable = _resumesAt(response, offset);
    if (offset > 0 && !resumable) {
      offset = 0;
      if (dest.existsSync()) await dest.delete();
    }
    if (response.statusCode >= 400) {
      throw HttpException('HTTP ${response.statusCode} for $url');
    }

    final sink = dest.openWrite(
      mode: offset > 0 ? FileMode.append : FileMode.write,
    );
    try {
      await response.pipe(sink);
    } finally {
      await sink.close();
    }
    return dest.lengthSync();
  }

  static bool _resumesAt(HttpClientResponse response, int offset) {
    if (offset <= 0) return false;
    final range = response.headers.value(HttpHeaders.contentRangeHeader);
    if (range == null) return false;
    if (response.statusCode != HttpStatus.partialContent &&
        response.statusCode != HttpStatus.ok) {
      return false;
    }
    return range.startsWith('bytes $offset-');
  }
}
