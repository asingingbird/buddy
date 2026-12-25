import 'dart:convert';
import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/settings/mcp/mcp_servers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/mcp/mcp_gallery.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';
import 'support/row_menu.dart';

/// REG-276 line 12 (sixteenth review): the rule for an address that may
/// itself be a secret (`mcpAddressMayHoldSecret`, used by Share without key
/// and a backup without keys) missed base64 tokens with `=` padding, tokens
/// with `.`, `~`, `+`, `:` or %-escapes, all-letter and all-digit tokens,
/// and a token in the host name.

/// Zapier's MCP addresses carry a base64 token in the path (`…/s/<token>/mcp`),
/// here with its `=` padding: the review's probe.
const _zapierToken =
    'NjU0ZTNiYzQtYWE5ZS00ZTg4LWI0YjMtOWQ4NjAxYzQ2ZWQxOjEyMzQ1Njc4OTA==';
const _zapierUrl = 'https://mcp.zapier.com/api/mcp/s/$_zapierToken/mcp';

/// jwt.io's sample token.
const _jwt =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9'
    '.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4gRG9lIiwiaWF0IjoxNTE2MjM5MDIyfQ'
    '.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c';

/// Addresses that may hold a secret.
const _personal = [
  // ModelScope's Hosted servers: the corpus's id, and real ones (14 hex
  // digits, from published configs), in the path and in the older
  // subdomain form.
  'https://mcp.api-inference.modelscope.net/3f9a0c1b2d4e4a7b/mcp',
  'https://mcp.api-inference.modelscope.net/13782d38101f40/sse',
  'https://mcp.api-inference.modelscope.net/d4ed08072d2846/sse',
  'https://40e75ac80c524b.api-inference.modelscope.net/sse',
  // Base64 with `=` padding (Zapier; the review's probe).
  _zapierUrl,
  'https://mcp.example.com/s/aGVsbG8gd29ybGQgdGhpcyBpcyBhIHRva2Vu==/mcp',
  'https://mcp.example.com/s/c2VjcmV0LXRva2VuLTEyMw=/mcp',
  // A UUID (Composio, Pipedream).
  'https://x.example/s/123e4567-e89b-12d3-a456-426614174000',
  'https://mcp.pipedream.net/5d4a1f6e-0b7c-4e9a-8d2f-3c1b0a9e8f7d/gmail',
  // A JWT: three base64url parts joined by `.`.
  'https://x.example/mcp/$_jwt/mcp',
  // %-escapes: `%2B` and `%2F` in a base64 token.
  'https://x.example/s/ab3D%2BfG7hJ9kL2mN4pQ6rS8tU0vW/mcp',
  'https://x.example/s/Qm9i%2FYXNlNjQ%2BdG9rZW4%3D/mcp',
  // A token in the host name: 32 hex digits, an AWS Lambda function URL.
  'https://0123456789abcdef0123456789abcdef.mcp.example.com/mcp',
  'https://k7x2m9q4w8e1r5t3y6u0i2o4p8a1s3d5.lambda-url.us-east-1.on.aws/',
  // Base64url with `-` and `_`, cutting it into short parts.
  'https://x.example/t/Xk-9_aQ2-Lm_7Rp4-Zs_1/mcp',
  // `.`, `~` and `:` inside a token.
  'https://x.example/k/sk.Ab3dE5fG7hJ9kL1m/mcp',
  'https://x.example/k/pk~7Hq2Wm9Zr4Lx8Nc3/mcp',
  'https://x.example/k/user:aB3cD4eF5gH6iJ7kL8/mcp',
  // Letters only in mixed case (as Dify's server ids); all digits (20, past
  // Discord's 17-19 digit ids); all lowercase, in the path and as a
  // subdomain; base32.
  'https://x.example/s/QwErTyUiOpAsDfGhJkLz/mcp',
  'https://api.dify.ai/mcp/server/CvNxYdsyOIcouhVo/mcp',
  'https://x.example/s/482910573648291057364829/mcp',
  'https://mcp.example.com/s/22512391677196685318/mcp',
  'https://x.example/s/qwhfkzpxmvlrtbnsjdgcyeua/mcp',
  'https://ylrxkbkkwzkxzhqtetrtzyterbjxyeuq.lambda-url.eu-west-1.on.aws/mcp',
  'https://x.example/s/JBSWY3DPEHPK3PXP4XQ6/mcp',
  // `=` padding on a token of one class: base32 in capitals, digits.
  'https://x.example/s/JBSWYQDPEHPKAPXPJBSWYQDPEH======/mcp',
  'https://x.example/s/48291057364829105736==/mcp',
  // Familiar key shapes in a path: Firecrawl's older hosted address, a
  // GitHub token.
  'https://mcp.firecrawl.dev/fc-33006ff5ded50fc6ebd45043042ccc34/v2/mcp',
  'https://x.example/k/ghp_'
      'aB3dE5fG7hJ9kL1mN3pQ5rS7tU9vW1xY3z/mcp',
];

