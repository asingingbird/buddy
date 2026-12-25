import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import '../../core/log.dart';
import '../crypto/common_passwords.dart';
import '../crypto/passphrase_policy.dart';

import 'backup_container.dart';
import 'backup_crypto_worker.dart';
import 'backup_staging.dart';
import 'backup_v3_frames.dart';
import 'backup_v3_types.dart';

export 'backup_v3_frames.dart' show BackupKeyCache;
export 'backup_v3_types.dart';
part 'backup_v3_plan.dart';

/// PBKDF2-SHA256 rounds a new backup's key is derived with. Frames refuse a
/// backup under 100,000.
const backupDefaultIterations = 600000;

class BackupV3 {
  /// Remove older plaintext scratch, only under locked canonical app support.
  static Future<void> clearInterruptedExports(Directory support) async {
    try {
      if (!await support.exists()) return;
      await for (final entry in support.list(followLinks: false)) {
        if (entry is Directory &&
            entry.path
                .split(Platform.pathSeparator)
                .last
                .startsWith('backup-export-')) {
          try {
            await entry.delete(recursive: true);
          } on Object catch (error) {
            AppLog.warn('backup', 'Could not clear interrupted export: $error');
          }
        }
      }
    } on Object catch (error) {
      AppLog.warn('backup', 'Could not scan interrupted exports: $error');
    }
  }

  static Future<bool> matches(File file) async {
    final input = await file.open();
    try {
      final bytes = await input.read(5);
      return bytes.length == 5 &&
          List.generate(5, (i) => bytes[i] == backupV3Magic[i]).every((v) => v);
    } finally {
      await input.close();
    }
  }

