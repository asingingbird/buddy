import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/sessions/sessions_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/semantics_stops.dart';
import 'support/tooltip_finder.dart';

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
  @override
  String get currentSessionId => 'fixture';
  final retries = <String?>[];
  final continues = <String>[];
  void show(List<ChatMessage> messages, {bool sending = false}) =>
      state = state.copyWith(messages: messages, sending: sending);
  @override
  Future<void> regenerate([String? messageId]) async {
    retries.add(messageId);
    show([
      for (final m in state.messages)
        if (m.id == messageId) m.copyWith(streaming: true) else m,
    ], sending: true);
  }

  @override
  Future<void> continueReply(String messageId) async {
    continues.add(messageId);
    await regenerate(messageId);
  }
}

class _Draw extends DrawController {
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(modelRef: 'p/m'),
    attempts: [
      DrawAttempt(
        id: 'earlier',
        request: ImageRequest(modelRef: 'p/m', prompt: 'Earlier picture'),
        candidates: [
          DrawCandidate(fileId: 'missing', mime: 'image/png', index: 0),
        ],
      ),
    ],
  );
  int retries = 0;
  void busy(bool value) => state = state.copyWith(generating: value);
  @override
  Future<void> regenerate(
    DrawAttempt attempt, {
    String extraInstruction = '',
  }) async {
    retries++;
  }

  // Retry's check before its dialog (DRAW-RETRY-OWNMODEL B) reads the
  // models; this card can always be retried.
  @override
  Future<bool> retryRefused(DrawAttempt attempt) async => false;
}

