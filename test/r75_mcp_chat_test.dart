import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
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
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/searches_block.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// Round 75, McpChat75 (owner, 2026-11-16): while a Custom server's tools are
/// on, another server's Ask when risky tool asks from the first message with
/// the usual note (UNC-321 B); a Declined or Stopped call's status keeps
/// 8 px from its name on the name's first line (CHAT-38 line 1 A); those
/// statuses and the sources card's trailing label are drawn in the secondary
/// grey, 4.5:1 on the page (REG-267 line 12 A).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group("UNC-321 B: a Custom server makes other servers' Ask when risky "
      'tools ask', () {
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

    /// Runs one fresh message whose model calls each round's tools, and
    /// returns the tools asked for, by name.
    Future<List<ToolApprovalRequest>> run(
      List<BuddyTool> tools,
      List<List<String>> rounds, {
      ToolApprovalAnswer answer = ToolApprovalAnswer.allowOnce,
    }) async {
      final asked = <ToolApprovalRequest>[];
      await LlmService(
            adapters: {ProviderKind.openAiCompatible: _Script(rounds)},
            providers: repo,
            keys: keys,
            attachments: AttachmentStore(db),
          )
          .chat(
            ChatTurnRequest(
              modelRef: 'p1/m1',
              messages: const [
                Message(
                  role: Role.user,
                  parts: [TextPart('File a bug about the login page')],
                ),
              ],
              extraTools: tools,
              approveTool: (r) async {
                asked.add(r);
                return answer;
              },
            ),
          )
          .toList();
      return asked;
    }

    _Remote notes({
      ToolApprovalPolicy approval = ToolApprovalPolicy.alwaysAllow,
    }) => _Remote(
      'Notes__save',
      serverId: 'notes',
      fromGallery: false,
      approval: approval,
    );
    _Remote createIssue({bool readOnly = false}) => _Remote(
      'GitHub__create_issue',
      serverId: 'gh',
      approval: ToolApprovalPolicy.askWhenRisky,
      readOnly: readOnly,
    );

    test("a fresh message asks for the gallery server's Ask when risky tool, "
        'which then runs', () async {
      final issue = createIssue();
      final asked = await run(
        [notes(), issue],
        [
          ['GitHub__create_issue'],
        ],
      );
      expect(asked.map((r) => r.toolName), ['GitHub__create_issue']);
      expect(
        asked.single.tool?.approval,
        ToolApprovalPolicy.askWhenRisky,
        reason: 'the card shows the outside-content note for this policy',
      );
      expect(issue.runs, 1);
    });

    test("the Custom server's own Ask when risky tool runs unasked", () async {
      final save = notes(approval: ToolApprovalPolicy.askWhenRisky);
      final asked = await run(
        [save, createIssue()],
        [
          ['Notes__save'],
        ],
      );
      expect(asked, isEmpty);
      expect(save.runs, 1);
    });

    test('with gallery servers only, nothing asks', () async {
      final issue = createIssue();
      final asked = await run(
        [
          _Remote(
            'Context7__docs',
            serverId: 'c7',
            approval: ToolApprovalPolicy.askWhenRisky,
          ),
          issue,
        ],
        [
          ['GitHub__create_issue'],
        ],
      );
      expect(asked, isEmpty);
      expect(issue.runs, 1);
    });

    test('a tool Buddy reviewed as read-only still runs unasked', () async {
      final issue = createIssue(readOnly: true);
      final asked = await run(
        [notes(), issue],
        [
          ['GitHub__create_issue'],
        ],
      );
      expect(asked, isEmpty);
      expect(issue.runs, 1);
    });

    test("another Custom server's Ask when risky tool asks too", () async {
      final other = _Remote(
        'Wiki__edit',
        serverId: 'wiki',
        fromGallery: false,
        approval: ToolApprovalPolicy.askWhenRisky,
      );
      final asked = await run(
        [notes(), other],
        [
          ['Wiki__edit'],
        ],
      );
      expect(asked.map((r) => r.toolName), ['Wiki__edit']);
    });

    test(
      'Allow for this reply keeps it to one card per tool per reply',
      () async {
        final issue = createIssue();
        final asked = await run(
          [notes(), issue],
          [
            ['GitHub__create_issue'],
            ['GitHub__create_issue'],
          ],
          answer: ToolApprovalAnswer.allowForReply,
        );
        expect(asked, hasLength(1));
        expect(issue.runs, 2);
      },
    );

    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('the card keeps the usual note and all three answers '
          '(${locale.languageCode})', (tester) async {
        final l10n = lookupAppLocalizations(locale);
        await tester.pumpWidget(
          l10nHost(
            ListView(
              children: [
                McpApprovalCard(
                  pending: PendingToolApproval(
                    ToolApprovalRequest.thirdParty(createIssue(), const {
                      'title': 'Login page',
                    }),
                  ),
                  fontSize: 16,
                ),
              ],
            ),
            locale: locale,
            theme: AppTheme.light(),
            scaffold: true,
          ),
        );
        await tester.pump();
        expect(find.text(l10n.mcpApprovalOutsideNote), findsOneWidget);
        for (final answer in [
          l10n.mcpApprovalAllowOnce,
          l10n.mcpApprovalAllowForReply,
          l10n.mcpApprovalDeny,
        ]) {
          expect(find.text(answer), findsOneWidget);
        }
      });
    }
  });

  group("CHAT-38 line 1 A: a Declined or Stopped call's status", () {
    setUpAll(loadRealFonts);

    const tool = 'Query Documentation for a very long library name';

    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('keeps 8 px from a wrapped name and sits on its first line '
          '(${locale.languageCode}, 360 px)', (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final l10n = lookupAppLocalizations(locale);
        await tester.pumpWidget(
          l10nHost(
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: McpToolStepsBlock(
                steps: [
                  ToolStep(
                    serverId: 'c7',
                    server: 'Context7',
                    tool: tool,
                    ok: false,
                    declined: true,
                  ),
                  ToolStep(
                    serverId: 'c7',
                    server: 'Context7',
                    tool: tool,
                    ok: false,
                    stopped: true,
                  ),
                ],
                fontSize: 15,
                replyFontSize: 17,
                initiallyExpanded: true,
              ),
            ),
            locale: locale,
            theme: AppTheme.light(),
            scaffold: true,
          ),
        );
        await tester.pumpAndSettle();
        // The tool at the start, its status before its server at the end
        // (owner, 2026-11-20, REPLY-1 A).
        final names = find.text(tool);
        expect(names, findsNWidgets(2));
        for (final (i, status) in [
          l10n.mcpStepDeclined,
          l10n.mcpStepStopped,
        ].indexed) {
          final name = names.at(i);
          final mark = find.text('$status · Context7');
          expect(
            tester.getSize(name).height,
            greaterThan(tester.getSize(mark).height * 1.5),
            reason: 'the name should wrap at 360 px',
          );
          expect(
            tester.getRect(mark).left - tester.getRect(name).right,
            greaterThanOrEqualTo(8 - 0.01),
            reason: '$status: 8 px between the name and its status',
          );
          expect(
            _baseline(tester, mark),
            closeTo(_baseline(tester, name), 0.5),
            reason: "$status: on the name's first line's baseline",
          );
        }
      });
    }
  });

  group('REG-267 line 12 A: Stopped, Declined and the sources label in the '
      'secondary grey', () {
    for (final (mode, theme) in [
      ('light', AppTheme.light()),
      ('dark', AppTheme.dark()),
    ]) {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        final tag = '$mode, ${locale.languageCode}';
        testWidgets('a tool call row ($tag)', (tester) async {
          final l10n = lookupAppLocalizations(locale);
          await tester.pumpWidget(
            l10nHost(
              const McpToolStepsBlock(
                steps: [
                  ToolStep(
                    serverId: 'c7',
                    server: 'Context7',
                    tool: 'Query Documentation',
                    ok: false,
                    declined: true,
                  ),
                  ToolStep(
                    serverId: 'c7',
                    server: 'Context7',
                    tool: 'Query Documentation',
                    ok: false,
                    stopped: true,
                  ),
                ],
                fontSize: 15,
                replyFontSize: 17,
                initiallyExpanded: true,
              ),
              locale: locale,
              theme: theme,
              scaffold: true,
            ),
          );
          await tester.pumpAndSettle();
          for (final status in [l10n.mcpStepDeclined, l10n.mcpStepStopped]) {
            _readable(tester, '$status · Context7', theme);
          }
        });

        testWidgets("the sources card's label ($tag)", (tester) async {
          final l10n = lookupAppLocalizations(locale);
          await tester.pumpWidget(
            l10nHost(
              const SearchesBlock(
                searches: [
                  SearchEntry(
                    query: 'https://example.org/riverpod-guide',
                    ok: false,
                    engine: 'web_fetch',
                    declined: true,
                  ),
                  SearchEntry(query: 'riverpod', ok: true, engine: 'brave'),
                ],
                fontSize: 15,
              ),
              locale: locale,
              theme: theme,
              scaffold: true,
            ),
          );
          await tester.tap(find.byType(ExpansionTile));
          await tester.pumpAndSettle();
          _readable(tester, l10n.chatFetchDeclined, theme);
          _readable(tester, 'Brave', theme);
        });
      }
    }
  });
}

