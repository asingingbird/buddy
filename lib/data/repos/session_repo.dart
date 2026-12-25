import 'dart:convert';

import 'package:drift/drift.dart';

import '../../domain/llm/message.dart';
import '../../domain/search/search.dart';
import '../attachments/attachment_references.dart';
import '../db/database.dart' as db;
import 'skill_choice.dart';

/// What a session row is: an ordinary chat, or a Workshop session (design
/// §3.6). Each history list shows only its own kind.
enum SessionKind {
  chat,
  workshop;

  static SessionKind parse(String? raw) =>
      SessionKind.values.where((k) => k.name == raw).firstOrNull ??
      SessionKind.chat;
}

class SessionRow {
  const SessionRow({
    required this.id,
    required this.title,
    this.agentId,
    this.defaultModelRef,
    this.pinned = false,
    required this.createdAt,
    required this.updatedAt,
    this.kind = SessionKind.chat,
    this.target,
    this.skills,
  });

  final String id;
  final String title;
  final String? agentId;
  final String? defaultModelRef;
  final bool pinned;
  final int createdAt;
  final int updatedAt;
  final SessionKind kind;

  /// Workshop only: `{"type": "agent"|"skill", "id": "…"}` as JSON.
  final String? target;

  /// The skills turned on in this chat or Workshop conversation. Null: never
  /// chosen (a conversation saved before the choice existed);
  /// [SessionRepo.upsertSession] then leaves the stored choice as it is.
  final SkillChoice? skills;

  SessionRow copyWith({
    String? title,
    String? agentId,
    bool clearAgentId = false,
    String? defaultModelRef,
    bool? pinned,
    int? updatedAt,
    String? target,
    bool clearTarget = false,
    SkillChoice? skills,
  }) => SessionRow(
    id: id,
    title: title ?? this.title,
    agentId: clearAgentId ? null : (agentId ?? this.agentId),
    defaultModelRef: defaultModelRef ?? this.defaultModelRef,
    pinned: pinned ?? this.pinned,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    kind: kind,
    target: clearTarget ? null : (target ?? this.target),
    skills: skills ?? this.skills,
  );
}

class StoredMessage {
  const StoredMessage({
    required this.id,
    required this.sessionId,
    required this.message,
    this.incomplete = false,
    this.reasoning = '',
    this.searches = const [],
    this.citations = const {},
    this.versions,
    this.selectedVersion = 0,
    this.hidden = false,
    required this.createdAt,
  });

  final String id;
  final String sessionId;
  final Message message;
  final bool incomplete;
  final String reasoning;
  final List<SearchEntry> searches;

  /// Web-search citations (global n→source) for a SINGLE-attempt reply, so `[n]`
  /// badges stay tappable after reload. Retry replies carry citations inside
  /// [versions] instead.
  final Map<int, Citation> citations;

  /// Retry history for an assistant reply, or null for a single-attempt
  /// (legacy) reply. Data-layer mirror of the feature layer's version list —
  /// the controller maps to/from its own `ChatMessageVersion` so the data
  /// layer never depends on the feature layer.
  final List<StoredMessageVersion>? versions;

  /// Index into [versions] currently shown (the pager position).
  final int selectedVersion;

  /// The user hid this reply on this device (Report → Hide).
  final bool hidden;
  final int createdAt;
}

/// Data-layer DTO for one persisted retry version of an assistant reply. Mirrors
/// the feature layer's `ChatMessageVersion` (kept separate so data doesn't
/// import feature). Carries only the regenerable content that varies per
/// version; the message identity/attachments are shared on [StoredMessage].
class StoredMessageVersion {
  const StoredMessageVersion({
    required this.text,
    this.reasoning = '',
    this.modelRef,
    this.incomplete = false,
    this.error,
    this.searches = const [],
    this.citations = const {},
    this.openAiMessages = const [],
    this.toolSteps = const [],
    this.proposals = const [],
    this.mcpProposals = const [],
    this.outside,
  });

