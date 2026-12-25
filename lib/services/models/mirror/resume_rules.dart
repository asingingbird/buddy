/// What to do with the bytes already on disk when a resumed request comes back.
enum ResumeOutcome {
  /// The response continues exactly where the partial ended: append to it.
  append,

  /// The response is a full body, or does not line up with the partial:
  /// discard what is on disk and write from zero.
  restart,
}

/// Decides whether a response may be appended to an existing partial file.
///
/// This is the rule that makes switching mirrors mid-download safe. Getting it
/// wrong corrupts a file that is exactly the right length, which no size check
/// would catch.
///
/// Both shapes of a valid partial are accepted:
///   - `206 Partial Content` with a matching `Content-Range` — what a CDN and
///     an LFS-backed object return.
///   - `200 OK` WITH a matching `Content-Range` — what ModelScope returns for
///     small non-LFS files (vocab.json, merges.txt, dict.txt). Demanding a
///     strict 206 would needlessly restart every one of them.
///
/// A `200` with no `Content-Range` is a full body: the server ignored the Range
/// header, so appending would duplicate the prefix.
ResumeOutcome classifyResume({
  required int status,
  required String? contentRange,
  required int offset,
  required int expectedTotal,
}) {
  if (offset <= 0) return ResumeOutcome.restart;
  if (status != 200 && status != 206) return ResumeOutcome.restart;

  final range = contentRange == null ? null : _parseContentRange(contentRange);
  if (range == null) return ResumeOutcome.restart;

  // Must continue from exactly where we stopped.
  if (range.start != offset) return ResumeOutcome.restart;

  // Must be the same file we started: a mirror serving a different total is a
  // different artifact, whatever its name says.
  if (range.total != null && range.total != expectedTotal) {
    return ResumeOutcome.restart;
  }
  return ResumeOutcome.append;
}

/// A parsed `Content-Range: bytes <start>-<end>/<total>` header.
class _ContentRange {
  const _ContentRange({required this.start, this.total});

  final int start;

  /// Null when the server sent `*` for the total.
  final int? total;
}

final _contentRangePattern = RegExp(
  r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$',
  caseSensitive: false,
);

_ContentRange? _parseContentRange(String header) {
  final match = _contentRangePattern.firstMatch(header.trim());
  if (match == null) return null;
  final start = int.tryParse(match.group(1)!);
  if (start == null) return null;
  final rawTotal = match.group(3)!;
  return _ContentRange(
    start: start,
    total: rawTotal == '*' ? null : int.tryParse(rawTotal),
  );
}