  static Future<void> write(
    File file, {
    required String passphrase,
    required Map<String, dynamic> header,
    required Stream<BackupEntry> entries,
    Map<String, String> secrets = const {},
    int pieceSize = backupPieceLimit,
    int chunkLimit = backupChunkLimit,
    int iterations = backupDefaultIterations,
    bool useNativeCrypto = true,
    Directory? temporaryDirectory,
    BackupCancellation? cancellation,
    void Function(BackupProgress)? onProgress,
    BackupPlanningObserver? onPlanning,
    Future<List<int>> Function(List<int> bytes, int level)? encoder,
  }) async {
    cancellation?.check();
    onProgress?.call(
      const BackupProgress(phase: BackupPhase.preparing, fraction: 0),
    );
    await CommonPasswords.load();
    if (!isPassphraseStrongEnough(passphrase)) {
      throw ArgumentError('Passphrase is too weak');
    }
    if (pieceSize < 1 || pieceSize > backupPieceLimit) {
      throw ArgumentError.value(pieceSize);
    }
    if (chunkLimit < 1 || chunkLimit > backupChunkLimit) {
      throw ArgumentError.value(chunkLimit);
    }
    final temporary = await (temporaryDirectory ?? Directory.systemTemp)
        .createTemp('buddy-backup-body-');
    RandomAccessFile? output;
    BackupFrames? frames;
    var complete = false;
    final spoolCrypto = await _SpoolCrypto.start(useNativeCrypto);
    try {
      cancellation?.check();
      if (Platform.isLinux || Platform.isMacOS) {
        final result = await Process.run('chmod', ['700', temporary.path]);
        if (result.exitCode != 0) {
          throw const FileSystemException('Cannot secure backup spool');
        }
      }
      // Collect descriptors only. A lazy source materializes its payload just
      // before this scope is verified/planned, and no record layout is retained
      // after its packets have been spooled.
      final descriptors = <String, BackupEntry>{};
      await for (final entry in entries) {
        cancellation?.check();
        if (descriptors.containsKey(entry.id)) {
          throw const BackupCorruptException();
        }
        descriptors[entry.id] = entry;
      }
      final previewBytes = (header['entries'] as List? ?? const []).fold<int>(
        0,
        (sum, entry) => sum + ((entry as Map)['bytes'] as int? ?? 0),
      );
      final expectedSnapshotBytes =
          (previewBytes > 0 ? previewBytes : backupChunkLimit) * 2;
      var snapshotBytes = 0;
      void preparationBytes(int bytes) {
        snapshotBytes += bytes;
        onProgress?.call(
          BackupProgress(
            phase: BackupPhase.preparing,
            completedBytes: snapshotBytes,
            fraction:
                .25 * (snapshotBytes / expectedSnapshotBytes).clamp(0.0, 1.0),
          ),
        );
      }

      final scopes = <String, List<BackupEntry>>{};
      final fileSources = <String, _Source>{};
      final sources = <String, _Source>{};
      var sourceNumber = 0;
      for (final entry in descriptors.values) {
        if (entry.kind == 'attachment') {
          fileSources[entry.id] = _diskSource(
            await _snapshotBackupEntry(
              entry,
              temporary,
              sourceNumber++,
              cancellation,
              onBytes: preparationBytes,
              crypto: spoolCrypto,
            ),
          );
        } else {
          scopes.putIfAbsent(_scope(entry), () => []).add(entry);
        }
      }
      if (secrets.isNotEmpty) {
        final entry = _secretEntry(secrets, utf8.encode(jsonEncode(secrets)));
        scopes.putIfAbsent('providers', () => []).add(entry);
      }
      descriptors.clear();
      final chunks = <_Chunk>[];
      final state = _BackupPlanningState();
      final orderedScopes = scopes.entries.toList()
        ..sort(
          (a, b) => backupKind(
            a.key.split(':').first,
          ).index.compareTo(backupKind(b.key.split(':').first).index),
        );
      for (final scope in orderedScopes) {
        final working = <String, _Source>{};
        var liveBytes = 0;
        try {
          for (final descriptor in scope.value) {
            cancellation?.check();
            final entry = await descriptor.materialize();
            if (entry.id != descriptor.id || entry.kind != descriptor.kind) {
              throw const BackupCorruptException();
            }
            if (onPlanning != null) {
              liveBytes +=
                  entry.records?.fold<int>(
                    0,
                    (bytes, record) =>
                        bytes + record.bytes.length + record.jsonLength,
                  ) ??
                  0;
              onPlanning(scope.key, liveBytes);
            }
            for (final file in entry.dependencies) {
              if (file.kind != 'attachment') {
                throw const BackupCorruptException();
              }
              if (!fileSources.containsKey(file.id)) {
                fileSources[file.id] = _diskSource(
                  await _snapshotBackupEntry(
                    file,
                    temporary,
                    sourceNumber++,
                    cancellation,
                    onBytes: preparationBytes,
                    crypto: spoolCrypto,
                  ),
                );
              }
            }
            working[entry.id] = await _snapshotBackupEntry(
              entry,
              temporary,
              sourceNumber++,
              cancellation,
              onBytes: preparationBytes,
              crypto: spoolCrypto,
            );
          }
          chunks.addAll(
            await _planBackupChunks(
              {...fileSources, ...working},
              temporary,
              chunkLimit,
              cancellation,
              state: state,
              crypto: spoolCrypto,
            ),
          );
          for (final source in working.values) {
            sources[source.entry.id] = _diskSource(source);
          }
        } finally {
          working.clear();
          scope.value.clear();
          onPlanning?.call(scope.key, 0);
        }
      }
      chunks.addAll(
        await _planBackupChunks(
          fileSources,
          temporary,
          chunkLimit,
          cancellation,
          state: state,
          finishFiles: true,
          crypto: spoolCrypto,
        ),
      );
      final totalPlaintext = chunks.fold<int>(
        0,
        (sum, chunk) => sum + chunk.size,
      );
      onProgress?.call(
        BackupProgress(
          phase: BackupPhase.preparing,
          fraction: .25,
          completedBytes: snapshotBytes,
          totalBytes: snapshotBytes + totalPlaintext,
        ),
      );
      output = await file.open(mode: FileMode.write);
      frames = await BackupFrames.create(
        output,
        passphrase,
        iterations,
        useNativeCrypto: useNativeCrypto,
      );
      final prefixLength = await output.position();
      final compressed = File('${temporary.path}/compressed');
      final spool = await compressed.open(mode: FileMode.write);
      var processedPlaintext = 0;
      final scopeIds = <BackupKind, Map<String, int>>{};
      for (final chunk in chunks) {
        final ids = scopeIds.putIfAbsent(backupKind(chunk.kind), () => {});
        ids.putIfAbsent(chunk.scope, () => ids.length + 1);
      }
      var bodyLength = 0;
      // Stored lengths determine the header's frame count and therefore every
      // encryption nonce. Spool under Preparing, then report each history once
      // across its complete encryption pass instead of replaying its counter.
      try {
        for (var number = 0; number < chunks.length; number++) {
          final chunk = chunks[number];
          final digest = _DigestSink();
          final hash = sha256.startChunkedConversion(digest);
          chunk.offset = bodyLength;
          var pieceOffset = 0;
          await for (final piece in backupPieces(chunk.open(), pieceSize)) {
            cancellation?.check();
            hash.add(piece);
            final level = chunk.compressionLevel(pieceOffset, piece.length);
            final bytes =
                await (encoder?.call(piece, level) ??
                    frames.compress(piece, level: level));
            pieceOffset += piece.length;
            processedPlaintext += piece.length;
            chunk.compressedLengths.add(bytes.length);
            await spool.writeFrom(await spoolCrypto.encryptCompressed(bytes));
            bodyLength += bytes.length + 33;
            onProgress?.call(
              BackupProgress(
                phase: BackupPhase.preparing,
                completedBytes: snapshotBytes + processedPlaintext,
                totalBytes: snapshotBytes + totalPlaintext,
                fraction:
                    .25 + .15 * processedPlaintext / max(1, totalPlaintext),
              ),
            );
          }
          hash.close();
          chunk.digest = digest.value.toString();
          chunk.length = bodyLength - chunk.offset;
        }
      } finally {
        await spool.close();
      }
      final previews = <String, Map<String, dynamic>>{
        for (final raw in header['entries'] as List? ?? const [])
          if (raw is Map<String, dynamic>) '${raw['kind']}:${raw['id']}': raw,
      };
      final histories = <Map<String, dynamic>>[];
      for (final source in sources.values) {
        if (!const {'chat', 'drawing', 'call'}.contains(source.entry.kind)) {
          continue;
        }
        final scope = _scope(source.entry);
        histories.add({
          ...?previews[scope],
          'id': scope.substring(source.entry.kind.length + 1),
          'kind': source.entry.kind,
          'title':
              previews[scope]?['title'] ?? source.entry.meta['title'] ?? '',
          'bytes': previews[scope]?['bytes'] ?? source.size,
        });
      }
      var headerPieces = 1;
      late List<Uint8List> encodedHeader;
      while (true) {
        var firstFrame = headerPieces;
        final index = <Map<String, dynamic>>[];
        for (final chunk in chunks) {
          index.add(chunk.index(firstFrame));
          firstFrame += chunk.compressedLengths.length;
        }
        final bytes = utf8.encode(
          jsonEncode({
            ...header,
            'format': 3,
            'sections': {
              'settings': scopes.containsKey('settings'),
              'providers': scopes.containsKey('providers'),
              'secrets': secrets.isNotEmpty,
            },
            'entries': histories,
            'secretCount': secrets.length,
            'chunkCount': chunks.length,
            'bodyLength': bodyLength,
            'index': index,
          }),
        );
        encodedHeader = await backupPieces(
          Stream.value(bytes),
          pieceSize,
        ).toList();
        if (encodedHeader.length == headerPieces) break;
        headerPieces = encodedHeader.length;
      }
      // Encrypt the body first, with the final file-order frame numbers.
      final body = await File(
        '${temporary.path}/body',
      ).open(mode: FileMode.write);
      final reader = await compressed.open();
      final destination = frames.file;
      frames.file = body;
      frames.index = headerPieces;
      var compressedOffset = 0;
      var encryptedPlaintext = 0;
      void exporting(_Chunk chunk) {
        final kind = backupKind(chunk.kind);
        final ids = scopeIds[kind]!;
        onProgress?.call(
          BackupProgress(
            phase: BackupPhase.exporting,
            kind: kind,
            current: ids[chunk.scope]!,
            total: ids.length,
            includesKeys: secrets.isNotEmpty,
            completedBytes: encryptedPlaintext,
            totalBytes: totalPlaintext,
            fraction: .4 + .55 * encryptedPlaintext / max(1, totalPlaintext),
          ),
        );
      }

      try {
        for (var number = 0; number < chunks.length; number++) {
          final chunk = chunks[number];
          frames.chunk = number;
          exporting(chunk);
          for (var piece = 0; piece < chunk.compressedLengths.length; piece++) {
            cancellation?.check();
            frames.piece = piece;
            final length = chunk.compressedLengths[piece];
            await reader.setPosition(compressedOffset);
            final bytes = await backupRead(reader, length + 16);
            await frames.write(3, await spoolCrypto.decryptCompressed(bytes));
            compressedOffset += length + 16;
            encryptedPlaintext += min(
              pieceSize,
              chunk.size - piece * pieceSize,
            );
            exporting(chunk);
          }
        }
      } finally {
        frames.file = destination;
        await reader.close();
        await body.close();
      }
      frames.index = 0;
      frames.chunk = -1;
      await destination.setPosition(prefixLength);
      for (var piece = 0; piece < encodedHeader.length; piece++) {
        cancellation?.check();
        frames.piece = piece;
        final bytes = await frames.compress(encodedHeader[piece]);
        await frames.write(1, [
          if (piece == 0) ...backupInteger(headerPieces, 4),
          ...bytes,
        ]);
      }
      var savedBytes = 0;
      await for (final bytes in File('${temporary.path}/body').openRead()) {
        cancellation?.check();
        await destination.writeFrom(bytes);
        savedBytes += bytes.length;
        onProgress?.call(
          BackupProgress(
            phase: BackupPhase.saving,
            completedBytes: encryptedPlaintext,
            totalBytes: totalPlaintext,
            fraction: .95 + .05 * savedBytes / max(1, bodyLength),
          ),
        );
      }
      await destination.flush();
      onProgress?.call(
        BackupProgress(
          phase: BackupPhase.saving,
          fraction: 1,
          completedBytes: totalPlaintext,
          totalBytes: totalPlaintext,
        ),
      );
      complete = true;
    } finally {
      await frames?.dispose();
      spoolCrypto.dispose();
      await output?.close();
      await temporary.delete(recursive: true);
      if (!complete && await file.exists()) await file.delete();
    }
  }

