/// Splits text chunks into lines at `\n` in time linear in the input. Each
/// chunk is searched once and a line split across chunks is gathered in a
/// [StringBuffer], so a megabyte `data:` line (an MCP picture result, a Gemini
/// inline image) arriving in many chunks is not re-copied and re-searched from
/// its start for every chunk on the UI isolate.
class SseLineBuffer {
  final _pending = StringBuffer();

  /// The lines [chunk] completes, without their `\n`. Read them all before
  /// the next [add].
  Iterable<String> add(String chunk) sync* {
    var start = 0;
    var newline = chunk.indexOf('\n');
    while (newline != -1) {
      if (_pending.isEmpty) {
        yield chunk.substring(start, newline);
      } else {
        _pending.write(chunk.substring(start, newline));
        final line = _pending.toString();
        _pending.clear();
        yield line;
      }
      start = newline + 1;
      newline = chunk.indexOf('\n', start);
    }
    if (start < chunk.length) _pending.write(chunk.substring(start));
  }

  /// The text after the last `\n` (empty when the input ended with one).
  String close() {
    final rest = _pending.toString();
    _pending.clear();
    return rest;
  }
}

/// Splits a raw byte/character stream into individual SSE `data:` payloads.
///
/// Joins consecutive SSE `data:` lines with a newline and emits them when the
/// event's blank-line delimiter arrives. The `[DONE]` sentinel is passed
/// through verbatim. Comments are ignored; CRLF and arbitrary chunking are
/// accepted.
Stream<String> parseSseData(Stream<String> chunks) async* {
  final lines = SseLineBuffer();
  final data = <String>[];

  String? consume(String line) {
    final normalized = line.endsWith('\r')
        ? line.substring(0, line.length - 1)
        : line;
    if (normalized.isEmpty) {
      if (data.isEmpty) return null;
      final payload = data.join('\n');
      data.clear();
      return payload;
    }
    if (normalized.startsWith(':') || !normalized.startsWith('data:')) {
      return null;
    }
    var value = normalized.substring(5);
    if (value.startsWith(' ')) value = value.substring(1);
    data.add(value);
    return null;
  }

  await for (final chunk in chunks) {
    for (final line in lines.add(chunk)) {
      final payload = consume(line);
      if (payload != null) yield payload;
    }
  }
  final rest = lines.close();
  if (rest.isNotEmpty) consume(rest);
  if (data.isNotEmpty) yield data.join('\n');
}

/// Safely narrows [v] to a `Map<String, dynamic>`, or null if it is not one.
///
/// A vendor SSE payload is JSON, but nothing guarantees a NESTED field has the
/// shape our mapper expects — a broken proxy, an in-progress API change, or a
/// genuinely malformed frame can put a string/number/list where an object was
/// expected. Using this instead of `as Map<String, dynamic>?` turns that
/// mismatch into "skip this piece of the frame" rather than an uncaught
/// [TypeError] that kills the whole stream mid-conversation.
Map<String, dynamic>? asJsonMap(dynamic v) =>
    v is Map<String, dynamic> ? v : null;

/// Safely narrows [v] to a [String], or null if it is not one. See [asJsonMap].
String? asJsonString(dynamic v) => v is String ? v : null;

/// Safely narrows [v] to a [num], or null if it is not one. See [asJsonMap].
num? asJsonNum(dynamic v) => v is num ? v : null;
