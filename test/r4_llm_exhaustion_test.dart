import 'dart:async';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

const _preamble = 'I will read that page.';
const _partial = 'Part of the final answer.';

class _Read implements BuddyTool {
  @override
  String get name => 'web_fetch';
  @override
  ToolNetwork get network => ToolNetwork.none;
  @override
  ToolSpec spec(ToolContext ctx) => const ToolSpec(
    name: 'web_fetch',
    description: 'Read a page',
    parameters: {'type': 'object'},
  );
  @override
  Future<ToolResult> run(Map<String, dynamic> input, ToolContext ctx) async =>
      const ToolResult('page content');
}

class _Rounds extends APIClient {
  _Rounds({
    required this.withTools,
    required this.partial,
    required this.hidden,
    this.finish = FinishReason.length,
    this.failure,
  });
  final bool withTools;
  final bool partial;
  final bool hidden;
  final FinishReason finish;
  final LlmError? failure;
  @override
  ProviderKind get kind => ProviderKind.openai;
  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials creds, {
    CancelToken? cancelToken,
  }) async => const ProviderProbeResult(ok: true);
  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    if (!request.reasoningEnabled) {
      yield const TextDelta('A title');
      yield const StreamDone(FinishReason.stop);
      return;
    }
    if (withTools && !request.messages.any((m) => m.role == Role.tool)) {
      expect(request.tools.map((t) => t.name), contains('web_fetch'));
      yield const TextDelta(_preamble);
      yield const ToolCallStart('read', 'web_fetch');
      yield const ToolCallArgsDelta('read', '{}');
      yield const ToolCallEnd('read');
      yield const StreamDone(FinishReason.toolCalls);
      return;
    }
    if (!hidden) yield const ReasoningDelta('final completion thinking');
    yield TextDelta(partial ? _partial : ' \n');
    if (failure != null) yield StreamError(failure!);
    yield StreamDone(finish);
  }
}

class _Fixture {
  _Fixture({
    required bool withTools,
    required bool partial,
    required bool hidden,
    FinishReason finish = FinishReason.length,
    LlmError? failure,
  }) : adapter = _Rounds(
         withTools: withTools,
         partial: partial,
         hidden: hidden,
         finish: finish,
         failure: failure,
       );
  final _Rounds adapter;
  late AppDatabase db;
  late ProviderContainer container;
  late LlmService llm;