  static Future<Map<String, dynamic>> _header(BackupFrames frames) async {
    final bytes = BytesBuilder(copy: false);
    var count = 1;
    for (var piece = 0; piece < count; piece++) {
      frames.piece = piece;
      final (type, raw) = await frames.read();
      if (type != 1) throw const BackupCorruptException();
      var compressed = raw;
      if (piece == 0) {
        if (raw.length < 4) throw const BackupCorruptException();
        count = ByteData.sublistView(
          Uint8List.fromList(raw),
          0,
          4,
        ).getUint32(0, Endian.little);
        if (count < 1 || count > (await frames.file.length()) ~/ 33) {
          throw const BackupCorruptException();
        }
        compressed = raw.sublist(4);
      }
      bytes.add(await frames.inflate(compressed));
    }
    final header = backupJson(bytes.takeBytes());
    _validateIndex(header, frames.index);
    if (await frames.file.position() + (header['bodyLength'] as int) !=
        await frames.file.length()) {
      throw const BackupCorruptException();
    }
    return header;
  }

  static Future<Map<String, dynamic>> preview(
    File file,
    String passphrase, {
    BackupKeyCache? keyCache,
    bool useNativeCrypto = true,
  }) async {
    final input = await file.open();
    BackupFrames? frames;
    try {
      frames = await BackupFrames.open(
        input,
        passphrase,
        keyCache: keyCache,
        useNativeCrypto: useNativeCrypto,
      );
      return await _header(frames);
    } on FormatException {
      throw const BackupCorruptException();
    } on TypeError {
      throw const BackupCorruptException();
    } on RangeError {
      throw const BackupCorruptException();
    } finally {
      await frames?.dispose();
      await input.close();
    }
  }