/// Addresses that do not: public servers, the gallery's, and ordinary ones.
final _ordinary = [
  for (final e in mcpGallery) ...[e.url, ?e.readOnlyUrl],
  'https://mcp.deepwiki.com/mcp',
  'https://api.githubcopilot.com/mcp/',
  'https://mcp.notion.com/mcp',
  'https://mcp.context7.com/mcp',
  'https://huggingface.co/mcp',
  'https://docs.mcp.cloudflare.com/sse',
  'https://server.smithery.ai/@owner/server-name/mcp',
  'https://mcp.linear.app/sse',
  'https://mcp.sentry.dev/mcp',
  'https://example.com/v1/mcp',
  'https://my-mcp-server-01.example.com/mcp',
  'https://api.example.com/mcp/2025-06-18/',
  'https://home.example/mcp',
  'https://home.example/mcp/',
  'https://x.example/mcp_server/streamable',
  'https://mcp.api-inference.modelscope.net/',
  'https://mcp.atlassian.com/v1/sse',
  'https://mcp.firecrawl.dev/v2/mcp',
  'https://remote.mcpservers.org/fetch/mcp',
  'https://app.hubspot.com/mcp/v1/http',
  'https://bindings.mcp.cloudflare.com/sse',
  'https://gitmcp.io/owner/repo',
  'https://example.com/.well-known/oauth-authorization-server',
  'https://example.com/@modelcontextprotocol/server-everything/mcp',
  'https://ec2-54-123-45-67.compute-1.amazonaws.com/mcp',
  'https://myapp-production-3f2a.up.railway.app/mcp',
  'https://my-app-git-feature-branch-myteam.vercel.app/api/mcp',
  'https://my-service-123456789012.us-central1.run.app/mcp',
  'https://us-east-1.example.com/mcp',
  'https://xn--fiqs8s.example/mcp',
  'http://localhost:8080/mcp',
  'https://192.168.1.10/mcp',
  'https://example.com/models/claude-3-5-sonnet-20241022/mcp',
  'https://example.com/Llama-3.1-70B-Instruct-Turbo/mcp',
  'https://example.com/Qwen2.5-Coder-32B-Instruct/mcp',
  'https://example.com/x86_64-linux-gnu/mcp',
  'https://example.com/release-v1.2.3/mcp',
  'https://example.com/files/report_2024_final_v2.pdf',
  'https://example.com/projects/my-project-2024/mcp',
  'https://example.com/api/v1/servers/12345/mcp',
  'https://example.com/users/1234567890/mcp',
  'https://example.com/2024/11/05/mcp',
  'https://example.com/getRepositoryInformation/mcp',
  'https://example.com/XMLHttpRequestHandler/mcp',
  'https://example.com/MyAwesomeMCPServer/mcp',
  'https://example.com/Get-Repo-Info-V2-Final/mcp',
  'https://example.com/oauth2callback',
  'https://example.com/internationalization/mcp',
  'https://example.com/very-long-descriptive-path-name-for-server/mcp',
  // Published public addresses (ChkRule76's sweep): a long registered name;
  // words joined, with digits, or in PascalCase.
  'https://agenticfabricationnetwork.ai/mcp',
  'https://mcp.familyofficeknowledgegraph.ai/mcp',
  'https://shakethatassshowmetwatyougot-qwen-image-edit-251-051e32f.hf.space/'
      'gradio_api/mcp/',
  'https://fishpasters-uncensored-imagetoimage2ref.hf.space/gradio_api/mcp/',
  'https://teamturnersolutions4all-mcp-sentiment.hf.space/gradio_api/mcp/',
  'https://fffiloni-video2openpose2.hf.space/gradio_api/mcp/',
  'https://gitmcp.io/bradtraversy/50projects50days',
  'https://gitmcp.io/swisskyrepo/PayloadsAllTheThings',
  'https://gitmcp.io/FreeCodeCampChina/freecodecamp.cn',
  'https://gitmcp.io/prajwalshettydev/UnrealGenAISupport',
  // A Chinese host name and path (Uri escapes a non-ASCII host).
  'https://工具.智能体平台.cn/mcp',
  'https://mcp.智能体平台.cn/工具/搜索/',
];

final _en = lookupAppLocalizations(const Locale('en'));
const _passphrase = 'Tr0ubad0ur&3';