/// [text] is drawn in the secondary grey, at least 4.5:1 on the page.
void _readable(WidgetTester tester, String text, ThemeData theme) {
  final color = tester.widget<Text>(find.text(text)).style!.color!;
  expect(color, AppColors.secondaryText(theme.brightness), reason: text);
  final page = theme.scaffoldBackgroundColor;
  final a = color.computeLuminance();
  final b = page.computeLuminance();
  final ratio = (a > b ? a + 0.05 : b + 0.05) / (a > b ? b + 0.05 : a + 0.05);
  expect(ratio, greaterThanOrEqualTo(4.5), reason: '$text on the page');
}

/// The global y of the alphabetic baseline of [text]'s first line.
double _baseline(WidgetTester tester, Finder text) {
  final p = tester.renderObject<RenderParagraph>(text);
  final painter = TextPainter(
    text: p.text,
    textAlign: p.textAlign,
    textDirection: p.textDirection,
    textScaler: p.textScaler,
    maxLines: p.maxLines,
    locale: p.locale,
    strutStyle: p.strutStyle,
    textWidthBasis: p.textWidthBasis,
    textHeightBehavior: p.textHeightBehavior,
  )..layout(maxWidth: p.softWrap ? p.constraints.maxWidth : double.infinity);
  final local = painter.computeLineMetrics().first.baseline;
  painter.dispose();
  return MatrixUtils.transformPoint(
    p.getTransformTo(null),
    Offset(0, local),
  ).dy;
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
        yield ToolCallArgsDelta(id, '{}');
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
    required this.serverId,
    this.approval = ToolApprovalPolicy.alwaysAsk,
    this.fromGallery = true,
    this.readOnly = false,
  });

  @override
  final String name;
  @override
  final String serverId;
  @override
  final ToolApprovalPolicy approval;
  @override
  final bool fromGallery;
  @override
  final bool readOnly;
  var runs = 0;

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
  Future<ToolResult> run(Map<String, dynamic> input, ToolContext ctx) async {
    runs++;
    return const ToolResult('remote output');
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