  static Future<StagedBackup> stage(
    File file,
    String passphrase,
    Directory support, {
    Set<String>? scopes,
    bool restoreSecrets = true,
    BackupKeyCache? keyCache,
    bool useNativeCrypto = true,
    BackupCancellation? cancellation,
    void Function(BackupProgress)? onProgress,
  }) async {
    final directory = await resetImportStaging(support);
    RandomAccessFile? input;
    BackupFrames? frames;
    var complete = false;
    try {
      if (Platform.isLinux || Platform.isMacOS) {
        final result = await Process.run('chmod', ['700', directory.path]);
        if (result.exitCode != 0) {
          throw const FileSystemException('Cannot secure import staging');
        }
      }
      cancellation?.check();
      onProgress?.call(
        const BackupProgress(phase: BackupPhase.checking, fraction: 0),
      );
      input = await file.open();
      frames = await BackupFrames.open(
        input,
        passphrase,
        keyCache: keyCache,
        useNativeCrypto: useNativeCrypto,
      );
      final header = await _header(frames);
      final bodyStart = await input.position();
      final index = (header['index'] as List).cast<Map<String, dynamic>>();
      final selected = <int>{};
      final selectedRecords = <int>{};
      final wantedEntries = <String>{};
      final wantedFiles = <String>{};
      for (var number = 0; number < index.length; number++) {
        final chunk = index[number];
        if (scopes != null && !scopes.contains(chunk['scope'])) continue;
        selected.add(number);
        selectedRecords.add(number);
        for (final raw in chunk['records'] as List) {
          final record = raw as Map<String, dynamic>;
          if (restoreSecrets || record['kind'] != 'secrets') {
            wantedEntries.add(_segmentKey(record, chunk['scope'] as String));
          }
        }
        wantedFiles.addAll((chunk['usesFiles'] as List).cast<String>());
      }
      for (var number = 0; number < index.length; number++) {
        for (final raw in index[number]['files'] as List) {
          final segment = raw as Map<String, dynamic>;
          if (wantedFiles.contains(segment['id'])) selected.add(number);
        }
      }
      final totalBytes = selected.fold<int>(
        0,
        (sum, number) => sum + (index[number]['size'] as int),
      );
      var checkedBytes = 0;
      onProgress?.call(
        BackupProgress(
          phase: BackupPhase.checking,
          fraction: 0,
          totalBytes: totalBytes,
        ),
      );
      final entries = <String, StagedBackupEntry>{};
      final written = <String, int>{};
      final secrets = <String, String>{};
      // The secrets packet is assembled in memory only. Decrypted chunks are
      // routed straight into the wanted entries, never into a chunk file, so
      // no staging file holds API keys, even with keys off or after a kill.
      final secretBytes = <String, BytesBuilder>{};
      final secretSizes = <String, int>{};
      for (final number in selected.toList()..sort()) {
        cancellation?.check();
        final chunk = index[number];
        await input.setPosition(bodyStart + (chunk['offset'] as int));
        frames.index = chunk['firstFrame'] as int;
        frames.chunk = number;
        // Validated: segments tile the chunk exactly, in offset order.
        final routes = <_StagingRoute>[];
        for (final raw in [
          ...chunk['records'] as List,
          ...chunk['files'] as List,
        ]) {
          final segment = raw as Map<String, dynamic>;
          final id = segment['id'] as String;
          final key = _segmentKey(segment, chunk['scope'] as String);
          final kind = segment['kind'] as String;
          final route = _StagingRoute(
            segment['offset'] as int,
            segment['length'] as int,
          );
          routes.add(route);
          if (kind == 'attachment'
              ? !wantedFiles.contains(id)
              : !selectedRecords.contains(number) ||
                    !wantedEntries.contains(key)) {
            continue;
          }
          if ((written[key] ?? 0) != segment['start']) {
            throw const BackupCorruptException();
          }
          written[key] = (written[key] ?? 0) + route.length;
          if (kind == 'secrets') {
            route.memory = secretBytes.putIfAbsent(key, BytesBuilder.new);
            secretSizes[key] = segment['size'] as int;
            continue;
          }
          final entry = entries.putIfAbsent(
            key,
            () => StagedBackupEntry(
              id,
              kind,
              segment['meta'] as Map<String, dynamic>,
              File('${directory.path}/entry-${entries.length}'),
              chunk: number,
              size: segment['size'] as int,
            ),
          );
          route.file = entry.file;
          // An empty entry still exists as an empty file.
          await entry.file.writeAsBytes(const [], mode: FileMode.append);
        }
        routes.sort((a, b) => a.offset.compareTo(b.offset));
        final digest = _DigestSink();
        final hash = sha256.startChunkedConversion(digest);
        var size = 0;
        var route = 0;
        RandomAccessFile? output;
        File? outputFile;
        try {
          for (var piece = 0; piece < (chunk['frames'] as int); piece++) {
            cancellation?.check();
            frames.piece = piece;
            final (type, compressed) = await frames.read();
            if (type != 3 ||
                await input.position() >
                    bodyStart +
                        (chunk['offset'] as int) +
                        (chunk['length'] as int)) {
              throw const BackupCorruptException();
            }
            final clear = await frames.inflate(compressed);
            if (size + clear.length > (chunk['size'] as int)) {
              throw const BackupCorruptException();
            }
            hash.add(clear);
            var at = 0;
            while (at < clear.length) {
              while (routes[route].end <= size) {
                route++;
              }
              final target = routes[route];
              final take = min(clear.length - at, target.end - size);
              if (target.memory case final memory?) {
                memory.add(clear.sublist(at, at + take));
              } else if (target.file case final file?) {
                if (!identical(file, outputFile)) {
                  await output?.close();
                  output = null;
                  output = await file.open(mode: FileMode.append);
                  outputFile = file;
                }
                await output!.writeFrom(clear, at, at + take);
              }
              at += take;
              size += take;
            }
            checkedBytes += clear.length;
            onProgress?.call(
              BackupProgress(
                phase: BackupPhase.checking,
                completedBytes: checkedBytes,
                totalBytes: totalBytes,
                fraction: .8 * checkedBytes / max(1, totalBytes),
              ),
            );
          }
        } finally {
          hash.close();
          await output?.close();
        }
        if (size != chunk['size'] ||
            digest.value.toString() != chunk['sha256'] ||
            await input.position() !=
                bodyStart +
                    (chunk['offset'] as int) +
                    (chunk['length'] as int)) {
          throw const BackupCorruptException();
        }
        cancellation?.check();
      }
      for (final entry in entries.entries) {
        if (written[entry.key] != entry.value.size) {
          throw const BackupCorruptException();
        }
      }
      for (final MapEntry(:key, :value) in secretBytes.entries) {
        if (written[key] != secretSizes[key] || value.length != written[key]) {
          throw const BackupCorruptException();
        }
        final values = backupJson(value.takeBytes()).cast<String, String>();
        if (values.keys.any(secrets.containsKey)) {
          throw const BackupCorruptException();
        }
        secrets.addAll(values);
      }
      cancellation?.check();
      onProgress?.call(
        BackupProgress(
          phase: BackupPhase.checking,
          fraction: .8,
          completedBytes: checkedBytes,
          totalBytes: totalBytes,
        ),
      );
      complete = true;
      return StagedBackup(directory, header, entries.values.toList(), secrets);
    } on FormatException {
      throw const BackupCorruptException();
    } on TypeError {
      throw const BackupCorruptException();
    } on RangeError {
      throw const BackupCorruptException();
    } finally {
      await frames?.dispose();
      await input?.close();
      if (!complete) await directory.delete(recursive: true);
    }
  }
}

