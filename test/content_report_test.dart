import 'dart:async';

import 'package:buddy/core/support_launcher.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_chat_extras.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/agents/workshop/workshop_tab.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/report/content_report.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/title_model_provider.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// Report under a Chat or Workshop reply and a Draw image
/// (PLAT-16, CHAT-28 line 2): the dialog names the model and provider, links
/// to the provider's own report channel when Buddy knows one, and Hide/Show
/// change what this device shows. A hidden reply also leaves what later turns
/// send to the model and what in-chat Search counts (CHAT-28 line 2a), and the
/// chat that Improve from this chat attaches (CHAT-28 line 3).
const String replyText = 'zithers klaxons quibbles';

/// The next prompt after the reply: it shares a word with the reply, so Search
/// has a match outside the reply too.
const String secondPrompt = 'zithers again, please';

/// Answers every request at once with [answer], keeping what each one sent.
/// The first request [holdIf] picks waits for [release] once [held] completes.
class _Llm extends Fake implements LlmService {
  final requests = <ChatTurnRequest>[];
  String answer = 'an answer';
  bool Function(ChatTurnRequest)? holdIf;
  final held = Completer<void>();
  final release = Completer<void>();

  /// The last conversation turn sent (automatic titles send no reasoning).
  ChatTurnRequest get turn => requests.lastWhere((r) => r.reasoningEnabled);

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(req);
    if (!held.isCompleted && (holdIf?.call(req) ?? false)) {
      held.complete();
      await release.future;
    }
    yield TextDelta(answer);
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

/// Real settings, except that while [titleGate] is set, reading the Title
/// model setting waits for it: a title lookup in progress.
class _Settings extends SettingsRepo {
  _Settings(super.db);
  Completer<void>? titleGate;
  final titleLookup = Completer<void>();

  @override
  Future<String?> getString(String key) async {
    final gate = titleGate;
    if (gate != null && key == titleModelSettingKey) {
      if (!titleLookup.isCompleted) titleLookup.complete();
      await gate.future;
    }
    return super.getString(key);
  }
}

/// Whether [request] sends [text] in any of its messages.
bool sends(ChatTurnRequest request, String text) => request.messages
    .expand((m) => m.parts)
    .whereType<TextPart>()
    .any((p) => p.text.contains(text));

const String drawPrompt = 'zebras juggling hexagons';

/// A real, decodable 1×1 greyscale PNG.
const String onePixelPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==';

const ent.Provider openAi = ent.Provider(
  id: 'p1',
  name: 'OpenAI',
  kind: ProviderKind.openai,
  baseUrl: 'https://api.openai.com',
  keyRef: 'k1',
);

const ent.Provider gateway = ent.Provider(
  id: 'p1',
  name: 'Example AI',
  kind: ProviderKind.openAiCompatible,
  baseUrl: 'https://llm.example.com/v1',
  keyRef: 'k1',
);

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late List<Uri> launched;
  late _Llm llm;
  late _Settings settings;

