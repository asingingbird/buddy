import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show compute, protected;

import '../../core/activity_registry.dart';
import '../../core/log.dart';
import '../db/database.dart' as db;
import '../db/database_file.dart';
import 'attachment_disk.dart';
import 'attachment_references.dart';
import 'image_dimensions.dart';

/// Persists binary attachments (images for now; PDFs/video later).
///
/// The bytes are written to a file under the app data directory and the DB row
/// stores its `path`. Callers reference an attachment by its `fileId` and read
/// it back via [bytesOf]; refCount tracks how many messages reference it for
/// orphan GC.
class AttachmentStore {
  AttachmentStore(this._db, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final db.AppDatabase _db;
  final DateTime Function() _clock;
  static final _recounts = Expando<Future<int>>();
  static int _lastTick = 0;
  static int _sequence = 0;
  // Marks the ids this run makes ([freshId]), so the launch recount can tell a
  // draft staged in this run from a file an earlier run left (CHAT-34). Not
  // the row's createdAt: that is wall-clock time, which can go back.
  static String _run = _runMark();

  static String _runMark() =>
      Random.secure().nextInt(0x7fffffff).toRadixString(16);

  /// Starts a new run: the rows made until now count as an earlier run's, so
  /// the next recount reclaims those left without a reference. Buddy's
  /// in-place reload calls it (`AppRestartScope`), as its fresh app has none
  /// of the old one's drafts; a launch starts with a mark of its own.
  static void startNewRun() => _run = _runMark();

  static bool _madeThisRun(String id) => id.endsWith('-$_run');

  // The ids this run's [incRef], [unpin] or [saveReference] touched, by
  // database: a count none of the stored references shows, such as Draw's
  // generation lease or a file the Workshop's Undo staged again, may hang on
  // one of them, so the launch recount never reclaims or lowers them
  // (REG-303 line 3). Raising is safe: an over-count waits for the next run.
  static final _touched = Expando<(String, Set<String>)>();

  Set<String> get _touchedThisRun {
    final entry = _touched[_db];
    if (entry != null && entry.$1 == _run) return entry.$2;
    final ids = <String>{};
    _touched[_db] = (_run, ids);
    return ids;
  }

  static String freshId([DateTime? now]) {
    final tick = (now ?? DateTime.now()).microsecondsSinceEpoch;
    if (tick > _lastTick) {
      _lastTick = tick;
      _sequence = 0;
    }
    return '${_lastTick.toString().padLeft(16, '0')}-${(_sequence++).toString().padLeft(10, '0')}-$_run';
  }

  Future<String> saveReference({
    required Uint8List bytes,
    required String mime,
  }) async {
    final digest = await compute(contentHash, bytes);
    return _db.transaction(() async {
      final rows =
          await (_db.select(_db.attachments)..where(
                (row) =>
                    row.mime.equals(mime) &
                    row.bytes.equals(bytes.length) &
                    row.refCount.isBiggerThanValue(0),
              ))
              .get();
      for (final row in rows) {
        final stored = await bytesOf(row.id);
        if (stored != null && await compute(contentHash, stored) == digest) {
          await incRef(row.id);
          return row.id;
        }
      }
      final id = await save(bytes: bytes, mime: mime);
      await incRef(id);
      return id;
    });
  }

  /// Saves [bytes] and returns the new attachment id (fileId).
  ///
  /// [width]/[height] are measured here when the caller doesn't supply them and
  /// the bytes are an image. Recording them ONCE at save time is what lets a UI
  /// size an image box before the pixels are read: without it every list had to
  /// decode each image just to learn how tall its own card should be, so cards
  /// changed height after they were already on screen and the scroll position
  /// shifted underneath the user.
  Future<String> save({
    required Uint8List bytes,
    required String mime,
    int? width,
    int? height,
  }) async {
    if (width == null || height == null) {
      final size = imageDimensions(bytes);
      width ??= size?.width;
      height ??= size?.height;
    }
    final id = freshId(_clock());
    // Stored as a BARE FILENAME, resolved against the attachments dir on
    // read. An absolute path does not survive on iOS: the app's data
    // container is a fresh UUID on every install, so yesterday's
    // /var/mobile/Containers/Data/Application/<uuid>/… points at a directory
    // that no longer exists and every image renders blank. macOS keeps a
    // stable container, which is why the same backup looked fine there.
    final path = '$id${_extFor(mime)}';
    final staged = '$id.pending${_extFor(mime)}';
    try {
      await _db.transaction(() async {
        await AttachmentDisk.write('$id.pending', _extFor(mime), bytes);
        await _db
            .into(_db.attachments)
            .insert(
              db.AttachmentsCompanion.insert(
                id: id,
                path: path,
                mime: mime,
                bytes: bytes.length,
                width: Value(width),
                height: Value(height),
                createdAt: DateTime.now().millisecondsSinceEpoch,
              ),
            );
        await AttachmentDisk.commit(staged, path);
      });
    } catch (_) {
      await AttachmentDisk.delete(await _resolve(staged));
      rethrow;
    }
    return id;
  }

  /// The sweep at launch and at each in-place reload: it waits for a running
  /// backup or restore, then registers, so neither starts while it moves
  /// files. It reclaims only rows earlier runs made ([startNewRun]): a row
  /// this run made with no reference is a draft or a live lease (CHAT-34),
  /// which a later run's sweep reclaims if it is left. Nor does it reclaim
  /// or lower a row this run leased or staged again (REG-303 line 3).
  ///
  /// It deletes no picture at once. A file no row lists, and the file of a
  /// row reclaimed for having no reference, are set aside in
  /// [AttachmentDisk.heldFolder] and deleted only once held for [holdFor].
  /// One that something uses again comes back first: a row that lists it
  /// brings it back, and a reference that names an id whose row is gone
  /// gets its row again from the file. So a database put back under its
  /// right name, or a build that knows a place an older one did not
  /// ([AttachmentReferences]), finds every picture still there. Nothing is
  /// set aside on a launch that created the database
  /// ([db.AppDatabase.createdOnOpen]) or while it has no attachment row at
  /// all beside files: both look like the wrong database, not unused
  /// pictures. Files already set aside still go after [holdFor] then, but
  /// none while a [legacyDatabaseFileName] is in the data folder. The
  /// photos and files an Incognito chat of an earlier run sent
  /// ([noteIncognito]) are deleted at once instead, when nothing else uses
  /// them.
  Future<int> recountReferences() => _recounts[_db] ??= ActivityRegistry
      .instance
      .run(Activity.cleanup, _recountReferences, automatic: true)
      .whenComplete(() => _recounts[_db] = null);

  /// How long a file nothing uses stays set aside before a sweep deletes it.
  static const holdFor = Duration(days: 30);

  @protected
  Future<Map<String, int>> countReferenceSnapshot(
    (List<String>, List<String>) snapshot,
  ) => compute(_countAttachmentReferences, snapshot);

  @protected
  Future<List<String>> listRecountCandidates() => AttachmentDisk.listFiles();

  Future<int> _recountReferences() async {
    // Each bounded keyset page releases the executor for normal startup reads.
    // A single SQLite connection serves this database. Its change counter
    // detects writes between pages so baseline leases and owners stay coherent.
    late (List<String>, List<String>, Map<String, int>) snapshot;
    while (true) {
      final revision = await _recountRevision();
      snapshot = await _readReferenceSnapshot();
      if (await _recountRevision() == revision) break;
    }
    final counts = await countReferenceSnapshot((snapshot.$1, snapshot.$2));
    // Snapshot disk candidates before applying: a file saved after this list
    // must never be set aside as untracked by an earlier row snapshot.
    final candidates = await listRecountCandidates();
    final held = await AttachmentDisk.listHeld();
    final heldByName = {for (final file in held) _name(file.path): file};
    // A temporary file a save stages is never a row's file: one left is a
    // save the app did not finish, which nothing can name.
    final staged = [
      for (final path in candidates)
        if (_isStaged(path)) path,
    ];
    final placed = {
      for (final path in candidates)
        if (!_isStaged(path)) _name(path): path,
    };
    final returning = await _returningRows(
      counts,
      snapshot.$3,
      placed,
      heldByName,
    );
    late Set<String> listed;
    late bool hadRows;
    // The ids an Incognito chat of an earlier run sent: unused now, their
    // files are deleted at once, not set aside (REG-306).
    late Set<String> incognito;
    final removed = await _db.transaction(() async {
      final orphans = <db.Attachment>[];
      final attachments = await _db.select(_db.attachments).get();
      hadRows = attachments.isNotEmpty;
      final touched = _touchedThisRun;
      final noted = await _incognitoNotes();
      incognito = noted.difference(touched);
      // This sweep settles them: each row is reclaimed below or kept for a
      // reference a saved chat has. This run's notes stay.
      if (incognito.isNotEmpty) {
        await _changeIncognito((now) => now.difference(incognito));
      }
      for (final row in attachments) {
        final baseline = snapshot.$3[row.id];
        if (baseline == null) continue;
        // Use committed count changes, not callbacks: a rolled-back lease
        // must not inflate the recount, including leases from another store.
        final count = (counts[row.id] ?? 0) + row.refCount - baseline;
        final held = touched.contains(row.id);
        if (count <= 0) {
          // A row with no reference that this run made is a draft staged in
          // it (Chat's, the Workshop's or Translate's, saved
          // before Send gives it its reference), not one an exit, a crash or
          // the app before an in-place reload left: its owner sends or
          // discards it, and a later run reclaims it if neither happens
          // (CHAT-34). So is one this run staged again or leased.
          if (_madeThisRun(row.id) || held) continue;
          await (_db.delete(
            _db.attachments,
          )..where((a) => a.id.equals(row.id))).go();
          orphans.add(row);
        } else if (count != row.refCount && !(held && count < row.refCount)) {
          await (_db.update(_db.attachments)..where((a) => a.id.equals(row.id)))
              .write(db.AttachmentsCompanion(refCount: Value(count)));
        }
      }
      final back = <db.AttachmentsCompanion>[];
      for (final row in returning) {
        final inserted = await _db
            .into(_db.attachments)
            .insert(row, mode: InsertMode.insertOrIgnore);
        if (inserted > 0) back.add(row);
      }
      final gone = {for (final row in orphans) row.id};
      listed = {
        for (final row in attachments)
          if (!gone.contains(row.id)) _name(row.path),
        for (final row in back) _name(row.path.value),
      };
      return orphans;
    });
    // Every file a row lists comes back from the holding folder.
    for (final name in listed) {
      if (!placed.containsKey(name) && heldByName.containsKey(name)) {
        await AttachmentDisk.unhold(name);
      }
    }
    final now = _clock();
    // A file set aside is on its 30-day clock whichever database is open,
    // one that looks wrong included (owner, 2026-11-24, DATA-55 line 1):
    // what waits for a database that looks right is setting files aside.
    // None goes while the database's name from before `buddy.ba` is in the
    // folder: that database's pictures look unused to this one until it is
    // renamed (DATA-55 line 2). A held file a row lists was put back above,
    // or stays held if it could not be: it is never deleted.
    if (await AttachmentDisk.dataFolderHas(legacyDatabaseFileName)) {
      if (held.isNotEmpty) {
        AppLog.logLazy(
          'attachments',
          () => 'sweep deleted no set-aside file: $legacyDatabaseFileName',
        );
      }
    } else {
      for (final file in held) {
        if (now.difference(file.heldAt) >= holdFor &&
            !listed.contains(_name(file.path))) {
          await AttachmentDisk.delete(file.path);
        }
      }
    }
    if (_db.createdOnOpen ||
        (!hadRows && (placed.isNotEmpty || held.isNotEmpty))) {
      AppLog.logLazy(
        'attachments',
        () =>
            'sweep moved no file: ${_db.createdOnOpen ? 'new database' : 'no attachment rows'}',
      );
      return removed.length;
    }
    for (final path in staged) {
      await AttachmentDisk.delete(path);
    }
    Future<void> setAside(String path) => incognito.contains(_idOf(_name(path)))
        ? AttachmentDisk.delete(path)
        : AttachmentDisk.hold(path, now);
    for (final MapEntry(key: name, value: path) in placed.entries) {
      if (!listed.contains(name)) await setAside(path);
    }
    for (final row in removed) {
      final path = await _resolve(row.path);
      // A file the listing found is set aside above, or is a row's again.
      if (!placed.containsKey(_name(path))) await setAside(path);
    }
    return removed.length;
  }

  /// The rows to make again: for each id a reference names whose row is
  /// gone, while its file is still here, in place or set aside. Read
  /// before the sweep's transaction, which inserts each one still missing.
  Future<List<db.AttachmentsCompanion>> _returningRows(
    Map<String, int> counts,
    Map<String, int> rows,
    Map<String, String> placed,
    Map<String, HeldAttachment> held,
  ) async {
    if (placed.isEmpty && held.isEmpty) return const [];
    final files = <String, String>{
      for (final MapEntry(key: name, value: file) in held.entries)
        _idOf(name): file.path,
      for (final MapEntry(key: name, value: path) in placed.entries)
        _idOf(name): path,
    };
    final returning = <db.AttachmentsCompanion>[];
    for (final MapEntry(key: id, value: count) in counts.entries) {
      final path = files[id];
      if (count <= 0 || path == null || rows.containsKey(id)) continue;
      final bytes = await AttachmentDisk.read(path);
      if (bytes == null) continue;
      final name = _name(path);
      final mime = _mimeOf(name, bytes);
      final size = mime.startsWith('image/') ? imageDimensions(bytes) : null;
      returning.add(
        db.AttachmentsCompanion.insert(
          id: id,
          path: name,
          mime: mime,
          bytes: bytes.length,
          width: Value(size?.width),
          height: Value(size?.height),
          refCount: Value(count),
          createdAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    }
    return returning;
  }

  Future<int> _recountRevision() async =>
      (await _db.customSelect('SELECT total_changes() AS revision').getSingle())
          .read<int>('revision');

  Future<(List<String>, List<String>, Map<String, int>)>
  _readReferenceSnapshot() async {
    final json = <String>[];
    final direct = <String>[];
    final baseline = <String, int>{};
    // Reads [table] in bounded keyset pages of [projection].
    Future<void> pages(
      String table,
      String projection,
      void Function(QueryRow row) read,
    ) async {
      String? after;
      while (true) {
        final rows = await _db
            .customSelect(
              'SELECT id AS cursor, $projection FROM $table '
              '${after == null ? '' : 'WHERE id > ? '}ORDER BY id LIMIT 500',
              variables: [if (after != null) Variable<String>(after)],
            )
            .get();
        rows.forEach(read);
        if (rows.length < 500) break;
        after = rows.last.read<String>('cursor');
      }
    }

    final tables = <String, List<ReferenceColumn>>{};
    for (final column in AttachmentReferences.columns) {
      (tables[column.table] ??= []).add(column);
    }
    for (final MapEntry(key: table, value: columns) in tables.entries) {
      final projection = [
        for (final c in columns)
          c.form == ReferenceForm.json
              // Only text that may name an attachment leaves SQLite.
              ? 'CASE WHEN ${AttachmentReferences.sqlMayReference(c.column)} '
                    'THEN ${c.column} END AS ${c.column}'
              : c.column,
      ].join(', ');
      await pages(table, projection, (row) {
        for (final c in columns) {
          final value = row.readNullable<String>(c.column);
          if (value == null || value.isEmpty) continue;
          switch (c.form) {
            case ReferenceForm.json:
              json.add(value);
            case ReferenceForm.id:
              direct.add(value);
            case ReferenceForm.prefixed:
              const prefix = AttachmentReferences.filePrefix;
              if (value.startsWith(prefix)) {
                direct.add(value.substring(prefix.length));
              }
          }
        }
      });
    }
    await pages('attachments', 'ref_count', (row) {
      baseline[row.read<String>('cursor')] = row.read<int>('ref_count');
    });
    // The tool histories that keep pictures (Translate's, the OCR tool's).
    final keys = AttachmentReferences.settingHistories.keys.toList();
    final histories = await _db
        .customSelect(
          'SELECT value FROM app_meta '
          'WHERE key IN (${List.filled(keys.length, '?').join(', ')})',
          variables: [for (final key in keys) Variable<String>(key)],
        )
        .get();
    for (final history in histories) {
      json.add(history.read<String>('value'));
    }
    return (json, direct, baseline);
  }

  /// Reads the bytes for an attachment, or null if missing.
  Future<Uint8List?> bytesOf(String id) async {
    final row = await (_db.select(
      _db.attachments,
    )..where((a) => a.id.equals(id))).getSingleOrNull();
    if (row == null) return null;
    final bytes = await AttachmentDisk.read(await _resolve(row.path));
    if (bytes != null || !await _putBack(row.path)) return bytes;
    return AttachmentDisk.read(await _resolve(row.path));
  }

  /// Puts back the file of a row whose file a sweep set aside, as the next
  /// sweep would: a database put back under its right name shows its
  /// pictures at once, not from the next launch. Whether it did.
  Future<bool> _putBack(String path) => AttachmentDisk.unhold(_name(path));

  /// The on-disk location of a stored [path].
  ///
  /// New rows hold a bare filename. Rows written before that (and any restored
  /// from an older backup) hold an absolute path whose container UUID is dead
  /// on iOS — so those are re-resolved by FILENAME against today's attachments
  /// directory, which is where the file actually is. That repairs existing
  /// libraries without a migration pass over every row.
  Future<String> _resolve(String path) => AttachmentDisk.resolve(path);

  Future<db.Attachment?> metadata(String id) => (_db.select(
    _db.attachments,
  )..where((a) => a.id.equals(id))).getSingleOrNull();

  Future<String?> backingPath(String id) async {
    final row = await metadata(id);
    if (row == null) return null;
    final path = await _resolve(row.path);
    if (!await AttachmentDisk.exists(path) && await _putBack(row.path)) {
      return _resolve(row.path);
    }
    return path;
  }

  Future<void> deleteBackingPath(String path) => AttachmentDisk.delete(path);

  /// The pixel size of attachment [id], or null if it isn't a readable image.
  ///
  /// Answered from the row when possible — that is the whole point of storing
  /// it, since a UI can then size an image box before reading any pixels. Rows
  /// written before dimensions were recorded (or restored from an older backup)
  /// are measured from the file's header once and BACKFILLED, so a library heals
  /// itself one image at a time rather than needing a migration that opens every
  /// file at once.
  Future<ImageSize?> dimensionsOf(String id) async {
    final row = await metadata(id);
    if (row == null) return null;
    final w = row.width;
    final h = row.height;
    if (w != null && h != null && h > 0) return ImageSize(w, h);

    final bytes = await bytesOf(id);
    if (bytes == null) return null;
    final size = imageDimensions(bytes);
    if (size == null || size.height <= 0) return null;
    await (_db.update(_db.attachments)..where((a) => a.id.equals(id))).write(
      db.AttachmentsCompanion(
        width: Value(size.width),
        height: Value(size.height),
      ),
    );
    return size;
  }

  Future<void> incRef(String id) {
    _touchedThisRun.add(id);
    return _addRef(id, 1);
  }

  Future<void> decRef(String id) => _addRef(id, -1);

  /// The setting that notes the photos and files an open Incognito chat
  /// sent: no stored message names them, so only these notes tell the
  /// launch sweep that a quit or a crash left them. The sweep deletes those
  /// it reclaims at once instead of setting them aside (owner, 2026-11-24,
  /// REG-306, as CHAT-07 A decided). No backup carries it.
  static const incognitoKey = 'attachments.incognito';

  /// Notes [ids] as sent in an Incognito chat, before Send pins them. This
  /// run's sweep never reclaims them, as with [incRef].
  Future<void> noteIncognito(Iterable<String> ids) async {
    final add = ids.toSet();
    if (add.isEmpty) return;
    _touchedThisRun.addAll(add);
    await _changeIncognito((noted) => noted.union(add));
  }

  /// Gives back an ending Incognito chat's pins on [ids] (New chat, opening
  /// another chat, the chat's disposal), each going with its last
  /// reference, and drops their notes. A failure is logged, not thrown: the
  /// next launch's sweep settles what is left.
  Future<void> releaseIncognito(Iterable<String> ids) async {
    final released = ids.toList();
    if (released.isEmpty) return;
    for (final id in released) {
      try {
        await decRef(id);
      } on Object catch (error, stack) {
        AppLog.error('attachments', 'Incognito release failed', error, stack);
      }
    }
    try {
      await _changeIncognito((noted) => noted.difference(released.toSet()));
    } on Object catch (error, stack) {
      AppLog.error('attachments', 'Incognito notes not updated', error, stack);
    }
  }

  Future<Set<String>> _incognitoNotes() async {
    final row = await (_db.select(
      _db.appMeta,
    )..where((m) => m.key.equals(incognitoKey))).getSingleOrNull();
    if (row == null) return {};
    try {
      return {...(jsonDecode(row.value) as List).whereType<String>()};
    } on Object {
      return {};
    }
  }

  Future<void> _changeIncognito(
    Set<String> Function(Set<String> noted) change,
  ) => _db.transaction(() async {
    final noted = await _incognitoNotes();
    final next = change(noted);
    if (next.length == noted.length && next.containsAll(noted)) return;
    if (next.isEmpty) {
      await (_db.delete(
        _db.appMeta,
      )..where((m) => m.key.equals(incognitoKey))).go();
    } else {
      await _db
          .into(_db.appMeta)
          .insertOnConflictUpdate(
            db.AppMetaCompanion.insert(
              key: incognitoKey,
              value: jsonEncode(next.toList()..sort()),
            ),
          );
    }
  });

  /// Gives back one reference to [id] without deleting it at none: the file
  /// is staged again, as one waiting in a message box is (the Workshop's
  /// Undo puts a prompt's files back there), until a send pins it again or
  /// [discardIfUnreferenced] drops it; left so, a later run's sweep does.
  Future<void> unpin(String id) {
    _touchedThisRun.add(id);
    return _db.customStatement(
      'UPDATE attachments SET ref_count = MAX(ref_count - 1, 0) WHERE id = ?',
      [id],
    );
  }

  /// Deletes attachment [id] if nothing has pinned it (refCount still 0),
  /// leaving a genuinely-referenced row untouched.
  ///
  /// For a STAGED attachment — [save]d speculatively but never [incRef]'d
  /// because whatever it belongs to turned out unused (e.g. a repeated
  /// config import whose session was a duplicate and skipped) — leaving it at
  /// refCount 0 would be reclaimed at startup. Discarding it now avoids keeping
  /// duplicate files and rows until the next launch. A no-op if
  /// the row is missing or has since been pinned (refCount > 0) by something
  /// else that DID end up referencing it.
  Future<void> discardIfUnreferenced(String id) async {
    final row = await _db.transaction(() async {
      final current = await metadata(id);
      if (current == null || current.refCount > 0) return null;
      final deleted =
          await (_db.delete(_db.attachments)..where(
                (a) => a.id.equals(id) & a.refCount.isSmallerOrEqualValue(0),
              ))
              .go();
      return deleted == 1 ? current : null;
    });
    if (row != null) await _deleteFile(row);
  }

  Future<void> _addRef(String id, int delta) async {
    final deleted = await _db.transaction(
      () => _changeReferenceCount(id, delta),
    );
    if (deleted != null) await _deleteFile(deleted);
  }

  /// Release row leases while an owner's outer transaction is still open.
  /// The returned cleanup MUST run only after that transaction commits: deleting
  /// pixels inside it would make a rolled-back owner point at a missing file.
  Future<Future<void> Function()> releaseReferencesInTransaction(
    Iterable<String> ids,
  ) async {
    final deleted = await _db.transaction(() async {
      final rows = <db.Attachment>[];
      for (final id in ids) {
        final row = await _changeReferenceCount(id, -1);
        if (row != null) rows.add(row);
      }
      return rows;
    });
    return () async {
      for (final row in deleted) {
        try {
          await _deleteFile(row);
        } on Object catch (error, stack) {
          AppLog.error(
            'attachments',
            'cleanup failed after owner deletion',
            error,
            stack,
          );
        }
      }
    };
  }

  Future<db.Attachment?> _changeReferenceCount(String id, int delta) async {
    final row = await metadata(id);
    if (row == null) return null;
    if (row.refCount + delta <= 0) {
      final count = await (_db.delete(
        _db.attachments,
      )..where((a) => a.id.equals(id) & a.refCount.equals(row.refCount))).go();
      return count == 1 ? row : null;
    }
    await _db.customStatement(
      'UPDATE attachments SET ref_count = ref_count + ? WHERE id = ?',
      [delta, id],
    );
    return null;
  }

  Future<void> _deleteFile(db.Attachment row) async {
    // Through _resolve, or a relative row would never match a real file and
    // the bytes would outlive their row as an unreachable orphan.
    await AttachmentDisk.delete(await _resolve(row.path));
  }

  String _extFor(String mime) => switch (mime) {
    'image/png' => '.png',
    'image/jpeg' => '.jpg',
    'image/gif' => '.gif',
    'image/webp' => '.webp',
    'application/pdf' => '.pdf',
    _ => '.bin',
  };
}

/// What [bytes] contain, as saveReference matches a stored picture: two
/// images with the same digest are the same picture.
String contentHash(Uint8List bytes) => sha256.convert(bytes).toString();

Map<String, int> _countAttachmentReferences(
  (List<String>, List<String>) input,
) {
  final counts = <String, int>{};
  void add(String id) => counts.update(id, (n) => n + 1, ifAbsent: () => 1);

  for (final id in input.$2) {
    if (id.isNotEmpty) add(id);
  }
  for (final raw in input.$1) {
    if (raw.isEmpty) continue;
    try {
      AttachmentReferences.collect(jsonDecode(raw), add);
    } on FormatException {
      /* Ignore invalid owner JSON. */
    }
  }
  return counts;
}

/// The file name at the end of [path].
String _name(String path) => path.split(RegExp(r'[/\\]')).last;

/// The attachment id a file [name] holds: the name up to its extension.
String _idOf(String name) {
  final dot = name.indexOf('.');
  return dot < 0 ? name : name.substring(0, dot);
}

/// Whether [path] is a file a save stages before its row commits.
bool _isStaged(String path) => _name(path).contains('.pending.');

/// The type of the file [name] holding [bytes], for a row made again from
/// it: by its extension ([AttachmentStore.save] names files after their
/// type), else by its first bytes, as a restored backup names every file
/// `.bin`.
String _mimeOf(String name, Uint8List bytes) {
  final dot = name.lastIndexOf('.');
  switch (dot < 0 ? '' : name.substring(dot).toLowerCase()) {
    case '.png':
      return 'image/png';
    case '.jpg':
      return 'image/jpeg';
    case '.gif':
      return 'image/gif';
    case '.webp':
      return 'image/webp';
    case '.pdf':
      return 'application/pdf';
  }
  bool starts(List<int> signature, [int at = 0]) {
    if (bytes.length < at + signature.length) return false;
    for (var i = 0; i < signature.length; i++) {
      if (bytes[at + i] != signature[i]) return false;
    }
    return true;
  }

  if (starts(const [0x89, 0x50, 0x4E, 0x47])) return 'image/png';
  if (starts(const [0xFF, 0xD8, 0xFF])) return 'image/jpeg';
  if (starts(const [0x47, 0x49, 0x46, 0x38])) return 'image/gif';
  if (starts(const [0x52, 0x49, 0x46, 0x46]) &&
      starts(const [0x57, 0x45, 0x42, 0x50], 8)) {
    return 'image/webp';
  }
  if (starts(const [0x25, 0x50, 0x44, 0x46])) return 'application/pdf';
  return 'application/octet-stream';
}
