import 'dart:convert';

import 'package:drift/drift.dart';

import '../../core/list_search.dart';
import '../../core/log.dart';
import '../../core/text_cut.dart';
import '../../domain/llm/llm.dart' show Role;
import '../../features/call/call_correction_service.dart'
    show GrammarAlternative;
import '../../features/call/call_grammar_storage.dart';
import '../../features/call/call_turn.dart';
import '../../features/call/call_turn_audio.dart';
import '../../features/call/pronunciation_critic.dart';
import '../db/database.dart' as db;

/// A saved call session's header (for the History list).
class CallSessionInfo {
  const CallSessionInfo({
    required this.id,
    required this.language,
    required this.title,
    required this.updatedAt,
    this.freeTalk = false,
  });
  final String id;
  final String language;
  final String title;
  final int updatedAt;

  /// A Free talk call: its turns were said at Free talk
  /// ([CallTurn.freeTalk]), so History marks it with its own icon.
  final bool freeTalk;
}

/// A complete [CallSessions] row. Unlike [CallSessionInfo] (a History-list
/// projection) this carries EVERY persisted column, so backup export/import
/// can round-trip a session exactly.
class CallSessionRow {
  const CallSessionRow({
    required this.id,
    required this.language,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
  });
  final String id;
  final String language;
  final String title;
  final int createdAt;
  final int updatedAt;
}

/// A complete [CallTurns] row. Unlike the in-memory [CallTurn] this carries the
/// persistence-only columns (`seq`, `createdAt`) as well as the learning-record
/// scores, so a backup round-trips a turn exactly — nulls included.
class CallTurnRow {
  const CallTurnRow({
    required this.id,
    required this.sessionId,
    required this.role,
    required this.content,
    required this.cancelled,
    required this.seq,
    required this.createdAt,
    this.grammarScore,
    this.audioPath,
    this.correction,
    this.explanation,
    this.pronCritique,
    this.grammarAlternatives,
    this.modelRef,
    this.hidden = false,
  });
  final String id;
  final String sessionId;
  final String role; // 'user' | 'assistant'
  final String content;
  final bool cancelled;
  final int seq;
  final int createdAt;
  final int? grammarScore;
  final String? audioPath;
  final String? correction;
  final String? explanation;

  /// Word-level pronunciation critique from the selected cloud model, as JSON.
  final String? pronCritique;

  /// Grammar review state and alternative phrasings, as a stored JSON map.
  final String? grammarAlternatives;

  /// The model that wrote a tutor line, and whether the user hid it.
  final String? modelRef;
  final bool hidden;
}

/// Persistence for speaking-call sessions + their turns. Mirrors the
/// in-memory [CallTurn]. Used by the History list and session reopen; the
/// live loop calls [saveSession] to snapshot the current conversation.
class CallRepo {
  CallRepo(
    this._db, {
    Future<void> Function(String audioRef)? deleteAudio,
    Future<void> Function(Set<String> keepRefs)? sweepAudio,
  }) : _deleteAudio = deleteAudio ?? deleteTurnAudio,
       // A database created on this open sets no recording aside: the clips
       // beside it belong to another database, or to none yet (DATA-56).
       _sweepAudio =
           sweepAudio ??
           ((keep) => sweepTurnAudioExcept(keep, setAside: !_db.createdOnOpen));

  final db.AppDatabase _db;

  /// The turn-audio file seams, injectable so tests can observe them without
  /// a filesystem.
  final Future<void> Function(String audioRef) _deleteAudio;
  final Future<void> Function(Set<String> keepRefs) _sweepAudio;

  /// Saved sessions, newest-updated first (History list order). Empty sessions
  /// (no turns) are still listed so an in-progress one shows up.
  Future<List<CallSessionInfo>> listSessions() async => [
    for (final row in await _sessionRows().get()) _sessionInfo(row),
  ];

  /// Session headers with their Free talk mark, in one query: a call said at
  /// Free talk has a turn whose saved grammar state carries the mark
  /// (`encodeGrammarState` writes it as `"freeTalk":true`). A call has no
  /// column for it, and needs none: every turn of one is said at the one
  /// level, and the mark goes wherever its turns go, backups included.
  Selectable<QueryRow> _sessionRows({String? id}) => _db.customSelect(
    'SELECT s.id, s.language, s.title, s.updated_at, '
    'EXISTS (SELECT 1 FROM call_turns t WHERE t.session_id = s.id '
    "AND t.grammar_alternatives LIKE '%\"freeTalk\":true%') AS free_talk "
    'FROM call_sessions s '
    '${id == null ? '' : 'WHERE s.id = ? '}'
    'ORDER BY s.updated_at DESC',
    variables: [if (id != null) Variable.withString(id)],
    readsFrom: {_db.callSessions, _db.callTurns},
  );

