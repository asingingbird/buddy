part of 'backup_v3.dart';

/// Scratch encryption uses an export-only random key, never persisted.
class _SpoolCrypto {
  _SpoolCrypto(this.worker);
  final BackupCryptoWorker worker;
  int nextFile = 0;
  int compressedWrite = 0;
  int compressedRead = 0;
  static const pieceSize = 1024 * 1024;

  static Future<_SpoolCrypto> start(bool native) async {
    final random = Random.secure();
    final key = List<int>.generate(32, (_) => random.nextInt(256));
    return _SpoolCrypto(
      await BackupCryptoWorker.startScratch(key, useNative: native),
    );
  }

  List<int> nonce(int file, int piece) => [
    ...backupInteger(file, 8),
    ...backupInteger(piece, 4),
  ];
  // Source file IDs are non-negative. The negative sentinel reserves a
  // disjoint nonce namespace for the compressed stream.
  Future<List<int>> encryptCompressed(List<int> bytes) => worker.run(
    BackupCryptoOperation.encrypt,
    bytes,
    nonce(-1, compressedWrite++),
  );
  Future<List<int>> decryptCompressed(List<int> bytes) => worker.run(
    BackupCryptoOperation.decrypt,
    bytes,
    nonce(-1, compressedRead++),
  );
  void dispose() => worker.dispose();
}

class _SpoolFile {
  _SpoolFile(this.path, this.crypto) : number = crypto.nextFile++;
  final String path;
  final _SpoolCrypto crypto;
  final int number;
  int size = 0;

  Future<void> write(Stream<List<int>> source) async {
    final output = await File(path).open(mode: FileMode.write);
    var piece = 0;
    try {
      await for (final bytes in backupPieces(source, _SpoolCrypto.pieceSize)) {
        size += bytes.length;
        await output.writeFrom(
          await crypto.worker.run(
            BackupCryptoOperation.encrypt,
            bytes,
            crypto.nonce(number, piece++),
          ),
        );
      }
      await output.flush();
    } finally {
      await output.close();
    }
  }

  Stream<List<int>> openRead([int start = 0, int? end]) async* {
    final stop = end ?? size;
    if (stop <= start) return;
    final input = await File(path).open();
    var piece = start ~/ _SpoolCrypto.pieceSize;
    try {
      await input.setPosition(piece * (_SpoolCrypto.pieceSize + 16));
      while (piece * _SpoolCrypto.pieceSize < stop) {
        final offset = piece * _SpoolCrypto.pieceSize;
        final length = min(_SpoolCrypto.pieceSize, size - offset);
        final bytes = await crypto.worker.run(
          BackupCryptoOperation.decrypt,
          await backupRead(input, length + 16),
          crypto.nonce(number, piece),
        );
        final from = max(0, start - offset);
        final to = min(length, stop - offset);
        yield from == 0 && to == length
            ? bytes
            : bytes is Uint8List
            ? Uint8List.sublistView(bytes, from, to)
            : bytes.sublist(from, to);
        piece++;
      }
    } finally {
      await input.close();
    }
  }
}

class _JsonPacket {
  _JsonPacket(this.source, this.number)
    : size = utf8.encode(jsonEncode(source.entry.jsonHeader)).length;
  final _Source source;
  final int number;
  final records = <BackupRecord>[];
  final counts = <String, int>{};
  int firstRecord = 0;
  int size;
  bool oversized = false;
  _Source? encoded;

  int additional(BackupRecord record) {
    if (record.jsonValue == null) return 0;
    final key = jsonEncode(record.jsonPath);
    return record.jsonLength + ((counts[key] ?? 0) > 0 ? 1 : 0);
  }

  void add(BackupRecord record) {
    size += additional(record);
    if (record.jsonValue != null) {
      final key = jsonEncode(record.jsonPath);
      counts[key] = (counts[key] ?? 0) + 1;
    }
    records.add(record);
  }

  Future<_Source> encode(Directory directory, _SpoolCrypto crypto) async {
    final previous = encoded;
    if (previous != null) return previous;
    final header = source.entry.jsonHeader!;
    final values = records;
    final bytes = await Isolate.run(() {
      final data = jsonDecode(jsonEncode(header)) as Map<String, dynamic>;
      for (final record in values) {
        if (record.jsonValue == null) continue;
        dynamic container = data;
        for (final step in record.jsonPath!) {
          container = container[step];
        }
        if (container is List) {
          container.add(record.jsonValue);
        } else {
          (container as Map).addAll(record.jsonValue as Map);
        }
      }
      return utf8.encode(jsonEncode(data));
    });
    if (bytes.length != size) throw const BackupCorruptException();
    final file = _SpoolFile('${directory.path}/packet-$number', crypto);
    await file.write(Stream.value(bytes));
    final entry = BackupEntry(
      source.entry.id,
      source.entry.kind,
      file.openRead,
      meta: {
        ...source.entry.meta,
        'packet': number,
        'firstRecord': firstRecord,
        'jsonRecords': records.length,
        if (oversized) 'oversizedRecord': true,
      },
    );
    return encoded = _Source(entry, file, bytes.length);
  }
}