class _Llm implements LlmService {
  final turns = <StreamController<LlmStreamEvent>>[];
  final tokens = <LlmCancelToken>[];
  final titles = <LlmCancelToken>[];
  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    if (!req.reasoningEnabled) {
      titles.add(cancel!);
      return const Stream.empty();
    }
    tokens.add(cancel!);
    final stream = StreamController<LlmStreamEvent>();
    turns.add(stream);
    return stream.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

List<ChatMessage> _exchanges({bool incomplete = false}) => [
  for (var i = 1; i <= 3; i++) ...[
    ChatMessage(id: 'u$i', role: Role.user, text: 'Prompt $i'),
    ChatMessage(
      id: 'a$i',
      role: Role.assistant,
      text: List.generate(7, (n) => 'Reply $i line $n.').join('\n\n'),
      modelRef: 'p/m',
      incomplete: incomplete && i == 1,
    ),
  ],
];

void main() {
  late AppDatabase db;
  late _Chat chat;
  late _Draw draw;
  late _Llm llm;
  late ProviderContainer container;

  Future<void> setup({bool realChat = false}) async {
    db = AppDatabase(NativeDatabase.memory());
    chat = _Chat();
    draw = _Draw();
    llm = _Llm();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        if (!realChat) chatControllerProvider.overrideWith(() => chat),
        drawControllerProvider.overrideWith(() => draw),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    final providers = ProviderRepo(db);
    await providers.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'Test',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.test',
        keyRef: 'key',
      ),
    );
    await providers.upsertModel(
      const ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'test',
        displayName: 'Test model',
        caps: ent.ModelCapabilities(),
      ),
    );
    await container.read(providersControllerProvider.future);
    final controller = container.read(chatControllerProvider.notifier);
    if (realChat) controller.setModel('p/m');
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
  }

  Future<void> pump(WidgetTester tester, Widget screen) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(container, screen));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Finder action(String label) => find.byWidgetPredicate(
    (w) => w is MessageActionButton && w.label == label,
  );

  ScrollPosition position(WidgetTester tester) => tester
      .state<ScrollableState>(
        find
            .descendant(
              of: find.byType(FollowingListView<ChatMessage>),
              matching: find.byType(Scrollable),
            )
            .first,
      )
      .position;

  for (final continuing in [false, true]) {
    testWidgets(
      'CHAT-42: earlier ${continuing ? 'Continue' : 'Retry'} stays in place; last follows',
      (tester) async {
        await tester.runAsync(() => setup());
        chat.show(_exchanges(incomplete: continuing));
        await pump(tester, const ChatScreen());
        await tester.drag(
          find.byType(FollowingListView<ChatMessage>),
          const Offset(0, 2200),
        );
        await tester.pumpAndSettle();
        final before = position(tester).pixels;
        expect(before, lessThan(position(tester).maxScrollExtent - 100));
        final label = continuing ? 'Continue' : 'Retry';
        final button = tester.widget<MessageActionButton>(action(label).first);
        button.onPressed();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(position(tester).pixels, closeTo(before, 1));
        chat.show(_exchanges(incomplete: continuing));
        await tester.pumpAndSettle();
        await chat.regenerate('a3');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          position(tester).pixels,
          closeTo(position(tester).maxScrollExtent, 1),
        );
      },
    );
  }

  testWidgets(
    'XC-62 Chat: turn actions hide while busy, read actions stay, and Retry works once idle',
    (tester) async {
      await tester.runAsync(() => setup());
      final messages = [
        const ChatMessage(id: 'u', role: Role.user, text: 'Prompt'),
        const ChatMessage(
          id: 'a',
          role: Role.assistant,
          text: 'Partial reply',
          incomplete: true,
        ),
        const ChatMessage(
          id: 'overflow',
          role: Role.assistant,
          text: '',
          error: chatContextOverflowMarker,
        ),
      ];
      chat.show(messages);
      await pump(tester, const ChatScreen());
      expect(action('Retry'), findsNWidgets(2));
      expect(action('Continue'), findsOneWidget);
      final l10n = AppLocalizations.of(tester.element(find.byType(ChatScreen)));
      expect(action(l10n.chatContinueWithSummary), findsOneWidget);
      chat.show(messages, sending: true);
      await tester.pump();
      expect(action('Retry'), findsNothing);
      expect(action('Continue'), findsNothing);
      expect(action(l10n.chatContinueWithSummary), findsNothing);
      expect(action('Share'), findsOneWidget);
      expect(action('Report'), findsOneWidget);
      expect(find.byType(CopyButton), findsNWidgets(3));
      chat.show(messages);
      await tester.pumpAndSettle();
      await tester.tap(action('Retry').first);
      expect(chat.retries, ['a']);
    },
  );

  testWidgets(
    'XC-62 Draw: earlier Retry hides while busy and its dialog works once idle',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await tester.runAsync(() => setup());
        await pump(tester, const DrawScreen());
        expect(action('Retry'), findsOneWidget);
        draw.busy(true);
        await tester.pump();
        // Under pictures Retry goes, and Share and Report take its place
        // (owner, 2026-11-18, REG-303.19 A).
        expect(action('Retry'), findsNothing);
        expect(
          semanticsStops(
            tester,
          ).where((node) => spokenName(node).split('\n').contains('Retry')),
          isEmpty,
        );
        expect(action('Share'), findsOneWidget);
        expect(action('Report'), findsOneWidget);
        draw.busy(false);
        await tester.pumpAndSettle();
        await tester.tap(action('Retry'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Retry'));
        await tester.pumpAndSettle();
        expect(draw.retries, 1);
      } finally {
        semantics.dispose();
      }
    },
  );

  test(
    'CHAT-44.3: auto-read tooltip and spoken copy call them replies',
    () async {
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      final zh = await AppLocalizations.delegate.load(const Locale('zh'));
      expect(
        en.chatAutoReadOff,
        'Auto-read off — tap to read new replies aloud',
      );
      expect(zh.chatAutoReadOff, '自动朗读已关闭——点击可自动朗读新回复');
    },
  );

  testWidgets(
    'CHAT-44.3: actual auto-read tooltip and spoken button say replies',
    (tester) async {
      await tester.runAsync(() => setup());
      await pump(tester, const ChatScreen());
      const expected = 'Auto-read off — tap to read new replies aloud';
      final semantics = tester.ensureSemantics();
      try {
        await tester.pump();
        final button = findTooltip(expected);
        expect(button, findsOneWidget);
        expect(
          tester.getSemantics(button).getSemanticsData().tooltip,
          expected,
        );
        final gesture = await tester.startGesture(tester.getCenter(button));
        await tester.pump(const Duration(milliseconds: 1600));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text(expected), findsOneWidget);
        await gesture.up();
        await tester.pump(const Duration(milliseconds: 200));
      } finally {
        semantics.dispose();
      }
    },
  );

  for (final background in [false, true]) {
    testWidgets(
      'CHAT-44.2: Delete stops ${background ? 'background' : 'open'} reply before Undo closes',
      (tester) async {
        await tester.runAsync(() => setup(realChat: true));
        final ctl = container.read(chatControllerProvider.notifier);
        final id = ctl.currentSessionId;
        late Future<void> sending;
        await tester.runAsync(() async {
          sending = ctl.send('Delete this chat');
          for (var i = 0; i < 100 && llm.turns.isEmpty; i++) {
            await Future<void>.delayed(Duration.zero);
          }
          expect(llm.turns, hasLength(1));
          llm.turns.single.add(const TextDelta('Kept partial reply'));
          await Future<void>.delayed(const Duration(milliseconds: 80));
          await container.read(sessionsControllerProvider.future);
          if (background) ctl.newSession();
        });
        await pump(tester, const ChatScreen());
        await tester.tap(findTooltip('History'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.runAsync(
          () => tester.tap(findTooltip('Delete Delete this chat')),
        );
        await tester.pump();
        final stoppedOnDelete = llm.tokens.single.isCancelled;
        await tester.runAsync(() async {
          llm.turns.single.add(const TextDelta(' forbidden late tail'));
          llm.turns.single.add(const StreamDone(FinishReason.stop));
          await llm.turns.single.close();
          await sending;
        });
        final titlesAfterDelete = llm.titles.length;
        await tester.pump();
        await tester.runAsync(() => tester.tap(find.text('Undo')));
        await tester.pumpAndSettle();
        expect(stoppedOnDelete, isTrue);
        expect(titlesAfterDelete, 0);
        await tester.runAsync(() => ctl.openSession(id));
        await tester.tapAt(const Offset(389, 400));
        await tester.pumpAndSettle();
        expect(find.text('Stopped'), findsOneWidget);
        expect(action('Continue'), findsOneWidget);
        final reply = container.read(chatControllerProvider).messages.last;
        expect(reply.text, 'Kept partial reply');
        expect(reply.incomplete, isTrue);
      },
    );
  }
}