  final String text;
  final String reasoning;
  final String? modelRef;
  final bool incomplete;
  final String? error;
  final List<SearchEntry> searches;
  final Map<int, Citation> citations;
  final List<Map<String, dynamic>> openAiMessages;

  /// The MCP tool calls this attempt made (the tool-step card). Kept only in
  /// the version JSON: Chat and the Workshop always write one.
  final List<ToolStep> toolSteps;

  /// The Workshop proposals this attempt made, kept in the version JSON: a
  /// Workshop reply's shown version also keeps them in its message's parts,
  /// which are what a reopen reads for it. Chat writes none.
  final List<ProposalPart> proposals;

  /// The MCP servers the Workshop helper suggested in this attempt (request
  /// 35), kept only in the version JSON, every version's: they have no
  /// state for Apply to record. Chat writes none.
  final List<McpServerProposal> mcpProposals;

  /// What a summary reply's source chat took in from outside it, which the
  /// summary carries though it shows no search, source or tool call:
  /// `outsideTools` or `toolOutput` (the feature layer's
  /// `ChatEvidenceOutside`), else null. Kept only in the version JSON
  /// (UNC-326).
  final String? outside;

  Map<String, dynamic> toJson() => {
    'text': text,
    'reasoning': reasoning,
    'modelRef': modelRef,
    'incomplete': incomplete,
    'error': error,
    'searches': [for (final s in searches) s.toJson()],
    if (openAiMessages.isNotEmpty) 'openAiMessages': openAiMessages,
    if (toolSteps.isNotEmpty)
      'toolSteps': [for (final s in toolSteps) s.toJson()],
    if (proposals.isNotEmpty)
      'proposals': [for (final p in proposals) _proposalToJson(p)],
    if (mcpProposals.isNotEmpty)
      'mcpProposals': [for (final p in mcpProposals) p.toJson()],
    'outside': ?outside,
    // Citations serialize as a list of {n, ...citation} so the int keys
    // survive JSON (which only allows string keys on maps).
    'citations': [
      for (final e in citations.entries) {'n': e.key, ...e.value.toJson()},
    ],
  };

  factory StoredMessageVersion.fromJson(Map<String, dynamic> json) =>
      StoredMessageVersion(
        text: json['text'] as String? ?? '',
        reasoning: json['reasoning'] as String? ?? '',
        modelRef: json['modelRef'] as String?,
        incomplete: json['incomplete'] as bool? ?? false,
        error: json['error'] as String?,
        openAiMessages: (json['openAiMessages'] as List? ?? const [])
            .cast<Map<String, dynamic>>(),
        toolSteps: ToolStep.listFromJson(json['toolSteps']),
        proposals: [
          for (final raw in json['proposals'] as List? ?? const [])
            if (raw is Map) _proposalFromJson(raw),
        ],
        mcpProposals: McpServerProposal.listFromJson(json['mcpProposals']),
        outside: json['outside'] is String ? json['outside'] as String : null,
        searches:
            (json['searches'] as List?)
                ?.cast<Map<String, dynamic>>()
                .map(SearchEntry.fromJson)
                .toList() ??
            const [],
        citations: {
          for (final raw in (json['citations'] as List? ?? const []))
            (raw as Map<String, dynamic>)['n'] as int: Citation.fromJson(raw),
        },
      );
}

Map<String, dynamic> _proposalToJson(ProposalPart p) => {
  't': 'proposal',
  'id': p.id,
  'document': p.document,
  'summary': p.summary,
  'state': p.state.name,
  if (p.baseVersion != null) 'baseVersion': p.baseVersion,
  if (p.baseSnapshot != null) 'baseSnapshot': p.baseSnapshot,
  if (p.rejectedSections.isNotEmpty) 'rejectedSections': p.rejectedSections,
  if (p.applied != null) 'applied': p.applied!.toJson(),
  if (p.supersedes != null) 'supersedes': p.supersedes,
};

