import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/mcp_chat_tools.dart';
import 'package:buddy/features/settings/mcp/mcp_server_setup_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_sharing.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/mcp/mcp_server_proposal.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    show ProviderContainer, UncontrolledProviderScope;
import 'package:flutter_test/flutter_test.dart';

import 'support/l10n_host.dart';

/// Round 82, the nineteenth review's MCP fixes that need no owner choice:
///
/// * REG-272: a server on a platform where anyone can have an address
///   (Tailscale Funnel, AWS Lambda URLs, Azure, tunnels…), on a country's
///   public suffix, or at a numeric address never reads Official.
/// * REG-276 line 26: `mcp_server_propose` refuses an address that still
///   holds a key placeholder, as it refused `{KEY}`.
/// * REG-276 line 10: a shared full-access GitHub server opens its add page
///   with Read-only off, as the file says.
/// * REG-276 line 6: an MCP call that failed in Buddy's own words, passing
///   none of its server's text on to the model, is not outside content: the
///   next Ask when risky tool doesn't ask for it.
void main() {
  group('REG-272: shared platforms, suffixes and numeric addresses', () {
    McpServerProposal said(String host, String domain, {String? page}) =>
        McpServerProposal(
          id: 'p',
          title: 'Acme',
          url: 'https://$host/mcp',
          authKind: 'bearer',
          publisher: 'Acme',
          official: true,
          publisherDomain: domain,
          sourceUrl: 'https://${page ?? host}/',
          summary: 'Notes.',
        );

    // The review's probe, each as the helper would call it.
    final strangers = {
      'abc.lambda-url.us-east-1.on.aws': 'on.aws',
      'box.tail1234.ts.net': 'ts.net',
      'srv.tail1234.ts.net': 'tail1234.ts.net',
      'acme.azure-api.net': 'azure-api.net',
      'acme.happyhill-1a2b3c.eastus.azurecontainerapps.io':
          'azurecontainerapps.io',
      'acme-mcp.cn-hangzhou.fcapp.run': 'fcapp.run',
      'acme.blogspot.com': 'blogspot.com',
      'a1b2c3d4e5f6.lhr.life': 'lhr.life',
      'acme.serveo.net': 'serveo.net',
      'rnxyz-1-2-3-4.a.free.pinggy.link': 'pinggy.link',
      'ab12-34-56.ngrok-free.dev': 'ngrok-free.dev',
      'mcp.gov.au': 'gov.au',
      'mcp.edu.au': 'edu.au',
      'mcp.co.ua': 'co.ua',
      'mcp.com.ru': 'com.ru',
      'acme.eu.org': 'eu.org',
      '0x7f.0.0.1': '0x7f.0.0.1',
      '0x7f.1': '0x7f.1',
      '2130706433.example.017': 'example.017',
    };
    for (final MapEntry(key: host, value: domain) in strangers.entries) {
      test('$host said official on $domain is third-party', () {
        expect(
          mcpProposalTrust(said(host, domain)),
          McpProposalTrust.thirdParty,
        );
      });
    }

    test('a vendor on its own domain is still official', () {
      for (final (host, domain, page) in [
        ('mcp.notion.com', 'notion.com', 'developers.notion.com'),
        ('mcp.1password.com', '1password.com', 'developer.1password.com'),
        ('mcp.acme.co.uk', 'acme.co.uk', 'docs.acme.co.uk'),
        ('mcp.acme.com.ua', 'acme.com.ua', 'acme.com.ua'),
      ]) {
        expect(
          mcpProposalTrust(said(host, domain, page: page)),
          McpProposalTrust.official,
          reason: host,
        );
      }
    });
  });

  group('REG-276 line 26: an address with a key placeholder', () {
    Map<String, dynamic> args(String url) => {
      'name': 'Weather',
      'summary': 'Forecasts for any city.',
      'publisher': 'someone',
      'url': url,
      'auth': 'url',
      'sourceUrl': 'https://github.com/someone/weather-mcp',
    };
    final placeholder = mcpProposalProblem(
      args('https://w.example.com/{KEY}/mcp'),
    );

    test('the {KEY} refusal, as before', () {
      expect(placeholder, contains('placeholders'));
    });
    for (final url in [
      'https://w.example.com/<YOUR_KEY>/mcp',
      'https://w.example.com/%3CYOUR_KEY%3E/mcp',
      'https://w.example.com/YOUR_API_KEY/mcp',
      'https://w.example.com/your-token/mcp',
      'https://w.example.com/my_secret/mcp',
      'https://w.example.com/API_KEY/mcp',
      'https://w.example.com/v1/ACCESS_TOKEN/mcp',
      'https://w.example.com/%7BKEY%7D/mcp',
      'https://w.example.com/your-api-key/mcp',
      'https://w.example.com/YOUR-API-KEY/mcp',
      // Written to be filled in "here".
      'https://w.example.com/your-api-key-here/mcp',
      'https://w.example.com/your_key_here/mcp',
      'https://w.example.com/YOUR_KEY_HERE/mcp',
      // A secret or id named after "your" or "my", whatever names it.
      'https://w.example.com/your-github-token/mcp',
      'https://w.example.com/your-openai-api-key/mcp',
      'https://w.example.com/your-notion-api-key/mcp',
      'https://w.example.com/your-smithery-api-key/mcp',
      'https://w.example.com/your-bearer-token/mcp',
      'https://w.example.com/your-personal-access-token/mcp',
      'https://w.example.com/your-client-secret/mcp',
      'https://w.example.com/your-secret-key/mcp',
      'https://w.example.com/your-private-key/mcp',
      'https://w.example.com/your-app-password/mcp',
      'https://w.example.com/my-bot-token/mcp',
      'https://w.example.com/your-user-token/mcp',
      'https://w.example.com/YOUR-GITHUB-TOKEN/mcp',
      'https://w.example.com/your-org-id/mcp',
      'https://w.example.com/your_client_id/mcp',
      'https://w.example.com/my-id/mcp',
      'https://w.example.com/my-docs-key/mcp',
    ]) {
      test('$url is refused like {KEY}', () {
        expect(mcpProposalProblem(args(url)), placeholder);
      });
    }
    for (final url in [
      'https://mcp.notion.com/mcp',
      'https://w.example.com/v1/mcp',
      'https://w.example.com/keyboard/mcp',
      'https://w.example.com/my-mcp/mcp',
      'https://w.example.com/your-notes/mcp',
      'https://w.example.com/tokens/list/mcp',
      'https://w.example.com/100%25/mcp',
      // Real paths: such a word inside another, or an id with KEY in it.
      'https://w.example.com/my-android/mcp',
      'https://w.example.com/my-paid/mcp',
      'https://w.example.com/your-grid/mcp',
      'https://w.example.com/my-monkey/mcp',
      'https://w.example.com/my-hockey/mcp',
      'https://w.example.com/my-turkey/mcp',
      'https://w.example.com/my-keyboard/mcp',
      'https://w.example.com/my-api/mcp',
      'https://w.example.com/your-account/mcp',
      'https://w.example.com/api-key-docs/mcp',
      'https://w.example.com/MONKEY/mcp',
      'https://w.example.com/KEYS/mcp',
      'https://w.example.com/TOKENS/mcp',
      'https://w.example.com/SECRETARIAT/mcp',
      'https://w.example.com/s/01HQKEYZ8X2M4N6P7R9T0V1W3Y/mcp',
      'https://w.example.com/s/MFRGGZDFKEYWQ2LKNNWG23TPOBYXE43U/mcp',
      // An escape that isn't UTF-8 is no placeholder, and no error.
      'https://w.example.com/%C3%28/mcp',
      'https://w.example.com/%E0%A4%A/mcp',
    ]) {
      test('$url is accepted', () {
        expect(mcpProposalProblem(args(url)), isNull);
      });
    }
  });

  group('REG-276 line 10: a shared GitHub server opens as it was shared', () {
    late AppDatabase db;
    late ProviderContainer c;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
    });
    tearDown(() async {
      c.dispose();
      await db.close();
    });

    /// GitHub's add page, opened from a file shared from a server at [url].
    Future<bool> readOnlyOf(WidgetTester tester, String url) async {
      final doc = McpShareDocument.parse(
        McpShareDocument.encode(
          McpServerConfig(
            id: 'gh',
            title: 'GitHub',
            url: url,
            authKind: McpAuthKind.bearer,
            galleryId: 'github',
            createdAt: DateTime(2026),
          ),
        ),
      );
      expect(doc.entryId, 'github');
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: l10nHost(
            McpServerSetupScreen(entryId: doc.entryId, prefill: doc.prefill),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return tester.widget<AppSwitch>(find.byType(AppSwitch)).value;
    }

    testWidgets('full access: Read-only off', (tester) async {
      expect(
        await readOnlyOf(tester, 'https://api.githubcopilot.com/mcp/'),
        isFalse,
      );
    });
    testWidgets('read-only: Read-only on', (tester) async {
      expect(
        await readOnlyOf(tester, 'https://api.githubcopilot.com/mcp/readonly'),
        isTrue,
      );
    });
    testWidgets('another address: Read-only on, as the page starts', (
      tester,
    ) async {
      expect(await readOnlyOf(tester, 'https://gh.example.com/mcp'), isTrue);
    });
    testWidgets('the helper\'s Set up still starts read-only', (tester) async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: l10nHost(
            const McpServerSetupScreen(
              entryId: 'github',
              prefill: McpServerPrefill(
                title: 'GitHub',
                url: 'https://api.githubcopilot.com/mcp/',
                authKind: McpAuthKind.bearer,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<AppSwitch>(find.byType(AppSwitch)).value, isTrue);
    });
  });

  group('REG-276 line 6: a failed call is not outside content', () {
    late AppDatabase db;
    late ProviderRepo repo;
    late _Keys keys;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      repo = ProviderRepo(db);
      keys = _Keys()..values['p1.key'] = 'sk-x';
      await repo.upsertProvider(
        const Provider(
          id: 'p1',
          name: 'GW',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://x/v1',
          keyRef: 'p1.key',
        ),
      );
      await repo.upsertModel(
        const Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'model-x',
          displayName: 'X',
          caps: ModelCapabilities(tools: true),
        ),
      );
    });
    tearDown(() => db.close());

    /// One message whose model calls the gallery Notes server's tool (which
    /// answers [notes]), then [next]: GitHub's Create issue on Ask when risky,
    /// or web_fetch; returns the tools asked for, by name.
    Future<List<String>> askedAfter(ToolResult notes, String next) async {
      final asked = <String>[];
      await LlmService(
            adapters: {
              ProviderKind.openAiCompatible: _Script([
                ['Notes__save'],
                [next],
              ]),
            },
            providers: repo,
            keys: keys,
            attachments: AttachmentStore(db),
          )
          .chat(
            ChatTurnRequest(
              modelRef: 'p1/m1',
              messages: const [
                Message(role: Role.user, parts: [TextPart('Save and file')]),
              ],
              extraTools: [
                _Remote('Notes__save', serverId: 'notes', result: notes),
                _Remote(
                  'GitHub__create_issue',
                  serverId: 'gh',
                  approval: ToolApprovalPolicy.askWhenRisky,
                ),
                _Fetch(),
              ],
              approveTool: (r) async {
                asked.add(r.toolName);
                return ToolApprovalAnswer.allowOnce;
              },
            ),
          )
          .toList();
      return asked;
    }

    const next = ['GitHub__create_issue', 'web_fetch'];
    for (final code in [
      'http:503',
      'timeout',
      'network',
      'auth:401',
      'missingSecret',
      'stopped',
    ]) {
      for (final tool in next) {
        test('$code, then $tool: it runs unasked', () async {
          expect(
            await askedAfter(
              ToolResult.error(
                'Notes could not run save: the server answered HTTP 503.',
                failure: code,
              ),
              tool,
            ),
            isEmpty,
          );
        });
      }
    }
    for (final (name, result) in [
      ('output', const ToolResult('saved')),
      ('an error result', const ToolResult.error('Note too long.')),
      (
        'a JSON-RPC error',
        const ToolResult.error(
          'Notes could not run save.\n<tool_result>Bad id</tool_result>',
          failure: 'rpc:-32602:Bad id',
        ),
      ),
      (
        'a protocol complaint',
        const ToolResult.error('…', failure: 'protocol'),
      ),
      (
        'a redirect',
        const ToolResult.error('…', failure: 'redirect:https://e.example'),
      ),
    ]) {
      for (final tool in next) {
        test('$name, then $tool: it asks, as before', () async {
          expect(await askedAfter(result, tool), [tool]);
        });
      }
    }

    test('a kept reply: only output the server sent counts', () {
      ToolStep step({String? failure, bool ok = false}) => ToolStep(
        serverId: 'notes',
        server: 'Notes',
        tool: 'save',
        ok: ok,
        failure: failure,
      );
      expect(mcpReplyHadToolOutput([step(failure: 'http:503')]), isFalse);
      expect(mcpReplyHadToolOutput([step(failure: 'timeout')]), isFalse);
      expect(
        mcpReplyUsedOutsideTools(
          citations: const {},
          toolSteps: [step(failure: 'network')],
        ),
        isFalse,
      );
      expect(mcpReplyHadToolOutput([step(ok: true)]), isTrue);
      expect(mcpReplyHadToolOutput([step()]), isTrue);
      expect(mcpReplyHadToolOutput([step(failure: 'rpc:1:x')]), isTrue);
      expect(
        mcpReplyHadToolOutput([step(failure: 'http:503'), step(ok: true)]),
        isTrue,
      );
    });
  });
}

