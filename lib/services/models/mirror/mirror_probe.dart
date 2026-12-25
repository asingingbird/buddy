import 'dart:async';
import 'dart:io';

import 'mirror_selector.dart';
import 'mirror_source.dart';

/// How much of a file to pull when measuring a host.
///
/// Big enough that throughput means something, small enough that probing three
/// hosts costs a fraction of a second even on a slow link.
const _probeBytes = 65536;

/// How long to wait before calling a host unreachable, and how long its
/// sample may take in all.
const _probeTimeout = Duration(seconds: 6);

/// Measures one candidate by asking for the first [_probeBytes] of the file.
///
/// This doubles as a correctness check: the response must honour the range AND
/// advertise the size the manifest recorded. A host that ignores `Range`
/// cannot support resume, and one serving a different total is serving a
/// different artifact — neither is usable as a mirror, however fast it is.
///
/// The range is honoured by a `206`, or by a `200` whose `Content-Range`
/// starts at the byte asked for: ModelScope answers so for small non-LFS files,
/// and the resume rule (`classifyResume`) appends to that same shape.
///
/// [timeout] bounds the connection, the answer and the sample each; tests
/// shorten it.
Future<MirrorProbe> probeMirror(
  MirrorSource source,
  int expectedTotal, {
  Duration timeout = _probeTimeout,
}) async {
  final client = HttpClient()..connectionTimeout = timeout;
  final started = DateTime.now();
  try {
    final request = await client.getUrl(Uri.parse(source.url)).timeout(timeout);
    request.followRedirects = true;
    request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-${_probeBytes - 1}');

    final response = await request.close().timeout(timeout);
    final ttfb = DateTime.now().difference(started);

    final contentRange = _parseContentRange(
      response.headers.value(HttpHeaders.contentRangeHeader),
    );
    final honoursRange =
        response.statusCode == HttpStatus.partialContent ||
        (response.statusCode == HttpStatus.ok && contentRange?.start == 0);
    if (!honoursRange) {
      await response.listen(null).cancel();
      return MirrorProbe.unreachable(source);
    }

    final total = contentRange?.total;
    if (total != null && total != expectedTotal) {
      await response.listen(null).cancel();
      return MirrorProbe.unreachable(source);
    }

    // The sample has a deadline of its own, not only one between chunks: a
    // host that answers slowly but steadily held the selection, and with it
    // the start of every download, until its whole sample came, about a
    // minute at 1 KB/s (SPEECH-57 line 2). It is timed on what came by then.
    var received = 0;
    var timedOut = false;
    final sampled = Completer<void>();
    final body = response.listen(
      (chunk) {
        received += chunk.length;
        // A host may send more than the range asked for (a 200 can carry the
        // whole file); the sample is enough to time it.
        if (received >= _probeBytes && !sampled.isCompleted) {
          sampled.complete();
        }
      },
      onError: (Object error, StackTrace stack) {
        if (!sampled.isCompleted) sampled.completeError(error, stack);
      },
      onDone: () {
        if (!sampled.isCompleted) sampled.complete();
      },
      cancelOnError: true,
    );
    final deadline = Timer(timeout, () {
      if (sampled.isCompleted) return;
      timedOut = true;
      sampled.complete();
    });
    try {
      await sampled.future;
    } finally {
      deadline.cancel();
      await body.cancel();
    }
    // Nothing at all by then: as unreachable as a host that stalls.
    if (timedOut && received == 0) return MirrorProbe.unreachable(source);
    final elapsed = DateTime.now().difference(started);
    final seconds = elapsed.inMicroseconds / Duration.microsecondsPerSecond;

    return MirrorProbe(
      source: source,
      reachable: true,
      supportsRange: true,
      timeToFirstByte: ttfb,
      bytesPerSecond: seconds > 0 ? received / seconds : null,
      totalBytes: total,
    );
  } on Object {
    // Any failure to reach or read the host means it cannot be chosen; the
    // selector will fall back to another mirror.
    return MirrorProbe.unreachable(source);
  } finally {
    client.close(force: true);
  }
}

/// The start and total from `Content-Range: bytes 0-65535/<total>`, when given.
({int start, int? total})? _parseContentRange(String? header) {
  if (header == null) return null;
  final match = RegExp(
    r'^bytes\s+(\d+)-\d+/(\d+|\*)$',
    caseSensitive: false,
  ).firstMatch(header.trim());
  if (match == null) return null;
  final start = int.tryParse(match.group(1)!);
  if (start == null) return null;
  return (start: start, total: int.tryParse(match.group(2)!));
}
