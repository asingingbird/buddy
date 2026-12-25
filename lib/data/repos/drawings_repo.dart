import 'dart:convert';

import 'package:drift/drift.dart';

import '../../domain/entities/drawing.dart';
import '../db/database.dart' as db;

/// Persistence for Draw results. Bytes are stored via [AttachmentStore]; this
/// repo holds the [Drawing] metadata (prompt, request params, edit lineage).
class DrawingsRepo {
  DrawingsRepo(this._db);

  final db.AppDatabase _db;

  Future<T> transaction<T>(Future<T> Function() action) =>
      _db.transaction(action);

  Drawing _toDrawing(db.Drawing r) => Drawing(
    id: r.id,
    sessionId: r.sessionId,
    sessionTitle: r.sessionTitle,
    prompt: r.prompt,
    modelRef: r.modelRef,
    attachmentId: r.attachmentId,
    createdAt: r.createdAt,
    size: r.size,
    request: jsonDecode(r.request) as Map<String, dynamic>,
    parentId: r.parentId,
  );

  /// All drawings, newest first (gallery order).
  Future<List<Drawing>> all() async {
    final rows = await (_db.select(
      _db.drawings,
    )..orderBy([(d) => OrderingTerm.desc(d.createdAt)])).get();
    return rows.map(_toDrawing).toList();
  }

  Future<Map<String, String>> backupSessionTitles() async {
    final rows = await _db
        .customSelect(
          'SELECT session_id, session_title, MAX(created_at) AS latest '
          'FROM drawings GROUP BY session_id ORDER BY latest DESC',
          readsFrom: {_db.drawings},
        )
        .get();
    return {
      for (final row in rows)
        row.read<String>('session_id'): row.read<String>('session_title'),
    };
  }

  Future<Drawing?> getById(String id) async {
    final row = await (_db.select(
      _db.drawings,
    )..where((drawing) => drawing.id.equals(id))).getSingleOrNull();
    return row == null ? null : _toDrawing(row);
  }

  /// Drawings belonging to a Draw session, oldest first (canvas order).
  Future<List<Drawing>> forSession(String sessionId) async {
    final rows =
        await (_db.select(_db.drawings)
              ..where((d) => d.sessionId.equals(sessionId))
              ..orderBy([(d) => OrderingTerm.asc(d.createdAt)]))
            .get();
    return rows.map(_toDrawing).toList();
  }

  /// Deletes every drawing in a session.
  Future<void> deleteSession(String sessionId) => (_db.delete(
    _db.drawings,
  )..where((d) => d.sessionId.equals(sessionId))).go();

  /// Drawings sharing a parent chain root, oldest first (a version chain).
  Future<List<Drawing>> children(String parentId) async {
    final rows =
        await (_db.select(_db.drawings)
              ..where((d) => d.parentId.equals(parentId))
              ..orderBy([(d) => OrderingTerm.asc(d.createdAt)]))
            .get();
    return rows.map(_toDrawing).toList();
  }

  Future<void> insert(Drawing d) async {
    // Inherit the session's title. A Draw session has no header row, so the
    // title lives on every drawing in it — and a new image inserted with an
    // empty one would leave the name on the OLDER rows only, so deleting the
    // image that happened to carry it would silently rename the session back
    // to its first prompt.
    final title = d.sessionTitle.isNotEmpty
        ? d.sessionTitle
        : await sessionTitle(d.sessionId);

    await _db
        .into(_db.drawings)
        .insert(
          db.DrawingsCompanion.insert(
            id: d.id,
            sessionId: Value(d.sessionId),
            sessionTitle: Value(title),
            prompt: d.prompt,
            modelRef: d.modelRef,
            attachmentId: d.attachmentId,
            createdAt: d.createdAt,
            size: Value(d.size),
            request: Value(jsonEncode(d.request)),
            parentId: Value(d.parentId),
          ),
        );
  }

  /// Hides the drawings [ids] on this device (Report → Hide) or shows them
  /// again, by their [Drawing.hidden] flag in the stored request.
  Future<void> setHidden(Iterable<String> ids, bool hidden) =>
      _db.transaction(() async {
        for (final id in ids) {
          final row = await (_db.select(
            _db.drawings,
          )..where((d) => d.id.equals(id))).getSingleOrNull();
          if (row == null) continue;
          final request = jsonDecode(row.request) as Map<String, dynamic>;
          if (hidden) {
            request[Drawing.hiddenKey] = true;
          } else {
            request.remove(Drawing.hiddenKey);
          }
          await (_db.update(_db.drawings)..where((d) => d.id.equals(id))).write(
            db.DrawingsCompanion(request: Value(jsonEncode(request))),
          );
        }
      });

  /// The written title of [sessionId], or `''` if it has none yet.
  Future<String> sessionTitle(String sessionId) async {
    if (sessionId.isEmpty) return '';
    final row =
        await (_db.select(_db.drawings)
              ..where(
                (d) =>
                    d.sessionId.equals(sessionId) &
                    d.sessionTitle.isNotValue(''),
              )
              ..limit(1))
            .getSingleOrNull();
    return row?.sessionTitle ?? '';
  }

  /// Names a Draw session, on every row that belongs to it.
  ///
  /// Written to all of them because there is no session header to hold it, so
  /// a title stored on one row alone would vanish if that image were deleted.
  Future<void> setSessionTitle(String sessionId, String title) async {
    final clean = title.trim();
    if (clean.isEmpty || sessionId.isEmpty) return;
    await (_db.update(_db.drawings)
          ..where((d) => d.sessionId.equals(sessionId)))
        .write(db.DrawingsCompanion(sessionTitle: Value(clean)));
  }

  /// Names a Draw session with a generated [title] if it has no written one
  /// yet, and says whether it did. The model call takes seconds, and a name
  /// the user typed meanwhile wins over the one written for them.
  Future<bool> setSessionTitleIfUntitled(String sessionId, String title) =>
      _db.transaction(() async {
        if ((await sessionTitle(sessionId)).isNotEmpty) return false;
        await setSessionTitle(sessionId, title);
        return true;
      });

  Future<void> delete(String id) =>
      (_db.delete(_db.drawings)..where((d) => d.id.equals(id))).go();
}
