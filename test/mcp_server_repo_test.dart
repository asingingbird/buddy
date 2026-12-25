import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/pre_migration_backup.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/llm/llm.dart' show ToolApprovalPolicy;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

/// The `mcp_servers` table (schema v5) and its repo (MCP_PLAN §5.1).
void main() {
  McpServerConfig server(String id, {int at = 1}) => McpServerConfig(
    id: id,
    title: 'Server $id',
    url: 'https://$id.example.com/mcp',
    authKind: McpAuthKind.header,
    headerName: 'X-API-Key',
    galleryId: 'g-$id',
    toolPolicy: const {
      'search': McpToolPolicy(
        on: true,
        approval: ToolApprovalPolicy.askWhenRisky,
        hash: 'h1',
      ),
    },
    createdAt: DateTime.fromMillisecondsSinceEpoch(at),
  );

  test('saves, lists oldest first, updates and deletes servers', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = McpServerRepo(db);
    await repo.upsert(server('b', at: 2));
    await repo.upsert(server('a', at: 1));

    final all = await repo.all();
    expect([for (final s in all) s.id], ['a', 'b']);
    final a = all.first;
    expect(a.title, 'Server a');
    expect(a.authKind, McpAuthKind.header);
    expect(a.headerName, 'X-API-Key');
    expect(a.galleryId, 'g-a');
    expect(
      a.toolPolicy['search'],
      const McpToolPolicy(
        on: true,
        approval: ToolApprovalPolicy.askWhenRisky,
        hash: 'h1',
      ),
    );
    expect(a.keyRef, 'mcp.a.key');

    await repo.setToolPolicy(
      'a',
      'fetch',
      const McpToolPolicy(on: true, hash: 'h2'),
    );
    final updated = (await repo.byId('a'))!;
    expect(updated.toolPolicy.keys, unorderedEquals(['search', 'fetch']));
    expect(updated.toolPolicy['fetch']!.approval, ToolApprovalPolicy.alwaysAsk);

    await repo.updateToolPolicy('a', const {});
    expect((await repo.byId('a'))!.toolPolicy, isEmpty);

    await repo.delete('a');
    expect(await repo.byId('a'), isNull);
    expect(await repo.all(), hasLength(1));
  });

  test('a damaged tool policy offers nothing', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await McpServerRepo(db).upsert(server('a'));
    await db.customStatement(
      "UPDATE mcp_servers SET tool_policy = '{not json'",
    );
    expect((await McpServerRepo(db).byId('a'))!.toolPolicy, isEmpty);
  });

  // The owner (2026-11-15): the three policies live in the tool_policy JSON,
  // so no schema change; a policy saved as the old Allow automatically
  // (`autoAllow: true`) becomes Ask when risky, which behaves as it did.
  test('a policy saved before the three policies reads as Ask when risky '
      '(autoAllow) or Always ask', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await McpServerRepo(db).upsert(server('a'));
    await db.customStatement('UPDATE mcp_servers SET tool_policy = ?', [
      '{"auto":{"on":true,"autoAllow":true,"hash":"h1"},'
          '"ask":{"on":true,"autoAllow":false,"hash":"h2"},'
          '"bare":{"on":false,"hash":"h3"}}',
    ]);
    final policy = (await McpServerRepo(db).byId('a'))!.toolPolicy;
    expect(policy, {
      'auto': const McpToolPolicy(
        on: true,
        approval: ToolApprovalPolicy.askWhenRisky,
        hash: 'h1',
      ),
      'ask': const McpToolPolicy(on: true, hash: 'h2'),
      'bare': const McpToolPolicy(on: false, hash: 'h3'),
    });
  });

  test('each policy is saved by name with the legacy autoAllow an older '
      'build reads, and reads back', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = McpServerRepo(db);
    await repo.upsert(server('a'));
    await repo.updateToolPolicy('a', {
      for (final p in ToolApprovalPolicy.values)
        p.name: McpToolPolicy(on: true, approval: p, hash: p.name),
    });
    final raw = await db
        .customSelect("SELECT tool_policy FROM mcp_servers WHERE id = 'a'")
        .getSingle();
    final json = jsonDecode(raw.read<String>('tool_policy')) as Map;
    expect(
      {
        for (final MapEntry(:key, :value) in json.entries)
          key: ((value as Map)['approval'], value['autoAllow']),
      },
      {
        'alwaysAsk': ('alwaysAsk', false),
        'askWhenRisky': ('askWhenRisky', true),
        'alwaysAllow': ('alwaysAllow', true),
      },
    );
    final back = (await repo.byId('a'))!.toolPolicy;
    expect(
      {for (final MapEntry(:key, :value) in back.entries) key: value.approval},
      {for (final p in ToolApprovalPolicy.values) p.name: p},
    );
  });

  test('an approval this build does not know falls back to its autoAllow', () {
    expect(
      McpToolPolicy.fromJson({
        'on': true,
        'approval': 'askOnTuesdays',
        'autoAllow': true,
        'hash': 'h',
      })!.approval,
      ToolApprovalPolicy.askWhenRisky,
    );
    expect(
      McpToolPolicy.fromJson({
        'on': true,
        'approval': 'askOnTuesdays',
        'hash': 'h',
      })!.approval,
      ToolApprovalPolicy.alwaysAsk,
    );
  });

  test('an old autoAllow policy is written back with its approval', () {
    expect(
      McpToolPolicy.fromJson({
        'on': true,
        'autoAllow': true,
        'hash': 'h',
      })!.toJson(),
      {'on': true, 'approval': 'askWhenRisky', 'autoAllow': true, 'hash': 'h'},
    );
  });

  test('watchAll emits on each change', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = McpServerRepo(db);
    final lists = repo.watchAll().map((l) => l.length);
    final seen = lists.take(2).toList();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await repo.upsert(server('a'));
    expect(await seen, [0, 1]);
  });

  test('a URL secret row keeps only the query-free address', () {
    expect(
      McpServerConfig.withoutQuery(
        'https://mcp.zapier.com/api/mcp?token=SECRET#x',
      ),
      'https://mcp.zapier.com/api/mcp',
    );
    expect(McpServerConfig.newId(), matches(RegExp(r'^mcp-[0-9a-f]{12}$')));
  });

  test('a v4 database upgrades past v5 with an empty mcp_servers table, after '
      'a pre-upgrade copy', () async {
    final root = await Directory.systemTemp.createTemp('mcp-migration-');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/buddy.sqlite');
    var db = AppDatabase(NativeDatabase(file));
    await db.customSelect('SELECT 1').get();
    await db.close();
    // Make the file what a v4 build left: no mcp_servers, stamped 4.
    final raw = sqlite.sqlite3.open(file.path);
    raw.execute('DROP TABLE mcp_servers');
    raw.execute('PRAGMA user_version = 4');
    raw.close();

    db = AppDatabase(
      NativeDatabase.createBackgroundConnection(
        file,
        setup: (raw) => PreMigrationBackup.run(
          raw,
          targetVersion: AppDatabase.currentSchemaVersion,
        ),
      ),
    );
    try {
      final version = await db.customSelect('PRAGMA user_version').getSingle();
      expect(
        version.read<int>('user_version'),
        AppDatabase.currentSchemaVersion,
      );
      final repo = McpServerRepo(db);
      expect(await repo.all(), isEmpty);
      await repo.upsert(server('a'));
      expect((await repo.byId('a'))!.headerName, 'X-API-Key');
    } finally {
      await db.close();
    }
    final copy = sqlite.sqlite3.open('${file.path}.v4.bak');
    addTearDown(copy.close);
    expect(copy.userVersion, 4);
    expect(
      copy.select("SELECT name FROM sqlite_master WHERE name = 'mcp_servers'"),
      isEmpty,
    );
  });

  // The owner (2026-11-16, request 29): Settings only lists the servers; on
  // and off is each conversation's. A server switched off in Settings
  // before the switch went stays off everywhere until a conversation turns
  // it on, and every row keeps the rest of what it had.
  test('a v8 database upgrades to v9 without the server switch: a server '
      'that was off is off in every conversation and agent', () async {
    final root = await Directory.systemTemp.createTemp('mcp-v9-');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/buddy.sqlite');
    var db = AppDatabase(NativeDatabase(file));
    await McpServerRepo(db).upsert(server('on'));
    await McpServerRepo(db).upsert(server('off', at: 2));
    final settings = SettingsRepo(db);
    await settings.setString('chat.mcpServers', '["off","on"]');
    await settings.setString('workshop.mcpServers', '["off"]');
    await AgentRepo(db).upsert(
      const Agent(
        id: 'researcher',
        name: 'Researcher',
        surface: AgentSurface.chat,
        settings: AgentSettings(
          tools: {'mcp:on': true, 'mcp:off': true, 'web': true},
        ),
      ),
    );
    await db.close();
    // Make the file what a v8 build left: the switch column, "off" off.
    final raw = sqlite.sqlite3.open(file.path);
    raw.execute(
      'ALTER TABLE mcp_servers ADD COLUMN enabled INTEGER NOT NULL '
      'DEFAULT 1 CHECK ("enabled" IN (0, 1))',
    );
    raw.execute("UPDATE mcp_servers SET enabled = 0 WHERE id = 'off'");
    raw.execute('PRAGMA user_version = 8');
    raw.close();

    db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);
    final columns = {
      for (final row
          in await db.customSelect('PRAGMA table_info(mcp_servers)').get())
        row.read<String>('name'),
    };
    expect(columns, isNot(contains('enabled')));
    final servers = await McpServerRepo(db).all();
    expect([for (final s in servers) s.id], ['on', 'off']);
    expect(servers.last.title, 'Server off');
    expect(servers.last.headerName, 'X-API-Key');
    expect(servers.last.toolPolicy.keys, ['search']);
    final after = SettingsRepo(db);
    expect(await after.getString('chat.mcpServers'), '["on"]');
    expect(await after.getString('workshop.mcpServers'), '[]');
    expect((await AgentRepo(db).byId('researcher'))!.settings.tools, {
      'mcp:on': true,
      'mcp:off': false,
      'web': true,
    });
  });
}