String _scope(BackupEntry entry) {
  if (entry.meta['scope'] case final String scope) return scope;
  if (const {'settings', 'agents', 'savedWords'}.contains(entry.kind)) {
    return 'settings';
  }
  if (const {
    'providers',
    'models',
    'tags',
    'websearch',
    'mcpServers',
    'secrets',
  }.contains(entry.kind)) {
    return 'providers';
  }
  if (const {'chat', 'drawing', 'call'}.contains(entry.kind)) {
    return entry.id.startsWith('${entry.kind}:')
        ? entry.id
        : '${entry.kind}:${entry.id}';
  }
  return entry.id;
}

/// Where one segment of a chunk being staged goes: an entry file, the
/// in-memory secrets packet, or nowhere (not selected).
class _StagingRoute {
  _StagingRoute(this.offset, this.length);
  final int offset;
  final int length;
  int get end => offset + length;
  File? file;
  BytesBuilder? memory;
}

class _Source {
  const _Source(this.entry, this.file, this.size);
  final BackupEntry entry;
  final _SpoolFile file;
  final int size;
}

class _Chunk {
  _Chunk(this.scope, this.kind);
  final String scope;
  final String kind;
  final segments = <Map<String, dynamic>>[];
  final sources = <(_Source, int, int)>[];
  final compressedLengths = <int>[];
  final usesFiles = <String>{};
  int size = 0, offset = 0, length = 0, part = 0, parts = 1;
  String digest = '';
  int _compressionSource = 0, _compressionPosition = 0;
  int compressionLevel(int offset, int length) {
    var compressed = 0;
    // Pieces arrive in order; retaining the cursor avoids rescanning a large
    // history's preceding record segments for every piece.
    while (_compressionSource < sources.length) {
      final (source, _, size) = sources[_compressionSource];
      final end = _compressionPosition + size;
      final mime = source.entry.meta['mime'] as String? ?? '';
      if (source.entry.kind == 'attachment' && _alreadyCompressed(mime)) {
        compressed += max(
          0,
          min(end, offset + length) - max(_compressionPosition, offset),
        );
      }
      if (end > offset + length) break;
      _compressionPosition = end;
      _compressionSource++;
      if (end == offset + length) break;
    }
    return compressed * 10 >= length * 9 ? 0 : -1;
  }