  static CallSessionInfo _sessionInfo(QueryRow row) => CallSessionInfo(
    id: row.read<String>('id'),
    language: row.read<String>('language'),
    title: row.read<String>('title'),
    updatedAt: row.read<int>('updated_at'),
    freeTalk: row.read<bool>('free_talk'),
  );

  /// The calls History's search finds: those holding every word of
  /// [query], in any order, ignoring case and Latin accents, each word in
  /// the title or any turn ([ListSearch], owner, 2026-11-30, XC-73.6 A).
  /// Newest first, as [listSessions].
  Future<List<CallSessionInfo>> searchSessions(String query) async {
    final filter = ListSearch(query);
    if (filter.isEmpty) return listSessions();
    final sessions = await listSessions();
    final turns = <String, List<String>>{};
    for (final turn
        in await _db
            .customSelect(
              'SELECT session_id, text FROM call_turns',
              readsFrom: {_db.callTurns},
            )
            .get()) {
      (turns[turn.read<String>('session_id')] ??= []).add(
        turn.read<String>('text'),
      );
    }
    return [
      for (final session in sessions)
        if (filter.matches([session.title, ...?turns[session.id]])) session,
    ];
  }

  Future<CallSessionInfo?> sessionById(String id) async {
    final row = await _sessionRows(id: id).getSingleOrNull();
    return row == null ? null : _sessionInfo(row);
  }

  /// Every session row with ALL columns (backup export). Ordered oldest-first
  /// so an import writes them in creation order.
  Future<List<CallSessionRow>> allSessionRows() async {
    final rows = await (_db.select(
      _db.callSessions,
    )..orderBy([(s) => OrderingTerm.asc(s.createdAt)])).get();
    return [
      for (final r in rows)
        CallSessionRow(
          id: r.id,
          language: r.language,
          title: r.title,
          createdAt: r.createdAt,
          updatedAt: r.updatedAt,
        ),
    ];
  }

  /// Every turn row with ALL columns (backup export), grouped by session and
  /// ordered by [CallTurns.seq] within it.
  Future<List<CallTurnRow>> allTurnRows() async {
    final rows =
        await (_db.select(_db.callTurns)..orderBy([
              (t) => OrderingTerm.asc(t.sessionId),
              (t) => OrderingTerm.asc(t.seq),
            ]))
            .get();
    return [for (final r in rows) _toTurnRow(r)];
  }

  Future<Set<String>> audioPaths() async {
    final query = _db.selectOnly(_db.callTurns)
      ..addColumns([_db.callTurns.audioPath])
      ..where(_db.callTurns.audioPath.isNotNull());
    return {
      for (final row in await query.get()) row.read(_db.callTurns.audioPath)!,
    };
  }

  /// A session's turn rows with ALL columns, ordered by seq.
  Future<List<CallTurnRow>> turnRowsFor(String sessionId) async {
    final rows =
        await (_db.select(_db.callTurns)
              ..where((t) => t.sessionId.equals(sessionId))
              ..orderBy([(t) => OrderingTerm.asc(t.seq)]))
            .get();
    return [for (final r in rows) _toTurnRow(r)];
  }

  Future<CallTurnRow?> turnRowById(String id) async {
    final row = await (_db.select(
      _db.callTurns,
    )..where((turn) => turn.id.equals(id))).getSingleOrNull();
    return row == null ? null : _toTurnRow(row);
  }

  CallTurnRow _toTurnRow(db.CallTurn r) => CallTurnRow(
    id: r.id,
    sessionId: r.sessionId,
    role: r.role,
    content: r.content,
    cancelled: r.cancelled,
    seq: r.seq,
    createdAt: r.createdAt,
    grammarScore: r.grammarScore,
    audioPath: r.audioPath,
    correction: r.correction,
    explanation: r.explanation,
    pronCritique: r.pronCritique,
    grammarAlternatives: r.grammarAlternatives,
    modelRef: r.modelRef,
    hidden: r.hidden,
  );

