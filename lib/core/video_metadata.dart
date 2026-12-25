// Nothing in Buddy calls this file since the owner's answer of 2026-11-27,
// "let's just send the original attachment, do not remove anything": every
// attachment goes to a model as the user chose it. It and its tests stay
// for the owner to remove.

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;

/// [bytes], a video going to a model, without the details hidden in it, such
/// as where and when it was recorded and with which phone or camera: every
/// frame and sound stays byte for byte, and nothing moves, so the copy keeps
/// its size and every offset in it still holds (owner, 2026-11-26, DATA-59
/// "Photo and video details" A, reversing the 2026-11-19 decision to send a
/// video with its details). [bytes] itself is never changed.
/// - MP4, MOV and 3GP (ISO media and QuickTime): only the boxes a player
///   needs stay, as a picture keeps only the chunks a decoder draws with
///   (DATA-62): at the top level [_fileBoxes], in the movie [_movieBoxes],
///   in each track [_trackBoxes]. Every other box becomes free space of its
///   size, zeros within, which readers skip: the user data (`udta`:
///   QuickTime's `©xyz` place, `©day` date, make, model and software, 3GPP's
///   `loci`, XMP), the metadata (`meta`: Apple's location, make, model,
///   software and creation date keys, iTunes items), `uuid` boxes (XMP,
///   cameras' own), a QuickTime preview (`pnot`) and its picture, a
///   producer's clock time (`prft`), free space with anything in it, and
///   where dashcams keep their GPS (a `gps ` index, a `GPS ` box, NMEA or
///   LIGOGPSINFO in `free` and `skip` boxes); within a track's media, user
///   data, metadata and `uuid` boxes go too. The creation and modification
///   times in the movie, track and media headers (`mvhd`, `tkhd`, `mdhd`)
///   become zero; and the samples of a timed-metadata track (`meta` handler:
///   GoPro's GPS, Google's camera motion, Apple's), which can trace where it
///   was recorded, and of a timecode track (`tmcd`), which tells the time of
///   day, become zeros. A compressed movie header (`cmov`), which can't be
///   cleaned, is refused.
/// - WebM and Matroska: the tags (`Tags`) and attached files (`Attachments`)
///   and the seek entries naming them become `Void` elements of their size,
///   which readers skip; so do the segment's date (`DateUTC`), title and
///   file names, and anything in the file or a segment that players don't
///   read (all but the EBML header, the seek head, info, tracks, clusters,
///   cues, chapters and free space); the names of the muxing and writing
///   apps become empty; a CRC-32 over what changed is worked out again.
///
/// Throws a [FormatException] for a file in another format, or one it can't
/// walk through to its end, which is then not sent (DATA-62): a box or an
/// element it can't read, or one larger than the one holding it, with
/// something after it; or an MP4 or MOV with no movie, which no player can
/// play and whose samples nothing can find. A file cut short is cleaned as
/// far as it holds, as players play it: what the end of the file cuts is
/// all there is to walk, a track's samples are zeroed as far as the file
/// holds them, and when the cut falls in the movie, media data no track left
/// refers to becomes zeros, as it may be a lost track's GPS.
Uint8List withoutVideoDetails(Uint8List bytes) {
  final copy = Uint8List.fromList(bytes);
  if (_isIsoMedia(bytes)) {
    _IsoMedia(copy).clean();
  } else if (_isMatroska(bytes)) {
    _Matroska(copy).clean();
  } else {
    throw const FormatException('Unsupported video format');
  }
  return copy;
}

/// Whether [bytes] starts with a box an ISO media or QuickTime file starts
/// with.
bool _isIsoMedia(Uint8List bytes) =>
    bytes.length >= 8 &&
    const {
      'ftyp',
      'moov',
      'mdat',
      'wide',
      'free',
      'skip',
      'pnot',
    }.contains(String.fromCharCodes(bytes, 4, 8));

/// Whether [bytes] starts with an EBML header, as WebM and Matroska do.
bool _isMatroska(Uint8List bytes) =>
    bytes.length >= 4 &&
    bytes[0] == 0x1a &&
    bytes[1] == 0x45 &&
    bytes[2] == 0xdf &&
    bytes[3] == 0xa3;

