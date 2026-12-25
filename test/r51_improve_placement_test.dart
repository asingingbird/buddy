import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/agents/workshop/workshop_tab.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// Improve from this chat and Reset to agent leave Chat's options row
/// (owner, 2026-11-14, "A and D", then "do A"): Improve is in the agent
/// picker's header and Reset at the agent row's end (AGENT_DESIGN §5.5).
/// The Workshop's + panel's agent-only Attach a chat gave way to Attach a
/// chat or Draw session (owner request 28, 2026-11-16), whose guarantees
/// test/r74_workshop_attach_session_test.dart keeps.

/// Answers every request at once, keeping what each one sent.
class _Llm extends Fake implements LlmService {
  final requests = <ChatTurnRequest>[];

  /// The last conversation turn sent (automatic titles send no reasoning).
  ChatTurnRequest get turn => requests.lastWhere((r) => r.reasoningEnabled);

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(req);
    yield const TextDelta('an answer');
    yield const StreamDone(FinishReason.stop);
  }
}

class _Background implements StreamBackgroundCoordinator {
  @override
  Stream<void> get backgrounded => const Stream.empty();
  @override
  Stream<void> get expired => const Stream.empty();
  @override
  Future<void> updateActiveStreams(
    StreamSource source,
    int activeStreams,
  ) async {}
  @override
  Future<void> dispose() async {}
}

/// Whether [request] sends [text] in any of its messages.
bool _sends(ChatTurnRequest request, String text) => request.messages
    .expand((m) => m.parts)
    .whereType<TextPart>()
    .any((p) => p.text.contains(text));

final _l10n = lookupAppLocalizations(const Locale('en'));