/// A custom server at the review's probe address, which the rule missed.
final _zapier = McpServerConfig(
  id: 'mcp-2a2a2a2a2a2a',
  title: 'Zapier',
  url: _zapierUrl,
  createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the rule', () {
    for (final url in _personal) {
      test('may hold a secret: $url', () {
        expect(mcpAddressMayHoldSecret(url), isTrue);
      });
    }
    for (final url in _ordinary) {
      test('ordinary: $url', () {
        expect(mcpAddressMayHoldSecret(url), isFalse);
      });
    }

    test('a gallery entry\'s address is never personal, even one the rule '
        'would catch on a custom server', () {
      const long = 'https://mcp.context7.com/mcp/$_zapierToken';
      McpServerConfig server(String? galleryId) => McpServerConfig(
        id: 'mcp-c7c7c7c7c7c7',
        title: 'Context7',
        url: long,
        galleryId: galleryId,
        createdAt: DateTime(2026),
      );
      expect(mcpServerAddressMayHoldSecret(server(null)), isTrue);
      expect(mcpServerAddressMayHoldSecret(server('context7')), isFalse);
    });
  });

  group('Share', () {
    late AppDatabase db;
    late _Keys keys;
    late ProviderContainer container;
    late _Files files;
    late FileSelectorPlatform previousFiles;
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('r76-mcp-share-');
      db = AppDatabase(NativeDatabase.memory());
      keys = _Keys();
      files = _Files('${root.path}/shared.bs');
      previousFiles = FileSelectorPlatform.instance;
      FileSelectorPlatform.instance = files;
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(keys),
        ],
      );
    });

    tearDown(() async {
      FileSelectorPlatform.instance = previousFiles;
      container.dispose();
      await db.close();
      await root.delete(recursive: true);
    });

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
    }

    for (final withKey in [false, true]) {
      testWidgets(
        withKey
            ? 'a newly caught address with no key asks; Include address '
                  'keeps it'
            : 'a newly caught address with no key asks, and Share without '
                  'address leaves the address out',
        (tester) async {
          // Share saves through the desktop's Save as… (the fake [_Files]).
          debugDefaultTargetPlatformOverride = TargetPlatform.linux;
          tester.view.physicalSize = const Size(1280, 800);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await tester.runAsync(
            () => container.read(mcpServerRepoProvider).upsert(_zapier),
          );
          final router = GoRouter(
            initialLocation: McpServersScreen.route,
            routes: [
              GoRoute(
                path: McpServersScreen.route,
                builder: (_, _) => const McpServersScreen(),
              ),
            ],
          );
          addTearDown(router.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp.router(
                routerConfig: router,
                theme: AppTheme.light(),
                locale: const Locale('en'),
                localizationsDelegates: appLocalizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
              ),
            ),
          );
          await settle(tester);

          await chooseRowAction(tester, _en, 'Zapier', _en.actionShare);
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsOneWidget);
          // With no key saved, the question is the address's (owner,
          // 2026-11-18, REG-276.9 A).
          expect(find.text(_en.mcpShareAddressBody), findsOneWidget);
          expect(files.saves, 0);
          await tester.tap(
            find.text(
              withKey ? _en.mcpShareWithAddress : _en.mcpShareWithoutAddress,
            ),
          );
          await settle(tester);

          expect(files.saves, 1);
          final text = await tester.runAsync(
            () => File(files.savePath).readAsString(),
          );
          final server =
              (jsonDecode(text!) as Map<String, Object?>)['server']! as Map;
          if (withKey) {
            expect(server['url'], _zapierUrl);
          } else {
            expect(server, isNot(contains('url')));
            expect(text, isNot(contains(_zapierToken)));
            expect(text, isNot(contains(_zapierToken.substring(0, 24))));
          }

          debugDefaultTargetPlatformOverride = null;
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 31));
        },
      );
    }
  });

  group('a backup without keys', () {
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
      root = await Directory.systemTemp.createTemp('r76-mcp-backup-');
      previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
      source = AppDatabase(NativeDatabase.memory());
      target = AppDatabase(NativeDatabase.memory());
      sourceKeys = _Keys();
      targetKeys = _Keys();
      await McpServerRepo(source).upsert(_zapier);
    });

    tearDown(() async {
      await source.close();
      await target.close();
      PathProviderPlatform.instance = previous;
      await root.delete(recursive: true);
    });

    Future<File> backup({required bool keys}) async {
      final plan = await config(
        source,
        sourceKeys,
      ).prepareBackup(BackupSelection(providers: true, secrets: keys));
      final file = File('${root.path}/address-$keys.bbk');
      await BackupV3.write(
        file,
        passphrase: _passphrase,
        header: plan.header,
        entries: Stream.fromIterable(plan.entries),
        secrets: plan.secrets,
        iterations: 100000,
      );
      return file;
    }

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

    test('leaves a newly caught address out, and the restore needs its '
        'address', () async {
      final file = await backup(keys: false);
      final text = await decrypted(file);
      expect(text, isNot(contains(_zapierToken)));
      expect(text, isNot(contains(_zapierToken.substring(0, 24))));

      await config(target, targetKeys).importBackup(
        file,
        _passphrase,
        target,
        resolveDestinations: approveBackupDestinations,
      );
      final restored = (await McpServerRepo(target).byId(_zapier.id))!;
      expect(restored.url, isEmpty);
      expect(restored.needsAddress, isTrue);
      expect(restored.title, 'Zapier');
    });

    test('with keys, the address travels', () async {
      final file = await backup(keys: true);
      await config(target, targetKeys).importBackup(
        file,
        _passphrase,
        target,
        resolveDestinations: approveBackupDestinations,
      );
      expect((await McpServerRepo(target).byId(_zapier.id))!.url, _zapierUrl);
    });
  });
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// Save as… to [savePath], counting saves.
class _Files extends FileSelectorPlatform {
  _Files(this.savePath);
  final String savePath;
  var saves = 0;

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    saves++;
    return FileSaveLocation(savePath);
  }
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
