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
import 'package:buddy/features/chat/mcp_chat_tools.dart';
import 'package:buddy/features/settings/mcp/mcp_sharing.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/mcp/mcp_server_service.dart';
import 'package:buddy/services/mcp/mcp_server_status.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';

/// DATA-50 A (owner, 2026-11-16): a backup made without keys treats an MCP
/// server address that may hold a secret like a key. It leaves the address
/// of such a custom server out (never a gallery server's); a restore adds a
/// new one without it, needing its address, never connected or offered to
/// chats or agents, and a server already on the device keeps its own.
class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  @override
  Future<void> write(String keyRef, String secret) async =>
      values[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async => values[keyRef];
  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);
}

const _passphrase = 'Tr0ubad0ur&3';

/// ModelScope's Hosted servers carry their secret in the path.
const _secretSegment = '3f9a0c1b2d4e4a7b';
const _personalUrl =
    'https://mcp.api-inference.modelscope.net/$_secretSegment/mcp';
const _toolHash =
    'a6a60e4e1dc87c2a2ecb9a922e01a0dd8a235afc4dcbade7447da0592c950adf';

final _modelScope = McpServerConfig(
  id: 'mcp-5c5c5c5c5c5c',
  title: 'ModelScope fetch',
  url: _personalUrl,
  authKind: McpAuthKind.bearer,
  toolPolicy: const {'fetch': McpToolPolicy(on: true, hash: _toolHash)},
  createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
);

/// An ordinary custom address: nothing in it looks personal.
final _home = McpServerConfig(
  id: 'mcp-40e40e40e40e',
  title: 'Home',
  url: 'https://home.example/mcp',
  createdAt: DateTime.fromMillisecondsSinceEpoch(2000),
);