/// A stored proposal. A field of the wrong type (only damaged or hand-made
/// data has one) reads as none, as a missing one does, so the session still
/// opens and restores (AGT-52 line 3).
ProposalPart _proposalFromJson(Map<dynamic, dynamic> raw) {
  T? read<T>(String key) => switch (raw[key]) {
    final T value => value,
    _ => null,
  };
  return ProposalPart(
    id: read<String>('id') ?? '',
    document:
        read<Map<Object?, Object?>>('document')?.cast<String, Object?>() ??
        const {},
    summary: read<String>('summary') ?? '',
    state: ProposalState.parse(read<String>('state')),
    baseVersion: read<String>('baseVersion'),
    baseSnapshot: read<Map<Object?, Object?>>(
      'baseSnapshot',
    )?.cast<String, Object?>(),
    rejectedSections:
        read<List<Object?>>('rejectedSections')?.whereType<String>().toList() ??
        const [],
    applied: AppliedChange.fromJson(raw['applied']),
    // Damaged, it reads as none kept, so the rule from before applies.
    supersedes: read<List<Object?>>('supersedes')?.whereType<String>().toList(),
  );
}

class SessionRepo {
  SessionRepo(this._db);

  final db.AppDatabase _db;

  /// Sessions of one [kind] (chats by default), most recently updated first.
  /// Chat history never lists Workshop sessions, and the reverse. Pass a null
  /// [kind] for every session (backup export, data wipe).
  Future<List<SessionRow>> allSessions({
    SessionKind? kind = SessionKind.chat,
  }) async {
    final q = _db.select(_db.sessions)
      ..orderBy([(s) => OrderingTerm.desc(s.updatedAt)]);
    if (kind != null) q.where((s) => s.kind.equals(kind.name));
    final rows = await q.get();
    return rows.map(_rowOf).toList();
  }

  SessionRow _rowOf(db.Session r) => SessionRow(
    id: r.id,
    title: r.title,
    agentId: r.agentId,
    defaultModelRef: r.defaultModelRef,
    pinned: r.pinned,
    createdAt: r.createdAt,
    updatedAt: r.updatedAt,
    kind: SessionKind.parse(r.kind),
    target: r.target,
    skills: SkillChoice.fromJson(r.skillChoice),
  );

  Future<void> upsertSession(SessionRow s) => _db
      .into(_db.sessions)
      .insertOnConflictUpdate(
        db.SessionsCompanion.insert(
          id: s.id,
          title: Value(s.title),
          agentId: Value(s.agentId),
          defaultModelRef: Value(s.defaultModelRef),
          pinned: Value(s.pinned),
          createdAt: s.createdAt,
          updatedAt: s.updatedAt,
          kind: Value(s.kind.name),
          target: Value(s.target),
          // A row written without a choice keeps the stored one.
          skillChoice: s.skills == null
              ? const Value.absent()
              : Value(s.skills!.toJson()),
        ),
      );

  /// Saves the skills chosen for an existing session (no-op if absent). The
  /// session's time is left alone: choosing skills is not new content.
  Future<void> updateSkills(String id, SkillChoice skills) async {
    await (_db.update(_db.sessions)..where((s) => s.id.equals(id))).write(
      db.SessionsCompanion(skillChoice: Value(skills.toJson())),
    );
  }