  Stream<List<int>> open() async* {
    for (final (source, start, length) in sources) {
      yield* source.file.openRead(start, start + length);
    }
  }

  Map<String, dynamic> index(int firstFrame) => {
    'scope': scope,
    'kind': kind,
    'part': part,
    'parts': parts,
    'offset': offset,
    'length': length,
    'size': size,
    'firstFrame': firstFrame,
    'frames': compressedLengths.length,
    'sha256': digest,
    'records': segments.where((s) => s['kind'] != 'attachment').toList(),
    'files': segments.where((s) => s['kind'] == 'attachment').toList(),
    'usesFiles': usesFiles.toList(),
  };
}

bool _alreadyCompressed(String mime) =>
    mime.startsWith('video/') ||
    const {
      'image/jpeg',
      'image/png',
      'image/webp',
      'image/gif',
      'image/heic',
      'image/heif',
      'image/avif',
      'audio/mpeg',
      'audio/mp4',
      'audio/aac',
      'audio/ogg',
      'audio/opus',
      'audio/webm',
      'audio/flac',
      'application/zip',
      'application/gzip',
      'application/x-7z-compressed',
      'application/x-rar-compressed',
    }.contains(mime);

class _DigestSink implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

void _validateIndex(Map<String, dynamic> header, int firstFrame) {
  // `created` is optional, as a backup without it unlocks; Restore's file
  // card reads it as a String (DATA-49 line 1), as the history list reads an
  // entry's `sessionKind` (REG-250 line 1).
  final created = header['created'];
  if (header['format'] != 3 ||
      header['bodyLength'] is! int ||
      header['chunkCount'] is! int ||
      header['index'] is! List ||
      (created != null && created is! String)) {
    throw const BackupCorruptException();
  }
  final index = (header['index'] as List).cast<Map<String, dynamic>>();
  if (index.length != header['chunkCount']) {
    throw const BackupCorruptException();
  }
  var offset = 0;
  final parts = <String, int>{};
  final totals = <String, int>{};
  final positions = <String, int>{};
  final entrySizes = <String, int>{};
  for (final chunk in index) {
    for (final field in [
      'part',
      'parts',
      'offset',
      'length',
      'size',
      'firstFrame',
      'frames',
    ]) {
      if (chunk[field] is! int || (chunk[field] as int) < 0) {
        throw const BackupCorruptException();
      }
    }
    final scope = chunk['scope'] as String;
    if (chunk['kind'] is! String ||
        chunk['sha256'] is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(chunk['sha256'] as String) ||
        (chunk['size'] as int) > backupChunkLimit ||
        chunk['offset'] != offset ||
        chunk['firstFrame'] != firstFrame ||
        chunk['part'] != (parts[scope] ?? 0) ||
        (chunk['parts'] as int) < 1 ||
        (totals[scope] != null && totals[scope] != chunk['parts'])) {
      throw const BackupCorruptException();
    }
    parts[scope] = (parts[scope] ?? 0) + 1;
    totals[scope] = chunk['parts'] as int;
    offset += chunk['length'] as int;
    firstFrame += chunk['frames'] as int;
    final segments =
        [
            ...chunk['records'] as List,
            ...chunk['files'] as List,
          ].cast<Map<String, dynamic>>().toList()
          ..sort((a, b) => (a['offset'] as int).compareTo(b['offset'] as int));
    var size = 0;
    for (final segment in segments) {
      final id = _segmentKey(segment, scope);
      for (final field in ['offset', 'start', 'length', 'size']) {
        if (segment[field] is! int || (segment[field] as int) < 0) {
          throw const BackupCorruptException();
        }
      }
      if (segment['kind'] is! String ||
          segment['record'] is! int ||
          (segment['record'] as int) < 0 ||
          segment['meta'] is! Map<String, dynamic> ||
          segment['offset'] != size ||
          segment['start'] != (positions[id] ?? 0) ||
          (entrySizes[id] != null && entrySizes[id] != segment['size']) ||
          (segment['start'] as int) + (segment['length'] as int) >
              (segment['size'] as int)) {
        throw const BackupCorruptException();
      }
      final meta = segment['meta'] as Map<String, dynamic>;
      if (meta['packet'] != null &&
          (meta['packet'] is! int || (meta['packet'] as int) < 0)) {
        throw const BackupCorruptException();
      }
      if (meta['oversizedRecord'] == true && meta['jsonRecords'] != 1) {
        throw const BackupCorruptException();
      }
      size += segment['length'] as int;
      positions[id] = (positions[id] ?? 0) + (segment['length'] as int);
      entrySizes[id] = segment['size'] as int;
    }
    if (size != chunk['size'] ||
        ((chunk['size'] as int) > 0 && (chunk['frames'] as int) < 1) ||
        (chunk['length'] as int) < (chunk['frames'] as int) * 33 ||
        (chunk['length'] as int) >
            (chunk['frames'] as int) * (backupFrameLimit + 33)) {
      throw const BackupCorruptException();
    }
    (chunk['usesFiles'] as List).cast<String>();
  }
  if (offset != header['bodyLength'] ||
      parts.entries.any((e) => totals[e.key] != e.value) ||
      positions.entries.any((e) => entrySizes[e.key] != e.value)) {
    throw const BackupCorruptException();
  }
  _validatePreviewScopes(header, index);
}