/// An ISO media or QuickTime file being cleaned in place.
class _IsoMedia {
  _IsoMedia(this.bytes) : data = ByteData.sublistView(bytes);

  final Uint8List bytes;
  final ByteData data;

  /// Each track's sample tables (`stbl`), and whether the track is timed
  /// metadata.
  final _tracks = <(bool, List<_Box>)>[];

  /// The media data boxes, when the end of the file cuts the movie short:
  /// the tracks it lost may have had samples there.
  List<_Box>? _cutMediaData;

  /// The boxes a player needs at the top level of a file: its type, the
  /// movie, the media data, and a fragmented file's segment types,
  /// fragments, indexes and random-access table.
  static const _fileBoxes = {
    'ftyp',
    'moov',
    'mdat',
    'styp',
    'moof',
    'sidx',
    'ssix',
    'mfra',
  };

  /// The boxes a player needs in the movie: its header, tracks, fragment
  /// defaults and object descriptor, the protection headers of an encrypted
  /// one, and QuickTime's colour table and clipping.
  static const _movieBoxes = {
    'mvhd',
    'trak',
    'mvex',
    'iods',
    'pssh',
    'ctab',
    'clip',
  };

  /// The boxes a player needs in a track: its header, references, groups,
  /// edits and media, and QuickTime's aperture, clipping, matte, preload,
  /// input map and exclusion from autoselection.
  static const _trackBoxes = {
    'tkhd',
    'tref',
    'trgr',
    'edts',
    'mdia',
    'tapt',
    'clip',
    'matt',
    'kmat',
    'load',
    'imap',
    'txas',
  };

  void clean() {
    var movie = false;
    final mediaData = <_Box>[];
    var movieCut = false;
    for (final box in _boxes(0, bytes.length)) {
      switch (box.type) {
        case 'moov':
          movie = true;
          movieCut = box.cut;
          _movie(box);
        case 'moof':
          movie = true;
        case 'mdat':
          mediaData.add(box);
        case final type when !_fileBoxes.contains(type):
          _free(box);
      }
    }
    if (!movie) throw const FormatException('No movie');
    if (movieCut) _cutMediaData = mediaData;
    _zeroMetadataSamples();
  }

  void _movie(_Box movie) {
    for (final box in _boxes(movie.content, movie.end)) {
      switch (box.type) {
        case 'mvhd':
          _zeroTimes(box);
        case 'trak':
          _track(box);
        case 'cmov':
          throw const FormatException('Compressed movie header');
        case final type when !_movieBoxes.contains(type):
          _free(box);
      }
    }
  }

  void _track(_Box track) {
    bool? metadata;
    final tables = <_Box>[];
    for (final box in _boxes(track.content, track.end)) {
      switch (box.type) {
        case 'tkhd':
          _zeroTimes(box);
        case 'mdia':
          for (final media in _boxes(box.content, box.end)) {
            switch (media.type) {
              case 'mdhd':
                _zeroTimes(media);
              case 'hdlr':
                // Version and flags, a QuickTime component type, then the
                // handler type: timed metadata, or a timecode, which tells
                // the time of day it was recorded.
                if (media.content + 12 <= media.end) {
                  metadata = const {'meta', 'tmcd'}.contains(
                    String.fromCharCodes(
                      bytes,
                      media.content + 8,
                      media.content + 12,
                    ),
                  );
                }
              case 'minf':
                for (final info in _boxes(media.content, media.end)) {
                  if (info.type == 'stbl') tables.add(info);
                }
              case 'udta' || 'meta' || 'uuid':
                _free(media);
            }
          }
        case final type when !_trackBoxes.contains(type):
          _free(box);
      }
    }
    _tracks.add((metadata ?? false, tables));
  }