  /// Upserts a full session header (backup import). Keyed by id, so
  /// re-importing the same backup updates in place instead of duplicating.
  Future<void> upsertSessionRow(CallSessionRow s) => _db
      .into(_db.callSessions)
      .insertOnConflictUpdate(
        db.CallSessionsCompanion(
          id: Value(s.id),
          language: Value(s.language),
          title: Value(s.title),
          createdAt: Value(s.createdAt),
          updatedAt: Value(s.updatedAt),
        ),
      );

  /// Upserts a full turn row (backup import), preserving nullable grammar scores.
  Future<void> upsertTurnRow(CallTurnRow t) => _db
      .into(_db.callTurns)
      .insertOnConflictUpdate(
        db.CallTurnsCompanion(
          id: Value(t.id),
          sessionId: Value(t.sessionId),
          role: Value(t.role),
          content: Value(t.content),
          cancelled: Value(t.cancelled),
          grammarScore: Value(t.grammarScore),
          audioPath: Value(t.audioPath),
          correction: Value(t.correction),
          explanation: Value(t.explanation),
          pronCritique: Value(t.pronCritique),
          grammarAlternatives: Value(t.grammarAlternatives),
          modelRef: Value(t.modelRef),
          hidden: Value(t.hidden),
          seq: Value(t.seq),
          createdAt: Value(t.createdAt),
        ),
      );

  /// Loads a session's turns in order (oldest first), or empty if unknown.
  Future<List<CallTurn>> loadTurns(String sessionId) async {
    final rows =
        await (_db.select(_db.callTurns)
              ..where((t) => t.sessionId.equals(sessionId))
              ..orderBy([(t) => OrderingTerm.asc(t.seq)]))
            .get();
    return [for (final r in rows) _toTurn(r)];
  }

  static CallTurn _toTurn(db.CallTurn r) {
    final grammar = decodeGrammarState(r.grammarAlternatives);
    final pron = _decodePronState(r.pronCritique);
    return CallTurn(
      id: r.id,
      role: r.role == 'assistant' ? Role.assistant : Role.user,
      text: r.content,
      reviewed: grammar.reviewed,
      grammarAttempts: grammar.attempts,
      grammarFailed: grammar.failed,
      grammarError: grammar.error,
      cancelled: r.cancelled,
      correction: r.correction,
      explanation: r.explanation,
      grammarScore: r.grammarScore,
      audioPath: r.audioPath,
      pronCritique: PronCritique.fromJson(pron),
      pronError: pron?['error'] is String ? pron!['error'] as String : null,
      pronAttempts: pron?['attempts'] is int ? pron!['attempts'] as int : 0,
      pronModelRef: pron?['modelRef'] is String
          ? pron!['modelRef'] as String
          : null,
      grammarAlternatives: _decodeAlternatives(r.grammarAlternatives),
      grammarModelRef: grammar.modelRef,
      grammarHidden: grammar.hidden,
      freeTalk: grammar.freeTalk,
      evidence: grammar.evidence,
      modelRef: r.modelRef,
      hidden: r.hidden,
      // No column of its own: the canned greeting is known by its id, and no
      // model wrote it (CALL-45 line 6).
      opener:
          r.role == 'assistant' &&
          r.modelRef == null &&
          CallTurn.isGreetingId(r.id),
    );
  }

  /// A corrupt feedback value must never make the conversation unopenable.
  static Map<String, dynamic>? _decodePronState(String? raw) {
    if (raw == null) return null;
    try {
      final value = jsonDecode(raw);
      return value is Map<String, dynamic> ? value : null;
    } catch (_) {
      return null;
    }
  }