  Future<void> init() async {
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
    final repo = ProviderRepo(db);
    final keys = KeyringSecureKeyStore();
    await keys.write('key', 'secret');
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'P',
        kind: ProviderKind.openai,
        baseUrl: 'https://unused.test',
        keyRef: 'key',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'gpt-5',
        displayName: 'M',
        caps: ent.ModelCapabilities(
          tools: true,
          acceptsReasoningEffort: true,
          reasoningOutput: true,
        ),
      ),
    );
    llm = LlmService(
      adapters: {ProviderKind.openai: adapter},
      providers: repo,
      keys: keys,
      attachments: AttachmentStore(db),
      webFetch: _Read(),
    );
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    await container.read(providersControllerProvider.future);
    await container.read(agentRegistryProvider.future);
    final chat = container.read(chatControllerProvider.notifier);
    await pumpEventQueue();
    chat.setModel('p/m');
    chat.setWebEnabled(adapter.withTools);
    await pumpEventQueue();
  }

  Future<void> close() async {
    await pumpEventQueue();
    container.dispose();
    await db.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final hidden in [false, true]) {
    for (final partial in [false, true]) {
      test(
        'Chat final tool completion hidden=$hidden partial=$partial persists the right cutoff',
        () async {
          final f = _Fixture(withTools: true, partial: partial, hidden: hidden);
          await f.init();
          addTearDown(f.close);
          final chat = f.container.read(chatControllerProvider.notifier);
          await chat.send('Read this page');
          final reply = f.container.read(chatControllerProvider).messages.last;
          final marker = partial
              ? 'chat.finish:length'
              : 'chat.finish:thinkingLimit';
          expect(reply.text, contains(_preamble));
          expect(reply.error, marker);
          final session = chat.currentSessionId;
          await chat.openSession(session);
          expect(
            f.container.read(chatControllerProvider).messages.last.error,
            marker,
          );
          await chat.regenerate(reply.id);
          chat.selectVersion(reply.id, 0);
          expect(
            f.container.read(chatControllerProvider).messages.last.error,
            marker,
          );
          chat.selectVersion(reply.id, 1);
          expect(
            f.container.read(chatControllerProvider).messages.last.error,
            marker,
          );
        },
      );
    }
  }

  for (final withTools in [false, true]) {
    for (final partial in [false, true]) {
      test(
        'Workshop tools=$withTools partial=$partial persists the right warning',
        () async {
          final f = _Fixture(
            withTools: withTools,
            partial: partial,
            hidden: true,
          );
          await f.init();
          addTearDown(f.close);
          final workshop = f.container.read(
            workshopControllerProvider.notifier,
          );
          workshop.start(preferredModel: 'p/m');
          workshop.setWebEnabled(withTools);
          await workshop.send('Help with this agent');
          final state = f.container.read(workshopControllerProvider);
          final marker = partial
              ? 'chat.finish:length'
              : 'chat.finish:thinkingLimit';
          expect(state.messages.last.error, marker);
          await workshop.open(state.sessionId!);
          expect(
            f.container.read(workshopControllerProvider).messages.last.error,
            marker,
          );
        },
      );
    }
  }

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets('Workshop reopens its warning in ${locale.languageCode}', (
      tester,
    ) async {
      final f = _Fixture(withTools: true, partial: false, hidden: false);
      final session = await tester.runAsync(() async {
        await f.init();
        final workshop = f.container.read(workshopControllerProvider.notifier);
        workshop.start(preferredModel: 'p/m');
        workshop.setWebEnabled(true);
        await workshop.send('Help with this agent');
        return f.container.read(workshopControllerProvider).sessionId!;
      });
      addTearDown(f.close);
      tester.view.physicalSize = const Size(1100, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(
          f.container,
          WorkshopScreen(sessionId: session!),
          locale: locale,
        ),
      );
      await tester.runAsync(() => pumpEventQueue());
      await tester.pumpAndSettle();
      final l10n = await AppLocalizations.delegate.load(locale);
      expect(find.text(l10n.chatThinkingUsedOutputLimit), findsOneWidget);
      expect(find.textContaining(_preamble), findsWidgets);
      expect(find.text('chat.finish:thinkingLimit'), findsNothing);
    });
  }

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    for (final finish in [FinishReason.length, FinishReason.contentFilter]) {
      testWidgets(
        'Workshop ${finish.name} warning keeps partial text in ${locale.languageCode}',
        (tester) async {
          final f = _Fixture(
            withTools: false,
            partial: true,
            hidden: true,
            finish: finish,
          );
          await tester.runAsync(f.init);
          addTearDown(f.close);
          tester.view.physicalSize = const Size(1100, 1600);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final l10n = await AppLocalizations.delegate.load(locale);
          final session = await tester.runAsync(() async {
            final ctl = f.container.read(workshopControllerProvider.notifier);
            ctl.start(preferredModel: 'p/m');
            await ctl.send('Help with this agent');
            final state = f.container.read(workshopControllerProvider);
            expect(
              state.messages.last.error,
              finish == FinishReason.length
                  ? 'chat.finish:length'
                  : 'chat.finish:contentFilter',
            );
            return state.sessionId!;
          });
          await tester.pumpWidget(
            l10nProviderHost(
              f.container,
              WorkshopScreen(sessionId: session!),
              locale: locale,
            ),
          );
          await tester.runAsync(() => pumpEventQueue());
          await tester.pumpAndSettle();
          expect(find.textContaining(_partial), findsWidgets);
          expect(
            find.text(
              finish == FinishReason.length
                  ? l10n.chatReplyLimit
                  : l10n.chatReplySafety,
            ),
            findsOneWidget,
          );
          expect(find.textContaining('chat.finish:'), findsNothing);
        },
      );
    }
  }

  for (final kind in [LlmErrorKind.authInvalid, LlmErrorKind.network]) {
    testWidgets('Workshop stored ${kind.name} failure relocalizes on reopen', (
      tester,
    ) async {
      final f = _Fixture(
        withTools: false,
        partial: true,
        hidden: true,
        finish: FinishReason.error,
        failure: LlmError(kind, 'Legacy provider diagnostic'),
      );
      final session = await tester.runAsync(() async {
        await f.init();
        final ctl = f.container.read(workshopControllerProvider.notifier);
        ctl.start(preferredModel: 'p/m');
        await ctl.send('Help with this agent');
        final state = f.container.read(workshopControllerProvider);
        expect(state.messages.last.error, startsWith('buddy.error:1:'));
        return state.sessionId!;
      });
      addTearDown(f.close);
      tester.view.physicalSize = const Size(1100, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      for (final locale in [const Locale('en'), const Locale('zh')]) {
        final l10n = await AppLocalizations.delegate.load(locale);
        await tester.pumpWidget(
          l10nProviderHost(
            f.container,
            WorkshopScreen(sessionId: session!),
            locale: locale,
          ),
        );
        await tester.runAsync(() => pumpEventQueue());
        await tester.pumpAndSettle();
        expect(
          find.text(
            kind == LlmErrorKind.authInvalid
                ? l10n.errorAuth
                : l10n.errorNetwork,
          ),
          findsOneWidget,
        );
        expect(find.textContaining(_partial), findsWidgets);
        expect(find.textContaining('buddy.error:1:'), findsNothing);
        expect(find.textContaining('Legacy provider diagnostic'), findsNothing);
      }
    });
  }

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets(
      'Workshop saved tool activity and legacy diagnostics render in ${locale.languageCode}',
      (tester) async {
        final f = _Fixture(withTools: false, partial: true, hidden: true);
        const session = 'saved-workshop';
        const legacy = 'Original failure diagnostic: server trace 123';
        await tester.runAsync(() async {
          await f.init();
          final repo = f.container.read(sessionRepoProvider);
          await repo.upsertSession(
            const SessionRow(
              id: session,
              title: 'Saved Workshop',
              defaultModelRef: 'p/m',
              createdAt: 1,
              updatedAt: 1,
              kind: SessionKind.workshop,
            ),
          );
          await repo.insertMessage(
            const StoredMessage(
              id: 'saved-reply',
              sessionId: session,
              createdAt: 2,
              message: Message(
                role: Role.assistant,
                parts: [TextPart('Saved result')],
              ),
              versions: [
                StoredMessageVersion(
                  text: 'Saved result',
                  error: legacy,
                  searches: [
                    SearchEntry(engine: 'agents_list', query: '1', ok: true),
                    SearchEntry(engine: 'skills_list', query: '2', ok: true),
                    SearchEntry(engine: 'agent_get', query: 'Coach', ok: true),
                    SearchEntry(engine: 'skill_get', query: '', ok: true),
                    SearchEntry(engine: 'tools_list', query: '', ok: true),
                    SearchEntry(engine: 'schema_get', query: '', ok: true),
                    SearchEntry(
                      engine: 'mcp_servers_list',
                      query: '',
                      ok: true,
                    ),
                    SearchEntry(
                      engine: 'mcp_servers_list',
                      query: '',
                      ok: false,
                    ),
                    SearchEntry(engine: 'web_search', query: '', ok: true),
                    SearchEntry(engine: 'web_fetch', query: '', ok: true),
                    SearchEntry(
                      engine: 'document_check',
                      query: '',
                      ok: true,
                      problems: 1,
                    ),
                    SearchEntry(engine: 'document_check', query: '', ok: false),
                    SearchEntry(engine: 'document_check', query: '', ok: true),
                    SearchEntry(
                      engine: 'document_propose',
                      query: '',
                      ok: true,
                    ),
                    // REG-309 line 10: the deletion tool's lines are named
                    // as document_propose's (AGT-47 line 8).
                    SearchEntry(
                      engine: 'item_delete_propose',
                      query: '',
                      ok: true,
                    ),
                    SearchEntry(
                      engine: 'item_delete_propose',
                      query: '',
                      ok: false,
                    ),
                    SearchEntry(engine: 'tools_list', query: '', ok: false),
                    SearchEntry(
                      engine: 'future_private_tool',
                      query: '',
                      ok: true,
                    ),
                    SearchEntry(engine: 'agents_list', query: '', ok: true),
                    SearchEntry(engine: 'skills_list', query: '', ok: false),
                  ],
                ),
              ],
            ),
          );
        });
        addTearDown(f.close);
        tester.view.physicalSize = const Size(1100, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final l10n = await AppLocalizations.delegate.load(locale);
        await tester.pumpWidget(
          l10nProviderHost(
            f.container,
            const WorkshopScreen(sessionId: session),
            locale: locale,
          ),
        );
        await tester.runAsync(() => pumpEventQueue());
        await tester.pumpAndSettle();
        for (final text in [
          l10n.workshopToolLookedAt(l10n.workshopToolAgents(1)),
          l10n.workshopToolLookedAt(l10n.workshopToolSkills(2)),
          l10n.workshopToolLookedAt('Coach'),
          l10n.workshopToolLookedAt(l10n.workshopToolSkill),
          l10n.workshopToolLookedAt(l10n.workshopToolTools),
          l10n.workshopToolLookedAt(l10n.workshopToolSchema),
          l10n.workshopToolLookedAt(l10n.mcpSettingsTitle),
          l10n.workshopToolFailed(l10n.mcpSettingsTitle),
          l10n.workshopToolOther(l10n.workshopToolWebSearch),
          l10n.workshopToolOther(l10n.workshopToolWebFetch),
          l10n.workshopToolChecked(l10n.workshopToolCheckedProblems(1)),
          l10n.workshopToolFailed(
            locale.languageCode == 'zh' ? '草稿检查' : 'Draft check',
          ),
          l10n.workshopToolChecked(l10n.workshopToolCheckedOk),
          l10n.workshopToolNotProposed,
          l10n.workshopToolFailed(l10n.workshopToolTools),
          l10n.workshopToolUnknown,
          l10n.workshopToolLookedAt(l10n.agentsTabAgents),
          l10n.workshopToolFailed(l10n.agentsTabSkills),
          legacy,
        ]) {
          expect(find.text(text), findsOneWidget);
        }
        // document_propose's and item_delete_propose's.
        expect(find.text(l10n.workshopToolProposed), findsNWidgets(2));
        expect(
          find.text(l10n.workshopToolFailed(l10n.workshopToolUnknown)),
          findsNothing,
        );
        for (final raw in [
          'item_delete_propose',
          'agents_list',
          'skills_list',
          'schema_get',
          'mcp_servers_list',
          'web_fetch',
          'future_private_tool',
        ]) {
          expect(find.textContaining(raw), findsNothing);
        }
      },
    );
  }

  test(
    'a normal final completion after tool preamble does not claim exhaustion',
    () async {
      final f = _Fixture(
        withTools: true,
        partial: false,
        hidden: true,
        finish: FinishReason.stop,
      );
      await f.init();
      addTearDown(f.close);
      final chat = f.container.read(chatControllerProvider.notifier);
      await chat.send('Read this page');
      final reply = f.container.read(chatControllerProvider).messages.last;
      expect(reply.text, contains(_preamble));
      expect(reply.error, isNull);
    },
  );
}