  /// Zeros the samples of each timed-metadata or timecode track, unless one
  /// of them shares a byte with another track's, which no real file does:
  /// that file keeps them rather than lose a frame or a sound.
  ///
  /// The tables are read only when there is such a track, a chunk at a time,
  /// and the chunks of every track together may take no more bytes than the
  /// file holds, as no two samples of a real file share a byte: a file whose
  /// tables claim more is unreadable. So a table made to claim millions of
  /// samples costs no more time or memory than the file's size allows
  /// (DATA-60).
  ///
  /// When the end of the file cuts the movie short, the tracks it lost can't
  /// be told, so media data no track left refers to becomes zeros too: no
  /// player reads it, and it may be a lost track's GPS (DATA-62).
  void _zeroMetadataSamples() {
    final cut = _cutMediaData;
    if (cut == null && !_tracks.any((track) => track.$1)) return;
    var claimed = 0;
    final tracks = [
      for (final (metadata, tables) in _tracks)
        (
          metadata,
          [
            for (final table in tables)
              for (final chunk in _chunks(table))
                if (chunk.$2 > chunk.$1) chunk,
          ],
        ),
    ];
    for (final (_, chunks) in tracks) {
      for (final (from, to) in chunks) {
        claimed += to - from;
      }
      if (claimed > bytes.length) {
        throw const FormatException('Sample tables claim more than the file');
      }
    }
    final media = [
      for (final (metadata, ranges) in tracks)
        if (!metadata) ...ranges,
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    // The furthest end among the media ranges up to each one.
    final reach = <int>[];
    for (final (_, to) in media) {
      reach.add(reach.isEmpty || to > reach.last ? to : reach.last);
    }
    bool overlaps((int, int) range) {
      // How many media ranges start before this one ends.
      var low = 0;
      var high = media.length;
      while (low < high) {
        final mid = (low + high) >> 1;
        if (media[mid].$1 < range.$2) {
          low = mid + 1;
        } else {
          high = mid;
        }
      }
      return low > 0 && reach[low - 1] > range.$1;
    }

    for (final (metadata, ranges) in tracks) {
      if (!metadata || ranges.any(overlaps)) continue;
      for (final (from, to) in ranges) {
        bytes.fillRange(from, to, 0);
      }
    }
    if (cut == null) return;
    // The media ranges merged, in order; what lies between them, in each
    // media data box in turn, becomes zeros.
    final kept = <(int, int)>[];
    for (final (from, to) in media) {
      if (kept.isNotEmpty && from <= kept.last.$2) {
        if (to > kept.last.$2) kept.last = (kept.last.$1, to);
      } else {
        kept.add((from, to));
      }
    }
    var first = 0;
    for (final box in cut) {
      while (first < kept.length && kept[first].$2 <= box.content) {
        first++;
      }
      var at = box.content;
      for (var i = first; i < kept.length && kept[i].$1 < box.end; i++) {
        if (kept[i].$1 > at) bytes.fillRange(at, kept[i].$1, 0);
        if (kept[i].$2 > at) at = kept[i].$2;
      }
      if (at < box.end) bytes.fillRange(at, box.end, 0);
    }
  }

  /// The byte ranges of a sample table's chunks, each its samples one after
  /// another: each chunk's offset (`stco` or `co64`), how many samples each
  /// chunk holds (`stsc`) and each sample's size (`stsz`). Empty when the
  /// table can't be read whole; a chunk the end of the file cuts is cut
  /// there, so a file cut short loses what it still holds of a track's
  /// samples (DATA-62). It takes a step for each chunk and each sample size
  /// listed, never one for each sample a fixed size claims.
  List<(int, int)> _chunks(_Box table) {
    _Box? sizes, toChunk, offsets;
    for (final box in _boxes(table.content, table.end)) {
      switch (box.type) {
        case 'stsz':
          sizes = box;
        case 'stsc':
          toChunk = box;
        case 'stco' || 'co64':
          offsets = box;
      }
    }
    final (stsz, stsc, chunkOffsets) = (sizes, toChunk, offsets);
    if (stsz == null || stsc == null || chunkOffsets == null) return const [];
    int? read32(int at, int end) => at + 4 <= end ? data.getUint32(at) : null;
    // Chunk offsets.
    final wide = chunkOffsets.type == 'co64';
    final chunkCount = read32(chunkOffsets.content + 4, chunkOffsets.end);
    if (chunkCount == null ||
        chunkOffsets.content + 8 + chunkCount * (wide ? 8 : 4) >
            chunkOffsets.end) {
      return const [];
    }
    final chunks = [
      for (var i = 0; i < chunkCount; i++)
        wide
            ? data.getUint32(chunkOffsets.content + 8 + i * 8) == 0
                  ? data.getUint32(chunkOffsets.content + 12 + i * 8)
                  : bytes.length
            : data.getUint32(chunkOffsets.content + 8 + i * 4),
    ];
    // Sample sizes: one for all, or one each.
    final fixed = read32(stsz.content + 4, stsz.end);
    final sampleCount = read32(stsz.content + 8, stsz.end);
    if (fixed == null ||
        sampleCount == null ||
        (fixed == 0 && stsz.content + 12 + sampleCount * 4 > stsz.end)) {
      return const [];
    }
    // Runs of chunks with the same number of samples.
    final runCount = read32(stsc.content + 4, stsc.end);
    if (runCount == null || stsc.content + 8 + runCount * 12 > stsc.end) {
      return const [];
    }
    final ranges = <(int, int)>[];
    var sample = 0;
    for (var run = 0; run < runCount; run++) {
      final at = stsc.content + 8 + run * 12;
      final first = data.getUint32(at) - 1;
      final perChunk = data.getUint32(at + 4);
      final last = run + 1 < runCount
          ? data.getUint32(at + 12) - 1
          : chunks.length;
      if (first < 0 || last > chunks.length || first > last) return const [];
      for (var chunk = first; chunk < last; chunk++) {
        final count = perChunk < sampleCount - sample
            ? perChunk
            : sampleCount - sample;
        if (count == 0) continue;
        final offset = chunks[chunk];
        // A fixed size times a count past the file reaches past the file.
        var length = fixed != 0 && count > bytes.length ~/ fixed
            ? bytes.length
            : fixed * count;
        if (fixed == 0) {
          for (var i = sample; i < sample + count; i++) {
            length += data.getUint32(stsz.content + 12 + i * 4);
          }
        }
        sample += count;
        if (offset >= bytes.length) continue;
        ranges.add((
          offset,
          offset + length > bytes.length ? bytes.length : offset + length,
        ));
      }
    }
    return ranges;
  }

  /// Sets the creation and modification times of a movie, track or media
  /// header to zero: after its version and flags, two 32-bit times, or two
  /// 64-bit ones in version 1.
  void _zeroTimes(_Box box) {
    final wide = box.content < box.end && bytes[box.content] == 1;
    final end = box.content + 4 + (wide ? 16 : 8);
    if (end <= box.end) bytes.fillRange(box.content + 4, end, 0);
  }

  /// Checks that the bytes from [at] to [end], which hold no box, are zeros,
  /// or, when [cut], a header the end of the file cuts short.
  void _noBox(int at, int end, {bool cut = false}) {
    if (cut) return;
    for (var i = at; i < end; i++) {
      if (bytes[i] != 0) throw const FormatException('Unreadable box');
    }
  }

  /// Makes [box] free space of its size, zeros within, which readers skip.
  void _free(_Box box) {
    bytes.setAll(box.start + 4, ascii.encode('free'));
    bytes.fillRange(box.content, box.end, 0);
  }

  /// The boxes from [from] to [end] in turn. One the end of the file cuts
  /// short is cut there; zeros after the last box (QuickTime ends user data
  /// with four) are no box. Throws a [FormatException] for a box it can't
  /// read with something after it, or one larger than the box holding it, as
  /// the walk would stop there and leave what follows as it is.
  Iterable<_Box> _boxes(int from, int end) sync* {
    final cut = end == bytes.length;
    var at = from;
    while (at < end) {
      if (at + 8 > end) {
        _noBox(at, end, cut: cut);
        return;
      }
      var size = data.getUint32(at);
      var header = 8;
      // Whether it claims more than there is.
      var past = false;
      if (size == 1) {
        // A 64-bit size; one past 32 bits runs past any file here.
        if (at + 16 > end) {
          _noBox(at, end, cut: cut);
          return;
        }
        header = 16;
        past = data.getUint32(at + 8) != 0;
        size = past ? end - at : data.getUint32(at + 12);
      } else if (size == 0) {
        // To the end of the box that holds it.
        size = end - at;
      }
      if (size < header) throw const FormatException('Unreadable box');
      past = past || size > end - at;
      if (past && !cut) {
        throw const FormatException('Box larger than the box holding it');
      }
      final next = past ? end : at + size;
      yield _Box(
        String.fromCharCodes(bytes, at + 4, at + 8),
        at,
        at + header,
        next,
        cut: past,
      );
      at = next;
    }
  }
}

/// One box: its type, where it starts, where its contents start, and its end.
class _Box {
  const _Box(this.type, this.start, this.content, this.end, {this.cut = false});
  final String type;
  final int start;
  final int content;
  final int end;

