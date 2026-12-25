import 'dart:typed_data';

/// Pure-Dart repair of the malformed WAV files cloud TTS proxies return.
///
/// Gemini TTS answers with a complete WAV whose audio is followed by a C2PA
/// content-credentials chunk (~7.6 KB). An OpenAI-compatible proxy asked for
/// `wav` treats that whole file as raw PCM and wraps it in a second WAV
/// header, so the outer `data` chunk holds the inner header, the audio and
/// the C2PA bytes — a player renders the tail as ~160 ms of full-scale buzz.
/// [sanitizeWavBytes] undoes that and the related shapes:
///
/// * a `data` chunk that is itself a complete RIFF/WAVE file is unwrapped
///   (and the inner file sanitized in turn); past [_kMaxNesting] wraps, or
///   when the inner file cannot be read, nothing is unwrapped or cut;
/// * a `data` chunk whose declared size also covers metadata chunks after the
///   audio (a known metadata id such as `C2PA` or `LIST` + little-endian
///   size, at an even offset, tiling exactly to the end of the data) is cut
///   where the first of them begins;
/// * a `data` size that runs past the end of the file is clamped to it —
///   always, so no returned file claims bytes it does not have.
///
/// Anything else — a valid file (trailing `LIST`/C2PA chunks after a
/// correctly sized `data` chunk included), or bytes that are not RIFF/WAVE —
/// is returned unchanged (the same instance).
Uint8List sanitizeWavBytes(Uint8List bytes) =>
    _sanitize(bytes, 0) ?? _sanitize(bytes, 0, clampOnly: true) ?? bytes;

/// Whether [bytes] start with a `RIFF....WAVE` header.
bool isRiffWave(Uint8List bytes) =>
    bytes.length >= 12 &&
    _fourccIs(bytes, 0, 'RIFF') &&
    _fourccIs(bytes, 8, 'WAVE');

/// How deep a WAV may be nested inside another's `data` chunk before the
/// sanitizer stops unwrapping (one proxy wrap is the observed case).
const int _kMaxNesting = 2;

/// Returns the sanitized file, [bytes] itself when nothing needs fixing, or
/// null when [bytes] must be left as it is (no `data` chunk to work with, or
/// WAVs nested deeper than [_kMaxNesting]). With [clampOnly] it neither
/// unwraps nor cuts: it only clamps a `data` size that runs past the file.
Uint8List? _sanitize(Uint8List bytes, int depth, {bool clampOnly = false}) {
  if (!isRiffWave(bytes)) return null;
  final view = ByteData.sublistView(bytes);
  var blockAlign = 0;
  var offset = 12;
  while (offset + 8 <= bytes.length) {
    final size = view.getUint32(offset + 4, Endian.little);
    final start = offset + 8;
    if (_fourccIs(bytes, offset, 'fmt ') &&
        size >= 16 &&
        start + 16 <= bytes.length) {
      blockAlign = view.getUint16(start + 12, Endian.little);
    }
    if (_fourccIs(bytes, offset, 'data')) {
      final declaredEnd = start + size;
      final regionEnd = declaredEnd < bytes.length ? declaredEnd : bytes.length;
      final region = Uint8List.sublistView(bytes, start, regionEnd);
      if (!clampOnly && isRiffWave(region)) {
        // Past the nesting limit nothing is cut: a WAV file is not audio, and
        // guessing which of its bytes are would only trade one noise for
        // another.
        return depth < _kMaxNesting ? _sanitize(region, depth + 1) : null;
      }
      final embedded = clampOnly
          ? null
          : _embeddedChunksStart(bytes, start, regionEnd);
      if (embedded == null && regionEnd == declaredEnd) return bytes;
      var end = embedded ?? regionEnd;
      if (blockAlign > 0) end -= (end - start) % blockAlign;
      return _withDataEnd(bytes, offset, end, declaredEnd);
    }
    offset = start + size + (size & 1);
  }
  return null;
}

/// The most trailing metadata the search below looks through. Gemini's C2PA
/// chunk is ~7.6 KB; the cap bounds the work on a large or crafted file.
const int _kMaxMetadataTail = 1 << 20;

