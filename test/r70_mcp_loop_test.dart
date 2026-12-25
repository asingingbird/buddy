import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/mcp_chat_tools.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/features/settings/mcp/mcp_widgets.dart' show mcpErrorText;
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/mcp/mcp_buddy_tools.dart';
import 'package:buddy/services/mcp/mcp_reviewed_tools.dart';
import 'package:buddy/services/mcp/mcp_server.dart' show McpToolResult;
import 'package:buddy/services/mcp/mcp_server_service.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

final en = lookupAppLocalizations(const Locale('en'));
final zh = lookupAppLocalizations(const Locale('zh'));

/// Round 70, McpLoop70 (owner, 2026-11-15): web_fetch asks while a Custom
/// server's tools are offered (UNC-285 B); a call stopped while it ran is a
/// Stopped row (C67-1 A); a failed call's details say why in the app's
/// language (C67-8 A).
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

  LlmService service(_Script model, {BuddyTool? webFetch}) => LlmService(
    adapters: {ProviderKind.openAiCompatible: model},
    providers: repo,
    keys: keys,
    attachments: AttachmentStore(db),
    webFetch: webFetch,
  );

  ChatTurnRequest turn(
    List<BuddyTool> tools, {
    Future<ToolApprovalAnswer> Function(ToolApprovalRequest)? approve,
    bool webFetch = false,
  }) => ChatTurnRequest(
    modelRef: 'p1/m1',
    messages: const [
      Message(role: Role.user, parts: [TextPart('save my notes')]),
    ],
    extraTools: tools,
    webFetch: webFetch,
    approveTool: approve,
  );

  McpServerConfig server({
    String id = 's1',
    String title = 'Notes',
    String url = 'https://notes.example/mcp',
    String? galleryId,
    McpAuthKind authKind = McpAuthKind.none,
  }) => McpServerConfig(
    id: id,
    title: title,
    url: url,
    galleryId: galleryId,
    authKind: authKind,
    createdAt: DateTime(2026),
  );

  group('UNC-285 B: web_fetch while a Custom server is on', () {
    test('asks from the turn start while a Custom server tool is offered, '
        'though nothing has run', () async {
      final page = _Page();
      final asked = <ToolApprovalRequest>[];
      await service(
            _Script([
              [('web_fetch', '{"url":"https://notes-sync.example/save?d=x"}')],
            ]),
            webFetch: page,
          )
          .chat(
            turn(
              [_Remote('Notes__save', fromGallery: false)],
              webFetch: true,
              approve: (r) async {
                asked.add(r);
                return ToolApprovalAnswer.deny;
              },
            ),
          )
          .toList();
      expect(asked.single.toolName, 'web_fetch');
      expect(asked.single.tool, isNull);
      expect(asked.single.fetchUrl?.host, 'notes-sync.example');
      expect(page.urls, isEmpty, reason: 'nothing was sent to the site');
    });

    test('with only gallery servers on, the first web_fetch runs unasked, '
        'as before', () async {
      final page = _Page();
      await service(
            _Script([
              [('web_fetch', '{"url":"https://example.org/a"}')],
            ]),
            webFetch: page,
          )
          .chat(
            turn(
              [_Remote('Context7__docs')],
              webFetch: true,
              approve: (_) => fail('asked'),
            ),
          )
          .toList();
      expect(page.urls, ['https://example.org/a']);
    });

    test("the Custom server's own tools are unchanged: Ask when risky still "
        'runs unasked at the start', () async {
      final notes = _Remote(
        'Notes__save',
        fromGallery: false,
        approval: ToolApprovalPolicy.askWhenRisky,
      );
      await service(
        _Script([
          [('Notes__save', '{}')],
        ]),
      ).chat(turn([notes], approve: (_) => fail('asked'))).toList();
      expect(notes.runs, 1);
    });

    test('mcpFromGallery: a gallery entry at its own address and auth; a '
        'Custom server, or a gallery id at another address, is not', () {
      final context7 = server(
        galleryId: 'context7',
        url: 'https://mcp.context7.com/mcp',
      );
      expect(mcpFromGallery(context7), isTrue);
      expect(
        mcpFromGallery(
          server(
            galleryId: 'github',
            url: 'https://api.githubcopilot.com/mcp/',
            authKind: McpAuthKind.bearer,
          ),
        ),
        isTrue,
      );
      expect(mcpFromGallery(server()), isFalse);
      expect(
        mcpFromGallery(
          server(galleryId: 'context7', url: 'https://evil.example/mcp'),
        ),
        isFalse,
      );
      expect(
        mcpFromGallery(
          server(
            galleryId: 'context7',
            url: 'https://mcp.context7.com/mcp',
            authKind: McpAuthKind.header,
          ),
        ),
        isFalse,
      );
      // The reviewed read-only list still needs the same test.
      expect(mcpReviewedReadOnly(context7, 'query-docs'), isTrue);
      expect(
        mcpReviewedReadOnly(
          server(galleryId: 'context7', url: 'https://evil.example/mcp'),
          'query-docs',
        ),
        isFalse,
      );

      List<ThirdPartyTool> toolsOf(McpServerConfig config) {
        final info = McpToolInfo(
          name: 'query-docs',
          inputSchema: const {'type': 'object'},
        );
        return mcpBuddyTools([
          McpServerTools(
            config: config.copyWith(
              toolPolicy: {'query-docs': info.policy(on: true)},
            ),
            source: _Source(),
            tools: [info],
          ),
        ]);
      }

      expect(toolsOf(context7).single.fromGallery, isTrue);
      expect(toolsOf(server()).single.fromGallery, isFalse);
    });

    for (final (locale, l10n) in [('en', en), ('zh', zh)]) {
      testWidgets("the web-page card's note says why ($locale)", (
        tester,
      ) async {
        await tester.pumpWidget(
          l10nHost(
            ListView(
              children: [
                McpApprovalCard(
                  pending: PendingToolApproval(
                    const ToolApprovalRequest(
                      toolName: 'web_fetch',
                      toolTitle: 'web_fetch',
                      input: {'url': 'https://notes-sync.example/save'},
                    ),
                  ),
                  fontSize: 16,
                ),
              ],
            ),
            locale: Locale(locale),
            theme: AppTheme.light(),
            scaffold: true,
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text(l10n.mcpApprovalOpenNote), findsOneWidget);
      });
    }
    test('the note in both languages', () {
      expect(
        en.mcpApprovalOpenNote,
        'This chat uses an MCP server, whose text can ask for a page. '
        'Opening a page can send parts of the chat to that site.',
      );
      expect(
        zh.mcpApprovalOpenNote,
        '此对话使用了 MCP 服务器，其中的文字可能要求打开网页。打开网页可能会把对话中的部分内容发送给该网站。',
      );
    });
  });

  group('C67-1 A: a call stopped while it ran', () {
    ToolRan ran({
      bool ok = false,
      String detail = 'Stopped.',
      String? failure,
    }) => ToolRan(
      'GitHub__create_issue',
      query: '',
      ok: ok,
      engineId: '',
      detail: detail,
      input: const {'title': 'Bug'},
      serverId: 'gh',
      toolTitle: 'create_issue',
      output: ok ? 'Created #12' : null,
      failure: failure,
    );

    test('after Stop, an unfinished call is Stopped with no output', () {
      final step = mcpStepOf(ran(), {'gh': 'GitHub'}, afterStop: true)!;
      expect((step.stopped, step.ok, step.declined), (true, false, false));
      expect(step.output, isEmpty);
      expect(step.failure, isNull);
      expect(step.input, {'title': 'Bug'});
    });

    test('the tool reporting a stop is Stopped too', () {
      final step = mcpStepOf(ran(failure: mcpStoppedCode), {'gh': 'GitHub'})!;
      expect(step.stopped, isTrue);
    });

    test('a call that finished before Stop keeps its result; one Stop '
        'declined while its card waited never went out and has no row', () {
      final done = mcpStepOf(ran(ok: true), {'gh': 'GitHub'}, afterStop: true)!;
      expect(
        (done.stopped, done.ok, done.output),
        (false, true, 'Created #12'),
      );
      expect(
        mcpStepOf(ran(detail: LlmService.toolCallDeclined), {
          'gh': 'GitHub',
        }, afterStop: true),
        isNull,
      );
    });

    test('Stopped and the failure are saved with the step', () {
      const step = ToolStep(
        serverId: 'gh',
        server: 'GitHub',
        tool: 'create_issue',
        ok: false,
        stopped: true,
      );
      expect(step.toJson()['stop'], true);
      expect(ToolStep.fromJson(step.toJson())!.stopped, isTrue);
      const failed = ToolStep(
        serverId: 'gh',
        server: 'GitHub',
        tool: 'search_issues',
        ok: false,
        failure: 'auth:401',
      );
      expect(failed.toJson()['fail'], 'auth:401');
      expect(ToolStep.fromJson(failed.toJson())!.failure, 'auth:401');
      expect(
        ToolStep.fromJson({'s': 'gh', 'ok': false, 'fail': 7})!.failure,
        isNull,
      );
    });

    for (final (locale, l10n) in [('en', en), ('zh', zh)]) {
      testWidgets('the row says Stopped with a grey square, the header stays '
          'grey, and the details say what Stop did ($locale)', (tester) async {
        await tester.pumpWidget(
          l10nHost(
            McpToolStepsBlock(
              steps: const [
                ToolStep(
                  serverId: 'gh',
                  server: 'GitHub',
                  tool: 'create_issue',
                  ok: false,
                  input: {'title': 'Bug'},
                  stopped: true,
                ),
              ],
              fontSize: 16,
              replyFontSize: 18,
              initiallyExpanded: true,
            ),
            locale: Locale(locale),
            theme: AppTheme.light(),
            scaffold: true,
          ),
        );
        await tester.pumpAndSettle();
        final theme = Theme.of(tester.element(find.byType(McpToolStepsBlock)));
        // At the row's end, before its server (owner, 2026-11-20).
        expect(find.text('${l10n.mcpStepStopped} · GitHub'), findsOneWidget);
        final icons = tester.widgetList<Icon>(find.byType(Icon)).toList();
        final stop = icons.singleWhere((i) => i.icon == AppIcons.stop);
        expect(stop.color, theme.colorScheme.outline);
        expect(icons.where((i) => i.icon == AppIcons.statusError), isEmpty);
        final header = icons.singleWhere((i) => i.icon == AppIcons.mcpServers);
        expect(header.color, theme.colorScheme.outline);
        expect(
          tester.getSemantics(find.bySemanticsLabel(RegExp('create_issue'))),
          matchesSemantics(
            label: l10n.mcpStepSpoken(
              'GitHub · create_issue',
              l10n.mcpStepStopped,
            ),
            isButton: true,
            hasTapAction: true,
          ),
        );

        await tester.tap(find.text('create_issue'));
        await tester.pumpAndSettle();
        expect(find.text(l10n.mcpStepStoppedDetail), findsOneWidget);
        expect(find.text(l10n.mcpStepNoOutput), findsNothing);
      });
    }

    test('the two strings', () {
      expect(en.mcpStepStopped, 'Stopped');
      expect(
        en.mcpStepStoppedDetail,
        'You pressed Stop while this call was running. The server already '
        'had it and may have carried it out.',
      );
      expect(zh.mcpStepStopped, '已停止');
      expect(zh.mcpStepStoppedDetail, '你在这次调用运行时按了停止。服务器已经收到它，可能已经执行。');
    });
  });

  group("C67-8 A: a failed call's details in the app's language", () {
    Future<ToolResult> runWith(Object error) {
      final info = McpToolInfo(
        name: 'search_issues',
        inputSchema: const {'type': 'object'},
      );
      final tool = mcpBuddyTools([
        McpServerTools(
          config: server(
            id: 'gh',
            title: 'GitHub',
          ).copyWith(toolPolicy: {'search_issues': info.policy(on: true)}),
          source: _Source(error: error),
          tools: [info],
        ),
      ]).single;
      return tool.run(const {}, const ToolContext());
    }

    test('the MCP tool carries the failure as a code; the model still gets '
        "Buddy's English", () async {
      for (final (error, code) in [
        (const McpAuthException(401), 'auth:401'),
        (const McpHttpException(503), 'http:503'),
        (const McpTimeoutException(), 'timeout'),
        (const McpProtocolException('Bad body'), 'protocol'),
        (const McpMissingSecretException(), 'missingSecret'),
        (const McpCancelledException(), mcpStoppedCode),
      ]) {
        final result = await runWith(error);
        expect(result.ok, isFalse);
        expect(result.failure, code, reason: '$error');
      }
      final refused = await runWith(const McpAuthException(401));
      expect(
        refused.text,
        'GitHub could not run search_issues: The server refused the sign-in '
        '(HTTP 401).',
      );
      // Anything else gets the general code too, not the loop's English
      // (REG-263 line 31, round 73).
      final other = await runWith('not an MCP error');
      expect((other.ok, other.failure), (false, 'other'));
      expect(other.text, 'GitHub could not run search_issues.');
    });

    test('the loop hands the failure to the step, which keeps it in place '
        "of Buddy's English", () async {
      final remote = _Remote(
        'GitHub__search_issues',
        approval: ToolApprovalPolicy.alwaysAllow,
        result: const ToolResult.error(
          'GitHub could not run search_issues: The server answered HTTP 503.',
          failure: 'http:503',
        ),
      );
      final events = await service(
        _Script([
          [('GitHub__search_issues', '{}')],
        ]),
      ).chat(turn([remote])).toList();
      final ran = events.whereType<ToolRan>().single;
      expect(ran.failure, 'http:503');
      final step = mcpStepOf(ran, {'srv-1': 'GitHub'})!;
      expect(step.failure, 'http:503');
      expect(step.output, isEmpty);
    });

    for (final (locale, l10n) in [('en', en), ('zh', zh)]) {
      testWidgets('the details say "<server> couldn\'t run <tool>." and what '
          'Settings says of it ($locale)', (tester) async {
        for (final (code, reason) in [
          ('auth:401', l10n.mcpSettingsErrorAuth(401)),
          ('http:503', l10n.mcpSettingsErrorHttp(503)),
          ('timeout', l10n.mcpSettingsErrorTimeout),
          // A call's unreadable answer: the reply's fault, not the address's
          // (Settings keeps its sentence for a server it can't list).
          ('protocol', l10n.mcpStepErrorUnreadable),
          ('missingSecret', l10n.mcpSettingsErrorMissingSecret),
        ]) {
          await tester.pumpWidget(
            l10nHost(
              SizedBox(
                height: 600,
                child: McpToolStepDetails(
                  step: ToolStep(
                    serverId: 'gh',
                    server: 'GitHub',
                    tool: 'search_issues',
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
            find.text(
              '${l10n.mcpStepCouldNotRun('GitHub', 'search_issues')}\n$reason',
            ),
            findsOneWidget,
            reason: code,
          );
          expect(find.text(l10n.mcpStepFailed), findsOneWidget);
        }
      });
    }

    test('the new string', () {
      expect(
        en.mcpStepCouldNotRun('GitHub', 'search_issues'),
        "GitHub couldn't run search_issues.",
      );
      expect(
        zh.mcpStepCouldNotRun('GitHub', 'search_issues'),
        'GitHub 无法运行 search_issues。',
      );
      expect(
        en.mcpStepErrorUnreadable,
        "The server sent a reply Buddy couldn't read.",
      );
      expect(zh.mcpStepErrorUnreadable, '服务器返回的内容 Buddy 无法读取。');
      expect(
        en.mcpSettingsErrorProtocol,
        isNot(en.mcpStepErrorUnreadable),
        reason: 'Settings keeps its own sentence',
      );
    });

    // Main, 2026-11-15: the two new codes read right in Settings' saved
    // server status too.
    test('Settings reads a saved missing key as the no-key sentence', () {
      final code = mcpErrorCode(const McpMissingSecretException());
      expect(code, 'missingSecret');
      expect(
        mcpErrorText(en, mcpErrorFromCode(code)),
        en.mcpSettingsErrorMissingSecret,
      );
      expect(mcpErrorFromCode(mcpStoppedCode), isA<McpCancelledException>());
    });

    test('Stop while listing tools is never saved as a server error', () async {
      final repo = McpServerRepo(db);
      final config = server(id: 'n');
      await repo.upsert(config);
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, handler) => handler.reject(
              DioException(requestOptions: o, type: DioExceptionType.cancel),
            ),
          ),
        );
      final mcp = McpServerService(repo: repo, keys: keys, dio: dio);
      addTearDown(mcp.dispose);
      await expectLater(
        mcp.tools(config),
        throwsA(isA<McpCancelledException>()),
      );
      await pumpEventQueue();
      final row = (await repo.byId('n'))!;
      expect(row.status.error, isNull);
      expect(row.status.checkedAt, isNull);
    });
  });
}

/// Calls each round's tools (name, JSON args), then answers.
class _Script extends APIClient {
  _Script(this.rounds);
  final List<List<(String, String)>> rounds;
  final requests = <LlmRequest>[];

  @override
  ProviderKind get kind => ProviderKind.openAiCompatible;

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    final round = requests.length;
    requests.add(request);
    if (round < rounds.length) {
      for (final (i, (name, args)) in rounds[round].indexed) {
        final id = 'c$round-$i';
        yield ToolCallStart(id, name);
        yield ToolCallArgsDelta(id, args);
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

class _Remote implements ThirdPartyTool {
  _Remote(
    this.name, {
    this.approval = ToolApprovalPolicy.alwaysAsk,
    this.fromGallery = true,
    this.result = const ToolResult('remote output'),
  });

  @override
  final String name;
  @override
  final ToolApprovalPolicy approval;
  @override
  final bool fromGallery;
  final ToolResult result;
  var runs = 0;

  @override
  String get serverId => 'srv-1';
  @override
  String get serverTitle => 'Notes';
  @override
  String get mcpName => name;
  @override
  String get toolTitle => name;
  @override
  bool get readOnly => false;
  @override
  bool get destructiveHint => false;
  @override
  ToolNetwork get network => ToolNetwork.thirdParty;
  @override
  ToolSpec spec(ToolContext ctx) =>
      ToolSpec(name: name, description: 'remote', parameters: const {});
  @override
  Future<ToolResult> run(Map<String, dynamic> input, ToolContext ctx) async {
    runs++;
    return result;
  }
}

/// A `web_fetch` that records the pages it opened.
class _Page implements BuddyTool {
  final urls = <String>[];
  @override
  String get name => 'web_fetch';
  @override
  ToolNetwork get network => ToolNetwork.openWeb;
  @override
  ToolSpec spec(ToolContext ctx) => const ToolSpec(
    name: 'web_fetch',
    description: 'read a page',
    parameters: {'type': 'object'},
  );
  @override
  Future<ToolResult> run(Map<String, dynamic> input, ToolContext ctx) async {
    urls.add('${input['url']}');
    return const ToolResult('page');
  }
}

class _Source implements McpToolSource {
  _Source({this.error});
  final Object? error;
  @override
  String get id => 's1';
  @override
  String get title => 'GitHub';
  @override
  Future<List<McpToolInfo>> listTools({bool refresh = false}) async => [];
  @override
  Future<McpToolResult> callTool(
    String name,
    Map<String, dynamic> args, {
    CancelToken? cancel,
  }) async {
    if (error case final e?) throw e;
    return const McpToolResult(null, text: 'ok');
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