  /// Whether the end of the file cuts it short.
  final bool cut;
}

/// A WebM or Matroska file being cleaned in place.
class _Matroska {
  _Matroska(this.bytes);

  final Uint8List bytes;

  // Four-byte element IDs, written in halves.
  static const _ebml = 0x1A45_DFA3;
  static const _segment = 0x1853_8067;
  static const _seekHead = 0x114D_9B74;
  static const _seek = 0x4DBB;
  static const _seekId = 0x53AB;
  static const _info = 0x1549_A966;
  static const _tracks = 0x1654_AE6B;
  static const _cluster = 0x1F43_B675;
  static const _cues = 0x1C53_BB6B;
  static const _chapters = 0x1043_A770;
  static const _tags = 0x1254_C367;
  static const _attachments = 0x1941_A469;
  static const _voidId = 0xEC;
  static const _crc = 0xBF;

  /// What a cluster of unknown size can hold; anything else ends it.
  static const _clusterChildren = {
    0xE7,
    0x5854,
    0xA7,
    0xAB,
    0xA3,
    0xA0,
    0xAF,
    _voidId,
    _crc,
  };

  /// Walks the file: its EBML header and segments stay, and so does free
  /// space (`Void`); anything else becomes `Void` as far as it reaches, as in
  /// a segment.
  void clean() {
    var at = 0;
    while (true) {
      final element = _element(at, bytes.length);
      if (element == null) return;
      switch (element.id) {
        case _segment:
          _segmentChildren(element.data, element.end);
        case _ebml || _voidId:
          break;
        default:
          _void(element);
      }
      if (element.end <= at) return;
      at = element.end;
    }
  }