  ProviderContainer open() {
    settings = _Settings(db);
    return ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        settingsRepoProvider.overrideWithValue(settings),
        streamBackgroundCoordinatorProvider.overrideWithValue(_Background()),
      ],
    );
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    llm = _Llm();
    container = open();
    launched = [];
    supportUriLauncher = (uri) async {
      launched.add(uri);
      return true;
    };
  });

  tearDown(() async {
    supportUriLauncher = null;
    container.dispose();
    await db.close();
  });

  Future<void> seedProvider(ent.Provider provider) async {
    final repo = ProviderRepo(db);
    await repo.upsertProvider(provider);
    await repo.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'gpt-4.1',
        displayName: 'GPT-4.1',
        // The Workshop's helper runs only on models that call tools.
        caps: ent.ModelCapabilities(tools: true),
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm2',
        providerId: 'p1',
        apiName: 'gpt-image-1',
        displayName: 'GPT Image 1',
        kind: ModelKind.image,
      ),
    );
  }

  /// A prompt and GPT-4.1's reply in session [id] (a chat unless [kind]),
  /// the reply carrying [proposal] if given (a Workshop proposal).
  Future<void> seedReply({
    String id = 's1',
    SessionKind kind = SessionKind.chat,
    bool hidden = false,
    ProposalPart? proposal,
  }) async {
    final sessions = container.read(sessionRepoProvider);
    await sessions.upsertSession(
      SessionRow(
        id: id,
        title: 'a chat',
        defaultModelRef: 'p1/m1',
        createdAt: 1,
        updatedAt: 1,
        kind: kind,
      ),
    );
    await sessions.insertMessage(
      StoredMessage(
        id: '${id}_u1',
        sessionId: id,
        createdAt: 1,
        message: const Message(role: Role.user, parts: [TextPart('a prompt')]),
      ),
    );
    await sessions.insertMessage(
      StoredMessage(
        id: '${id}_a1',
        sessionId: id,
        createdAt: 2,
        hidden: hidden,
        message: Message(
          role: Role.assistant,
          parts: [const TextPart(replyText), ?proposal],
          modelRef: 'p1/m1',
        ),
      ),
    );
  }

  /// A second prompt and reply after [seedReply]'s.
  Future<void> seedSecondRound({String id = 's1'}) async {
    final sessions = container.read(sessionRepoProvider);
    await sessions.insertMessage(
      StoredMessage(
        id: '${id}_u2',
        sessionId: id,
        createdAt: 3,
        message: const Message(
          role: Role.user,
          parts: [TextPart(secondPrompt)],
        ),
      ),
    );
    await sessions.insertMessage(
      StoredMessage(
        id: '${id}_a2',
        sessionId: id,
        createdAt: 4,
        message: const Message(
          role: Role.assistant,
          parts: [TextPart('a second reply')],
          modelRef: 'p1/m1',
        ),
      ),
    );
  }

  Future<void> seedDrawing() async {
    await db.customStatement(
      'INSERT INTO attachments (id, path, mime, bytes, created_at, ref_count) '
      "VALUES ('f1', 'data:image/png;base64,$onePixelPngBase64', "
      "'image/png', 1, 0, 1)",
    );
    await container
        .read(drawingsRepoProvider)
        .insert(
          const Drawing(
            id: 'att1.0',
            sessionId: 'd1',
            prompt: drawPrompt,
            modelRef: 'p1/m2',
            attachmentId: 'f1',
            createdAt: 100,
            request: {'prompt': drawPrompt, 'n': 1},
          ),
        );
  }

  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    Size size = const Size(900, 2400),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(size: size),
        child: l10nProviderHost(container, screen),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Leaves the screen, drops every in-memory state and opens the stored
  /// session again, as after a restart.
  Future<void> reload(
    WidgetTester tester,
    Widget screen,
    Future<void> Function(ProviderContainer) openSession,
  ) async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    container = open();
    await container.read(providersControllerProvider.future);
    await openSession(container);
    await pump(tester, screen);
  }

  Future<void> openChat(ProviderContainer c) =>
      c.read(chatControllerProvider.notifier).openSession('s1');

  Future<void> openDraw(ProviderContainer c) =>
      c.read(drawControllerProvider.notifier).openSession('d1');

  final reply = find.textContaining(replyText, findRichText: true);
  final hiddenReply = find.text('You hid this reply on this device.');
  final hiddenImage = find.text('You hid this image on this device.');

  /// The match count of the conversation's Search for [query], opening it.
  Future<int> search(WidgetTester tester, String query) async {
    await tester.tap(findTooltip('Search'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byType(FindBar),
        matching: find.byType(TextField),
      ),
      query,
    );
    await tester.pumpAndSettle();
    return tester.widget<FindBar>(find.byType(FindBar)).total;
  }

  int matches(WidgetTester tester) =>
      tester.widget<FindBar>(find.byType(FindBar)).total;

  group('Chat', () {
    testWidgets('Report names the model and provider and links to its form', (
      tester,
    ) async {
      await seedProvider(openAi);
      await seedReply();
      await container.read(providersControllerProvider.future);
      await openChat(container);
      await pump(tester, const ChatScreen());

      await tester.tap(findTooltip('Report'));
      await tester.pumpAndSettle();

      expect(find.text('Report this reply'), findsOneWidget);
      expect(
        find.text(
          'This reply was written by GPT-4.1 on OpenAI, a provider you added. '
          "Buddy's developer, asingingbird, neither creates nor receives what models "
          'return, so reports go to the provider. Hiding removes the reply from '
          'this chat on this device.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining("doesn't know"), findsNothing);

      await tester.tap(find.text('Report to OpenAI'));
      await tester.pumpAndSettle();
      expect(launched, [Uri.parse('https://openai.com/form/report-content/')]);
      expect(
        find.text('Report this reply'),
        findsOneWidget,
        reason: 'the dialog stays open so the reply can still be hidden',
      );

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(reply, findsOneWidget, reason: 'Cancel hides nothing');
      expect(hiddenReply, findsNothing);
    });

    testWidgets('a provider without a known channel gets the "doesn\'t know" '
        'line and no link', (tester) async {
      await seedProvider(gateway);
      await seedReply();
      await container.read(providersControllerProvider.future);
      await openChat(container);
      await pump(tester, const ChatScreen());

      await tester.tap(findTooltip('Report'));
      await tester.pumpAndSettle();

      expect(
        find.text(
          "Buddy doesn't know how Example AI takes reports; check its website.",
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Report to'), findsNothing);
      expect(launched, isEmpty);
    });

    // REG-233.14 (owner, 2026-11-08, B): a failure names what to do for the
    // channel's kind instead of Chat's link sentence.
    // The toast says the short text where the sentence is over two lines;
    // the notification centre keeps the whole sentence (owner, 2026-11-13).
    for (final (provider, message, toast) in const [
      (
        openAi,
        'No app is set up to open that.',
        'No app is set up to open that.',
      ),
      (
        ent.Provider(
          id: 'p1',
          name: 'xAI',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://api.x.ai/v1',
          keyRef: 'k1',
        ),
        'No email app is set up. Write to support@x.ai instead.',
        'No email app is set up. Write to support@x.ai instead.',
      ),
    ]) {
      testWidgets('REG-233.14 when no app opens ${provider.name}\'s channel, '
          'the error says "$message"', (tester) async {
        supportUriLauncher = (uri) async {
          launched.add(uri);
          return false;
        };
        await seedProvider(provider);
        await seedReply();
        await container.read(providersControllerProvider.future);
        await openChat(container);
        await pump(tester, const ChatScreen());

        await tester.tap(findTooltip('Report'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Report to ${provider.name}'));
        await tester.pumpAndSettle();

        expect(launched, [providerReportChannel(provider)]);
        expect(find.text(toast), findsOneWidget);
        expect(
          container.read(notificationServiceProvider).single.message,
          message,
          reason: 'the centre keeps the whole sentence',
        );
        expect(find.text('Could not open the link.'), findsNothing);
        expect(
          find.text('Report this reply'),
          findsOneWidget,
          reason: 'the dialog stays open so the reply can still be hidden',
        );
      });
    }

    // REG-233.16 (owner, 2026-11-08, A): the line is a start-aligned row, so
    // a wrapped text keeps the icon and Show on its first line.
    for (final scale in const [1.0, 2.0]) {
      testWidgets('REG-233.16 on a 320-pixel phone the hidden line centres its '
          'icon, its first line and Show on one line (text ×$scale)', (
        tester,
      ) async {
        await seedProvider(openAi);
        await seedReply(hidden: true);
        await container.read(providersControllerProvider.future);
        await openChat(container);
        const size = Size(320, 640);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(
              size: size,
              textScaler: TextScaler.linear(scale),
            ),
            child: l10nProviderHost(container, const ChatScreen()),
          ),
        );
        await tester.pumpAndSettle();

        final text = tester.renderObject<RenderParagraph>(hiddenReply);
        final line = text.getFullHeightForCaret(const TextPosition(offset: 0));
        expect(text.size.height, greaterThan(line * 1.5), reason: 'it wraps');
        final show = find.widgetWithText(TextButton, 'Show');
        final centre = tester.getCenter(show).dy;
        expect(
          tester.getTopLeft(hiddenReply).dy + line / 2,
          moreOrLessEquals(centre, epsilon: 0.5),
          reason: "the first line sits on Show's centre",
        );
        expect(
          tester
              .getCenter(
                find.descendant(
                  of: find.byType(HiddenContentLine),
                  matching: find.byType(Icon),
                ),
              )
              .dy,
          moreOrLessEquals(centre, epsilon: 0.5),
          reason: 'so does the icon',
        );
        expect(
          tester.getTopLeft(show).dx,
          greaterThan(tester.getTopRight(hiddenReply).dx),
          reason: 'Show ends the line',
        );
      });
    }

    testWidgets('Hide hides the reply, Show brings it back, across reloads', (
      tester,
    ) async {
      await seedProvider(openAi);
      await seedReply();
      await container.read(providersControllerProvider.future);
      await openChat(container);
      await pump(tester, const ChatScreen());

      await tester.tap(findTooltip('Report'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hide reply'));
      await tester.pumpAndSettle();

      expect(reply, findsNothing);
      expect(hiddenReply, findsOneWidget);
      expect(find.text('a prompt'), findsOneWidget, reason: 'the prompt stays');
      expect(findTooltip('Retry'), findsNothing);

      await reload(tester, const ChatScreen(), openChat);
      expect(reply, findsNothing, reason: 'the flag is stored with the reply');
      expect(hiddenReply, findsOneWidget);

      await tester.tap(find.text('Show'));
      await tester.pumpAndSettle();
      expect(reply, findsOneWidget);
      expect(hiddenReply, findsNothing);

      await reload(tester, const ChatScreen(), openChat);
      expect(reply, findsOneWidget);
      expect(findTooltip('Report'), findsOneWidget);
      expect(launched, isEmpty, reason: 'nothing is sent anywhere');
    });

    testWidgets('on a 320-pixel phone a reply with versions keeps Report and '
        'its pager without overflowing', (tester) async {
      await seedProvider(openAi);
      await seedReply();
      await container
          .read(sessionRepoProvider)
          .insertAssistantMessage(
            StoredMessage(
              id: 's1_a1',
              sessionId: 's1',
              createdAt: 2,
              versions: const [
                StoredMessageVersion(text: replyText, modelRef: 'p1/m1'),
                StoredMessageVersion(text: replyText, modelRef: 'p1/m1'),
              ],
              selectedVersion: 1,
              message: const Message(
                role: Role.assistant,
                parts: [TextPart(replyText)],
                modelRef: 'p1/m1',
              ),
            ),
          );
      await container.read(providersControllerProvider.future);
      await openChat(container);
      await pump(tester, const ChatScreen(), size: const Size(320, 640));

      expect(tester.takeException(), isNull);
      expect(findTooltip('Report'), findsOneWidget);
      expect(find.text('2/2'), findsOneWidget);
    });

    test('a hidden reply leaves later turns, a Retry and Continue with a '
        'summary; Show puts it back', () async {
      await seedProvider(openAi);
      await seedReply(hidden: true);
      await seedSecondRound();
      await container.read(providersControllerProvider.future);
      final chat = container.read(chatControllerProvider.notifier);
      await openChat(container);

      await chat.send('a third prompt');
      expect(sends(llm.turn, secondPrompt), isTrue);
      expect(sends(llm.turn, replyText), isFalse, reason: 'a later turn');

      await chat.regenerate('s1_a2');
      expect(llm.turn.messages.map((m) => m.text), [
        'a prompt',
        secondPrompt,
      ], reason: 'a Retry of an earlier reply');

      await chat.continueInNewChatWithSummary();
      final summary = llm.requests.last;
      expect(summary.messages.first.text, startsWith('Summarize'));
      expect(sends(summary, secondPrompt), isTrue);
      expect(sends(summary, replyText), isFalse, reason: 'the summary');

      await openChat(container);
      chat.setHidden('s1_a1', false);
      await chat.send('a fourth prompt');
      expect(sends(llm.turn, replyText), isTrue, reason: 'Show puts it back');
      await chat.continueInNewChatWithSummary();
      expect(sends(llm.requests.last, replyText), isTrue);
    });

    testWidgets('Search counts only what is shown; Show counts the reply '
        'again', (tester) async {
      await seedProvider(openAi);
      await seedReply(hidden: true);
      await seedSecondRound();
      await container.read(providersControllerProvider.future);
      await openChat(container);
      await pump(tester, const ChatScreen());

      expect(await search(tester, 'zithers'), 1, reason: 'the prompt only');

      await tester.tap(find.text('Show'));
      await tester.pumpAndSettle();
      expect(matches(tester), 2);
    });

    testWidgets('Improve from this chat attaches the chat without a hidden '
        'reply; Show puts it back', (tester) async {
      await seedProvider(openAi);
      await seedReply(hidden: true);
      await seedSecondRound();
      await container.read(providersControllerProvider.future);
      await container
          .read(agentsProvider.notifier)
          .save(const Agent(id: 'a', name: 'A', surface: AgentSurface.chat));
      await openChat(container);
      final chat = container.read(chatControllerProvider.notifier)
        ..setAgent('a');
      // The agent picker's Improve calls this with Chat's messages
      // (test/r51_improve_placement_test.dart drives the picker itself). It
      // switches to the Workshop tool (owner, 2026-11-14), so it needs a
      // router with the Workshop's route.
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => Scaffold(
              body: Consumer(
                builder: (context, ref, _) => TextButton(
                  onPressed: () => openImproveFromChat(
                    context,
                    ref.read(chatControllerProvider.notifier).activeAgent!,
                    ref.read(chatControllerProvider).messages,
                  ),
                  child: const Text('Improve'),
                ),
              ),
            ),
          ),
          GoRoute(
            path: '/workshop',
            builder: (context, state) => const WorkshopTabScreen(),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: l10nRouterHost(router),
        ),
      );
      await tester.pumpAndSettle();

      /// Opens Improve, sends the helper a request with the attached chat,
      /// then goes back to Chat.
      Future<void> improve() async {
        await tester.tap(find.text('Improve'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'fix it');
        await tester.pump();
        await tester.tap(findTooltip('Send'));
        await tester.pumpAndSettle();
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.text('Improve'), findsOneWidget);
      }

      await improve();
      expect(
        sends(
          llm.turn,
          'User: a prompt\n\nUser: $secondPrompt\n\nAgent: a second reply',
        ),
        isTrue,
        reason: 'the shown messages stay, in order',
      );
      expect(sends(llm.turn, replyText), isFalse);

      chat.setHidden('s1_a1', false);
      await tester.pumpAndSettle();
      await improve();
      expect(
        sends(
          llm.turn,
          'User: a prompt\n\nAgent: $replyText\n\nUser: $secondPrompt',
        ),
        isTrue,
        reason: 'Show puts it back',
      );
    });

    for (final leave in [false, true]) {
      test('a reply hidden while the title is being prepared is not sent to '
          'name the chat${leave ? ', the chat left meanwhile' : ''}', () async {
        await seedProvider(openAi);
        await container.read(providersControllerProvider.future);
        final chat = container.read(chatControllerProvider.notifier);
        chat.setModel('p1/m1');
        final lookup = settings.titleGate = Completer<void>();
        llm.answer = replyText;
        await chat.send('a prompt');
        await settings.titleLookup.future;

        chat.setHidden(
          container.read(chatControllerProvider).messages.last.id,
          true,
        );
        if (leave) chat.newSession();
        lookup.complete();
        await pumpEventQueue();
        expect(llm.requests.where((r) => sends(r, replyText)), isEmpty);
      });
    }

    // REG-218: Report → Hide still works while these requests are out.
    test('a reply hidden while Continue with a summary runs leaves its later '
        'batches', () async {
      await seedProvider(openAi);
      // A 512-token window gives 64-character batches: one round each.
      await ProviderRepo(db).upsertModel(
        const ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'gpt-4.1',
          displayName: 'GPT-4.1',
          caps: ent.ModelCapabilities(tools: true, contextWindow: 512),
        ),
      );
      await seedReply();
      await seedSecondRound();
      await container.read(providersControllerProvider.future);
      final chat = container.read(chatControllerProvider.notifier);
      await openChat(container);
      bool summarizes(ChatTurnRequest r) =>
          r.messages.first.text.startsWith('Summarize');
      llm.holdIf = summarizes;
      final summary = chat.continueInNewChatWithSummary();
      await llm.held.future;
      expect(sends(llm.requests.last, 'a second reply'), isFalse);
      chat.setHidden('s1_a2', true);
      llm.release.complete();
      await summary;
      final batches = llm.requests.where(summarizes);
      expect(batches.where((r) => sends(r, 'a second reply')), isEmpty);
      expect(sends(batches.last, secondPrompt), isTrue);
      expect(
        container.read(chatControllerProvider).messages.single.text,
        contains(llm.answer),
      );
    });

    test('a reply hidden while its title request is out does not name the '
        'chat', () async {
      await seedProvider(openAi);
      await container.read(providersControllerProvider.future);
      final chat = container.read(chatControllerProvider.notifier);
      chat.setModel('p1/m1');
      llm
        ..holdIf = ((r) => !r.reasoningEnabled)
        ..answer = replyText;
      await chat.send('a prompt');
      await llm.held.future;
      chat.setHidden(
        container.read(chatControllerProvider).messages.last.id,
        true,
      );
      llm.release.complete();
      await pumpEventQueue(times: 200);
      final row = await container
          .read(sessionRepoProvider)
          .sessionById(chat.currentSessionId);
      expect(row!.title, 'a prompt');
    });

    // REG-233.1: Incognito stops saving what happens from then on; a Hide on a
    // reply saved before is saved, so the reply doesn't come back.
    test('with Incognito on, Hide on a saved reply is saved; a reply written '
        'then stays unsaved', () async {
      await seedProvider(openAi);
      await seedReply();
      await container.read(providersControllerProvider.future);
      final chat = container.read(chatControllerProvider.notifier);
      await openChat(container);
      chat.setIncognito(true);
      await chat.send(secondPrompt);
      final unsaved = container.read(chatControllerProvider).messages.last.id;
      chat
        ..setHidden('s1_a1', true)
        ..setHidden(unsaved, true);
      await pumpEventQueue();

      // Leave the chat and open it again, as from History.
      container.dispose();
      container = open();
      await container.read(providersControllerProvider.future);
      await openChat(container);
      final messages = container.read(chatControllerProvider).messages;
      expect(messages.map((m) => m.id), ['s1_u1', 's1_a1']);
      expect(messages.last.hidden, isTrue);

      await container
          .read(chatControllerProvider.notifier)
          .send('a third prompt');
      expect(sends(llm.turn, 'a prompt'), isTrue);
      expect(sends(llm.turn, replyText), isFalse, reason: 'the next turn');
    });
  });

  group('Workshop', () {
    testWidgets('a reply has Report; Hide is saved with it and leaves Search, '
        'Show brings it back', (tester) async {
      await seedProvider(openAi);
      await seedReply(id: 'w1', kind: SessionKind.workshop);
      await seedSecondRound(id: 'w1');
      await container.read(providersControllerProvider.future);
      const screen = WorkshopScreen(sessionId: 'w1');
      await pump(tester, screen);
      Future<bool> stored() async =>
          (await container.read(sessionRepoProvider).messagesFor('w1'))
              .singleWhere((m) => m.id == 'w1_a1')
              .hidden;

      await tester.tap(findTooltip('Report').first);
      await tester.pumpAndSettle();
      expect(find.text('Report this reply'), findsOneWidget);
      expect(
        find.textContaining('This reply was written by GPT-4.1 on OpenAI'),
        findsOneWidget,
      );
      expect(find.text('Report to OpenAI'), findsOneWidget);
      await tester.tap(find.text('Hide reply'));
      await tester.pumpAndSettle();

      expect(reply, findsNothing);
      expect(hiddenReply, findsOneWidget);
      expect(await stored(), isTrue);
      expect(await search(tester, 'zithers'), 1, reason: 'the prompt only');

      await reload(tester, screen, (_) async {});
      expect(reply, findsNothing, reason: 'the flag is stored with the reply');
      expect(hiddenReply, findsOneWidget);

      await tester.tap(find.text('Show'));
      await tester.pumpAndSettle();
      expect(reply, findsOneWidget);
      expect(await stored(), isFalse);
      expect(launched, isEmpty, reason: 'nothing is sent anywhere');
    });

    test('a hidden reply leaves the helper\'s later turns; Show puts it '
        'back', () async {
      await seedProvider(openAi);
      await seedReply(id: 'w1', kind: SessionKind.workshop, hidden: true);
      await container.read(providersControllerProvider.future);
      await container.read(agentRegistryProvider.future);
      container.listen(workshopControllerProvider, (_, _) {});
      final workshop = container.read(workshopControllerProvider.notifier);
      await workshop.open('w1');

      await workshop.send(secondPrompt);
      expect(sends(llm.turn, 'a prompt'), isTrue);
      expect(sends(llm.turn, replyText), isFalse);

      await workshop.setHidden('w1_a1', false);
      await workshop.send('once more');
      expect(sends(llm.turn, replyText), isTrue);
    });

    test('a hidden reply\'s proposal stays in Changes but leaves what the '
        'helper is told; Show puts it back', () async {
      const rule = 'Quote the zebra almanac.';
      const choices = '# User proposal choices';
      await seedProvider(openAi);
      await seedReply(
        id: 'w1',
        kind: SessionKind.workshop,
        proposal: const ProposalPart(
          id: 'w1_p1',
          summary: 'A coach.',
          document: {
            'format': 'buddy.agent/2',
            'agent': {
              'identity': {'name': 'Coach'},
              'instructions': rule,
              'settings': {'temperature': 0.37},
            },
          },
          rejectedSections: ['settings'],
        ),
      );
      await container.read(providersControllerProvider.future);
      await container.read(agentRegistryProvider.future);
      container.listen(workshopControllerProvider, (_, _) {});
      final workshop = container.read(workshopControllerProvider.notifier);
      await workshop.open('w1');

      await workshop.setHidden('w1_a1', true);
      await workshop.send(secondPrompt);
      expect(llm.turn.messages.first.role, Role.system);
      expect(sends(llm.turn, rule), isFalse, reason: 'the open proposal');
      expect(sends(llm.turn, choices), isFalse, reason: 'its rejected values');
      expect(
        container.read(workshopControllerProvider).openProposal?.id,
        'w1_p1',
        reason: 'Changes still lists it',
      );

      await workshop.setHidden('w1_a1', false);
      await workshop.send('once more');
      expect(sends(llm.turn, rule), isTrue);
      expect(sends(llm.turn, choices), isTrue);
    });

    testWidgets('REG-233.3 a hidden reply\'s failed proposal can\'t be '
        'retried until Show', (tester) async {
      const rule = 'Quote the zebra almanac.';
      const note = 'The reply with this proposal is hidden. Show it to retry.';
      await seedProvider(openAi);
      // Its target, agent a1, is gone: Changes offers Retry at once
      // (AGT-33.3; owner, 2026-11-15).
      await seedReply(
        id: 'w1',
        kind: SessionKind.workshop,
        hidden: true,
        proposal: const ProposalPart(
          id: 'w1_p1',
          summary: 'Quote the almanac.',
          document: {
            'format': 'buddy.agent/2',
            'agent': {
              'id': 'a1',
              'identity': {'name': 'Almanac'},
              'instructions': rule,
            },
          },
        ),
      );
      await container.read(providersControllerProvider.future);
      await pump(tester, const WorkshopScreen(sessionId: 'w1'));
      final redo = find.widgetWithText(TextButton, 'Retry');
      expect(find.text(note), findsOneWidget);
      expect(tester.widget<TextButton>(redo).onPressed, isNull);

      await tester.tap(find.text('Show'));
      await tester.pumpAndSettle();
      expect(find.text(note), findsNothing);
      await tester.tap(redo);
      await tester.pumpAndSettle();
      expect(sends(llm.turn, 'which no longer applies'), isTrue);
      expect(sends(llm.turn, 'Quote the almanac.'), isTrue);
      expect(
        sends(llm.turn, rule),
        isFalse,
        reason: 'Retry answers the request again, without the attempt',
      );
    });

    test('a reply hidden while the title is being prepared is not sent to '
        'name the session', () async {
      await seedProvider(openAi);
      await container.read(providersControllerProvider.future);
      await container.read(agentRegistryProvider.future);
      container.listen(workshopControllerProvider, (_, _) {});
      final workshop = container.read(workshopControllerProvider.notifier);
      workshop.start();
      final lookup = settings.titleGate = Completer<void>();
      llm.answer = replyText;
      await workshop.send('a prompt');
      await settings.titleLookup.future;

      final hiding = workshop.setHidden(
        container.read(workshopControllerProvider).messages.last.id,
        true,
      );
      lookup.complete();
      await hiding;
      await pumpEventQueue();
      expect(llm.requests.where((r) => sends(r, replyText)), isEmpty);
    });

    test('a reply hidden while its title request is out does not name the '
        'session', () async {
      await seedProvider(openAi);
      await container.read(providersControllerProvider.future);
      await container.read(agentRegistryProvider.future);
      container.listen(workshopControllerProvider, (_, _) {});
      final workshop = container.read(workshopControllerProvider.notifier);
      workshop.start();
      llm
        ..holdIf = ((r) => !r.reasoningEnabled)
        ..answer = replyText;
      await workshop.send('a prompt');
      await llm.held.future;
      await workshop.setHidden(
        container.read(workshopControllerProvider).messages.last.id,
        true,
      );
      llm.release.complete();
      await pumpEventQueue(times: 200);
      final id = container.read(workshopControllerProvider).sessionId!;
      final row = await container.read(sessionRepoProvider).sessionById(id);
      expect(row!.title, 'a prompt');
    });
  });

  group('Draw', () {
    testWidgets('Report names the image model and provider', (tester) async {
      await seedProvider(openAi);
      await seedDrawing();
      await container.read(providersControllerProvider.future);
      await openDraw(container);
      await pump(tester, const DrawScreen());

      await tester.tap(findTooltip('Report'));
      await tester.pumpAndSettle();

      expect(find.text('Report this image'), findsOneWidget);
      expect(
        find.text(
          'This image was made by GPT Image 1 on OpenAI, a provider you added. '
          "Buddy's developer, asingingbird, neither creates nor receives what models "
          'return, so reports go to the provider. Hiding removes the image from '
          'this conversation on this device.',
        ),
        findsOneWidget,
      );
      expect(find.text('Report to OpenAI'), findsOneWidget);
    });

    testWidgets('Hide hides the image, Show brings it back, across reloads', (
      tester,
    ) async {
      await seedProvider(gateway);
      await seedDrawing();
      await container.read(providersControllerProvider.future);
      await openDraw(container);
      await pump(tester, const DrawScreen());

      await tester.tap(findTooltip('Report'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          "Buddy doesn't know how Example AI takes reports; check its website.",
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Hide image'));
      await tester.pumpAndSettle();

      expect(hiddenImage, findsOneWidget);
      expect(findTooltip('Save image 1 to device'), findsNothing);
      expect(findTooltip('Retry'), findsNothing);
      expect(find.text(drawPrompt), findsOneWidget, reason: 'the prompt stays');

      await reload(tester, const DrawScreen(), openDraw);
      expect(hiddenImage, findsOneWidget);
      expect(findTooltip('Save image 1 to device'), findsNothing);

      await tester.tap(find.text('Show'));
      await tester.pumpAndSettle();
      expect(hiddenImage, findsNothing);
      expect(findTooltip('Save image 1 to device'), findsOneWidget);

      await reload(tester, const DrawScreen(), openDraw);
      expect(hiddenImage, findsNothing);
      expect(findTooltip('Save image 1 to device'), findsOneWidget);
      expect(
        await container.read(drawingsRepoProvider).forSession('d1'),
        hasLength(1),
        reason: 'hiding never deletes the picture',
      );
    });
  });

  test('report channels come from the provider host, default URL included', () {
    Uri? channel(ProviderKind kind, String baseUrl) => providerReportChannel(
      ent.Provider(
        id: 'p',
        name: 'P',
        kind: kind,
        baseUrl: baseUrl,
        keyRef: 'k',
      ),
    );
    expect(
      channel(ProviderKind.openai, ''),
      Uri.parse('https://openai.com/form/report-content/'),
    );
    expect(
      channel(ProviderKind.openAiCompatible, 'https://api.groq.com/openai/v1'),
      Uri.parse('mailto:AIsafety@groq.com'),
    );
    expect(
      channel(ProviderKind.openai, 'https://proxy.example.com/v1'),
      isNull,
      reason: 'a proxy is not the provider it forwards to',
    );
    expect(
      channel(
        ProviderKind.googleGenAI,
        'https://generativelanguage.googleapis.com',
      ),
      isNull,
      reason: 'no channel was confirmed on Google pages',
    );
  });

  /// A reply or picture whose provider, or whose model, the user removed
  /// since (REG-231): the dialog says so in a sentence of its own.
  group('removed model or provider', () {
    Future<void> openDialog(
      WidgetTester tester,
      ReportedContent content,
      String modelRef,
    ) async {
      await container.read(providersControllerProvider.future);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          Scaffold(
            body: ContentReportDialog(content: content, modelRef: modelRef),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('a reply whose provider was removed says so, with no '
        'provider left to report to', (tester) async {
      await seedProvider(openAi);
      await openDialog(tester, ReportedContent.reply, 'gone/m1');

      expect(
        find.text(
          'This reply was written by a model on a provider you have since '
          "removed. Buddy's developer, asingingbird, neither creates nor receives "
          'what models return, so reports go to the provider. Hiding removes '
          'the reply from this chat on this device.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining("doesn't know"), findsNothing);
      expect(find.textContaining('Report to'), findsNothing);
    });

    testWidgets('a picture whose model was removed names the provider still '
        'there and keeps its Report link', (tester) async {
      await seedProvider(openAi);
      await openDialog(tester, ReportedContent.image, 'p1/gone');

      expect(
        find.text(
          'This image was made by a model you have since removed from OpenAI, '
          "a provider you added. Buddy's developer, asingingbird, neither creates "
          'nor receives what models return, so reports go to the provider. '
          'Hiding removes the image from this conversation on this device.',
        ),
        findsOneWidget,
      );
      expect(find.text('Report to OpenAI'), findsOneWidget);
    });

    testWidgets('a removed model on a provider with no known channel keeps '
        'the "doesn\'t know" line', (tester) async {
      await seedProvider(gateway);
      await openDialog(tester, ReportedContent.reply, 'p1/gone');

      expect(
        find.textContaining(
          'This reply was written by a model you have since removed from '
          'Example AI, a provider you added.',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          "Buddy doesn't know how Example AI takes reports; check its website.",
        ),
        findsOneWidget,
      );
    });
  });
}
