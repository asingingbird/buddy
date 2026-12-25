import 'dart:io';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:buddy/services/mcp/mcp_server_service.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';

/// The twenty-third review's Workshop answers (owner, 2026-11-28):
/// AGT-57.4 A, Copy under a stopped or failed Workshop reply carries the line
/// drawn under it, as Chat's does (CHAT-48.4 A); DOC-AA15.14 B, the
/// Workshop's MCP tool-limit warning speaks of this session.

/// Answers every turn at once: a title for a title request, else [reply].
class _Llm extends Fake implements LlmService {
  final requests = <ChatTurnRequest>[];
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(req);
    yield TextDelta(req.extraTools.isEmpty ? 'Title' : 'Done.');
    yield const StreamDone(FinishReason.stop);
  }
}

/// MCP servers offering [offered] tools, as `McpServerService` hands them
/// over for a turn.
class _Mcp implements McpServerService {
  int offered = 52;
  @override
  Future<List<ThirdPartyTool>> toolsForTurn(
    Iterable<String> serverIds, {
    Set<String> reserved = const {},
  }) async => [for (var i = 0; i < offered; i++) _Tool(i)];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Tool implements ThirdPartyTool {
  _Tool(this.i);
  final int i;
  @override
  String get name => 'docs_tool_$i';
  @override
  String get serverId => 's1';
  @override
  String get serverTitle => 'Docs';
  @override
  String get mcpName => 'tool_$i';
  @override
  String get toolTitle => 'Tool $i';
  @override
  ToolApprovalPolicy get approval => ToolApprovalPolicy.alwaysAsk;
  @override
  bool get readOnly => true;
  @override
  bool get fromGallery => false;
  @override
  bool get destructiveHint => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late AppDatabase db;
  late _Llm llm;
  late _Mcp mcp;
  final containers = <ProviderContainer>[];

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    llm = _Llm();
    mcp = _Mcp();
    final providers = ProviderRepo(db);
    await providers.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'P',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.com',
        keyRef: 'k',
      ),
    );
    await providers.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'm1',
        displayName: 'M1',
        caps: ent.ModelCapabilities(tools: true),
      ),
    );
    await AgentLoader(AgentRepo(db)).saveAgent(
      const Agent(
        id: 'a1',
        name: 'Coach',
        surface: AgentSurface.chat,
        systemPrompt: 'Be kind.',
      ),
    );
    await SessionRepo(db).upsertSession(
      const SessionRow(
        id: 'w1',
        title: 'Coach',
        defaultModelRef: 'p1/m1',
        createdAt: 1,
        updatedAt: 1,
        kind: SessionKind.workshop,
        target: '{"type":"agent","id":"a1"}',
      ),
    );
  });

  tearDown(() async {
    for (final c in containers) {
      c.dispose();
    }
    containers.clear();
    await db.close();
    ActivityRegistry.instance.reset();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(pumpEventQueue);
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<ProviderContainer> open(WidgetTester tester, Locale locale) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        mcpServerServiceProvider.overrideWithValue(mcp),
      ],
    );
    containers.add(c);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const WorkshopScreen(sessionId: 'w1'),
        locale: locale,
        theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
      ),
    );
    await settle(tester);
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(
      tester.element(find.byType(ChatInputBar, skipOffstage: false)),
    );
  }

  Future<void> store(List<StoredMessage> messages) async {
    final sessions = SessionRepo(db);
    for (final m in messages) {
      await sessions.insertMessage(m);
    }
  }

  StoredMessage request(String id, int at, String text) => StoredMessage(
    id: id,
    sessionId: 'w1',
    createdAt: at,
    message: Message(role: Role.user, parts: [TextPart(text)]),
  );

  StoredMessage reply(
    String id,
    int at,
    String text, {
    bool incomplete = false,
    String? error,
  }) => StoredMessage(
    id: id,
    sessionId: 'w1',
    createdAt: at,
    incomplete: incomplete,
    versions: [
      StoredMessageVersion(
        text: text,
        modelRef: 'p1/m1',
        incomplete: incomplete,
        error: error,
      ),
    ],
    message: Message(
      role: Role.assistant,
      parts: [TextPart(text)],
      modelRef: 'p1/m1',
    ),
  );

  group('AGT-57.4 A: Copy under a cut-short Workshop reply adds its line', () {
    test('the Workshop guides say so, as the Chat guide does', () {
      String prose(String path) =>
          File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
      expect(
        prose('website/content/en/tools/workshop.md'),
        contains(
          '**Copy** under a reply copies its text. On a reply that was cut '
          'short it copies the line the conversation shows under it too, '
          'after a blank line: **Stopped**, or the reply\'s own error, as '
          "Chat's **Copy** does",
        ),
      );
      expect(
        prose('website/content/zh/tools/workshop.md'),
        contains(
          '对被中断的回复，会在空一行后一并复制对话中显示在它下方的那行说明：'
          '**已停止**，或这条回复自己的错误说明，与聊天的**复制**一样',
        ),
      );
    });

    for (final (locale, stopped, cut) in const [
      (
        Locale('en'),
        'Stopped',
        "I'd make the instructions shorter: keep the first two rules and",
      ),
      (Locale('zh'), '已停止', '我会把说明改短：保留前两条规则，并且'),
    ]) {
      testWidgets(
        'stopped, failed and whole replies (${locale.languageCode})',
        (tester) async {
          await tester.runAsync(
            () => store([
              request('u1', 1, 'Shorten it'),
              reply('r1', 2, cut, incomplete: true),
              request('u2', 3, 'Again'),
              reply('r2', 4, 'Keep rule one', error: 'chat.finish:length'),
              request('u3', 5, 'Once more'),
              reply('r3', 6, '', error: 'chat.finish:contentFilter'),
              request('u4', 7, 'Last'),
              reply('r4', 8, 'All done.'),
            ]),
          );
          await open(tester, locale);
          final l10n = lookupAppLocalizations(locale);
          final copied = [
            for (final b in tester.widgetList<CopyButton>(
              find.byType(CopyButton, skipOffstage: false),
            ))
              b.text,
          ];
          expect(copied, [
            'Shorten it',
            // Its text, a blank line, then the line drawn under it.
            '$cut\n\n$stopped',
            'Again',
            'Keep rule one\n\n${l10n.chatReplyLimit}',
            'Once more',
            // No text: the error alone, as before.
            l10n.chatReplySafety,
            'Last',
            // A whole reply: its text alone, as before.
            'All done.',
          ]);
        },
      );
    }
  });

  // Plain tests: the turn runs on real async, as r70_workshop_declined_test's.
  group(
    "DOC-AA15.14 B: the Workshop's tool-limit warning names the session",
    () {
      for (final (locale, words) in const [
        (
          Locale('en'),
          "This session's MCP servers offer 52 tools. Buddy sends at most 40 "
              'with a message, so 12 were left out. Turn some tools off in '
              'Settings → MCP servers.',
        ),
        (
          Locale('zh'),
          '此会话的 MCP 服务器提供 52 个工具。Buddy 每条消息最多发送 40 个，因此有 12 个未发送。'
              '请在“设置 → MCP 服务器”中关闭一些工具。',
        ),
      ]) {
        test('more than 40 tools (${locale.languageCode})', () async {
          final c = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              llmServiceProvider.overrideWithValue(llm),
              mcpServerServiceProvider.overrideWithValue(mcp),
              appLocalizationsProvider.overrideWithValue(
                lookupAppLocalizations(locale),
              ),
            ],
          );
          containers.add(c);
          final notifications = c.read(notificationServiceProvider.notifier);
          final warnings = <String>[];
          c.listen(notificationToastSignalProvider, (_, _) {
            final toast = notifications.pendingToast;
            if (toast != null &&
                toast.notice.level == NotificationLevel.warning &&
                !warnings.contains(toast.notice.message)) {
              warnings.add(toast.notice.message);
            }
          });
          // Kept alive, as the Workshop's screen keeps it.
          c.listen(workshopControllerProvider, (_, _) {});
          final ctl = c.read(workshopControllerProvider.notifier)
            ..start()
            ..setModel('p1/m1');
          // The session's saved options load first.
          await Future<void>.delayed(const Duration(milliseconds: 100));
          ctl.setMcpServer('s1', true);
          await ctl.send('Make it shorter');
          final end = DateTime.now().add(const Duration(seconds: 10));
          while (c.read(workshopControllerProvider).sending) {
            if (DateTime.now().isAfter(end)) fail('timed out');
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          final turn = llm.requests.lastWhere((r) => r.extraTools.isNotEmpty);
          expect(
            turn.extraTools.where((t) => t.name.startsWith('docs_tool_')),
            hasLength(40),
          );
          expect(warnings, [words]);
        });
      }

      test('one left out is said in the singular, as in Chat', () {
        expect(
          lookupAppLocalizations(
            const Locale('en'),
          ).mcpWorkshopToolCap(41, 40, 1),
          contains('so 1 was left out.'),
        );
      });
    },
  );
}
