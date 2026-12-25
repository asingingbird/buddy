// Round 80: Workshop Undo baselines and cancellation regressions.
import 'dart:async';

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
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';

class _Answer {
  const _Answer(this.text);
  final String text;
}

class _Background implements StreamBackgroundCoordinator {
  final timeOut = StreamController<void>.broadcast(sync: true);
  @override
  Stream<void> get expired => timeOut.stream;
  @override
  Stream<void> get backgrounded => const Stream.empty();
  @override
  Future<void> updateActiveStreams(
    StreamSource source,
    int activeStreams,
  ) async {}
  @override
  Future<void> dispose() => timeOut.close();
}

class _Llm extends Fake implements LlmService {
  final script = <_Answer>[];
  var titles = 0;
  var failTitles = false;
  bool approval = false;
  ToolApprovalAnswer? answer;

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    if (req.extraTools.isEmpty) {
      if (failTitles) {
        yield const StreamDone(FinishReason.error);
        return;
      }
      yield TextDelta('Title ${++titles}');
      yield const StreamDone(FinishReason.stop);
      return;
    }
    if (approval) {
      yield const TextDelta('Let me read that page.');
      answer = await req.approveTool!(
        const ToolApprovalRequest(
          toolName: 'web_fetch',
          toolTitle: 'web_fetch',
          input: {'url': 'https://example.org/'},
        ),
      );
      yield const StreamDone(FinishReason.stop);
      return;
    }
    final a = script.isEmpty ? const _Answer('Again.') : script.removeAt(0);
    yield TextDelta(a.text);
    yield const StreamDone(FinishReason.stop);
  }
}

const _coach = Agent(
  id: 'a1',
  name: 'Coach',
  surface: AgentSurface.chat,
  systemPrompt: 'Be kind.',
);

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));
  late AppDatabase db;
  late _Llm llm;
  late _Background background;
  final containers = <ProviderContainer>[];

  ProviderContainer buddy() {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        streamBackgroundCoordinatorProvider.overrideWithValue(background),
      ],
    );
    containers.add(c);
    return c;
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    llm = _Llm();
    background = _Background();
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
    await AgentLoader(AgentRepo(db)).saveAgent(_coach);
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
    await background.dispose();
    ActivityRegistry.instance.reset();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(pumpEventQueue);
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> open(WidgetTester tester, {String sessionId = 'w1'}) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    await tester.pumpWidget(
      l10nProviderHost(
        buddy(),
        WorkshopScreen(sessionId: sessionId),
        theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
      ),
    );
    await settle(tester);
    await tester.pumpAndSettle();
  }

  ProviderContainer screen(WidgetTester tester) => ProviderScope.containerOf(
    tester.element(find.byType(ChatInputBar, skipOffstage: false)),
  );
  WorkshopController ctl(WidgetTester tester) =>
      screen(tester).read(workshopControllerProvider.notifier);
  WorkshopState st(WidgetTester tester) =>
      screen(tester).read(workshopControllerProvider);

  Future<void> send(WidgetTester tester, String text) async {
    await tester.runAsync(() => ctl(tester).send(text));
    await settle(tester);
    await tester.pumpAndSettle();
  }

  Future<void> undoRound(WidgetTester tester) async {
    expect(ctl(tester).undo(), isNotNull);
    await settle(tester);
    await tester.pumpAndSettle();
  }

  // REG-273, REG-289 and REG-279's tests of Buddy's own revert, its
  // provenance and its changed-since warning went with the owner's UNDO-AI
  // A2 (2026-11-20): Undo under an applied round asks the helper instead
  // (test/r87_workshop_test.dart).
  for (final expired in [false, true]) {
    testWidgets(
      'AGT-49.4 cancellation clears approval and answers Deny expired=$expired',
      (tester) async {
        llm.approval = true;
        await open(tester);
        ctl(tester).setWebEnabled(true);
        await tester.runAsync(() async {
          unawaited(ctl(tester).send('Read example.org'));
          await pumpEventQueue();
        });
        await settle(tester);
        expect(find.byType(McpApprovalCard), findsOneWidget);
        if (expired) {
          background.timeOut.add(null);
        } else {
          ctl(tester).stop();
        }
        await settle(tester);
        expect(llm.answer, ToolApprovalAnswer.deny);
        expect(st(tester).messages.last.pendingApproval, isNull);
        expect(find.byType(McpApprovalCard), findsNothing);
        expect(st(tester).messages.last.incomplete, isTrue);
      },
    );
  }

  for (final fails in [false, true]) {
    for (final rename in [false, true]) {
      testWidgets(
        'REG-284.1 retitles after restart failed=$fails rename=$rename',
        (tester) async {
          await open(tester);
          ctl(tester).start();
          llm.failTitles = fails;
          await send(tester, 'A trip planner agent');
          final id = st(tester).sessionId!;
          if (rename) {
            await tester.runAsync(
              () => SessionRepo(db).updateTitle(id, 'My title'),
            );
          }
          await open(tester, sessionId: id);
          llm.failTitles = false;
          await undoRound(tester);
          await send(tester, 'Actually, a recipe helper agent');
          final after = await tester.runAsync(
            () => SessionRepo(db).sessionById(id),
          );
          expect(after!.title, rename ? 'My title' : 'Title ${fails ? 1 : 2}');
        },
      );
    }
  }
}