/// Calls each round's tools (by name, no arguments), then answers.
class _Script extends APIClient {
  _Script(this.rounds);
  final List<List<String>> rounds;
  var _round = 0;

  @override
  ProviderKind get kind => ProviderKind.openAiCompatible;

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    final round = _round++;
    if (round < rounds.length) {
      for (final (i, name) in rounds[round].indexed) {
        final id = 'c$round-$i';
        yield ToolCallStart(id, name);
        yield ToolCallArgsDelta(
          id,
          name == 'web_fetch' ? '{"url":"https://example.com"}' : '{}',
        );
        yield ToolCallEnd(id);
      }
      yield const StreamDone(FinishReason.toolCalls);
    } else {
      yield const TextDelta('Answer.');
      yield const StreamDone(FinishReason.stop);
    }
  }

  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials creds, {
    CancelToken? cancelToken,
  }) async => const ProviderProbeResult(ok: true);
}

/// A gallery server's tool (no Custom server is on, so only outside content
/// makes Ask when risky ask).
class _Remote implements ThirdPartyTool {
  _Remote(
    this.name, {
    required this.serverId,
    this.approval = ToolApprovalPolicy.alwaysAllow,
    this.result = const ToolResult('remote output'),
  });

  @override
  final String name;
  @override
  final String serverId;
  @override
  final ToolApprovalPolicy approval;
  final ToolResult result;

  @override
  bool get fromGallery => true;
  @override
  bool get readOnly => false;
  @override
  String get serverTitle => name.split('__').first;
  @override
  String get mcpName => name.split('__').last;
  @override
  String get toolTitle => mcpName;
  @override
  bool get destructiveHint => false;
  @override
  ToolNetwork get network => ToolNetwork.thirdParty;
  @override
  ToolSpec spec(ToolContext ctx) =>
      ToolSpec(name: name, description: 'remote', parameters: const {});
  @override
  Future<ToolResult> run(Map<String, dynamic> input, ToolContext ctx) async =>
      result;
}

/// Buddy's own page reader: asks once the chat holds a server's output.
class _Fetch implements BuddyTool {
  @override
  String get name => 'web_fetch';
  @override
  ToolNetwork get network => ToolNetwork.openWeb;
  @override
  ToolSpec spec(ToolContext ctx) =>
      ToolSpec(name: name, description: 'fetch', parameters: const {});
  @override
  Future<ToolResult> run(Map<String, dynamic> input, ToolContext ctx) async =>
      const ToolResult('page');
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