/// A gallery entry's address is the gallery's, even one that would look
/// personal on a custom server.
const _galleryLongUrl = 'https://mcp.context7.com/mcp/v2a3b4c5d6e7f8a9';
final _gallery = McpServerConfig(
  id: 'mcp-c7c7c7c7c7c7',
  title: 'Context7',
  url: _galleryLongUrl,
  galleryId: 'context7',
  createdAt: DateTime.fromMillisecondsSinceEpoch(3000),
);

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
    root = await Directory.systemTemp.createTemp('r75-mcp-address-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    source = AppDatabase(NativeDatabase.memory());
    target = AppDatabase(NativeDatabase.memory());
    sourceKeys = _Keys();
    targetKeys = _Keys();
    for (final server in [_modelScope, _home, _gallery]) {
      await McpServerRepo(source).upsert(server);
    }
    sourceKeys.values[_modelScope.keyRef] = 'ms-token-SECRET';
  });

  tearDown(() async {
    await source.close();
    await target.close();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });

  /// [mcpRows], when given, replaces the servers entry's rows: a hand-made
  /// file.
  Future<File> backup({
    required bool keys,
    List<Map<String, Object?>>? mcpRows,
  }) async {
    final plan = await config(
      source,
      sourceKeys,
    ).prepareBackup(BackupSelection(providers: true, secrets: keys));
    final file = File('${root.path}/address-$keys.bbk');
    await BackupV3.write(
      file,
      passphrase: _passphrase,
      header: plan.header,
      entries: Stream.fromIterable([
        for (final e in plan.entries)
          if (mcpRows != null && e.kind == 'mcpServers')
            BackupEntry.bytes(
              e.id,
              e.kind,
              utf8.encode(jsonEncode({'mcpServers': mcpRows})),
            )
          else
            e,
      ]),
      secrets: plan.secrets,
      iterations: 100000,
    );
    return file;
  }

  /// Everything the file holds, decrypted: its header, every entry and its
  /// keys.
  Future<String> decrypted(File file) async {
    final staged = await BackupV3.stage(
      file,
      _passphrase,
      Directory('${root.path}/staged')..createSync(),
    );
    try {
      return [
        jsonEncode(staged.header),
        for (final entry in staged.entries) await entry.file.readAsString(),
        jsonEncode(staged.secrets),
      ].join('\n');
    } finally {
      await staged.dispose();
    }
  }

  Future<Map<String, Map<String, dynamic>>> serverRows(File file) async {
    final staged = await BackupV3.stage(
      file,
      _passphrase,
      Directory('${root.path}/rows')..createSync(),
    );
    try {
      final entry = staged.entries.singleWhere((e) => e.kind == 'mcpServers');
      final data = jsonDecode(await entry.file.readAsString()) as Map;
      return {
        for (final row
            in (data['mcpServers'] as List).cast<Map<String, dynamic>>())
          row['id'] as String: row,
      };
    } finally {
      await staged.dispose();
    }
  }

  Future<ImportResult> restore(
    File file, {
    ImportMode mode = ImportMode.merge,
  }) => config(target, targetKeys).importBackup(
    file,
    _passphrase,
    target,
    mode: mode,
    resolveDestinations: approveBackupDestinations,
  );

  group('export', () {
    test('without keys, a custom server whose address may hold a secret '
        'has no url, and the secret is nowhere in the backup', () async {
      final file = await backup(keys: false);

      final rows = await serverRows(file);
      expect(rows[_modelScope.id], isNot(contains('url')));
      // Nothing else in its row changes.
      expect(rows[_modelScope.id], {
        'id': _modelScope.id,
        'title': 'ModelScope fetch',
        'authKind': 'bearer',
        'galleryId': null,
        'toolPolicy': {
          'fetch': {
            'on': true,
            'approval': 'alwaysAsk',
            'autoAllow': false,
            'hash': _toolHash,
          },
        },
        'createdAt': 1000,
      });
      expect(await decrypted(file), isNot(contains(_secretSegment)));
    });

    test('with keys, the address travels as today', () async {
      final file = await backup(keys: true);

      final rows = await serverRows(file);
      expect(rows[_modelScope.id]!['url'], _personalUrl);
      expect(await decrypted(file), contains('ms-token-SECRET'));
    });

    for (final keys in [false, true]) {
      test('gallery and ordinary addresses are kept '
          '(${keys ? 'with' : 'without'} keys)', () async {
        final rows = await serverRows(await backup(keys: keys));
        expect(rows[_home.id]!['url'], 'https://home.example/mcp');
        expect(rows[_gallery.id]!['url'], _galleryLongUrl);
      });
    }
  });

  group('restore', () {
    for (final mode in ImportMode.values) {
      test(
        'into an empty device, the server needs its address, is never '
        'connected and is offered to no chat or agent (${mode.name})',
        () async {
          final file = await backup(keys: false);

          final result = await restore(file, mode: mode);

          expect(result.mcpServers, 3);
          final restored = (await McpServerRepo(target).byId(_modelScope.id))!;
          expect(restored.url, isEmpty);
          expect(restored.title, 'ModelScope fetch');
          expect(restored.authKind, McpAuthKind.bearer);
          expect(restored.toolPolicy, _modelScope.toolPolicy);
          // The others arrive with their addresses.
          expect(
            (await McpServerRepo(target).byId(_home.id))!.url,
            'https://home.example/mcp',
          );
          expect(
            (await McpServerRepo(target).byId(_gallery.id))!.url,
            _galleryLongUrl,
          );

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
          final service = McpServerService(
            repo: McpServerRepo(target),
            keys: targetKeys..values[restored.keyRef] = 'typed-token',
            dio: dio,
          );
          // A chat or an agent that has it on is offered none of its tools.
          expect(await service.toolsForTurn([restored.id]), isEmpty);
          await expectLater(
            service.tools(restored, refresh: true),
            throwsA(isA<McpException>()),
          );
          expect(requests, isEmpty);
          // Nothing was learned from a server never asked.
          await Future<void>.delayed(Duration.zero);
          final after = (await McpServerRepo(target).byId(restored.id))!;
          expect(after.status.checkedAt, isNull);
          expect(after.status.error, isNull);
          final all = await McpServerRepo(target).all();
          expect(mcpActiveServerIds({restored.id, _home.id}, all), {_home.id});
          expect(mcpOfferedTools(after), isEmpty);
        },
      );

      test('into a device that has the server, it keeps its own address '
          '(${mode.name})', () async {
        final file = await backup(keys: false);
        const local =
            'https://mcp.api-inference.modelscope.net/9e8d7c6b5a4f3e2d/mcp';
        final checked = McpServerStatus(
          checkedAt: DateTime.fromMillisecondsSinceEpoch(5000),
          listedHashes: const {'fetch': _toolHash},
        );
        await McpServerRepo(
          target,
        ).upsert(_modelScope.copyWith(url: local, status: checked));

        await restore(file, mode: mode);

        final kept = (await McpServerRepo(target).byId(_modelScope.id))!;
        expect(kept.url, local);
        expect(kept.status.checkedAt, checked.checkedAt);
        expect(kept.status.listedHashes, checked.listedHashes);
      });
    }

    test('a row without url that is not a custom server is refused', () async {
      final file = await backup(
        keys: false,
        mcpRows: [
          {
            'id': 'mcp-617417417417',
            'title': 'GitHub',
            'authKind': 'bearer',
            'galleryId': 'github',
            'toolPolicy': const <String, Object?>{},
            'createdAt': 2000,
          },
        ],
      );

      await expectLater(restore(file), throwsA(isA<Exception>()));
      expect(await McpServerRepo(target).all(), isEmpty);
    });

    test('a with-keys backup restores the address as today', () async {
      final file = await backup(keys: true);

      await restore(file);

      expect(
        (await McpServerRepo(target).byId(_modelScope.id))!.url,
        _personalUrl,
      );
    });
  });

  test('Share leaves out the same addresses it did: a custom server whose '
      'address may hold a secret, never a gallery one', () {
    expect(mcpAddressMayHoldSecret(_personalUrl), isTrue);
    final file = jsonDecode(
      McpShareDocument.encode(_modelScope, withAddress: false),
    );
    expect((file as Map)['server'], isNot(contains('url')));
    expect(
      jsonDecode(McpShareDocument.encode(_gallery))['server']['url'],
      _galleryLongUrl,
    );
  });
}