void main() {
  late AppDatabase db;
  late ProviderContainer c;
  late _Llm llm;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    llm = _Llm();
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        streamBackgroundCoordinatorProvider.overrideWithValue(_Background()),
      ],
    );
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'OpenAI',
        kind: ProviderKind.openai,
        baseUrl: 'https://api.openai.com',
        keyRef: 'k1',
      ),
    );
    // Options with known capabilities, and a model the Workshop's helper
    // can run on (it calls tools).
    await repo.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'gpt-4.1',
        displayName: 'GPT-4.1',
        caps: ent.ModelCapabilities(tools: true, acceptsTemperature: true),
      ),
    );
    await c.read(providersControllerProvider.future);
    await c
        .read(agentsProvider.notifier)
        .save(
          const Agent(
            id: 'a1',
            name: 'Tutor',
            surface: AgentSurface.chat,
            settings: AgentSettings(temperature: 0.7, temperatureSet: true),
          ),
        );
    await c
        .read(agentsProvider.notifier)
        .save(const Agent(id: 'a2', name: 'Other', surface: AgentSurface.chat));
  });

  tearDown(() async {
    c.dispose();
    await db.close();
  });

  /// Saves chat [id] steered by [agentId], last used at [updatedAt]: a
  /// prompt, a reply the user hid, a prompt and a shown reply.
  Future<void> seedChat(
    String id, {
    required String agentId,
    required String title,
    required int updatedAt,
  }) async {
    final sessions = c.read(sessionRepoProvider);
    await sessions.upsertSession(
      SessionRow(
        id: id,
        title: title,
        agentId: agentId,
        defaultModelRef: 'p1/m1',
        createdAt: updatedAt,
        updatedAt: updatedAt,
      ),
    );
    var at = updatedAt;
    for (final (role, text, hidden) in [
      (Role.user, '$id first prompt', false),
      (Role.assistant, '$id hidden reply', true),
      (Role.user, '$id second prompt', false),
      (Role.assistant, '$id shown reply', false),
    ]) {
      await sessions.insertMessage(
        StoredMessage(
          id: '$id-${at++}',
          sessionId: id,
          createdAt: at,
          hidden: hidden,
          message: Message(role: role, parts: [TextPart(text)]),
        ),
      );
    }
  }

  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    Size size = const Size(1200, 1600),
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: l10nProviderHost(c, screen),
      ),
    );
    await tester.pumpAndSettle();
  }

  // The dropdown's section labels are drawn in capitals; its agent section
  // on screen is how a test knows the dropdown is open.
  final dropdown = find.text('AGENTS');
  final agentRow = find.descendant(
    of: find.byType(ListTile),
    matching: find.text('Tutor'),
  );
  final improve = findTooltip(_l10n.agentImprove);

  /// Opens Chat's options, then the agent picker from its agent row.
  Future<void> openPicker(WidgetTester tester) async {
    if (dropdown.evaluate().isEmpty) {
      await tester.tap(find.byType(CapabilityBar));
      await tester.pumpAndSettle();
    }
    expect(dropdown, findsOneWidget);
    expect(find.text(_l10n.agentImprove), findsNothing, reason: 'not here');
    await tester.tap(agentRow.first);
    await tester.pumpAndSettle();
    expect(find.text(_l10n.agentChoose), findsOneWidget);
  }

  Future<void> closePicker(WidgetTester tester) async {
    Navigator.of(tester.element(find.text(_l10n.agentChoose))).pop();
    await tester.pumpAndSettle();
  }

  group('A: Improve from this chat is in the agent picker', () {
    testWidgets('AGT-07 only for an agent, a conversation, not incognito', (
      tester,
    ) async {
      final chat = c.read(chatControllerProvider.notifier)
        ..setModel('p1/m1')
        ..setAgent('a1');
      await pump(tester, const ChatScreen());
      await openPicker(tester);
      expect(
        improve,
        findsNothing,
        reason: 'an empty conversation cannot be attached',
      );
      await closePicker(tester);

      await tester.runAsync(() async {
        await seedChat('s1', agentId: 'a1', title: 'Fractions', updatedAt: 10);
        await chat.openSession('s1');
      });
      await tester.pumpAndSettle();
      await openPicker(tester);
      expect(improve, findsOneWidget);
      expect(tester.getSize(improve), const Size(48, 48));
      final label = tester.getSemantics(improve);
      expect(label.label, _l10n.agentImprove);
      await closePicker(tester);

      chat.setIncognito(true);
      await tester.pumpAndSettle();
      await openPicker(tester);
      expect(improve, findsNothing, reason: 'incognito');
      await closePicker(tester);
      chat.setIncognito(false);

      chat.setAgent(null);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(ListTile),
          matching: find.text(_l10n.agentNone),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        improve,
        findsNothing,
        reason: 'an unassigned conversation has no agent to improve',
      );
    });

    testWidgets('opens the Workshop on the agent with the chat attached, '
        'closing the picker and the dropdown', (tester) async {
      await tester.runAsync(() async {
        await seedChat('s1', agentId: 'a1', title: 'Fractions', updatedAt: 10);
        final chat = c.read(chatControllerProvider.notifier);
        await chat.openSession('s1');
      });
      // Improve switches to the Workshop tool (owner, 2026-11-14): Chat and
      // the Workshop under a router.
      tester.view.physicalSize = const Size(1200, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, _) => const ChatScreen()),
          GoRoute(
            path: '/workshop',
            builder: (_, _) => const WorkshopTabScreen(),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(container: c, child: l10nRouterHost(router)),
      );
      await tester.pumpAndSettle();
      await openPicker(tester);
      await tester.tap(improve);
      await tester.pumpAndSettle();

      expect(find.byType(WorkshopScreen), findsOneWidget);
      expect(find.byType(ChatScreen), findsNothing);
      expect(find.text(_l10n.agentChoose), findsNothing);
      expect(dropdown, findsNothing);
      expect(find.textContaining('Chat from'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, 'fix it');
      await tester.pump();
      await tester.tap(findTooltip('Send'));
      // Real time for the database, with frames pumped, rather than waiting
      // for every animation to end.
      Future<void> settle() async {
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      await settle();
      expect(
        _sends(
          llm.turn,
          'User: s1 first prompt\n\nUser: s1 second prompt\n\n'
          'Agent: s1 shown reply',
        ),
        isTrue,
      );
      expect(_sends(llm.turn, 'hidden reply'), isFalse);

      // Back in Chat, the dropdown is not reopened over it.
      await tester.pageBack();
      await settle();
      expect(find.byType(ChatScreen), findsOneWidget);
      expect(dropdown, findsNothing);
    });
  });

  group('Reset to agent is at the agent row\'s end', () {
    for (final scale in const [1.0, 2.0]) {
      testWidgets('320 px, a long name, OS text ×$scale', (tester) async {
        const long = 'Tutor for long questions about everything at once';
        await tester.runAsync(
          () => c
              .read(agentsProvider.notifier)
              .save(
                const Agent(
                  id: 'a1',
                  name: long,
                  surface: AgentSurface.chat,
                  settings: AgentSettings(
                    temperature: 0.7,
                    temperatureSet: true,
                  ),
                ),
              ),
        );
        final chat = c.read(chatControllerProvider.notifier)
          ..setModel('p1/m1')
          ..setAgent('a1')
          ..setTemperature(0.3);
        expect(chat.agentOverridden, isTrue);
        await pump(
          tester,
          const ChatScreen(),
          size: const Size(320, 640),
          textScale: scale,
        );
        await tester.tap(find.byType(FoldedCapabilityButton));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final row = find.ancestor(
          of: find.text(long),
          matching: find.byType(ListTile),
        );
        final reset = find.descendant(
          of: row,
          matching: findTooltip(_l10n.agentResetToAgent),
        );
        expect(reset, findsOneWidget);
        expect(find.text(_l10n.agentResetToAgent), findsNothing);
        final rowRect = tester.getRect(row);
        // The whole button: its tooltip wraps only the painted highlight.
        final resetRect = tester.getRect(
          find.ancestor(of: reset, matching: find.byType(IconButton)),
        );
        expect(resetRect.height, greaterThanOrEqualTo(48));
        expect(resetRect.width, greaterThanOrEqualTo(48));
        expect(rowRect.contains(resetRect.topLeft), isTrue);
        expect(rowRect.right, greaterThanOrEqualTo(resetRect.right));
        expect(
          tester.getRect(find.text(long)).right,
          lessThanOrEqualTo(resetRect.left),
        );
        final name = tester.renderObject<RenderParagraph>(find.text(long));
        expect(name.didExceedMaxLines, isTrue, reason: 'ends in …');
        // A screen reader reads the button with its tooltip as its name.
        final spoken = tester.getSemantics(
          find.ancestor(of: reset, matching: find.byType(IconButton)),
        );
        expect([
          spoken.label,
          spoken.tooltip,
        ], contains(_l10n.agentResetToAgent));
        expect(spoken.flagsCollection.isButton, isTrue);

        await tester.tap(reset);
        await tester.pumpAndSettle();
        expect(chat.agentOverridden, isFalse);
        expect(reset, findsNothing);
        expect(dropdown, findsOneWidget, reason: 'still open');
      });
    }
  });
}