  /// Sets or clears a Workshop session's target.
  Future<void> updateTarget(String id, String? target) async {
    await (_db.update(_db.sessions)..where((s) => s.id.equals(id))).write(
      db.SessionsCompanion(
        target: Value(target),
        updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
  }

  /// Pins or unpins a session.
  Future<void> setPinned(String id, bool pinned) async {
    await (_db.update(_db.sessions)..where((s) => s.id.equals(id))).write(
      db.SessionsCompanion(pinned: Value(pinned)),
    );
  }

  /// Updates just the default model of an existing session (no-op if absent).
  Future<void> updateDefaultModel(String id, String modelRef) async {
    final existing = await sessionById(id);
    if (existing == null) return;
    await upsertSession(
      existing.copyWith(
        defaultModelRef: modelRef,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  /// Updates (or clears) the agent steering an existing session.
  Future<void> updateAgent(String id, String? agentId) async {
    final existing = await sessionById(id);
    if (existing == null) return;
    await upsertSession(
      existing.copyWith(
        agentId: agentId,
        clearAgentId: agentId == null,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  /// Updates just the title (and bumps updatedAt) of an existing session.
  /// Marks a session as just used, so it moves to the top of its list.
  Future<void> touchSession(String id) async {
    await (_db.update(_db.sessions)..where((s) => s.id.equals(id))).write(
      db.SessionsCompanion(
        updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
  }

  Future<void> updateTitle(String id, String title) async {
    await (_db.update(_db.sessions)..where((s) => s.id.equals(id))).write(
      db.SessionsCompanion(title: Value(title)),
    );
  }

  /// Writes [to] only while the title is still [from], and says whether it
  /// did. For a generated title: the model call takes seconds, and a rename
  /// the user made meanwhile must win over the name written for them.
  Future<bool> replaceTitle(
    String id, {
    required String from,
    required String to,
  }) async {
    final rows =
        await (_db.update(_db.sessions)
              ..where((s) => s.id.equals(id) & s.title.equals(from)))
            .write(db.SessionsCompanion(title: Value(to)));
    return rows > 0;
  }

  Future<SessionRow?> sessionById(String id) async {
    final r = await (_db.select(
      _db.sessions,
    )..where((s) => s.id.equals(id))).getSingleOrNull();
    if (r == null) return null;
    return _rowOf(r);
  }

  /// Deletes a session and its messages. Callers that own attachment
  /// references should use `deleteSessionReleasing` (sessions controller,
  /// Workshop) so the session's images and files are released too; this is
  /// the bare row deletion.
  Future<void> deleteSession(String id) async {
    await _db.transaction(() async {
      await (_db.delete(
        _db.messages,
      )..where((m) => m.sessionId.equals(id))).go();
      await (_db.delete(_db.sessions)..where((s) => s.id.equals(id))).go();
    });
  }

  /// Every attachment the session's messages reference, once per reference
  /// (a file attached to two messages appears twice, matching two incRefs).
  Future<List<String>> attachmentIdsFor(String sessionId) async => [
    for (final m in await messagesFor(sessionId))
      for (final p in m.message.parts)
        if (p is ImagePart && p.fileId.isNotEmpty)
          p.fileId
        else if (p is FilePart && p.fileId.isNotEmpty)
          p.fileId,
  ];

  /// Full-text search across message bodies (FTS5), returning the matching
  /// sessions most-recently-updated first. Short words use literal substring
  /// matches; every word must appear in the same body or in the title.
  Future<List<SessionRow>> searchSessions(
    String query, {
    SessionKind kind = SessionKind.chat,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return allSessions(kind: kind);

    final words = trimmed
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    final shortQuery = words.any((word) => word.runes.length < 3);
    final tokens = words.map((t) => '"${t.replaceAll('"', '""')}"').join(' ');
    final patterns = words
        .map(
          (word) =>
              '%${word.replaceAll('\\', '\\\\').replaceAll('%', '\\%').replaceAll('_', '\\_')}%',
        )
        .toList();
    final bodyMatch = shortQuery
        ? List.filled(words.length, "body LIKE ? ESCAPE '\\'").join(' AND ')
        : 'message_fts MATCH ?';
    final titleMatch = List.filled(
      words.length,
      "s.title LIKE ? ESCAPE '\\'",
    ).join(' AND ');

    final rows = await _db
        .customSelect(
          'SELECT s.* FROM sessions s '
          'WHERE s.kind = ? AND (s.id IN (SELECT DISTINCT session_id FROM '
          '  message_fts WHERE $bodyMatch) OR ($titleMatch)) '
          'ORDER BY s.updated_at DESC',
          variables: [
            Variable<String>(kind.name),
            if (shortQuery)
              ...patterns.map(Variable<String>.new)
            else
              Variable<String>(tokens),
            ...patterns.map(Variable<String>.new),
          ],
          readsFrom: {_db.sessions, _db.messages},
        )
        .get();

    return rows
        .map(
          (r) => SessionRow(
            id: r.read<String>('id'),
            title: r.read<String>('title'),
            agentId: r.readNullable<String>('agent_id'),
            defaultModelRef: r.readNullable<String>('default_model_ref'),
            pinned: r.read<bool>('pinned'),
            createdAt: r.read<int>('created_at'),
            updatedAt: r.read<int>('updated_at'),
            kind: SessionKind.parse(r.readNullable<String>('kind')),
            target: r.readNullable<String>('target'),
            skills: SkillChoice.fromJson(
              r.readNullable<String>('skill_choice'),
            ),
          ),
        )
        .toList();
  }

  Future<List<StoredMessage>> messagesFor(String sessionId) async {
    final rows =
        await (_db.select(_db.messages)
              ..where((m) => m.sessionId.equals(sessionId))
              ..orderBy([(m) => OrderingTerm.asc(m.createdAt)]))
            .get();
    return rows.map(_toStored).toList();
  }

  /// The existing session/created-at index makes keyset paging linear. Page
  /// only small ids/order keys; fetch and decode each potentially large turn
  /// individually, rather than retaining a whole conversation's JSON.
  Stream<StoredMessage> streamMessagesFor(String sessionId) async* {
    int? created;
    var rowId = 0;
    while (true) {
      final page = await _db
          .customSelect(
            'SELECT rowid AS backup_rowid, id, created_at FROM messages '
            'WHERE session_id = ? '
            '${created == null ? '' : 'AND (created_at > ? OR (created_at = ? AND rowid > ?)) '} '
            'ORDER BY created_at, rowid LIMIT 128',
            variables: [
              Variable<String>(sessionId),
              if (created != null) ...[
                Variable<int>(created),
                Variable<int>(created),
                Variable<int>(rowId),
              ],
            ],
            readsFrom: {_db.messages},
          )
          .get();
      if (page.isEmpty) return;
      for (final order in page) {
        created = order.read<int>('created_at');
        rowId = order.read<int>('backup_rowid');
        final row =
            await (_db.select(_db.messages)..where(
                  (message) => message.id.equals(order.read<String>('id')),
                ))
                .getSingleOrNull();
        if (row != null) yield _toStored(row);
      }
    }
  }

  Future<void> insertMessage(StoredMessage m) => _insertMessage(m);

  Future<void> insertAssistantMessage(StoredMessage m) =>
      _insertMessage(m, preserveCreatedAt: true, requireSession: true);

  Future<void> _insertMessage(
    StoredMessage m, {
    bool preserveCreatedAt = false,
    bool requireSession = false,
  }) => _db.transaction(() async {
    // Serialize with deletion so a late reply cannot recreate an orphan row.
    if (requireSession && await sessionById(m.sessionId) == null) return;
    final existing = preserveCreatedAt
        ? await (_db.select(
            _db.messages,
          )..where((row) => row.id.equals(m.id))).getSingleOrNull()
        : null;
    await _db
        .into(_db.messages)
        .insertOnConflictUpdate(
          db.MessagesCompanion.insert(
            id: m.id,
            sessionId: m.sessionId,
            role: m.message.role.name,
            parts: jsonEncode(_partsToJson(m.message.parts)),
            modelRef: Value(m.message.modelRef),
            reasoning: Value(m.reasoning.isEmpty ? null : m.reasoning),
            searches: Value(
              m.searches.isEmpty
                  ? null
                  : jsonEncode(m.searches.map((s) => s.toJson()).toList()),
            ),
            citations: Value(
              m.citations.isEmpty
                  ? null
                  : jsonEncode([
                      for (final e in m.citations.entries)
                        {'n': e.key, ...e.value.toJson()},
                    ]),
            ),
            versions: Value(
              m.versions == null || m.versions!.isEmpty
                  ? null
                  : jsonEncode([for (final v in m.versions!) v.toJson()]),
            ),
            selectedVersion: Value(m.selectedVersion),
            incomplete: Value(m.incomplete),
            // Only [setMessageHidden] clears the flag: a later save of the
            // reply, or a restore that does not carry it, never shows a reply
            // the user hid.
            hidden: m.hidden ? const Value(true) : const Value.absent(),
            createdAt: existing?.createdAt ?? m.createdAt,
          ),
        );
  });

  /// Updates just the shown retry-version index of a message (no-op if absent).
  /// Mirrors the single-column update pattern used elsewhere in this repo.
  Future<void> updateSelectedVersion(String messageId, int index) =>
      (_db.update(_db.messages)..where((m) => m.id.equals(messageId))).write(
        db.MessagesCompanion(selectedVersion: Value(index)),
      );

  /// Points each attachment [messageId]'s parts name that is a key of [ids]
  /// at the attachment it maps to: a restore giving a picture missing here
  /// the backup's copy. The caller moves the references. No-op if absent.
  Future<void> repointAttachments(String messageId, Map<String, String> ids) =>
      _db.transaction(() async {
        final row = await (_db.select(
          _db.messages,
        )..where((m) => m.id.equals(messageId))).getSingleOrNull();
        if (row == null) return;
        final parts = AttachmentReferences.remap(
          jsonDecode(row.parts),
          (id) => ids[id] ?? id,
        );
        await (_db.update(_db.messages)..where((m) => m.id.equals(messageId)))
            .write(db.MessagesCompanion(parts: Value(jsonEncode(parts))));
      });

  /// Hides [messageId] on this device (Report → Hide) or shows it again.
  /// No-op if the message is absent.
  Future<void> setMessageHidden(String messageId, bool hidden) =>
      (_db.update(_db.messages)..where((m) => m.id.equals(messageId))).write(
        db.MessagesCompanion(hidden: Value(hidden)),
      );

  /// Deletes the messages [ids] (the Workshop's Undo of its last round). The
  /// caller gives back the attachment references they held.
  Future<void> deleteMessages(Iterable<String> ids) =>
      (_db.delete(_db.messages)..where((m) => m.id.isIn(ids))).go();

  StoredMessage _toStored(db.Message r) => StoredMessage(
    id: r.id,
    sessionId: r.sessionId,
    incomplete: r.incomplete,
    reasoning: r.reasoning ?? '',
    searches: r.searches == null || r.searches!.isEmpty
        ? const []
        : (jsonDecode(r.searches!) as List)
              .cast<Map<String, dynamic>>()
              .map(SearchEntry.fromJson)
              .toList(),
    citations: r.citations == null || r.citations!.isEmpty
        ? const {}
        : {
            for (final raw in (jsonDecode(r.citations!) as List))
              (raw as Map<String, dynamic>)['n'] as int: Citation.fromJson(raw),
          },
    versions: r.versions == null || r.versions!.isEmpty
        ? null
        : (jsonDecode(r.versions!) as List)
              .cast<Map<String, dynamic>>()
              .map(StoredMessageVersion.fromJson)
              .toList(),
    selectedVersion: r.selectedVersion,
    hidden: r.hidden,
    createdAt: r.createdAt,
    message: Message(
      role: Role.values.firstWhere(
        (x) => x.name == r.role,
        orElse: () => Role.assistant,
      ),
      modelRef: r.modelRef,
      parts: _partsFromJson(jsonDecode(r.parts)),
    ),
  );

  /// Public JSON shape for a message's content parts, reused by config export
  /// so history round-trips ALL part types (text/image/file/tool*), not just
  /// text. Transient Inline*Part forms are dropped (same as DB persistence).
  List<Map<String, dynamic>> partsToJson(List<ContentPart> parts) =>
      _partsToJson(parts);

  /// Inverse of [partsToJson]; reconstructs content parts from exported JSON.
  List<ContentPart> partsFromJson(dynamic json) => _partsFromJson(json);

  List<Map<String, dynamic>> _partsToJson(List<ContentPart> parts) => parts
      // Inline*Part are transient send-time forms (raw bytes); never
      // persisted — the stored Image/FilePart (fileId) is the source.
      // InlineAudioPart has no stored counterpart at all: a pronunciation
      // recording is sent, judged and forgotten, so it must not reach here.
      .where(
        (p) =>
            p is! InlineImagePart &&
            p is! InlineFilePart &&
            p is! InlineAudioPart,
      )
      .map(
        (p) => switch (p) {
          TextPart() => {
            't': 'text',
            'text': p.text,
            if (p.responsesItem != null) 'responsesItem': p.responsesItem,
          },
          ImagePart() => {'t': 'image', 'fileId': p.fileId},
          FilePart() => {
            't': 'file',
            'fileId': p.fileId,
            'mime': p.mime,
            'name': p.name,
          },
          ToolCallPart() => {
            't': 'toolCall',
            'id': p.id,
            'name': p.name,
            'args': p.args,
            if (p.responseItemId != null) 'responseItemId': p.responseItemId,
          },
          ToolResultPart() => {
            't': 'toolResult',
            'callId': p.callId,
            'result': p.result,
          },
          ThinkingPart() => {
            't': 'thinking',
            'thinking': p.thinking,
            if (p.signature != null) 'signature': p.signature,
            if (p.redactedData != null) 'redactedData': p.redactedData,
          },
          OpenAiReasoningPart() => {'t': 'openAiReasoning', 'item': p.item},
          InlineImagePart() => <String, dynamic>{}, // filtered above
          InlineFilePart() => <String, dynamic>{}, // filtered above
          InlineAudioPart() => <String, dynamic>{}, // filtered above
          ProposalPart() => _proposalToJson(p),
        },
      )
      .toList();

  List<ContentPart> _partsFromJson(dynamic json) {
    if (json is! List) return const [];
    final out = <ContentPart>[];
    for (final raw in json) {
      if (raw is! Map) continue;
      switch (raw['t']) {
        case 'text':
          out.add(
            TextPart(
              raw['text'] as String? ?? '',
              responsesItem: (raw['responsesItem'] as Map?)
                  ?.cast<String, dynamic>(),
            ),
          );
        case 'image':
          out.add(ImagePart(raw['fileId'] as String? ?? ''));
        case 'file':
          out.add(
            FilePart(
              raw['fileId'] as String? ?? '',
              raw['mime'] as String? ?? '',
              raw['name'] as String? ?? '',
            ),
          );
        case 'toolCall':
          out.add(
            ToolCallPart(
              raw['id'] as String? ?? '',
              raw['name'] as String? ?? '',
              (raw['args'] as Map?)?.cast<String, dynamic>() ?? const {},
              responseItemId: raw['responseItemId'] as String?,
            ),
          );
        case 'toolResult':
          out.add(
            ToolResultPart(
              raw['callId'] as String? ?? '',
              raw['result'] as String? ?? '',
            ),
          );
        case 'proposal':
          out.add(_proposalFromJson(raw));
        case 'thinking':
          out.add(
            ThinkingPart(
              thinking: raw['thinking'] as String? ?? '',
              signature: raw['signature'] as String?,
              redactedData: raw['redactedData'] as String?,
            ),
          );
        case 'openAiReasoning':
          final item = raw['item'];
          if (item is Map) {
            out.add(OpenAiReasoningPart(item.cast<String, dynamic>()));
          }
        default:
          break;
      }
    }
    return out;
  }
}