  void _segmentChildren(int from, int end) {
    var at = from;
    while (true) {
      final element = _element(at, end);
      if (element == null) return;
      // Only a cluster may run on with no size; where anything else ends
      // can't be told, nor what follows it walked.
      if (element.unknownSize && element.id != _cluster) {
        throw const FormatException('Element of unknown size');
      }
      switch (element.id) {
        case _seekHead:
          _master(element, (child) {
            if (child.id == _seek && _seeksDetails(child)) _void(child);
          });
        case _info:
          _master(element, (child) {
            switch (child.id) {
              // The date, the title and the file names.
              case 0x4461 || 0x7BA9 || 0x7384 || 0x3C83BB || 0x3E83BB:
                _void(child);
              // The apps that wrote it, which every file has: left empty.
              case 0x4D80 || 0x5741:
                bytes.fillRange(child.data, child.end, 0);
            }
          });
        case _tags || _attachments:
          _void(element);
        // What players read, kept as it is.
        case _tracks || _cluster || _cues || _chapters || _voidId || _crc:
          break;
        // Anything else, which no player reads, or which a walk thrown off
        // by damage made up, becomes Void as far as it reaches, so what it
        // covers isn't sent (DATA-62).
        default:
          _void(element);
      }
      if (element.unknownSize) {
        // A cluster with no size ends where an element it can't hold starts.
        at = _clusterEnd(element.data, end);
      } else {
        at = element.end;
      }
      if (at >= end) return;
    }
  }

  /// Where a cluster of unknown size, its children from [from], ends.
  int _clusterEnd(int from, int end) {
    var at = from;
    while (true) {
      final element = _element(at, end);
      if (element == null ||
          element.unknownSize ||
          !_clusterChildren.contains(element.id)) {
        return element == null ? end : at;
      }
      at = element.end;
    }
  }