void _validatePreviewScopes(
  Map<String, dynamic> header,
  List<Map<String, dynamic>> index,
) {
  final sections = header['sections'] as Map<String, dynamic>;
  final shown = <String>{};
  for (final raw in header['entries'] as List) {
    final entry = raw as Map<String, dynamic>;
    final kind = entry['kind'] as String;
    final id = entry['id'] as String;
    // `sessionKind` (DATA-47.1) and `textBytes` are optional, since a backup
    // made before them has none; Restore's history list reads them as a
    // String and an int (REG-250 line 1).
    final sessionKind = entry['sessionKind'];
    final textBytes = entry['textBytes'];
    if (entry['title'] is! String ||
        entry['bytes'] is! int ||
        (entry['bytes'] as int) < 0 ||
        (sessionKind != null && sessionKind is! String) ||
        (textBytes != null && (textBytes is! int || textBytes < 0))) {
      throw const BackupCorruptException();
    }
    if (!const {'chat', 'drawing', 'call'}.contains(kind) ||
        !shown.add('$kind:$id')) {
      throw const BackupCorruptException();
    }
  }
  final histories = <String>{};
  var hasSecrets = false;
  for (final chunk in index) {
    final scope = chunk['scope'] as String;
    final kind = chunk['kind'] as String;
    if (scope == 'settings' || scope == 'providers') {
      if (sections[scope] != true || kind != scope) {
        throw const BackupCorruptException();
      }
    } else if (const {'chat', 'drawing', 'call'}.contains(kind)) {
      if (!shown.contains(scope) || !scope.startsWith('$kind:')) {
        throw const BackupCorruptException();
      }
      histories.add(scope);
    } else if (kind != 'file' || !scope.startsWith('file:')) {
      throw const BackupCorruptException();
    }
    for (final raw in chunk['files'] as List) {
      if ((raw as Map)['kind'] != 'attachment') {
        throw const BackupCorruptException();
      }
    }
    for (final raw in chunk['records'] as List) {
      final record = raw as Map<String, dynamic>;
      final recordKind = record['kind'] as String;
      final allowed = scope == 'settings'
          ? const {'settings', 'agents', 'savedWords'}
          : scope == 'providers'
          ? const {
              'providers',
              'models',
              'tags',
              'websearch',
              'mcpServers',
              'secrets',
              'settings',
            }
          : {kind};
      if (!allowed.contains(recordKind)) throw const BackupCorruptException();
      if (recordKind == 'settings' &&
          scope == 'providers' &&
          (record['meta'] as Map)['scope'] != 'providers') {
        throw const BackupCorruptException();
      }
      if (recordKind == 'secrets') {
        hasSecrets = true;
        if (sections['secrets'] != true) throw const BackupCorruptException();
      }
      if (const {'chat', 'drawing', 'call'}.contains(kind)) {
        final id = record['id'] as String;
        if ((id.startsWith('$kind:') ? id : '$kind:$id') != scope) {
          throw const BackupCorruptException();
        }
      }
    }
  }
  final scopes = index.map((chunk) => chunk['scope']).toSet();
  for (final group in ['settings', 'providers']) {
    if (sections[group] != scopes.contains(group)) {
      throw const BackupCorruptException();
    }
  }
  if (sections['secrets'] != hasSecrets) throw const BackupCorruptException();
  if (histories.length != shown.length ||
      (header['secretCount'] as int) < 0 ||
      ((header['secretCount'] as int) > 0 && !hasSecrets)) {
    throw const BackupCorruptException();
  }
}

String _segmentKey(Map<String, dynamic> segment, String scope) =>
    segment['kind'] == 'attachment'
    ? jsonEncode(['file', segment['id']])
    : jsonEncode([
        scope,
        segment['kind'],
        segment['id'],
        (segment['meta'] as Map)['packet'],
      ]);