class _RawSlice {
  const _RawSlice(this.source, this.start, this.length, this.record);
  final _Source source;
  final int start;
  final int length;
  final int record;
}

class _ChunkPlan {
  _ChunkPlan(this.chunk);
  final _Chunk chunk;
  final items = <Object>[];
  final packets = <_Source, _JsonPacket>{};
  int size = 0;
}

class _BackupPlanningState {
  final storedFiles = <String>{};
  var packetNumber = 0;
}

_Source _diskSource(_Source source) => _Source(
  BackupEntry(
    source.entry.id,
    source.entry.kind,
    source.file.openRead,
    meta: source.entry.meta,
  ),
  source.file,
  source.size,
);

Future<_Source> _snapshotBackupEntry(
  BackupEntry entry,
  Directory directory,
  int number,
  BackupCancellation? cancellation, {
  void Function(int bytes)? onBytes,
  required _SpoolCrypto crypto,
}) async {
  final file = _SpoolFile('${directory.path}/source-$number', crypto);
  final digestSink = _DigestSink();
  final hash = sha256.startChunkedConversion(digestSink);
  try {
    await file.write(
      entry.open().map((bytes) {
        cancellation?.check();
        hash.add(bytes);
        onBytes?.call(bytes.length);
        return bytes;
      }),
    );
  } finally {
    hash.close();
  }
  final digest = digestSink.value;
  if (entry.records != null &&
      await sha256
              .bind(
                Stream.fromIterable(
                  entry.records!.map((record) => record.bytes),
                ),
              )
              .first !=
          digest) {
    throw const FileSystemException('Backup source changed after planning');
  }
  final second = await sha256
      .bind(
        entry.open().map((bytes) {
          cancellation?.check();
          onBytes?.call(bytes.length);
          return bytes;
        }),
      )
      .first;
  if (digest != second) {
    throw const FileSystemException('Backup source changed during export');
  }
  return _Source(entry, file, file.size);
}