  /// Whether a seek entry points at the tags or the attached files.
  bool _seeksDetails(_Element seek) {
    var at = seek.data;
    while (true) {
      final child = _element(at, seek.end);
      if (child == null) return false;
      if (child.id == _seekId) {
        var id = 0;
        for (var i = child.data; i < child.end; i++) {
          id = id << 8 | bytes[i];
        }
        return id == _tags || id == _attachments;
      }
      at = child.end;
    }
  }

  /// Runs [each] over a master element's children, then works its CRC-32
  /// out again when it has one, as its first child.
  void _master(_Element master, void Function(_Element child) each) {
    _Element? crc;
    var at = master.data;
    while (true) {
      final child = _element(at, master.end);
      if (child == null) break;
      if (child.id == _crc && at == master.data) {
        crc = child;
      } else {
        each(child);
      }
      at = child.end;
    }
    if (crc != null && crc.end - crc.data == 4) {
      final sum = getCrc32(Uint8List.sublistView(bytes, crc.end, master.end));
      ByteData.sublistView(bytes).setUint32(crc.data, sum, Endian.little);
    }
  }

  /// Makes [element] a Void element of the same size, zeros within, which
  /// readers skip: its ID and size field become a one-byte Void ID and a
  /// longer size field, so nothing after it moves.
  void _void(_Element element) {
    final header = element.data - element.start;
    final sizeLength = header - 1 > 8 ? 8 : header - 1;
    final length = element.end - element.start - 1 - sizeLength;
    if (sizeLength < 1 || length < 0 || length >= (1 << (7 * sizeLength)) - 1) {
      return;
    }
    bytes[element.start] = _voidId;
    // The size, with its length marker in the first byte.
    for (var i = sizeLength - 1, value = length; i >= 0; i--, value >>= 8) {
      bytes[element.start + 1 + i] = value & 0xff;
    }
    bytes[element.start + 1] |= 0x80 >> (sizeLength - 1);
    bytes.fillRange(element.start + 1 + sizeLength, element.end, 0);
  }

  /// The element at [at], or null when there is none before [end]: nothing
  /// is left, only zeros are, or the end of the file cuts its header short.
  /// One the end of the file cuts short is cut there. Throws a
  /// [FormatException] for an element it can't read, or one larger than the
  /// element holding it, as the walk would stop there and leave what follows
  /// as it is (DATA-62).
  _Element? _element(int at, int end) {
    if (at >= end) return null;
    final cut = end == bytes.length;
    Never unreadable() => throw const FormatException('Unreadable element');
    final idLength = _vintLength(bytes[at]);
    if (idLength == null || idLength > 4) {
      for (var i = at; i < end; i++) {
        if (bytes[i] != 0) unreadable();
      }
      return null;
    }
    if (at + idLength >= end) return cut ? null : unreadable();
    var id = 0;
    for (var i = 0; i < idLength; i++) {
      id = id << 8 | bytes[at + i];
    }
    final sizeAt = at + idLength;
    final sizeLength = _vintLength(bytes[sizeAt]);
    if (sizeLength == null) unreadable();
    if (sizeAt + sizeLength > end) return cut ? null : unreadable();
    var size = bytes[sizeAt] & (0xff >> sizeLength);
    var unknown = size == (0xff >> sizeLength);
    for (var i = 1; i < sizeLength; i++) {
      size = size * 256 + bytes[sizeAt + i];
      unknown = unknown && bytes[sizeAt + i] == 0xff;
    }
    final data = sizeAt + sizeLength;
    if (!unknown && size > end - data && !cut) {
      throw const FormatException('Element larger than the one holding it');
    }
    final next = unknown || size > end - data ? end : data + size;
    return _Element(id, at, data, next, unknownSize: unknown);
  }

  /// How many bytes an EBML number starting with [first] takes, from its
  /// leading zeros, or null for a zero byte.
  static int? _vintLength(int first) {
    for (var length = 1; length <= 8; length++) {
      if (first & (0x100 >> length) != 0) return length;
    }
    return null;
  }
}

/// One EBML element: its ID, where it starts, where its data starts, and its
/// end.
class _Element {
  const _Element(
    this.id,
    this.start,
    this.data,
    this.end, {
    this.unknownSize = false,
  });
  final int id;
  final int start;
  final int data;
  final int end;
  final bool unknownSize;
}