/// Chunk ids a WAV carries as metadata, never audio. Only these count as
/// "chunks after the audio": PCM that happens to hold some other
/// fourcc-shaped bytes whose size tiles to the end is left alone.
final Set<int> _kMetadataIds = {
  for (final id in const [
    'C2PA', 'LIST', 'JUNK', 'junk', 'JUNQ', 'PAD ', 'FLLR', 'fact', 'cue ', //
    'plst', 'smpl', 'inst', 'acid', 'bext', 'iXML', 'axml', 'cart', 'id3 ', //
    'ID3 ', 'DISP', '_PMX', 'umid', 'PEAK', 'levl', 'mext', 'minf', 'regn', //
  ])
    _idCode(id.codeUnits, 0),
};

/// The offset of the first metadata chunk (see [_kMetadataIds]) inside
/// `[start, end)` from which a run of metadata chunks tiles exactly to [end]
/// (a missing final pad byte tolerated), or null when the data holds none.
///
/// One backward pass over the even offsets of the last [_kMaxMetadataTail]
/// bytes: the chain from an offset is fixed by its size field, so whether it
/// tiles to [end] is known once the offset it jumps to has been visited.
int? _embeddedChunksStart(Uint8List bytes, int start, int end) {
  final view = ByteData.sublistView(bytes);
  // Even offsets after the first sample: RIFF chunks are word-aligned, and a
  // chunk at the very start would mean the data holds no audio at all.
  var low = start + 2;
  if (end - low > _kMaxMetadataTail) {
    low = end - _kMaxMetadataTail;
    low += (low - start) & 1;
  }
  var last = end - 8;
  if (last < low) return null;
  last -= (last - low) & 1;
  // tiles[(p - low) >> 1] == 1: a metadata chain from p ends exactly at end.
  Uint8List? tiles;
  int? first;
  for (var p = last; p >= low; p -= 2) {
    if (!_kMetadataIds.contains(_idCode(bytes, p))) continue;
    final size = view.getUint32(p + 4, Endian.little);
    final chunkEnd = p + 8 + size;
    final next = chunkEnd + (size & 1);
    final known = tiles ??= Uint8List(((last - low) >> 1) + 1);
    if (chunkEnd == end ||
        next == end ||
        (next <= last && known[(next - low) >> 1] == 1)) {
      known[(p - low) >> 1] = 1;
      first = p;
    }
  }
  return first;
}

/// A copy of [bytes] whose `data` chunk (header at [dataOffset]) ends at
/// [end], keeping any chunks that followed the declared data, with the RIFF
/// and `data` sizes rewritten.
Uint8List _withDataEnd(
  Uint8List bytes,
  int dataOffset,
  int end,
  int declaredEnd,
) {
  final pad = end.isOdd ? 1 : 0;
  final tailStart = declaredEnd + (declaredEnd.isOdd ? 1 : 0);
  final tail = tailStart < bytes.length
      ? Uint8List.sublistView(bytes, tailStart)
      : Uint8List(0);
  final out = Uint8List(end + pad + tail.length)
    ..setRange(0, end, bytes)
    ..setRange(end + pad, end + pad + tail.length, tail);
  ByteData.sublistView(out)
    ..setUint32(4, out.length - 8, Endian.little)
    ..setUint32(dataOffset + 4, end - dataOffset - 8, Endian.little);
  return out;
}

bool _fourccIs(Uint8List bytes, int offset, String id) =>
    bytes[offset] == id.codeUnitAt(0) &&
    bytes[offset + 1] == id.codeUnitAt(1) &&
    bytes[offset + 2] == id.codeUnitAt(2) &&
    bytes[offset + 3] == id.codeUnitAt(3);

/// The four bytes at [offset] as one big-endian integer, for set lookups.
int _idCode(List<int> bytes, int offset) =>
    bytes[offset] << 24 |
    bytes[offset + 1] << 16 |
    bytes[offset + 2] << 8 |
    bytes[offset + 3];