  /// Decodes stored alternatives, dropping any row that is unusable.
  static List<GrammarAlternative> _decodeAlternatives(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final value = jsonDecode(raw);
      if (value is! Map) return const [];
      final decoded = value['alternatives'];
      if (decoded is! List) return const [];
      return decoded
          .map(GrammarAlternative.fromJson)
          .whereType<GrammarAlternative>()
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// The title for a call, or `''` when nothing said so far has earned one.
  ///
  /// A call cannot be titled the way a chat is. Chat has the user's opening
  /// message — the reason they came — whereas a call opens with the OTHER side
  /// speaking, so the learner's first words are a reply to a greeting, and
  /// usually just "hi". Titling from that produced a History full of rows called
  /// "Hi", which is the one thing a title must not be.
  ///
  /// Only a CHOSEN topic titles a call here. Everything else waits for the
  /// model, which runs in the background moments later and is the only thing
  /// able to judge whether a conversation is about anything yet.
  ///
  /// An earlier version stripped salutations with a pattern and titled from
  /// whatever remained. That cannot work: greetings are unbounded across
  /// languages and registers, so a list catching "hi" and "hello" still admits
  /// "morning!", "长话短说" and every regional variant — and each one it misses
  /// becomes a history row named after a hello. Leaving the row on its
  /// timestamp for a few seconds is the better trade.
  String callSessionTitle(List<CallTurn> committed, {String? topic}) {
    final chosen = topic?.trim() ?? '';
    return chosen.isEmpty ? '' : _capped(chosen);
  }

  String _capped(String s) =>
      s.length > 60 ? '${prefixKeepingPairs(s, 60).trimRight()}…' : s;

  /// Snapshots [turns] under [sessionId], upserting the session header and
  /// replacing its turns. Skips streaming/empty turns. A no-op if there are no
  /// committed turns yet (nothing worth saving).
  Future<void> saveSession({
    required String sessionId,
    required String language,
    required List<CallTurn> turns,
    String? topic,
  }) async {
    final committed = turns
        .where((t) => !t.streaming && t.text.trim().isNotEmpty)
        .toList();
    if (committed.isEmpty) return;

    final now = DateTime.now().millisecondsSinceEpoch;

    await _db.transaction(() async {
      final existing = await (_db.select(
        _db.callSessions,
      )..where((s) => s.id.equals(sessionId))).getSingleOrNull();

      // Only bump updatedAt (which controls History ordering) when the user
      // has actually SPOKEN MORE since the last save — i.e. the committed user
      // turn count grew. Mere browsing/reopening, or a grammar-review pass that
      // rewrites turns in place, must NOT reorder the list. New session: stamp
      // now; otherwise keep the prior updatedAt unless a user turn was added.
      final userTurns = committed.where((t) => t.role == Role.user).length;
      final prevUserTurns = existing == null
          ? -1
          : await (_db.select(_db.callTurns)..where(
                  (t) => t.sessionId.equals(sessionId) & t.role.equals('user'),
                ))
                .get()
                .then((r) => r.length);
      final grewByUserTurn = userTurns > prevUserTurns;
      final updatedAt = grewByUserTurn ? now : (existing?.updatedAt ?? now);

      // Settled once and then left alone: a title that moves under someone as
      // the talk drifts is worse than one that records where it began, and
      // chat does not retitle either. An EMPTY title is not a decision though
      // — it means nothing has earned one yet — so it stays open to a later
      // turn that does.
      final title = (existing?.title.isNotEmpty ?? false)
          ? existing!.title
          : callSessionTitle(committed, topic: topic);

      await _db
          .into(_db.callSessions)
          .insertOnConflictUpdate(
            db.CallSessionsCompanion(
              id: Value(sessionId),
              language: Value(language),
              title: Value(title),
              createdAt: Value(existing?.createdAt ?? now),
              updatedAt: Value(updatedAt),
            ),
          );
      // Replace turns wholesale (simplest correct snapshot).
      await (_db.delete(
        _db.callTurns,
      )..where((t) => t.sessionId.equals(sessionId))).go();
      var seq = 0;
      for (final t in committed) {
        await _db
            .into(_db.callTurns)
            .insert(
              db.CallTurnsCompanion(
                id: Value(t.id),
                sessionId: Value(sessionId),
                role: Value(t.role == Role.assistant ? 'assistant' : 'user'),
                content: Value(t.text),
                cancelled: Value(t.cancelled),
                correction: Value(t.correction),
                explanation: Value(t.explanation),
                grammarScore: Value(t.grammarScore),
                audioPath: Value(t.audioPath),
                pronCritique: Value(
                  t.pronError != null
                      ? jsonEncode({
                          'error': t.pronError,
                          'attempts': t.pronAttempts,
                          'modelRef': t.pronModelRef,
                        })
                      : t.pronCritique == null
                      ? null
                      : jsonEncode(t.pronCritique!.toJson()),
                ),
                grammarAlternatives: Value(encodeGrammarState(t)),
                modelRef: Value(t.modelRef),
                hidden: Value(t.hidden),
                seq: Value(seq++),
                createdAt: Value(now),
              ),
            );
      }
    });
  }

  /// Names [sessionId] [title], replacing whatever it had: the user's rename.
  Future<void> setTitle(String sessionId, String title) async {
    final clean = title.trim();
    if (clean.isEmpty) return;
    await (_db.update(_db.callSessions)..where((s) => s.id.equals(sessionId)))
        .write(db.CallSessionsCompanion(title: Value(_capped(clean))));
  }

  /// Names [sessionId] with a title the call's model wrote, if it is still
  /// untitled, and says whether it did.
  ///
  /// Unlike the transcript-derived name [saveSession] falls back to, a
  /// written headline is what an empty title was waiting for. But the model
  /// call takes seconds, and a name the user typed meanwhile wins. The caller
  /// decides whether to ask at all — a call whose topic the learner CHOSE is
  /// already named.
  Future<bool> setTitleIfUntitled(String sessionId, String title) async {
    final clean = title.trim();
    if (clean.isEmpty) return false;
    final rows =
        await (_db.update(_db.callSessions)
              ..where((s) => s.id.equals(sessionId) & s.title.equals('')))
            .write(db.CallSessionsCompanion(title: Value(_capped(clean))));
    return rows > 0;
  }

  /// Deletes a session and its turns, taking the referenced turn audio with
  /// them. The audio refs are captured BEFORE the rows go — afterwards there
  /// would be nothing left to name the files/records by — but the clips
  /// themselves are deleted only AFTER the row delete commits: deleting them
  /// first would strand the rows' replay references if the transaction failed.
  /// Each clip delete is best-effort (a missing file must not resurrect the
  /// row delete); a clip whose delete fails is left for the call-start orphan
  /// sweep ([sweepOrphanedAudio]), which sets aside exactly the clips no
  /// surviving row references.
  Future<void> deleteSession(String sessionId) async {
    final refs = await _db.transaction(() async {
      final turns = await turnRowsFor(sessionId);
      final refs = [
        for (final turn in turns)
          if (turn.audioPath != null && turn.audioPath!.isNotEmpty)
            turn.audioPath!,
      ];
      await (_db.delete(
        _db.callTurns,
      )..where((t) => t.sessionId.equals(sessionId))).go();
      await (_db.delete(
        _db.callSessions,
      )..where((s) => s.id.equals(sessionId))).go();
      return refs;
    });
    // The rows are gone, so these clips are orphaned by definition. A failure
    // here must not undo the committed delete or fail the caller.
    for (final ref in refs) {
      try {
        await _deleteAudio(ref);
      } catch (e) {
        AppLog.log('call', 'session audio cleanup failed for a clip: $e');
      }
    }
  }

  /// Sets aside every stored turn-audio clip no persisted turn still
  /// references, and deletes those set aside 30 days before: the backstop
  /// for clips orphaned by a crash or a stop that raced their save. None is
  /// deleted at once, so the recordings of a database missing or replaced
  /// for a while come back when it is put back (owner, 2026-11-25, DATA-56
  /// A; [sweepTurnAudioExcept] has the rules). Cheap enough to run at call
  /// start; bounded to the app's own store.
  Future<void> sweepOrphanedAudio() async {
    final query = _db.selectOnly(_db.callTurns)
      ..addColumns([_db.callTurns.audioPath])
      ..where(
        _db.callTurns.audioPath.isNotNull() &
            _db.callTurns.audioPath.equals('').not(),
      );
    final rows = await query.get();
    await _sweepAudio({for (final r in rows) r.read(_db.callTurns.audioPath)!});
  }

  /// Attaches a late-arriving audio ref to an already-persisted turn — the
  /// save runs off the hot path, so a stop() snapshot can precede it. Returns
  /// false when no such turn row exists (never persisted, or its session was
  /// deleted underneath the save).
  Future<bool> updateTurnAudioPath(String turnId, String audioPath) async {
    final count =
        await (_db.update(_db.callTurns)..where((t) => t.id.equals(turnId)))
            .write(db.CallTurnsCompanion(audioPath: Value(audioPath)));
    return count > 0;
  }

  Future<bool> updateTurnPronunciation(
    String turnId, {
    PronCritique? critique,
    String? error,
    int attempts = 0,
    String? modelRef,
  }) async {
    final count =
        await (_db.update(
          _db.callTurns,
        )..where((t) => t.id.equals(turnId))).write(
          db.CallTurnsCompanion(
            pronCritique: error != null
                ? Value(
                    jsonEncode({
                      'error': error,
                      'attempts': attempts,
                      'modelRef': modelRef,
                    }),
                  )
                : critique == null
                ? const Value(null)
                : Value(jsonEncode(critique.toJson())),
          ),
        );
    return count > 0;
  }
}
