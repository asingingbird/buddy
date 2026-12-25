import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart';

import '../../data/db/database.dart';
import 'backup_v3_types.dart';

class BackupRestoreFiles {
  BackupRestoreFiles(this.database, this.support);
  final AppDatabase database;
  final Directory support;
  final paths = <File>[];
  final audioNames = <String, String>{};

  Future<String> missingAttachment() async {
    final random = Random.secure();
    final id = List.generate(
      24,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    await database
        .into(database.attachments)
        .insert(
          AttachmentsCompanion.insert(
            id: id,
            path: '$id.bin',
            mime: 'application/octet-stream',
            bytes: 0,
            createdAt: DateTime.now().millisecondsSinceEpoch,
          ),
        );
    return id;
  }

  /// Moves the staged attachment files into place. Each destination is
  /// appended to [installedFilesLog] BEFORE the file moves, so if the app dies
  /// before the import commits, the next import knows which files it put
  /// outside the staging folder and can remove them ([sweepInterrupted]).
  Future<Map<String, String>> install(
    List<StagedBackupEntry> entries, {
    File? installedFilesLog,
  }) async {
    final log = await installedFilesLog?.open(mode: FileMode.append);
    try {
      return await _install(entries, log);
    } finally {
      await log?.close();
    }
  }

  Future<Map<String, String>> _install(
    List<StagedBackupEntry> entries,
    RandomAccessFile? log,
  ) async {
    final ids = <String, String>{};
    final directory = await Directory(
      '${support.path}/attachments',
    ).create(recursive: true);
    final random = Random.secure();
    for (final entry in entries.where((entry) => entry.kind == 'attachment')) {
      final id = List.generate(
        24,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      final audio = entry.meta['callAudio'] == true;
      final name = audio ? '$id.wav' : '$id.bin';
      final target = audio
          ? await Directory(
              '${support.path}/call_audio',
            ).create(recursive: true)
          : directory;
      final destination = File('${target.path}/$name');
      paths.add(destination);
      if (log != null) {
        await log.writeString(
          '${audio ? 'call_audio' : 'attachments'}/$name\n',
        );
        await log.flush();
      }
      await entry.file.rename(destination.path);
      if (audio) {
        audioNames[entry.id] = name;
        continue;
      }
      await database
          .into(database.attachments)
          .insert(
            AttachmentsCompanion.insert(
              id: id,
              path: name,
              mime: entry.meta['mime'] as String? ?? 'application/octet-stream',
              bytes: await destination.length(),
              width: Value(entry.meta['width'] as int?),
              height: Value(entry.meta['height'] as int?),
              refCount: const Value(1),
              createdAt: DateTime.now().millisecondsSinceEpoch,
            ),
          );
      ids[entry.id] = id;
    }
    return ids;
  }

  Future<void> rollback() async {
    for (final file in paths) {
      if (await file.exists()) await file.delete();
    }
  }

  /// Removes the files an interrupted import moved into place but never
  /// committed: every file named in [log] that no database row refers to.
  /// A file the import did commit is referenced and stays.
  Future<void> sweepInterrupted(File log) async {
    if (!await log.exists()) return;
    final names = (await log.readAsLines()).where((l) => l.trim().isNotEmpty);
    if (names.isEmpty) return;
    final attachmentPaths = {
      for (final row in await database.select(database.attachments).get())
        row.path,
    };
    final audioPaths = {
      for (final row in await database.select(database.callTurns).get())
        if (row.audioPath != null)
          row.audioPath!.replaceAll('\\', '/').split('/').last,
    };
    for (final entry in names) {
      final slash = entry.indexOf('/');
      if (slash < 0) continue;
      final folder = entry.substring(0, slash);
      final name = entry.substring(slash + 1);
      // Only the two folders install() writes to, and only a bare file name:
      // the log sits in a folder the user could edit.
      if (name.isEmpty || name.contains('/') || name.contains('..')) continue;
      final referenced = switch (folder) {
        'attachments' => attachmentPaths.contains(name),
        'call_audio' => audioPaths.contains(name),
        _ => true,
      };
      if (referenced) continue;
      final file = File('${support.path}/$folder/$name');
      if (await file.exists()) await file.delete();
    }
  }
}
