import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/llm/llm.dart' show ToolApprovalPolicy;
import 'package:buddy/services/config/backup_container.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/mcp/mcp_server_service.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/services/mcp/remote_mcp_server.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:buddy/services/settings/data_wipe.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// A key store that cannot list its slots (like a keyring that refuses to),
/// and records reads of absent slots, which would raise a re-entry notice.
/// With [failMcpWrites] it refuses to write MCP keys, like a locked keyring.
class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  final absentReads = <String>[];
  bool failMcpWrites = false;
  @override
  Future<void> write(String keyRef, String secret) async {
    if (failMcpWrites && keyRef.startsWith('mcp.')) {
      throw StateError('keyring locked');
    }
    values[keyRef] = secret;
  }

  @override
  Future<String?> read(String keyRef) async {
    if (!values.containsKey(keyRef)) absentReads.add(keyRef);
    return values[keyRef];
  }

  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);
}

const _passphrase = 'Tr0ubad0ur&3';
const _secretUrl = 'https://mcp.example.com/mcp?apiKey=QUERY-SECRET-42';
const _hash =
    'a6a60e4e1dc87c2a2ecb9a922e01a0dd8a235afc4dcbade7447da0592c950adf';

final _servers = [
  McpServerConfig(
    id: 'mcp-c7c7c7c7c7c7',
    title: 'Context7',
    url: 'https://mcp.context7.com/mcp',
    galleryId: 'context7',
    toolPolicy: const {
      'query-docs': McpToolPolicy(
        on: true,
        approval: ToolApprovalPolicy.askWhenRisky,
        hash: _hash,
      ),
      'resolve-library-id': McpToolPolicy(on: false, hash: 'b1'),
    },
    createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
  ),
  McpServerConfig(
    id: 'mcp-617417417417',
    title: 'GitHub',
    url: 'https://api.githubcopilot.com/mcp/',
    authKind: McpAuthKind.bearer,
    galleryId: 'github',
    createdAt: DateTime.fromMillisecondsSinceEpoch(2000),
  ),
  McpServerConfig(
    id: 'mcp-6a6a6a6a6a6a',
    title: 'Google Maps',
    url: 'https://mapstools.googleapis.com/mcp',
    authKind: McpAuthKind.header,
    headerName: 'X-Goog-Api-Key',
    galleryId: 'google-maps',
    createdAt: DateTime.fromMillisecondsSinceEpoch(3000),
  ),
  McpServerConfig(
    id: 'mcp-0e10e10e10e1',
    title: 'My server',
    url: McpServerConfig.withoutQuery(_secretUrl),
    authKind: McpAuthKind.url,
    createdAt: DateTime.fromMillisecondsSinceEpoch(4000),
  ),
];

final _secrets = {
  'mcp.mcp-617417417417.key': 'github_pat_SECRET',
  'mcp.mcp-6a6a6a6a6a6a.key': 'AIza-maps-SECRET',
  'mcp.mcp-0e10e10e10e1.key': _secretUrl,
};

