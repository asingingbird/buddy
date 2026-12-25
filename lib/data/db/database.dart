import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:sqlite3/common.dart' show CommonDatabase;

import '../../services/agents/agent_schema.dart';
import '../repos/agent_repo.dart' show AgentSurface;
import '../repos/mcp_server_repo.dart' show McpServerRepo;

import 'database_file.dart';
import 'pre_migration_backup.dart';
import 'private_data_directory.dart';
import 'tables.dart';

part 'database.g.dart';

class AppMeta extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

@DriftDatabase(
  tables: [
    AppMeta,
    Providers,
    Models,
    ModelDownloads,
    Tags,
    Agents,
    Skills,
    AgentSkills,
    AgentRevisions,
    Sessions,
    Messages,
    Attachments,
    Drawings,
    CallSessions,
    CallTurns,
    SavedWords,
    McpServers,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor])
    : super(executor ?? _defaultConnection());

  /// Shared with the setup hook running in the database isolate.
  static const currentSchemaVersion = 10;

  static QueryExecutor _defaultConnection() => DatabaseConnection.delayed(
    Future(() async {
      final support = await privateDataDirectory();
      return driftDatabase(
        name: 'buddy',
        native: DriftNativeOptions(
          // `buddy.ba`, not drift's `buddy.sqlite` (owner, 2026-11-21).
          databasePath: () async => databasePathIn(support),
          // SQLite may need disk-backed temporary files. Keep them private,
          // without requiring a fresh cache directory merely to read history.
          tempDirectoryPath: () async => support.path,
          setup: (CommonDatabase db) =>
              PreMigrationBackup.run(db, targetVersion: currentSchemaVersion),
        ),
      );
    }),
  );

  @override
  int get schemaVersion => currentSchemaVersion;

  /// Whether opening this database created its file: none was there, or it
  /// held no schema yet, as when the file went missing or the database's
  /// name changed. The launch sweep moves no picture file then
  /// (`AttachmentStore.recountReferences`): the attachments folder beside it
  /// belongs to another database, or to none yet. An in-memory database has
  /// no file and never counts as created.
  bool get createdOnOpen => _createdOnOpen;
  bool _createdOnOpen = false;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await _createMessageFts();
      await _createHistoryIndexes();
    },
    onUpgrade: (m, from, to) async {
      if (from > to) throw DatabaseTooNewException(from, to);
      await transaction(() async {
        await upgradeSchema(m, from, to);
        // drift also stamps after onUpgrade. Include the stamp in our commit
        // so a kill cannot leave the new schema labelled as the old one.
        await customStatement('PRAGMA user_version = $to');
      });
    },
    beforeOpen: (details) async {
      // This callback runs only after schema creation/upgrade succeeds. Never
      // expire the user's recovery source on an unsuccessful database open.
      // The upgrade's own copy starts its window here, on a working schema.
      final databases = await customSelect('PRAGMA database_list').get();
      for (final row in databases) {
        if (row.read<String>('name') == 'main') {
          _createdOnOpen =
              details.wasCreated && row.read<String>('file').isNotEmpty;
          PreMigrationBackup.expire(
            row.read<String>('file'),
            upgradedFrom: details.hadUpgrade ? details.versionBefore : null,
          );
        }
      }
    },
  );

  /// Future schema steps run only inside the upgrade transaction above. Each
  /// step first checks what it changes, so a file whose schema is ahead of its
  /// stamp opens without a step being applied twice.
  Future<void> upgradeSchema(Migrator migrator, int from, int to) async {
    if (from < 2) await _upgradeSkillsToV2();
    if (from < 3) await _addMessageHidden(migrator);
    if (from < 4) await _addCallTurnReport(migrator);
    if (from < 5) await _addMcpServers(migrator);
    if (from < 6) await _addSessionSkills(migrator);
    if (from < 7) await _addMcpServerStatus(migrator);
    if (from < 9) await _retireMcpServerSwitch(migrator);
    // v8 and v10 each gave the message index a new body; one rebuild with
    // today's body serves both.
    if (from < 10) await _reindexMessages();
  }

  /// v9: a server's on/off is the conversation's alone; Settings only lists
  /// the servers (owner, 2026-11-16). A server switched off there stays off
  /// everywhere until a conversation turns it on
  /// ([McpServerRepo.switchOffEverywhere]), then the `enabled` column goes,
  /// the rest of each row kept. Without the column there is nothing to do.
  Future<void> _retireMcpServerSwitch(Migrator migrator) async {
    final columns = {
      for (final row in await customSelect(
        'PRAGMA table_info(mcp_servers)',
      ).get())
        row.read<String>('name'),
    };
    if (!columns.contains('enabled')) return;
    final off = {
      for (final row in await customSelect(
        'SELECT id FROM mcp_servers WHERE enabled = 0',
      ).get())
        row.read<String>('id'),
    };
    await McpServerRepo.switchOffEverywhere(this, off);
    await migrator.alterTable(TableMigration(mcpServers));
  }

  /// v8 and v10: the message index's body changed. v8 left out the text
  /// parts starting with NUL (the Workshop's attached chat with its
  /// transcript, its outside-content mark and a redo request; AGT-43.1); v10
  /// added every version of a reply (UNC-334, owner 2026-11-16). The two
  /// triggers that write `message_fts` take the new body and every message is
  /// indexed again. Dropping and rebuilding is safe to repeat.
  Future<void> _reindexMessages() async {
    await customStatement('DROP TRIGGER IF EXISTS messages_ai');
    await customStatement('DROP TRIGGER IF EXISTS messages_au');
    await _createMessageFts();
    await customStatement('DELETE FROM message_fts');
    await customStatement(
      'INSERT INTO message_fts(rowid, id, session_id, body) '
      'SELECT k.search_id, m.id, m.session_id, ${_messageText('m')} '
      'FROM messages m JOIN message_search_keys k ON k.id = m.id',
    );
  }

  /// v7: an MCP server keeps what Buddy last learned from it
  /// ([McpServers.checkedAt], [McpServers.lastError],
  /// [McpServers.listedHashes]), so opening Settings shows it without asking
  /// the server again. Existing rows start unchecked.
  Future<void> _addMcpServerStatus(Migrator migrator) async {
    final columns = {
      for (final row in await customSelect(
        'PRAGMA table_info(mcp_servers)',
      ).get())
        row.read<String>('name'),
    };
    for (final (name, column) in [
      ('checked_at', mcpServers.checkedAt),
      ('last_error', mcpServers.lastError),
      ('listed_hashes', mcpServers.listedHashes),
    ]) {
      if (!columns.contains(name)) await migrator.addColumn(mcpServers, column);
    }
  }

  /// v6: a chat or Workshop conversation keeps the skills chosen for it
  /// ([Sessions.skillChoice]).
  Future<void> _addSessionSkills(Migrator migrator) async {
    final columns = {
      for (final row in await customSelect('PRAGMA table_info(sessions)').get())
        row.read<String>('name'),
    };
    if (!columns.contains('skill_choice')) {
      await migrator.addColumn(sessions, sessions.skillChoice);
    }
  }

  /// v5: the remote MCP servers the user adds ([McpServers]).
  Future<void> _addMcpServers(Migrator migrator) async {
    final existing = await customSelect(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
      variables: [Variable.withString(mcpServers.actualTableName)],
    ).get();
    if (existing.isEmpty) await migrator.createTable(mcpServers);
  }

  /// v3: replies gain the Report → Hide flag ([Messages.hidden]).
  Future<void> _addMessageHidden(Migrator migrator) async {
    final columns = {
      for (final row in await customSelect('PRAGMA table_info(messages)').get())
        row.read<String>('name'),
    };
    if (!columns.contains('hidden')) {
      await migrator.addColumn(messages, messages.hidden);
    }
  }

  /// v4: Call's tutor lines record their model and gain the Report → Hide
  /// flag ([CallTurns.modelRef], [CallTurns.hidden]).
  Future<void> _addCallTurnReport(Migrator migrator) async {
    final columns = {
      for (final row in await customSelect(
        'PRAGMA table_info(call_turns)',
      ).get())
        row.read<String>('name'),
    };
    if (!columns.contains('model_ref')) {
      await migrator.addColumn(callTurns, callTurns.modelRef);
    }
    if (!columns.contains('hidden')) {
      await migrator.addColumn(callTurns, callTurns.hidden);
    }
  }

  /// v2: skills drop their legacy tools/knowledge columns, folded into their
  /// instructions and the linked agents' settings.
  Future<void> _upgradeSkillsToV2() async {
    final columns = {
      for (final row in await customSelect('PRAGMA table_info(skills)').get())
        row.read<String>('name'),
    };
    if (!columns.contains('tools') && !columns.contains('knowledge')) return;
    // Raw reads must precede dropping the legacy columns. All writes below
    // change content only, preserving ids, origins, links and timestamps.
    final legacyTools = <String, Object?>{};
    for (final row in await customSelect('SELECT * FROM skills').get()) {
      final id = row.read<String>('id');
      try {
        final tools = row.readNullable<String>('tools');
        if (tools != null) legacyTools[id] = jsonDecode(tools);
      } on FormatException {
        // Invalid legacy tool data never enables a capability.
      }
      final body = AgentSchema.upgradeLegacySkillBody({
        'instructions': row.read<String>('instructions'),
        'knowledge': row.readNullable<String>('knowledge') ?? '',
      });
      await customStatement('UPDATE skills SET instructions = ? WHERE id = ?', [
        body['instructions'],
        id,
      ]);
    }
    final surfaces = <String, AgentSurface>{};
    final linkedWeb = <String>{};
    for (final link in await customSelect('SELECT * FROM agent_skills').get()) {
      if (AgentSchema.legacyWebEnabled(
        legacyTools[link.read<String>('skill_id')],
      )) {
        linkedWeb.add(link.read<String>('agent_id'));
      }
    }
    for (final row in await customSelect('SELECT * FROM agents').get()) {
      final id = row.read<String>('id');
      final surface =
          AgentSurface.parse(row.read<String>('surface')) ?? AgentSurface.chat;
      surfaces[id] = surface;
      try {
        final settings = AgentSchema.inheritLegacyWeb(
          jsonDecode(row.read<String>('settings')),
          enabled: surface == AgentSurface.chat && linkedWeb.contains(id),
        );
        await customStatement('UPDATE agents SET settings = ? WHERE id = ?', [
          jsonEncode(settings),
          id,
        ]);
      } on FormatException {
        // Preserve damaged settings rather than replacing user data.
      }
    }
    for (final row in await customSelect(
      'SELECT * FROM agent_revisions',
    ).get()) {
      try {
        final raw = jsonDecode(row.read<String>('snapshot'));
        if (raw is! Map<String, Object?>) continue;
        final upgraded = AgentSchema.upgradeLegacy(
          raw,
          legacySkillTools: legacyTools,
          surface: surfaces[row.read<String>('target_id')],
        );
        await customStatement(
          'UPDATE agent_revisions SET snapshot = ? WHERE id = ?',
          [jsonEncode(upgraded), row.read<String>('id')],
        );
      } on FormatException {
        // Preserve unreadable recovery data verbatim for future recovery.
      }
    }
    if (columns.contains('knowledge')) {
      await customStatement('ALTER TABLE skills DROP COLUMN knowledge');
    }
    if (columns.contains('tools')) {
      await customStatement('ALTER TABLE skills DROP COLUMN tools');
    }
  }

  Future<void> _createMessageFts() async {
    // An explicit integer primary key survives VACUUM; messages' rowid does not.
    await customStatement(
      'CREATE TABLE IF NOT EXISTS message_search_keys '
      '(search_id INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT NOT NULL UNIQUE)',
    );
    await customStatement(
      'INSERT OR IGNORE INTO message_search_keys(id) SELECT id FROM messages ORDER BY rowid',
    );
    await customStatement(
      'CREATE VIRTUAL TABLE IF NOT EXISTS message_fts '
      "USING fts5(id UNINDEXED, session_id UNINDEXED, body, tokenize='trigram')",
    );
    await customStatement(
      'CREATE TRIGGER IF NOT EXISTS messages_ai AFTER INSERT ON messages BEGIN '
      'INSERT INTO message_search_keys(id) VALUES (new.id); '
      'INSERT INTO message_fts(rowid, id, session_id, body) '
      'VALUES ((SELECT search_id FROM message_search_keys WHERE id = new.id), '
      'new.id, new.session_id, ${_messageText('new')}); END',
    );
    await customStatement(
      'CREATE TRIGGER IF NOT EXISTS messages_ad AFTER DELETE ON messages BEGIN '
      'DELETE FROM message_fts WHERE rowid = '
      '(SELECT search_id FROM message_search_keys WHERE id = old.id); '
      'DELETE FROM message_search_keys WHERE id = old.id; END',
    );
    await customStatement(
      'CREATE TRIGGER IF NOT EXISTS messages_au '
      'AFTER UPDATE OF id, session_id, parts, versions ON messages '
      'WHEN old.id IS NOT new.id '
      'OR old.session_id IS NOT new.session_id OR old.parts IS NOT new.parts '
      'OR old.versions IS NOT new.versions BEGIN '
      'DELETE FROM message_fts WHERE rowid = '
      '(SELECT search_id FROM message_search_keys WHERE id = old.id); '
      'UPDATE message_search_keys SET id = new.id WHERE id = old.id; '
      'INSERT INTO message_fts(rowid, id, session_id, body) '
      'VALUES ((SELECT search_id FROM message_search_keys WHERE id = new.id), '
      'new.id, new.session_id, ${_messageText('new')}); END',
    );
  }

  /// The searchable body of a message: its text parts and the text of each of
  /// its versions (a retried reply's other versions too; UNC-334), without
  /// those starting with NUL (the Workshop's hidden marker parts). UNION
  /// keeps the shown version, also in the parts, indexed once. The NUL test
  /// uses hex because SQLite's substr, length and comparisons stop at a NUL.
  static String _messageText(String row) =>
      "(SELECT coalesce(group_concat(t, char(10)), '') FROM ("
      "SELECT json_extract(value, '\$.text') AS t FROM json_each($row.parts) "
      "WHERE json_extract(value, '\$.t') = 'text' "
      "UNION SELECT json_extract(value, '\$.text') "
      "FROM json_each($row.versions) WHERE type = 'object'"
      ") WHERE substr(hex(t), 1, 2) <> '00')";

  Future<void> _createHistoryIndexes() async {
    for (final (table, name, columns) in [
      ('messages', 'messages_session_created', 'session_id, created_at'),
      ('call_turns', 'call_turns_session_seq', 'session_id, seq'),
      ('drawings', 'drawings_session', 'session_id'),
    ]) {
      await customStatement(
        'CREATE INDEX IF NOT EXISTS $name ON $table ($columns)',
      );
    }
  }
}

class DatabaseTooNewException implements Exception {
  const DatabaseTooNewException(this.version, this.supportedVersion);

  final int version;
  final int supportedVersion;

  @override
  String toString() =>
      'Database schema $version is newer than $supportedVersion';
}
