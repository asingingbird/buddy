import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/mcp_chat_tools.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/mcp/mcp_buddy_tools.dart';
import 'package:buddy/services/mcp/mcp_client.dart';
import 'package:buddy/services/mcp/mcp_server.dart' show McpToolResult;
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/ui/theme.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

final en = lookupAppLocalizations(const Locale('en'));
final zh = lookupAppLocalizations(const Locale('zh'));

/// Round 73, McpLoop73 (fifteenth-review fix round, 2026-11-16): "Allow for
/// this reply" follows the tool, not the name the model calls it by
/// (REG-264); stopped calls and declined pages are not outside content
/// (REG-267 line 7); a call that fails in a way Buddy has no MCP error for
/// still says why in the app's language (REG-263 line 31). The real tool
/// loop and the real MCP tools run; the model and the servers are scripted.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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

  LlmService service(_Script model) => LlmService(
    adapters: {ProviderKind.openAiCompatible: model},
    providers: repo,
    keys: keys,
    attachments: AttachmentStore(db),
  );

  McpToolInfo info(String name) =>
      McpToolInfo(name: name, inputSchema: const {'type': 'object'});

  /// A server titled [title] whose [tools] are on, on Always ask, in the
  /// order given (as its `tools/list` sent them).
  McpServerTools server(String id, String title, List<String> tools) {
    final infos = [for (final t in tools) info(t)];
    return McpServerTools(
      config: McpServerConfig(
        id: id,
        title: title,
        url: 'https://$id.example/mcp',
        createdAt: DateTime(2026),
        toolPolicy: {for (final i in infos) i.name: i.policy(on: true)},
      ),
      source: _Source(id, title),
      tools: infos,
    );
  }

  /// One turn of a reply (the first, or a Continue of it): the model calls
  /// [call] once; each card is answered [answer] and recorded in [asked]
  /// as `<server id>/<MCP name>` (the tools have no titles, so the card's
  /// title is the MCP name).
  Future<List<LlmStreamEvent>> turn(
    List<ThirdPartyTool> tools,
    String call,
    Set<String> allowed,
    List<String> asked, {
    ToolApprovalAnswer answer = ToolApprovalAnswer.allowForReply,
  }) => service(_Script([(call, '{}')]))
      .chat(
        ChatTurnRequest(
          modelRef: 'p1/m1',
          messages: const [
            Message(role: Role.user, parts: [TextPart('file it')]),
          ],
          extraTools: tools,
          allowedForReply: allowed,
          approveTool: (r) async {
            asked.add('${r.tool!.serverId}/${r.tool!.toolTitle}');
            return answer;
          },
        ),
      )
      .toList();

  group('REG-264: Allow for this reply follows the tool, not its name', () {
    test("a Continue asks for another server's tool that took the allowed "
        "tool's name", () async {
      final personal = server('a', 'GitHub', ['create_issue']);
      final work = server('b', 'GitHub', ['create_issue']);
      final both = mcpBuddyTools([personal, work]);
      expect(both.map((t) => t.name), [
        'GitHub__create_issue',
        startsWith('GitHub__create_issue_'),
      ]);
      final allowed = <String>{};
      final asked = <String>[];
      // The reply: the personal server's create_issue, allowed for the
      // reply.
      await turn(both, 'GitHub__create_issue', allowed, asked);
      expect(asked, ['a/create_issue']);
      expect((personal.source as _Source).runs, 1);

      // Its Continue, with the personal server off: the work server's
      // create_issue now has the plain name, and must ask.
      final onlyWork = mcpBuddyTools([work]);
      expect(onlyWork.single.name, 'GitHub__create_issue');
      await turn(onlyWork, 'GitHub__create_issue', allowed, asked);
      expect(asked, ['a/create_issue', 'b/create_issue']);
      expect((work.source as _Source).runs, 1);
    });

    test("a Continue asks for the server's other tool that took the allowed "
        "tool's name", () async {
      // `x.y` and `x_y` both read `Notes__x_y`; the first listed gets it.
      final first = server('n', 'Notes', ['x.y', 'x_y']);
      final allowed = <String>{};
      final asked = <String>[];
      final tools = mcpBuddyTools([first]);
      expect(tools.first.name, 'Notes__x_y');
      await turn(tools, 'Notes__x_y', allowed, asked);
      expect(asked, ['n/x.y']);

      // The server lists them the other way round in the Continue.
      final swapped = mcpBuddyTools([
        server('n', 'Notes', ['x_y', 'x.y']),
      ]);
      expect(swapped.first.toolTitle, 'x_y');
      expect(swapped.first.name, 'Notes__x_y');
      await turn(swapped, 'Notes__x_y', allowed, asked);
      expect(asked, ['n/x.y', 'n/x_y']);
    });

    test('the allowed tool itself still runs unasked through a Continue, '
        'under another name', () async {
      final personal = server('a', 'GitHub', ['create_issue']);
      final work = server('b', 'GitHub', ['create_issue']);
      final allowed = <String>{};
      final asked = <String>[];
      // Allowed while it had the hashed name (the work server listed first).
      final both = mcpBuddyTools([work, personal]);
      final hashed = both.firstWhere((t) => t.serverId == 'a').name;
      expect(hashed, startsWith('GitHub__create_issue_'));
      await turn(both, hashed, allowed, asked);
      expect(asked, ['a/create_issue']);
      // The Continue offers it alone, under the plain name: no card.
      await turn(
        mcpBuddyTools([personal]),
        'GitHub__create_issue',
        allowed,
        asked,
      );
      expect(asked, ['a/create_issue']);
      expect((personal.source as _Source).runs, 2);
    });
  });

  group('REG-267 line 7: what counts as outside content', () {
    ToolStep step({bool stopped = false, bool declined = false}) => ToolStep(
      serverId: 'gh',
      server: 'GitHub',
      tool: 'Create issue',
      ok: false,
      stopped: stopped,
      declined: declined,
    );

    test('a Stopped call brought nothing back', () {
      expect(mcpReplyHadToolOutput([step(stopped: true)]), isFalse);
      expect(
        mcpReplyUsedOutsideTools(
          citations: const {},
          toolSteps: [step(stopped: true)],
        ),
        isFalse,
      );
      // Another call of the reply that brought output still counts.
      expect(
        mcpReplyHadToolOutput([
          step(stopped: true),
          const ToolStep(
            serverId: 'gh',
            server: 'GitHub',
            tool: 'Search',
            ok: true,
            output: 'issue text',
          ),
        ]),
        isTrue,
      );
    });

    test('a declined page was never opened', () {
      const declined = SearchEntry(
        query: 'https://example.org/a',
        ok: false,
        engine: '',
        turn: 1,
        declined: true,
      );
      expect(
        mcpReplyUsedOutsideTools(
          searches: const [declined],
          citations: const {},
          toolSteps: const [],
        ),
        isFalse,
      );
      const read = SearchEntry(
        query: 'https://example.org/a',
        ok: true,
        engine: '',
        turn: 1,
      );
      expect(
        mcpReplyUsedOutsideTools(
          searches: const [declined, read],
          citations: const {},
          toolSteps: const [],
        ),
        isTrue,
      );
    });
  });

  group("REG-263 line 31: a failure Buddy has no MCP error for, in the app's "
      'language', () {
    test('a tools/call result whose content is not a list is not MCP', () {
      expect(
        () => McpClient.mapToolCallResult({'content': 'oops'}),
        throwsA(isA<McpProtocolException>()),
      );
      expect(
        McpClient.mapToolCallResult({
          'content': [
            {'type': 'text', 'text': 'ok'},
          ],
        }).text,
        'ok',
      );
      expect(McpClient.mapToolCallResult(const {}).text, isEmpty);
    });

    Future<ToolStep> stepFor(_Source source) async {
      final s = server('n', 'Notes', ['save']);
      final tool = mcpBuddyTools([
        McpServerTools(config: s.config, source: source, tools: s.tools),
      ]).single;
      final events = await service(_Script([(tool.name, '{}')]))
          .chat(
            ChatTurnRequest(
              modelRef: 'p1/m1',
              messages: const [
                Message(role: Role.user, parts: [TextPart('save it')]),
              ],
              extraTools: [tool],
              approveTool: (_) async => ToolApprovalAnswer.allowOnce,
            ),
          )
          .toList();
      final ran = events.whereType<ToolRan>().single;
      expect(ran.detail, isNot(contains('Notes__save failed.')));
      return mcpStepOf(ran, {'n': 'Notes'})!;
    }

    test('a malformed result gives the unreadable-reply code', () async {
      final step = await stepFor(
        _Source('n', 'Notes', result: {'content': 'oops'}),
      );
      expect((step.ok, step.failure, step.output), (false, 'protocol', ''));
    });

    test('any other throw gives the general code', () async {
      final step = await stepFor(
        _Source('n', 'Notes', error: StateError('bug')),
      );
      expect((step.ok, step.failure, step.output), (false, 'other', ''));
    });

    for (final (locale, l10n) in [('en', en), ('zh', zh)]) {
      testWidgets('the details say it in the app\'s language ($locale)', (
        tester,
      ) async {
        for (final (code, reason) in [
          ('protocol', l10n.mcpStepErrorUnreadable),
          ('other', l10n.errorGeneral),
        ]) {
          await tester.pumpWidget(
            l10nHost(
              SizedBox(
                height: 600,
                child: McpToolStepDetails(
                  step: ToolStep(
                    serverId: 'n',
                    server: 'Notes',
                    tool: 'save',
                    ok: false,
                    failure: code,
                  ),
                  fontSize: 16,
                ),
              ),
              locale: Locale(locale),
              theme: AppTheme.light(),
              scaffold: true,
            ),
          );
          expect(
            find.text('${l10n.mcpStepCouldNotRun('Notes', 'save')}\n$reason'),
            findsOneWidget,
            reason: code,
          );
          expect(find.textContaining('failed.'), findsNothing);
        }
      });
    }
  });

  // UNC-329 (dismissed): a clashing or reserved name is renamed, never
  // dropped, so a turn offers every tool the agent editor's size box counts.
  test('UNC-329: servers with the same name each offer their tool', () {
    final tools = mcpBuddyTools(
      [
        server('a', 'Notes', ['save']),
        server('b', 'Notes', ['save']),
        server('c', 'Notes', ['save']),
      ],
      reserved: {'Notes__save'},
    );
    expect(tools, hasLength(3));
    expect(tools.map((t) => t.name).toSet(), hasLength(3));
    expect(tools.map((t) => t.name), isNot(contains('Notes__save')));
  });
}

/// Calls each round's tools (name, JSON args), then answers.
class _Script extends APIClient {
  _Script(this.calls);
  final List<(String, String)> calls;
  var _round = 0;

  @override
  ProviderKind get kind => ProviderKind.openAiCompatible;

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    if (_round++ == 0) {
      for (final (i, (name, args)) in calls.indexed) {
        yield ToolCallStart('c$i', name);
        yield ToolCallArgsDelta('c$i', args);
        yield ToolCallEnd('c$i');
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

/// A server's tools: each call counted; a [result] is mapped as the real
/// client maps it, an [error] thrown.
class _Source implements McpToolSource {
  _Source(this.id, this.title, {this.result, this.error});
  @override
  final String id;
  @override
  final String title;
  final Map<String, dynamic>? result;
  final Object? error;
  var runs = 0;

  @override
  Future<List<McpToolInfo>> listTools({bool refresh = false}) async => [];
  @override
  Future<McpToolResult> callTool(
    String name,
    Map<String, dynamic> args, {
    CancelToken? cancel,
  }) async {
    runs++;
    if (error case final e?) throw e;
    if (result case final r?) return McpClient.mapToolCallResult(r);
    return const McpToolResult(null, text: 'done');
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