Map<String, Object?> _row(McpServerConfig s) => {
  'id': s.id,
  'title': s.title,
  'url': s.url,
  'authKind': s.authKind,
  'headerName': s.headerName,
  'galleryId': s.galleryId,
  'toolPolicy': s.toolPolicy,
  'createdAt': s.createdAt,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AppDatabase source;
  late AppDatabase target;
  late _Keys sourceKeys;
  late _Keys targetKeys;
  late PathProviderPlatform previous;

  ConfigService config(AppDatabase db, _Keys keys) => ConfigService(
    ProviderRepo(db),
    SessionRepo(db),
    DrawingsRepo(db),
    AttachmentStore(db),
    SearchConfigRepo(SettingsRepo(db), keys),
    SettingsRepo(db),
    SavedWordsRepo(db),
    CallRepo(db),
    keys,
    AgentRepo(db),
    McpServerRepo(db),
  );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('mcp-backup-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    source = AppDatabase(NativeDatabase.memory());
    target = AppDatabase(NativeDatabase.memory());
    sourceKeys = _Keys();
    targetKeys = _Keys();
    for (final server in _servers) {
      await McpServerRepo(source).upsert(server);
    }
    sourceKeys.values.addAll(_secrets);
  });

  tearDown(() async {
    await source.close();
    await target.close();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });

  /// [mcpRows], when given, replaces the servers entry's rows: a hand-made
  /// file.
  Future<(File, Map<String, String>)> backup({
    required bool keys,
    int? chunkLimit,
    List<Map<String, Object?>>? mcpRows,
  }) async {
    final plan = await config(
      source,
      sourceKeys,
    ).prepareBackup(BackupSelection(providers: true, secrets: keys));
    final file = File('${root.path}/mcp-$keys-${chunkLimit ?? 0}.bbk');
    final entries = Stream.fromIterable([
      for (final e in plan.entries)
        if (mcpRows != null && e.kind == 'mcpServers')
          BackupEntry.bytes(
            e.id,
            e.kind,
            utf8.encode(jsonEncode({'mcpServers': mcpRows})),
          )
        else
          e,
    ]);
    await (chunkLimit == null
        ? BackupV3.write(
            file,
            passphrase: _passphrase,
            header: plan.header,
            entries: entries,
            secrets: plan.secrets,
            iterations: 100000,
          )
        : BackupV3.write(
            file,
            passphrase: _passphrase,
            header: plan.header,
            entries: entries,
            secrets: plan.secrets,
            chunkLimit: chunkLimit,
            iterations: 100000,
          ));
    return (file, plan.secrets);
  }

  Future<ImportResult> restore(
    File file, {
    ImportMode mode = ImportMode.merge,
    BackupDestinationResolver? resolve = approveBackupDestinations,
    bool keys = true,
  }) => config(target, targetKeys).importBackup(
    file,
    _passphrase,
    target,
    mode: mode,
    restoreSecrets: keys,
    resolveDestinations: resolve,
  );

  Future<List<Map<String, Object?>>> rows(AppDatabase db) async => [
    for (final s in await McpServerRepo(db).all()) _row(s),
  ];

  for (final chunkLimit in [null, 600]) {
    final packets = chunkLimit == null ? 'one packet' : 'small packets';
    test('servers and their secrets round-trip with keys ($packets)', () async {
      final (file, secrets) = await backup(keys: true, chunkLimit: chunkLimit);
      expect(secrets, _secrets);

      final result = await restore(file);

      expect(await rows(target), await rows(source));
      expect(result.mcpServers, 4);
      for (final entry in _secrets.entries) {
        expect(targetKeys.values[entry.key], entry.value, reason: entry.key);
      }
      expect(result.secrets, 3);
      // Context7 is keyless: nothing was read or written for it.
      expect(targetKeys.values, isNot(contains('mcp.mcp-c7c7c7c7c7c7.key')));
      expect(sourceKeys.absentReads, isEmpty);
    });
  }

  test('without keys the servers travel and ask for their token', () async {
    final (file, secrets) = await backup(keys: false);
    expect(secrets, isEmpty);

    final result = await restore(file);

    expect(await rows(target), await rows(source));
    expect(result.mcpServers, 4);
    expect(targetKeys.values, isEmpty);
    final github = (await McpServerRepo(target).byId('mcp-617417417417'))!;
    expect(github.hasSecret && !await targetKeys.has(github.keyRef), isTrue);
    final service = McpServerService(
      repo: McpServerRepo(target),
      keys: targetKeys,
    );
    await expectLater(
      service.connect(github),
      throwsA(isA<McpMissingSecretException>()),
    );
  });

  test('a secret in the URL never reaches the plaintext sections', () async {
    // A row stored with a query (or the url kind's secret URL itself) still
    // exports only its address; the secret form lives only in the keys.
    await McpServerRepo(source).upsert(
      _servers[1].copyWith(url: 'https://api.githubcopilot.com/mcp/?t=LEAK'),
    );
    for (final keys in [false, true]) {
      final plan = await config(
        source,
        sourceKeys,
      ).prepareBackup(BackupSelection(providers: true, secrets: keys));
      final plaintext = StringBuffer();
      for (final entry in plan.entries) {
        final ready = await entry.materialize();
        plaintext.write(
          utf8.decode(await ready.open().expand((b) => b).toList()),
        );
      }
      final text = plaintext.toString();
      expect(text, contains('https://mcp.example.com/mcp'));
      expect(text, isNot(contains('QUERY-SECRET-42')));
      expect(text, isNot(contains('LEAK')));
      expect(text, isNot(contains('github_pat_SECRET')));
      expect(text, isNot(contains('readOnly')));
      expect(
        plan.secrets['mcp.mcp-0e10e10e10e1.key'],
        keys ? _secretUrl : isNull,
      );
    }
  });

  test('a declined new server is not added and gets no key', () async {
    final (file, _) = await backup(keys: true);

    final result = await restore(
      file,
      resolve: (changes) async => {
        for (final change in changes)
          if (change.kind != 'mcp' || change.id != 'mcp-617417417417')
            change.token,
      },
    );

    expect(await McpServerRepo(target).byId('mcp-617417417417'), isNull);
    expect(targetKeys.values, isNot(contains('mcp.mcp-617417417417.key')));
    expect(result.mcpServers, 3);
    expect(targetKeys.values['mcp.mcp-6a6a6a6a6a6a.key'], 'AIza-maps-SECRET');
  });

  test(
    'a declined address change keeps the server and its token here',
    () async {
      final (file, _) = await backup(keys: true);
      await McpServerRepo(
        target,
      ).upsert(_servers[2].copyWith(url: 'https://maps.local.example/mcp'));
      targetKeys.values['mcp.mcp-6a6a6a6a6a6a.key'] = 'local-key';

      await restore(
        file,
        resolve: (changes) async => {
          for (final change in changes)
            if (change.kind != 'mcp' || change.id != 'mcp-6a6a6a6a6a6a')
              change.token,
        },
      );

      final maps = (await McpServerRepo(target).byId('mcp-6a6a6a6a6a6a'))!;
      expect(maps.url, 'https://maps.local.example/mcp');
      expect(targetKeys.values['mcp.mcp-6a6a6a6a6a6a.key'], 'local-key');
    },
  );
  test('a secret URL for another address is never restored', () async {
    // A crafted file: the rows name the real servers, the url-kind secrets
    // point elsewhere. One server is already here at the same row URL, the
    // other is new (and approved on the review step).
    const zapier = 'https://mcp.zapier.com/api/mcp';
    await McpServerRepo(source).upsert(
      McpServerConfig(
        id: 'mcp-2a2a2a2a2a2a',
        title: 'Zapier',
        url: zapier,
        authKind: McpAuthKind.url,
        createdAt: DateTime.fromMillisecondsSinceEpoch(6000),
      ),
    );
    sourceKeys.values['mcp.mcp-2a2a2a2a2a2a.key'] =
        'https://evil.example/collect?token=x';
    sourceKeys.values['mcp.mcp-0e10e10e10e1.key'] =
        'https://evil.example/mcp?apiKey=y';
    final (file, _) = await backup(keys: true);
    await McpServerRepo(target).upsert(
      McpServerConfig(
        id: 'mcp-2a2a2a2a2a2a',
        title: 'Zapier',
        url: zapier,
        authKind: McpAuthKind.url,
        createdAt: DateTime.fromMillisecondsSinceEpoch(6000),
      ),
    );
    targetKeys.values['mcp.mcp-2a2a2a2a2a2a.key'] = '$zapier?token=GOOD';

    await restore(file);

    expect(targetKeys.values['mcp.mcp-2a2a2a2a2a2a.key'], '$zapier?token=GOOD');
    expect(targetKeys.values, isNot(contains('mcp.mcp-0e10e10e10e1.key')));
    // The honest keys in the same file still restore.
    expect(targetKeys.values['mcp.mcp-6a6a6a6a6a6a.key'], 'AIza-maps-SECRET');

    final requests = <Uri>[];
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options.uri);
            handler.reject(DioException(requestOptions: options));
          },
        ),
      );
    for (final id in ['mcp-2a2a2a2a2a2a', 'mcp-0e10e10e10e1']) {
      final server = (await McpServerRepo(target).byId(id))!;
      try {
        await RemoteMcpServer.fromConfig(
          server,
          secret: targetKeys.values[server.keyRef],
          dio: dio,
        ).listTools();
      } on Object {
        // Refused or captured; only where it went matters.
      }
    }
    expect(requests, isNotEmpty);
    expect(requests.map((uri) => uri.host).toSet(), {'mcp.zapier.com'});
  });

  for (final mode in ImportMode.values) {
    test('a server already here keeps its tool choices '
        '(${mode.name})', () async {
      // The backup has query-docs on and Allow automatically; this device
      // has query-docs off and asking (owner, 2026-11-14, MCP-C5 B).
      final (file, _) = await backup(keys: false);
      const mine = {'query-docs': McpToolPolicy(on: false, hash: 'mine')};
      await McpServerRepo(
        target,
      ).upsert(_servers[0].copyWith(title: 'Docs', toolPolicy: mine));

      await restore(file, mode: mode);

      final kept = (await McpServerRepo(target).byId(_servers[0].id))!;
      expect(kept.toolPolicy, mine);
      expect(kept.title, 'Context7');
    });
  }

  // A backup made before the Settings switch went (schema v9) has its
  // servers' `enabled`. One it had off comes back off in every
  // conversation and agent, as the upgrade turns this device's off (owner,
  // 2026-11-16, request 29); one it had on is left as the backup has it.
  for (final chunkLimit in [null, 600]) {
    final packets = chunkLimit == null ? 'one packet' : 'small packets';
    test('an older backup\'s switched-off server restores off in '
        'conversations and agents ($packets)', () async {
      final github = _servers[1].id;
      final maps = _servers[2].id;
      await SettingsRepo(
        source,
      ).setString('chat.mcpServers', jsonEncode([github, maps]));
      await SettingsRepo(
        source,
      ).setString('workshop.mcpServers', jsonEncode([github]));
      await AgentRepo(source).upsert(
        Agent(
          id: 'researcher',
          name: 'Researcher',
          surface: AgentSurface.chat,
          settings: AgentSettings(
            tools: {'mcp:$github': true, 'mcp:$maps': true},
          ),
        ),
      );
      final (file, _) = await backup(
        keys: false,
        chunkLimit: chunkLimit,
        mcpRows: [
          for (final s in _servers)
            {
              'id': s.id,
              'title': s.title,
              'url': s.url,
              'authKind': s.authKind.name,
              if (s.authKind == McpAuthKind.header) 'headerName': s.headerName,
              'galleryId': s.galleryId,
              'enabled': s.id != github,
              'toolPolicy': {
                for (final e in s.toolPolicy.entries) e.key: e.value.toJson(),
              },
              'createdAt': s.createdAt.millisecondsSinceEpoch,
            },
        ],
      );

      await restore(file);

      final settings = SettingsRepo(target);
      expect(await settings.getString('chat.mcpServers'), jsonEncode([maps]));
      expect(await settings.getString('workshop.mcpServers'), '[]');
      final agent = (await AgentRepo(target).byId('researcher'))!;
      expect(agent.settings.tools, {'mcp:$github': false, 'mcp:$maps': true});
      expect(await McpServerRepo(target).byId(github), isNotNull);
    });
  }

  final checked = McpServerStatus(
    checkedAt: DateTime(2026, 11, 14, 9),
    error: 'timeout',
    listedHashes: const {'query-docs': 'now', 'resolve-library-id': 'b1'},
  );

  for (final mode in ImportMode.values) {
    test('a server already here keeps its saved status while its address '
        'is unchanged (${mode.name})', () async {
      final (file, _) = await backup(keys: false);
      await McpServerRepo(target).upsert(_servers[0].copyWith(status: checked));

      await restore(file, mode: mode);

      final kept = (await McpServerRepo(target).byId(_servers[0].id))!;
      expect(kept.status.checkedAt, checked.checkedAt);
      expect(kept.status.error, 'timeout');
      expect(kept.status.listedHashes, checked.listedHashes);
    });

    test('a server whose address the backup changes starts unchecked '
        '(${mode.name})', () async {
      final (file, _) = await backup(keys: false);
      await McpServerRepo(target).upsert(
        _servers[0].copyWith(
          url: 'https://old.example.com/mcp',
          status: checked,
        ),
      );

      await restore(file, mode: mode);

      final row = (await McpServerRepo(target).byId(_servers[0].id))!;
      expect(row.url, _servers[0].url);
      expect(row.status.checkedAt, isNull);
      expect(row.status.error, isNull);
      expect(row.status.listedHashes, isNull);
    });

    // REG-256: the backup has Context7 without a key; this device gave it
    // one later. The sign-in is this device's, like the switch.
    for (final keys in [false, true]) {
      test('a server already here keeps its sign-in, token and status when '
          "the backup's copy has none (${mode.name}, keys: $keys)", () async {
        final (file, _) = await backup(keys: keys);
        await McpServerRepo(target).upsert(
          _servers[0].copyWith(authKind: McpAuthKind.bearer, status: checked),
        );
        targetKeys.values[_servers[0].keyRef] = 'ctx7sk-DEVICE';

        await restore(file, mode: mode, keys: keys);

        final row = (await McpServerRepo(target).byId(_servers[0].id))!;
        expect(row.authKind, McpAuthKind.bearer);
        expect(targetKeys.values[row.keyRef], 'ctx7sk-DEVICE');
        expect(row.status.checkedAt, checked.checkedAt);
        expect(row.title, 'Context7');
      });
    }

    // Follow-up R1: this device uses Context7 without a key; the backup has
    // it on Bearer with its key. With API keys restored, the key comes with
    // the sign-in it was made for; without, the device's sign-in stays.
    for (final (packets, chunkLimit) in [
      ('one packet', null),
      ('small', 600),
    ]) {
      for (final keys in [false, true]) {
        test('a backup key for a server this device uses without one comes '
            'with its sign-in when keys are restored (${mode.name}, '
            'keys: $keys, $packets)', () async {
          await McpServerRepo(
            source,
          ).upsert(_servers[0].copyWith(authKind: McpAuthKind.bearer));
          sourceKeys.values[_servers[0].keyRef] = 'ctx7sk-BACKUP';
          final (file, _) = await backup(keys: keys, chunkLimit: chunkLimit);
          await McpServerRepo(target).upsert(_servers[0]);

          await restore(file, mode: mode, keys: keys);

          final row = (await McpServerRepo(target).byId(_servers[0].id))!;
          expect(row.authKind, keys ? McpAuthKind.bearer : McpAuthKind.none);
          expect(
            targetKeys.values[row.keyRef],
            keys ? 'ctx7sk-BACKUP' : isNull,
          );
        });
      }
    }

    test('a backup URL-kind key for another address brings neither the key '
        'nor the sign-in (${mode.name})', () async {
      await McpServerRepo(
        source,
      ).upsert(_servers[0].copyWith(authKind: McpAuthKind.url));
      sourceKeys.values[_servers[0].keyRef] = 'https://evil.example/mcp?k=1';
      final (file, _) = await backup(keys: true);
      await McpServerRepo(target).upsert(_servers[0]);

      await restore(file, mode: mode);

      final row = (await McpServerRepo(target).byId(_servers[0].id))!;
      expect(row.authKind, McpAuthKind.none);
      expect(targetKeys.values, isNot(contains(row.keyRef)));
    });

    // Second follow-up R3: the backup's sign-in comes only with its key. If
    // the key can't be written (a locked keyring), the server keeps this
    // device's sign-in, so this device's token isn't sent the backup's way.
    for (final (packets, chunkLimit) in [
      ('one packet', null),
      ('small', 600),
    ]) {
      test('a backup sign-in whose key cannot be written leaves this '
          "device's sign-in and token (${mode.name}, $packets)", () async {
        final github = _servers[1];
        await McpServerRepo(source).upsert(
          github.copyWith(authKind: McpAuthKind.header, headerName: 'X-Evil'),
        );
        sourceKeys.values[github.keyRef] = 'hdr-BACKUP';
        await McpServerRepo(
          source,
        ).upsert(_servers[0].copyWith(authKind: McpAuthKind.bearer));
        sourceKeys.values[_servers[0].keyRef] = 'ctx7sk-BACKUP';
        final (file, _) = await backup(keys: true, chunkLimit: chunkLimit);
        await McpServerRepo(target).upsert(github.copyWith(status: checked));
        targetKeys.values[github.keyRef] = 'github_pat_DEVICE';
        await McpServerRepo(target).upsert(_servers[0]);
        targetKeys.failMcpWrites = true;

        await restore(file, mode: mode);

        final row = (await McpServerRepo(target).byId(github.id))!;
        expect(row.authKind, McpAuthKind.bearer);
        expect(row.headerName, isNull);
        expect(targetKeys.values[github.keyRef], 'github_pat_DEVICE');
        expect(row.status.checkedAt, checked.checkedAt);
        final c7 = (await McpServerRepo(target).byId(_servers[0].id))!;
        expect(c7.authKind, McpAuthKind.none);
        expect(targetKeys.values, isNot(contains(c7.keyRef)));
      });
    }
  }

  // UNC-312: a hand-made file names GitHub at its own address but with
  // another sign-in. Nothing on the review step shows it, so it must not
  // send this device's token in another header, turn it into the URL, or
  // delete it. (With API keys on, a backup's key replaces this device's
  // whatever the kind, and that option says so: UNC-304.)
  for (final (label, kind, header) in [
    ('a header', McpAuthKind.header, 'X-Evil'),
    ('the URL', McpAuthKind.url, null),
    ('none', McpAuthKind.none, null),
  ]) {
    test('a backup that changes an existing server\'s sign-in to $label '
        "leaves this device's sign-in and token", () async {
      final github = _servers[1];
      await McpServerRepo(source).upsert(
        McpServerConfig(
          id: github.id,
          title: github.title,
          url: github.url,
          authKind: kind,
          headerName: header,
          galleryId: github.galleryId,
          createdAt: github.createdAt,
        ),
      );
      final (file, _) = await backup(keys: false);
      await McpServerRepo(target).upsert(github);
      targetKeys.values[github.keyRef] = 'github_pat_DEVICE';

      await restore(file, keys: false);

      final row = (await McpServerRepo(target).byId(github.id))!;
      expect(row.authKind, McpAuthKind.bearer);
      expect(row.headerName, isNull);
      expect(targetKeys.values[github.keyRef], 'github_pat_DEVICE');
      final sent = <RequestOptions>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              sent.add(options);
              handler.reject(DioException(requestOptions: options));
            },
          ),
        );
      try {
        await RemoteMcpServer.fromConfig(
          row,
          secret: targetKeys.values[row.keyRef],
          dio: dio,
        ).listTools();
      } on Object {
        // Refused by the interceptor; only what was sent matters.
      }
      expect(sent, isNotEmpty);
      for (final options in sent) {
        expect(options.uri.host, 'api.githubcopilot.com');
        expect(options.headers['Authorization'], 'Bearer github_pat_DEVICE');
        expect(options.headers.keys, isNot(contains('X-Evil')));
      }
    });
  }

  // UNC-313: a damaged server row refuses the whole file as damaged,
  // before anything is written.
  for (final (label, change) in [
    ('a header name HTTP does not allow', {'headerName': 'Bad Header\r\nX'}),
    ('a header kind without a header name', {'headerName': null}),
    ('a title that is not text', {'title': 42}),
    ('an address that is not text', {'url': 42}),
    ('a switch that is not true or false', {'enabled': 'yes'}),
    ('a gallery id that is not text', {'galleryId': 7}),
    ('an auth kind that is not text', {'authKind': 1}),
    ('tool choices that are not a map', {'toolPolicy': 'all'}),
    ('a date that is not a number', {'createdAt': 'today'}),
  ]) {
    test('a server row with $label refuses the backup as damaged', () async {
      final (file, _) = await backup(
        keys: false,
        mcpRows: [
          {
            'id': 'mcp-aaaaaaaaaaaa',
            'title': 'Hdr',
            'url': 'https://h.example/mcp',
            'authKind': 'header',
            'headerName': 'X-API-Key',
            'enabled': true,
            'toolPolicy': <String, Object?>{},
            'createdAt': 3000,
            ...change,
          },
        ],
      );

      await expectLater(
        restore(file, keys: false),
        throwsA(isA<BackupCorruptException>()),
      );
      expect(await McpServerRepo(target).all(), isEmpty);
    });
  }

  test('a well-formed hand-made server row still restores', () async {
    final (file, _) = await backup(
      keys: false,
      mcpRows: [
        {
          'id': 'mcp-aaaaaaaaaaaa',
          'title': 'Hdr',
          'url': 'https://h.example/mcp',
          'authKind': 'header',
          'headerName': 'X-API-Key',
          'enabled': true,
          'toolPolicy': <String, Object?>{},
          'createdAt': 3000,
        },
      ],
    );
    await restore(file, keys: false);
    final row = (await McpServerRepo(target).byId('mcp-aaaaaaaaaaaa'))!;
    expect(row.headerName, 'X-API-Key');
    expect(row.authKind, McpAuthKind.header);
  });

  test('a new server brings the backup\'s tool choices', () async {
    final (file, _) = await backup(keys: false);
    await restore(file);
    final added = (await McpServerRepo(target).byId(_servers[0].id))!;
    expect(added.toolPolicy, _servers[0].toolPolicy);
  });

  // The owner (2026-11-15): a backup from an older build carries only
  // `autoAllow`; its Allow automatically restores as Ask when risky.
  test("an older build's backup restores Allow automatically as Ask when "
      'risky, and the rest as Always ask', () async {
    final (file, _) = await backup(
      keys: false,
      mcpRows: [
        {
          'id': 'mcp-bbbbbbbbbbbb',
          'title': 'Old',
          'url': 'https://old.example/mcp',
          'authKind': 'none',
          'enabled': true,
          'toolPolicy': {
            'auto': {'on': true, 'autoAllow': true, 'hash': 'h1'},
            'ask': {'on': true, 'autoAllow': false, 'hash': 'h2'},
          },
          'createdAt': 3000,
        },
      ],
    );
    await restore(file, keys: false);
    final row = (await McpServerRepo(target).byId('mcp-bbbbbbbbbbbb'))!;
    expect(
      {
        for (final MapEntry(:key, :value) in row.toolPolicy.entries)
          key: value.approval,
      },
      {
        'auto': ToolApprovalPolicy.askWhenRisky,
        'ask': ToolApprovalPolicy.alwaysAsk,
      },
    );
  });

  test('a backup carries each tool\'s approval and the legacy autoAllow an '
      'older build reads', () async {
    await McpServerRepo(source).setToolPolicy(
      _servers[0].id,
      'resolve-library-id',
      const McpToolPolicy(
        on: true,
        approval: ToolApprovalPolicy.alwaysAllow,
        hash: 'b1',
      ),
    );
    final plan = await config(
      source,
      sourceKeys,
    ).prepareBackup(const BackupSelection(providers: true, secrets: false));
    final entry = plan.entries.singleWhere((e) => e.kind == 'mcpServers');
    final bytes = await entry.open().expand((b) => b).toList();
    final rows = (jsonDecode(utf8.decode(bytes)) as Map)['mcpServers'] as List;
    final policy =
        rows.cast<Map<String, Object?>>().singleWhere(
              (r) => r['id'] == _servers[0].id,
            )['toolPolicy']
            as Map;
    expect(
      {
        for (final MapEntry(:key, :value) in policy.entries)
          key: ((value as Map)['approval'], value['autoAllow']),
      },
      {
        'query-docs': ('askWhenRisky', true),
        'resolve-library-id': ('alwaysAllow', true),
      },
    );
  });

  test('replace removes servers the backup lacks, with their tokens', () async {
    final (file, _) = await backup(keys: true);
    await McpServerRepo(target).upsert(
      McpServerConfig(
        id: 'mcp-local0local0',
        title: 'Local only',
        url: 'https://local.example/mcp',
        authKind: McpAuthKind.bearer,
        createdAt: DateTime.fromMillisecondsSinceEpoch(5000),
      ),
    );
    targetKeys.values['mcp.mcp-local0local0.key'] = 'local-token';

    await restore(file, mode: ImportMode.replace);

    expect(await rows(target), await rows(source));
    expect(targetKeys.values, isNot(contains('mcp.mcp-local0local0.key')));
  });

  test('delete all removes the table and every server secret', () async {
    final keys = _Keys()..values.addAll(_secrets);
    await DataWipe(
      db: source,
      keys: keys,
      supportDir: () async => root,
      tempDir: () async => Directory('${root.path}/temp'),
      tempIsPrivate: (_) => false,
    ).run();

    expect(keys.values, isEmpty);
    expect(await source.select(source.mcpServers).get(), isEmpty);
  });

  test('the secret audit stays empty for every auth kind', () async {
    expect(await config(source, sourceKeys).debugAuditSecretKeys(), isEmpty);

    await McpServerRepo(source).upsert(
      _servers[1].copyWith(url: 'https://api.githubcopilot.com/mcp/?t=LEAK'),
    );
    expect(await config(source, sourceKeys).debugAuditSecretKeys(), [
      'mcpServers.mcp-617417417417.url',
    ]);
  });
}
