import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/common.dart';
import 'package:sqlite3/sqlite3.dart' show sqlite3, OpenMode;

/// Keeps a copy of the database from before each schema upgrade.
///
/// An upgrade rewrites tables in place. If it fails half-way, or a later
/// version turns out to have a bug that damages data, the copy is the only way
/// back to the user's history. The copy is taken with `VACUUM INTO`, which
/// writes a consistent, compact snapshot of committed data without copying
/// transient rollback-journal files.
abstract final class PreMigrationBackup {
  /// Recovery copies expire only after a successful database open, counted
  /// from the open that upgraded past them.
  static const retention = Duration(days: 7);

  /// Copies [db] to `<name>.v<version>.bak` beside
  /// the database file when its stored schema version is older than
  /// [targetVersion].
  ///
  /// Does nothing for a new database (version 0), an in-memory one, or one
  /// already at [targetVersion]. Never throws: a failed backup must not stop
  /// the app from opening.
  static void run(
    CommonDatabase db, {
    required int targetVersion,
    DateTime? now,
  }) {
    try {
      final path = _mainFile(db);
      if (path == null) return;
      final name = p.basename(path);
      final dir = Directory(p.dirname(path));
      final current = db.userVersion;
      if (current == 0 || current >= targetVersion) return;
      dir.createSync(recursive: true);
      final target = p.join(dir.path, '$name.v$current.bak');
      final existing = File(target);
      if (existing.existsSync()) {
        final copy = sqlite3.open(target, mode: OpenMode.readOnly);
        var usable = false;
        try {
          usable =
              copy.userVersion == current &&
              copy
                  .select('PRAGMA quick_check')
                  .every((row) => row.values.single == 'ok');
        } on SqliteException {
          usable = false;
        } finally {
          copy.close();
        }
        if (usable) return;
        existing.deleteSync();
        final age = File('$target.created');
        if (age.existsSync()) age.deleteSync();
        final journal = File('$target-journal');
        if (journal.existsSync()) journal.deleteSync();
      }
      final temporary = '$target.tmp';
      for (final path in [temporary, '$temporary-journal']) {
        final stale = File(path);
        if (stale.existsSync()) stale.deleteSync();
      }
      db.execute('VACUUM INTO ?', [temporary]);
      // Record creation independently of the file's mutable mtime. Publish the
      // timestamp first so an interrupted rename never makes an unaged copy.
      File('$target.created').writeAsStringSync(
        (now ?? DateTime.now()).toUtc().toIso8601String(),
        flush: true,
      );
      File(temporary).renameSync(target);
    } on Object {
      // Opening the database matters more than keeping a copy.
    }
  }

  /// Path of the database's main file, or null when it is in memory.
  static String? _mainFile(CommonDatabase db) {
    for (final row in db.select('PRAGMA database_list')) {
      if (row['name'] == 'main') {
        final file = row['file'] as String?;
        return (file == null || file.isEmpty) ? null : file;
      }
    }
    return null;
  }

  /// The `<name>.v<version>.bak` copies in [dir].
  static List<File> _copies(Directory dir, String name) {
    if (!dir.existsSync()) return const [];
    return [
      for (final f in dir.listSync(followLinks: false).whereType<File>())
        if (RegExp(
          '^${RegExp.escape(name)}\\.v\\d+\\.bak\$',
        ).hasMatch(p.basename(f.path)))
          f,
    ];
  }

  /// Called after Drift has opened and, if necessary, upgraded the schema.
  /// [upgradedFrom] is the schema version this open upgraded from, if any.
  /// That upgrade's copy gets its record restamped to now, once, so it keeps
  /// [retention] on a working schema however long the upgrade kept failing.
  /// Existing copies without an age record receive one recovery window from
  /// their first successful open: their actual creation time is unknowable.
  /// Restoring/copying the live database never changes these per-copy records.
  static void expire(String databasePath, {int? upgradedFrom, DateTime? now}) {
    if (databasePath.isEmpty) return; // in-memory database
    final instant = (now ?? DateTime.now()).toUtc();
    final dir = Directory(p.dirname(databasePath));
    final name = p.basename(databasePath);
    final upgraded = upgradedFrom == null ? null : '$name.v$upgradedFrom.bak';
    try {
      for (final copy in _copies(dir, name)) {
        try {
          final age = File('${copy.path}.created');
          if (!age.existsSync() || p.basename(copy.path) == upgraded) {
            age.writeAsStringSync(instant.toIso8601String(), flush: true);
            continue;
          }
          final created = DateTime.tryParse(
            age.readAsStringSync().trim(),
          )?.toUtc();
          // An invalid record cannot extend retention indefinitely.
          if (created == null || instant.difference(created) > retention) {
            copy.deleteSync();
            for (final suffix in ['.created', '-journal']) {
              final file = File('${copy.path}$suffix');
              if (file.existsSync()) file.deleteSync();
            }
          } else if (created.isAfter(instant)) {
            // Made while the clock ran ahead: counting from that date would
            // keep the copy until then plus the window. Count it from now.
            age.writeAsStringSync(instant.toIso8601String(), flush: true);
          }
        } on Object {
          // Retry inaccessible copies on the next successful open.
        }
      }
      _deleteLeftovers(dir, name);
    } on Object {
      // Recovery-copy cleanup must not prevent a working database opening.
    }
  }

  /// A copy whose final rename failed (`.bak.tmp`, with any journal) never
  /// became a recovery copy: [run] went on without one, as for any failed
  /// copy, and only recopies that version before a later upgrade from it.
  /// Its record, and any record whose copy is gone, ages nothing.
  static void _deleteLeftovers(Directory dir, String name) {
    final leftover = RegExp(
      '^${RegExp.escape(name)}\\.v\\d+\\.bak(?:\\.tmp.*|\\.created)\$',
    );
    for (final file in dir.listSync(followLinks: false).whereType<File>()) {
      final path = file.path;
      if (!leftover.hasMatch(p.basename(path))) continue;
      if (path.endsWith('.created') &&
          File(
            path.substring(0, path.length - '.created'.length),
          ).existsSync()) {
        continue;
      }
      try {
        file.deleteSync();
      } on Object {
        // Retry on the next successful open.
      }
    }
  }
}