Future<List<_Chunk>> _planBackupChunks(
  Map<String, _Source> sources,
  Directory directory,
  int limit,
  BackupCancellation? cancellation, {
  required _BackupPlanningState state,
  required _SpoolCrypto crypto,
  bool finishFiles = false,
}) async {
  final scopes = <String, List<_Source>>{};
  for (final source in sources.values) {
    if (source.entry.kind != 'attachment') {
      scopes.putIfAbsent(_scope(source.entry), () => []).add(source);
    }
  }
  final plans = <_ChunkPlan>[];
  final storedFiles = state.storedFiles;
  Future<void> scope(String id, List<_Source> members) async {
    final parts = <_ChunkPlan>[];
    _ChunkPlan next() {
      final plan = _ChunkPlan(_Chunk(id, id.split(':').first));
      plans.add(plan);
      parts.add(plan);
      return plan;
    }

    var current = next();
    for (final source in members) {
      var start = 0;
      var ordinal = 0;
      final headerSize = source.entry.jsonHeader == null
          ? 0
          : utf8.encode(jsonEncode(source.entry.jsonHeader)).length;
      final records =
          source.entry.records ??
          [
            BackupRecord(
              const [],
              files:
                  (source.entry.meta['files'] as List?)?.cast<String>() ??
                  const [],
            ),
          ];
      for (final record in records) {
        cancellation?.check();
        final rawLength = source.entry.records == null
            ? source.size
            : record.bytes.length;
        final files = <_Source>[];
        for (final fileId in record.files) {
          final file = sources[fileId];
          if (file != null &&
              !storedFiles.contains(fileId) &&
              !files.contains(file)) {
            files.add(file);
          }
        }
        final fileBytes = files.fold<int>(0, (n, file) => n + file.size);
        final structured = source.entry.jsonHeader != null;
        final standalone = structured
            ? headerSize + record.jsonLength
            : rawLength;
        var packet = current.packets[source];
        var additional = structured
            ? packet?.additional(record) ?? standalone
            : rawLength;
        final fits = standalone + fileBytes <= limit;
        if (fits && current.size + additional + fileBytes > limit) {
          current = next();
          packet = null;
          additional = standalone;
        }
        void span(_Source item, int offset, int length) {
          final uses = record.files.where(
            (fileId) => sources[fileId]?.entry.kind == 'attachment',
          );
          current.chunk.usesFiles.addAll(uses);
          if (length == 0 && item.entry.kind != 'file') {
            current.items.add(_RawSlice(item, offset, 0, ordinal));
          }
          var used = 0;
          while (used < length) {
            if (current.size == limit) current = next();
            current.chunk.usesFiles.addAll(uses);
            final count = min(limit - current.size, length - used);
            current.items.add(_RawSlice(item, offset + used, count, ordinal));
            current.size += count;
            used += count;
          }
        }

        if (!structured) {
          span(source, start, rawLength);
        } else if (standalone > limit || current.size + additional > limit) {
          // Only this record's JSON is reassembled. A large record+files run
          // may cross a boundary, but never combines a whole split history.
          final single = _JsonPacket(source, state.packetNumber++)
            ..firstRecord = ordinal;
          single.add(record);
          single.oversized = single.size > limit;
          span(await single.encode(directory, crypto), 0, single.size);
        } else {
          final created = packet == null;
          packet ??= _JsonPacket(source, state.packetNumber++)
            ..firstRecord = ordinal;
          if (created) {
            current.packets[source] = packet;
            current.items.add(packet);
          }
          final before = packet.size;
          packet.add(record);
          current.size += created ? packet.size : packet.size - before;
          current.chunk.usesFiles.addAll(
            record.files.where(
              (fileId) => sources[fileId]?.entry.kind == 'attachment',
            ),
          );
        }
        start += rawLength;
        for (final file in files) {
          storedFiles.add(file.entry.id);
          span(file, 0, file.size);
        }
        ordinal++;
      }
      if (start != source.size) throw const BackupCorruptException();
    }
    for (var part = 0; part < parts.length; part++) {
      parts[part].chunk.part = part;
      parts[part].chunk.parts = parts.length;
    }
  }

  for (final entry in scopes.entries) {
    await scope(entry.key, entry.value);
  }
  for (final source in finishFiles ? sources.values : const <_Source>[]) {
    if (source.entry.kind == 'attachment' &&
        !storedFiles.contains(source.entry.id)) {
      final owner = BackupEntry(
        source.entry.id,
        'file',
        source.entry.open,
        meta: {
          'files': [source.entry.id],
        },
      );
      final empty = _SpoolFile(
        '${directory.path}/empty-${plans.length}',
        crypto,
      );
      await empty.write(const Stream.empty());
      await scope('file:${source.entry.id}', [_Source(owner, empty, 0)]);
    }
  }
  for (final plan in plans) {
    final chunk = plan.chunk;
    for (final item in plan.items) {
      final _Source source;
      final int start, length, ordinal;
      if (item is _JsonPacket) {
        source = await item.encode(directory, crypto);
        start = 0;
        length = source.size;
        ordinal = item.firstRecord;
      } else {
        final raw = item as _RawSlice;
        source = _diskSource(raw.source);
        start = raw.start;
        length = raw.length;
        ordinal = raw.record;
      }
      chunk.segments.add({
        'id': source.entry.id,
        'kind': source.entry.kind,
        'record': ordinal,
        'meta': source.entry.meta,
        'offset': chunk.size,
        'start': start,
        'length': length,
        'size': source.size,
      });
      chunk.sources.add((source, start, length));
      chunk.size += length;
    }
    if (chunk.size != plan.size || chunk.size > limit) {
      throw const BackupCorruptException();
    }
  }
  return plans.map((plan) => plan.chunk).toList();
}

BackupEntry _secretEntry(Map<String, String> secrets, List<int> bytes) {
  final records = <BackupRecord>[];
  var index = 0;
  for (final entry in secrets.entries) {
    final member = utf8.encode(
      '${jsonEncode(entry.key)}:${jsonEncode(entry.value)}',
    );
    records.add(
      BackupRecord(
        [
          index == 0 ? 123 : 44,
          ...member,
          if (index == secrets.length - 1) 125,
        ],
        jsonPath: const [],
        jsonValue: {entry.key: entry.value},
        jsonLength: member.length,
      ),
    );
    index++;
  }
  return BackupEntry(
    'section:secrets',
    'secrets',
    () => Stream.value(bytes),
    records: records,
    jsonHeader: const {},
  );
}
