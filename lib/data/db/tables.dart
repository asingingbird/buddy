import 'package:drift/drift.dart';

class Providers extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get kind => text()();
  TextColumn get baseUrl => text()();
  TextColumn get extraHeaders => text().withDefault(const Constant('{}'))();
  TextColumn get keyRef => text()();
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  TextColumn get keyPreview => text().withDefault(const Constant(''))();

  @override
  Set<Column> get primaryKey => {id};
}

class Models extends Table {
  TextColumn get id => text()();
  TextColumn get providerId => text().references(Providers, #id)();
  TextColumn get apiName => text()();
  TextColumn get displayName => text()();
  TextColumn get capabilities => text().withDefault(const Constant('{}'))();
  TextColumn get tagIds => text().withDefault(const Constant('[]'))();
  BoolColumn get favorite => boolean().withDefault(const Constant(false))();
  IntColumn get lastUsedAt => integer().withDefault(const Constant(0))();

  /// Modality/capability class (chat|image|stt|tts|translate). Default 'chat'
  /// is correct for all pre-voice rows. See [ModelKind].
  TextColumn get kind => text().withDefault(const Constant('chat'))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Download/file state for on-device (downloadable) models — 1:1 with a `local`
/// [Models] row, keyed by modelId. Kept OUT of [Models] so frequent progress
/// writes don't invalidate the models list. [extractSubpath] is RELATIVE to the
/// app-support dir (resolve at read time — absolute paths go stale on reinstall).
class ModelDownloads extends Table {
  TextColumn get modelId => text().references(Models, #id)();
  TextColumn get downloadUrl => text()();
  TextColumn get archiveFormat =>
      text().withDefault(const Constant('tar.bz2'))();

  /// Relative subpath under app-support where the model was extracted; NULL
  /// until installed. Resolve against the CURRENT app-support dir on read.
  TextColumn get extractSubpath => text().nullable()();

  /// notDownloaded | downloading | extracting | ready | failed
  TextColumn get status =>
      text().withDefault(const Constant('notDownloaded'))();
  IntColumn get downloadedBytes => integer().withDefault(const Constant(0))();
  IntColumn get totalBytes => integer().nullable()();
  TextColumn get checksum => text().nullable()();
  TextColumn get version => text().nullable()();
  TextColumn get errorMessage => text().nullable()();
  IntColumn get updatedAt => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {modelId};
}

class Tags extends Table {
  TextColumn get id => text()();
  TextColumn get label => text()();
  IntColumn get colorValue => integer()();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {id};
}

/// A user-authored agent: a saved instruction the user attaches to a Chat or
/// Draw surface so a model behaves as one specific assistant.
///
/// [surface] scopes an agent to where its instruction can actually take
/// effect. A chat turn carries a SYSTEM message; an image request has no
/// message roles at all, so a Draw agent is composed into the prompt text
/// itself ([promptPrefix]). One row cannot be both without the instruction
/// silently doing nothing on one of the two surfaces.
///
/// A null [modelRef] means "any model": the agent layers onto whatever model
/// is selected. A set one PINS the agent to that model.
class Agents extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get surface => text()();

  /// Chat: sent as the leading `Role.system` message of the turn.
  TextColumn get systemPrompt => text().withDefault(const Constant(''))();

  /// Draw: prepended to the user's prompt (image APIs have no system role).
  TextColumn get promptPrefix => text().withDefault(const Constant(''))();
  TextColumn get modelRef => text().nullable()();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  /// An emoji, or `file:<attachmentId>` for an image. Empty = initial letter.
  TextColumn get avatar => text().withDefault(const Constant(''))();

  /// One line shown in pickers and lists.
  TextColumn get description => text().withDefault(const Constant(''))();

  /// JSON object of the settings the agent defines (`temperature`,
  /// `reasoningEffort`, `tools`). A missing key means "not set by the agent".
  TextColumn get settings => text().withDefault(const Constant('{}'))();

  /// Who created the row: `user`, `imported` or `ai`. Never changes.
  TextColumn get origin => text().withDefault(const Constant('user'))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Reusable Markdown instructions, live-linked to any number of agents.
class Skills extends Table {
  TextColumn get id => text()();

  /// Unique in the library ignoring case (enforced by the agent loader, since
  /// SQLite's UNIQUE is case-sensitive for non-ASCII text).
  TextColumn get name => text()();
  TextColumn get avatar => text().withDefault(const Constant(''))();
  TextColumn get description => text().withDefault(const Constant(''))();
  TextColumn get instructions => text().withDefault(const Constant(''))();
  TextColumn get origin => text().withDefault(const Constant('user'))();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => {id};
}

/// "This agent has this skill". Skills are composed in [addedAt] order.
///
/// No foreign keys: the app never turns SQLite's foreign-key enforcement on,
/// so a declared cascade would not run. The agent loader deletes an agent's
/// or a skill's links in the same transaction as the row itself.
class AgentSkills extends Table {
  TextColumn get agentId => text()();
  TextColumn get skillId => text()();
  IntColumn get addedAt => integer()();

  @override
  Set<Column> get primaryKey => {agentId, skillId};
}

/// A snapshot of an agent or skill taken BEFORE a save, so any change can be
/// undone. The newest 20 per target are kept.
class AgentRevisions extends Table {
  TextColumn get id => text()();

  /// `agent` or `skill`.
  TextColumn get targetType => text()();
  TextColumn get targetId => text()();

  /// The full previous version as a `buddy.agent/2` or `buddy.skill/2`
  /// document (an agent's includes its skill links).
  TextColumn get snapshot => text()();

  /// `manual`, `ai`, `import` or `restore`.
  TextColumn get source => text()();
  TextColumn get note => text().withDefault(const Constant(''))();
  IntColumn get createdAt => integer()();

  @override
  Set<Column> get primaryKey => {id};
}

class Sessions extends Table {
  TextColumn get id => text()();
  TextColumn get title => text().withDefault(const Constant(''))();
  TextColumn get agentId => text().nullable()();
  TextColumn get defaultModelRef => text().nullable()();
  BoolColumn get pinned => boolean().withDefault(const Constant(false))();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  /// `chat` or `workshop`. Each history list shows only its own kind.
  TextColumn get kind => text().withDefault(const Constant('chat'))();

  /// Workshop only: `{"type": "agent"|"skill", "id": "…"}`, the target the
  /// session is working on. Null for chats and for a session with no target.
  TextColumn get target => text().nullable()();

  /// Chat and Workshop: the skills turned on for this conversation and which
  /// of them came from its agent, as [SkillChoice] JSON (AGENT_DESIGN §4.1).
  /// Null for a conversation saved before the choice existed: it starts from
  /// its agent's skills.
  TextColumn get skillChoice => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class Messages extends Table {
  TextColumn get id => text()();
  TextColumn get sessionId => text().references(Sessions, #id)();
  TextColumn get role => text()();
  TextColumn get parts => text()();
  TextColumn get modelRef => text().nullable()();
  TextColumn get reasoning => text().nullable()();
  TextColumn get searches => text().nullable()();
  TextColumn get usage => text().nullable()();

  /// JSON list of web-search citations (`{n, title, url}`) for a single-attempt
  /// reply, so `[n]` badges stay tappable after reload. (Retry replies carry
  /// their citations inside [versions] instead.) NULL = no citations.
  TextColumn get citations => text().nullable()();

  /// JSON array of retry version objects for an assistant reply (each carries
  /// its own text/reasoning/searches/citations/model/flags). NULL = a
  /// single-attempt (legacy) reply — the top-level parts columns hold it.
  TextColumn get versions => text().nullable()();

  /// Index into [versions] currently shown (the pager position). 0 for legacy
  /// single-attempt replies.
  IntColumn get selectedVersion => integer().withDefault(const Constant(0))();
  BoolColumn get incomplete => boolean().withDefault(const Constant(false))();
  IntColumn get createdAt => integer()();

  /// The user hid this reply on this device (Report → Hide). The reply stays
  /// stored; Chat and the Workshop show a line with Show instead, and leave it
  /// out of later turns and Search. Added in schema version 3.
  BoolColumn get hidden => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

class Attachments extends Table {
  TextColumn get id => text()();
  TextColumn get path => text()();
  TextColumn get mime => text()();
  IntColumn get bytes => integer()();
  IntColumn get width => integer().nullable()();
  IntColumn get height => integer().nullable()();
  IntColumn get refCount => integer().withDefault(const Constant(0))();
  IntColumn get createdAt => integer()();

  @override
  Set<Column> get primaryKey => {id};
}

/// A generated/edited image in the Draw surface. Bytes live in [Attachments]
/// (refCounted); this row holds the originating request so "retry" can rebuild
/// the [ImageRequest], and [parentId] links an edit to its source for version
/// chains / undo. [request] is the JSON-serialized request params (prompt,
/// size/aspect/imageSize/quality/n, reference attachment ids).
class Drawings extends Table {
  TextColumn get id => text()();

  /// Groups drawings into a Draw "session" (like chat sessions). All images
  /// generated in one working session share this id; history lists sessions.
  TextColumn get sessionId => text().withDefault(const Constant(''))();

  /// The session's written title, or empty to fall back to its first prompt.
  ///
  /// Stored per ROW because a Draw session has no header table of its own —
  /// history groups drawings by [sessionId] at read time. Every row in a
  /// session carries the same value, and the reader takes the first non-empty
  /// one, so a title survives an image being deleted from the middle.
  TextColumn get sessionTitle => text().withDefault(const Constant(''))();
  TextColumn get prompt => text()();
  TextColumn get modelRef => text()();
  TextColumn get size => text().withDefault(const Constant(''))();
  TextColumn get request => text().withDefault(const Constant('{}'))();
  TextColumn get attachmentId => text().references(Attachments, #id)();
  TextColumn get parentId => text().nullable()();
  IntColumn get createdAt => integer()();

  @override
  Set<Column> get primaryKey => {id};
}

/// A saved speaking-call conversation session (bilingual en/zh). Turns live
/// in [CallTurns]. History lists these; "New" starts a fresh one.
class CallSessions extends Table {
  TextColumn get id => text()();

  /// The spoken language selected for this Call session.
  TextColumn get language => text().withDefault(const Constant('en'))();

  /// Short auto-title (first user utterance, trimmed) for the history list.
  TextColumn get title => text().withDefault(const Constant(''))();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => {id};
}

/// One turn in a saved call session. Mirrors the in-memory CallTurn:
/// text + role, the cancelled flag, and review-time feedback.
class CallTurns extends Table {
  TextColumn get id => text()();
  TextColumn get sessionId => text().references(CallSessions, #id)();

  /// 'user' | 'assistant'.
  TextColumn get role => text()();

  /// The turn text. Named getter avoids colliding with drift's `Table.text()`.
  TextColumn get content => text().named('text')();

  /// User mis-spoke: struck-through, kept, excluded from context.
  BoolColumn get cancelled => boolean().withDefault(const Constant(false))();

  /// Turn-level grammar score (0–100) from the review pass, null if not scored.
  IntColumn get grammarScore => integer().nullable()();

  /// Path to the saved WAV of the user's speech for this turn (replay/review),
  /// null for assistant turns or when capture was unavailable.
  TextColumn get audioPath => text().nullable()();

  /// Review-time grammar correction + explanation (null if OK / not reviewed).
  TextColumn get correction => text().nullable()();
  TextColumn get explanation => text().nullable()();

  /// Word-level pronunciation critique for this turn, as JSON.
  ///
  /// Persisted because reopening a session used to bring back the SCORE with
  /// none of the reasoning behind it — the learner saw "Pronunciation 62" and
  /// no longer which word caused it. The feedback is the part worth reviewing
  /// later; the number alone is not actionable.
  TextColumn get pronCritique => text().nullable()();

  /// Grammar review state and alternative phrasings, as a JSON map.
  ///
  /// Kept for the same reason, and it matters most on the turns that were
  /// already correct: those have no correction to fall back on, so without
  /// this a reopened perfect turn has nothing inside it at all.
  TextColumn get grammarAlternatives => text().nullable()();

  /// Ordering within the session.
  IntColumn get seq => integer()();
  IntColumn get createdAt => integer()();

  /// `providerId/modelId` of the model that wrote a tutor line, named by
  /// Report. Null for the learner's turns, the canned greeting and lines
  /// saved before schema version 4.
  TextColumn get modelRef => text().nullable()();

  /// The user hid this tutor line on this device (Report → Hide). It stays
  /// stored; Call shows a line with Show instead and leaves it out of later
  /// requests. Added in schema version 4.
  BoolColumn get hidden => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

class SavedWords extends Table {
  TextColumn get word => text()();

  /// 'en2zh' or 'zh2en' — a word can be saved once per direction.
  TextColumn get direction => text()();

  /// Epoch millis when saved (for "saved Xh ago" + newest-first ordering).
  IntColumn get savedAt => integer()();

  /// The word's AI Forms & Synonyms block as JSON, kept HERE rather than only in
  /// the 30-day dictionary cache: a starred word must keep its enrichment
  /// indefinitely, survive a cache clear, and travel in a backup (the cache is
  /// excluded from exports as regenerable). Null until the block is fetched.
  TextColumn get enrichment => text().nullable()();

  @override
  Set<Column> get primaryKey => {word, direction};
}

/// A remote MCP server the user added (MCP_PLAN §5.1, schema v5). Its
/// credential (a token, a header value, or a whole URL that carries one) is
/// never here: it is only in the key store, at `mcp.<id>.key`.
@DataClassName('McpServerRow')
class McpServers extends Table {
  TextColumn get id => text()();
  TextColumn get title => text()();

  /// The endpoint, without its query when [authKind] is `url`.
  TextColumn get url => text()();

  /// none | bearer | header | url (`McpAuthKind`).
  TextColumn get authKind => text().withDefault(const Constant('none'))();

  /// The header the secret goes in, for `header`.
  TextColumn get headerName => text().nullable()();

  /// The gallery entry it was added from; null for a custom server.
  TextColumn get galleryId => text().nullable()();

  /// `{toolName: {on, approval, autoAllow, hash, definition}}` as JSON
  /// (`McpToolPolicy`); `autoAllow` is kept for older builds and read when
  /// `approval` is missing, so the three policies need no schema change.
  TextColumn get toolPolicy => text().withDefault(const Constant('{}'))();
  IntColumn get createdAt => integer()();

  /// When Buddy last asked the server for its tools (Settings' Refresh
  /// tools, a chat turn), in ms; null until it has (schema v7). Opening a
  /// page never asks: it shows this.
  IntColumn get checkedAt => integer().nullable()();

  /// Why that last ask failed, as `mcpErrorCode` writes it; null when it
  /// worked.
  TextColumn get lastError => text().nullable()();

  /// `{toolName: definitionHash}` of the last list that worked, as JSON:
  /// which chosen tools the server changed since, without asking again.
  TextColumn get listedHashes => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
