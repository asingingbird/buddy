import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/search/search.dart' show Citation;
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/workshop/attached_session_chip.dart';
import 'package:buddy/features/agents/workshop/chat_evidence.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_drawer.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/sessions/sessions_controller.dart';
import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_page.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// Owner request 28 (2026-11-16): the Workshop's + panel attaches part or
/// all of any saved chat or Draw session, in place of the agent-only
/// "Attach a chat": a sheet of the user's chats and Draw sessions, newest
/// first and searchable as History lists them, then the share screen's turn
/// list with every turn checked, then the chosen turns attached as the
/// attached chat is (design §7.3, REG-259, UNC-326).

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

Drawing _drawing(
  String id,
  int at, {
  String prompt = 'a cat',
  String? parentId,
  Map<String, dynamic> request = const {'n': 2, 'aspectRatio': '1:1'},
}) => Drawing(
  id: id,
  sessionId: 'd1',
  sessionTitle: 'Cats',
  prompt: prompt,
  modelRef: 'p1/m1',
  attachmentId: 'img-$id',
  createdAt: at,
  request: request,
  parentId: parentId,
);

void main() {
  group('the attached text', () {
    test('a Draw session: each prompt, then the pictures, model and '
        'settings; a hidden card its prompt only', () {
      final text = drawEvidenceTranscript([
        (
          prompt: ' a cat ',
          model: 'Image One',
          modelRemoved: false,
          request: const {
            'aspectRatio': '16:9',
            'quality': 'high',
            'n': 2,
            'referenceIds': ['r1'],
            'maskId': 'm',
          },
          pictures: 2,
          notes: const ['Here it is', ''],
          hidden: false,
        ),
        (
          prompt: 'a dog',
          model: 'Image One',
          modelRemoved: false,
          request: const {'quality': 'auto'},
          pictures: 1,
          notes: const [],
          hidden: true,
        ),
      ]);
      expect(
        text,
        'User: a cat\n\n'
        'Draw: 2 pictures by Image One (aspect ratio 16:9, quality high, '
        '2 asked for, 1 reference picture, an edit mask). '
        'The model said: Here it is\n\n'
        'User: a dog',
      );
    });

    test('the line it starts with names what it is and the turns chosen', () {
      expect(
        attachedSessionHeading(
          draw: false,
          title: 'Trip',
          agent: 'Tutor',
          chosen: 1,
          total: 3,
        ),
        'A chat titled "Trip" with the agent "Tutor": 1 of its 3 turns.',
      );
      expect(
        attachedSessionHeading(draw: true, title: 'Cats', chosen: 2, total: 2),
        'A Draw session titled "Cats": all 2 turns.',
      );
    });

    test("the chip's words: kept as parts and said in the app's language; "
        'an untitled one by its kind; a time saved before reads as one', () {
      final zh = lookupAppLocalizations(const Locale('zh'));
      AttachedLabel read(AttachedLabel l) => AttachedLabel.decode(l.encoded);
      final chat = read(const AttachedLabel.chat('Trip', 2));
      expect(chat.name(_l10n), 'Trip');
      expect(chat.detail(_l10n), '2 turns');
      expect(chat.spoken(_l10n), 'Trip, Chat · 2 turns');
      expect(chat.spoken(zh), 'Trip，聊天 · 2 轮对话');
      final draw = read(const AttachedLabel.draw('', 1));
      expect(draw.draw, isTrue);
      expect(draw.name(_l10n), 'Draw');
      expect(draw.name(zh), '画图');
      // Named by its kind, it doesn't repeat it (AGT-44 line 6 A). Its
      // prompts are counted as 轮 (owner, 2026-11-18, REG-276.17 A).
      expect(draw.subtitle(zh), '1 轮');
      expect(draw.spoken(_l10n), 'Draw, 1 turn');
      expect(read(const AttachedLabel.chat('', 3)).name(zh), '聊天');
      final time = read(const AttachedLabel.time('9:00'));
      expect(time.name(zh), '9:00 的对话');
      expect(time.detail(zh), isNull);
      expect(
        AttachedLabel.decode('Nov 1 9:00').name(_l10n),
        'Chat from Nov 1 9:00',
      );
    });

    test('the preview reads the attached text back as its turns, without '
        'the line it starts with', () {
      expect(
        attachedTurns(
          'A chat titled "T": all 2 turns.\n\nUser: hi\n\nAgent: one\n\n'
          'two\n\nUser: a cat\n\nDraw: 1 picture by M (1 asked for).',
        ),
        [
          (role: AttachedTurnRole.user, text: 'hi'),
          (role: AttachedTurnRole.agent, text: 'one\n\ntwo'),
          (role: AttachedTurnRole.user, text: 'a cat'),
          (role: AttachedTurnRole.draw, text: '1 picture by M (1 asked for).'),
        ],
      );
    });

    test("a Draw session's cards as Draw opens them: a retry folded into "
        'the card it retried, cards oldest first', () {
      final cards = drawSessionCards([
        _drawing('30-c.0', 30, parentId: '10-a'),
        _drawing('20-b.0', 20),
        _drawing('10-a.1', 10),
        _drawing('10-a.0', 10),
      ]);
      expect([for (final c in cards) c.id], ['10-a', '20-b']);
      expect(
        [
          for (final v in cards.first.versions) [for (final d in v) d.id],
        ],
        [
          ['10-a.0', '10-a.1'],
          ['30-c.0'],
        ],
      );
    });
  });

  group('Attach a session (a chat or Draw session)', () {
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
      await repo.upsertModel(
        const ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'gpt-4.1',
          displayName: 'GPT-4.1',
          caps: ent.ModelCapabilities(tools: true),
        ),
      );
      await c.read(providersControllerProvider.future);
      await c
          .read(agentsProvider.notifier)
          .save(
            const Agent(id: 'a1', name: 'Tutor', surface: AgentSurface.chat),
          );
      c.read(chatControllerProvider.notifier).setModel('p1/m1');
    });

    tearDown(() async {
      c.dispose();
      await db.close();
    });

    /// Saves chat [id] last used at [updatedAt]: a prompt, a reply the user
    /// hid, a prompt and a shown reply, so two turns; [cites] gives that
    /// reply (1 or 2) a web source.
    Future<void> seedChat(
      String id, {
      required String title,
      required int updatedAt,
      String? agentId,
      int? cites,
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
      for (final (role, text, hidden, turn) in [
        (Role.user, '$id first prompt', false, 1),
        (Role.assistant, '$id first reply', cites == null, 1),
        (Role.user, '$id second prompt', false, 2),
        (Role.assistant, '$id shown reply', false, 2),
      ]) {
        await sessions.insertMessage(
          StoredMessage(
            id: '$id-${at++}',
            sessionId: id,
            createdAt: at,
            hidden: hidden,
            citations: role == Role.assistant && cites == turn
                ? {1: const Citation(title: 'Docs', url: 'https://x.org')}
                : const {},
            message: Message(role: role, parts: [TextPart(text)]),
          ),
        );
      }
    }

    Future<void> seedDraw() async {
      final drawings = c.read(drawingsRepoProvider);
      for (final d in [
        _drawing('20-a.0', 20),
        _drawing('20-a.1', 20),
        _drawing('21-b.0', 21, prompt: 'a dog'),
        _drawing(
          '22-c.0',
          22,
          prompt: 'a dog again',
          parentId: '21-b',
          request: const {'n': 1, 'responseText': 'Woof'},
        ),
      ]) {
        await drawings.insert(d);
      }
    }

    Future<void> pump(
      WidgetTester tester,
      Widget screen, {
      Locale locale = const Locale('en'),
    }) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(l10nProviderHost(c, screen, locale: locale));
      await settle(tester);
    }

    final tile = findTooltip(_l10n.workshopAttachSession);

    Future<void> tap(WidgetTester tester, Finder finder) async {
      await tester.tap(finder);
      await settle(tester);
    }

    Future<void> openSheet(WidgetTester tester) async {
      await tap(tester, findTooltip(_l10n.chatAddAttachment));
      await tap(tester, tile);
    }

    Future<void> send(WidgetTester tester, String text) async {
      await tester.enterText(find.byType(TextField).last, text);
      await tester.pump();
      await tap(tester, findTooltip('Send'));
    }

    Future<void> search(WidgetTester tester, String text) async {
      await tester.enterText(find.byType(TextField).hitTestable().last, text);
      await settle(tester);
    }

    final attach = find.widgetWithText(FilledButton, _l10n.workshopAttachTurns);
    final drawTab = find.widgetWithText(Tab, _l10n.workshopAttachTabDraw);

    /// The attached session's chip, by its tooltip (its whole title, kind
    /// and turns).
    Finder chip(String name, int turns, {bool draw = false}) => findTooltip(
      _l10n.workshopAttachedSpoken(
        name,
        '${draw ? _l10n.navDraw : _l10n.navChat} · ${_l10n.shareTurnCount(turns)}',
      ),
    );

    testWidgets('a new agent too: two tabs, chats and Draw sessions, each '
        'newest first with its own search', (tester) async {
      await tester.runAsync(() async {
        await seedChat('old', title: 'Old chat', updatedAt: 10);
        await seedChat('else', title: 'Else', agentId: 'a1', updatedAt: 30);
        await seedChat('none', title: '', updatedAt: 5);
        await seedDraw();
      });
      await pump(tester, const WorkshopScreen());
      await tap(tester, findTooltip(_l10n.chatAddAttachment));
      expect(tile, findsOneWidget);
      expect(tester.getSize(tile).height, greaterThanOrEqualTo(48));
      expect(
        find.bySemanticsLabel(_l10n.workshopAttachSession),
        findsOneWidget,
      );
      expect(find.text('Attach a chat…'), findsNothing);
      await tap(tester, tile);

      expect(find.text(_l10n.workshopAttachSessionTitle), findsOneWidget);
      expect(
        find.widgetWithText(Tab, _l10n.workshopAttachTabChats),
        findsOneWidget,
      );
      // The tab on show's rows.
      List<String?> titles() => [
        for (final t in tester.widgetList<ListTile>(
          find.byType(ListTile).hitTestable(),
        ))
          (t.title! as Text).data,
      ];
      // An untitled chat as its chip names it (AGT-44 line 5).
      expect(titles(), ['Else', 'Old chat', _l10n.navChat]);
      // A chat by its title or words.
      await search(tester, 'else');
      expect(titles(), ['Else']);

      await tap(tester, drawTab);
      expect(titles(), ['Cats']);
      expect(find.textContaining(_l10n.drawHistoryImageCount(4)), findsOne);
      expect(
        tester.getSize(find.widgetWithText(ListTile, 'Cats')).height,
        greaterThanOrEqualTo(48),
      );
      // A Draw session by its prompts, in its own search.
      await search(tester, 'dog again');
      expect(titles(), ['Cats']);
      await search(tester, 'zzz');
      expect(find.text(_l10n.historyNoMatches), findsOneWidget);
    });

    testWidgets('nothing saved: a short line in each tab', (tester) async {
      await pump(tester, const WorkshopScreen());
      await openSheet(tester);
      expect(find.text(_l10n.workshopAttachChatsEmpty), findsOneWidget);
      await tap(tester, drawTab);
      expect(find.text(_l10n.workshopAttachDrawEmpty), findsOneWidget);
    });

    testWidgets('part of a chat: every turn starts checked, the ones left '
        'checked are attached, and the request saves them', (tester) async {
      await tester.runAsync(
        () => seedChat('old', title: 'Old chat', agentId: 'a1', updatedAt: 10),
      );
      await pump(tester, WorkshopScreen.forAgent(targetId: 'a1'));
      await openSheet(tester);
      await tap(tester, find.text('Old chat'));

      expect(find.text(_l10n.shareSelectedCount(2)), findsOneWidget);
      expect(find.text(_l10n.shareTurnCount(2)), findsOneWidget);
      expect(find.textContaining(_l10n.sharePictureCount(0)), findsNothing);
      await tap(tester, find.text('old first prompt'));
      expect(find.text(_l10n.shareSelectedCount(1)), findsOneWidget);
      await tap(tester, attach);

      // A document's chip among the box's attachments; no "Using:" line.
      final attached = chip('Old chat', 1);
      expect(
        find.descendant(of: find.byType(ChatInputBar), matching: attached),
        findsOneWidget,
      );
      expect(find.textContaining('Using:'), findsNothing);
      expect(findTooltip(_l10n.removeNamed('Old chat')), findsOneWidget);
      // A tap shows the attached turns, read-only.
      await tap(tester, attached);
      expect(find.text('old second prompt'), findsOneWidget);
      expect(find.text('old shown reply'), findsOneWidget);
      expect(find.text('old first prompt'), findsNothing);
      expect(
        find.text('${_l10n.navChat} · ${_l10n.shareTurnCount(1)}'),
        findsOneWidget,
      );
      await tester.tapAt(const Offset(10, 10));
      await settle(tester);

      await send(tester, 'fix it');
      expect(
        _sends(
          llm.turn,
          'A chat titled "Old chat" with the agent "Tutor": 1 of its 2 '
          'turns.\n\nUser: old second prompt\n\nAgent: old shown reply',
        ),
        isTrue,
      );
      expect(_sends(llm.turn, 'old first prompt'), isFalse);
      expect(_sends(llm.turn, 'old first reply'), isFalse);
      // The sent request carries the same chip, and it previews too.
      expect(attached, findsOneWidget);
      await tap(tester, attached);
      expect(find.text('old shown reply'), findsWidgets);
      await tester.tapAt(const Offset(10, 10));
      await settle(tester);

      // Saved with the session: reopened, the request still names it and
      // the next turn sends it again.
      final saved = await tester.runAsync(
        () =>
            c.read(sessionRepoProvider).allSessions(kind: SessionKind.workshop),
      );
      final id = saved!.single.id;
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
      await pump(tester, WorkshopScreen(sessionId: id));
      expect(attached, findsOneWidget);
      await send(tester, 'and more');
      expect(_sends(llm.turn, 'User: old second prompt'), isTrue);
    });

    testWidgets('a Draw session: its cards as Draw shows them, sent as '
        'prompts, pictures, model and settings', (tester) async {
      await tester.runAsync(seedDraw);
      await pump(tester, const WorkshopScreen());
      await openSheet(tester);
      await tap(tester, drawTab);
      await tap(tester, find.text('Cats'));
      // The retry is the dog card's newest version, as Draw opens it.
      expect(find.text('a cat'), findsOneWidget);
      expect(find.text('a dog again'), findsOneWidget);
      expect(find.text('a dog'), findsNothing);
      await tap(tester, attach);
      expect(chip('Cats', 2, draw: true), findsOneWidget);
      await send(tester, 'make a Draw agent like this');
      expect(
        _sends(
          llm.turn,
          'A Draw session titled "Cats": all 2 turns.\n\n'
          'User: a cat\n\n'
          'Draw: 2 pictures by GPT-4.1 (aspect ratio 1:1, 2 asked for).\n\n'
          'User: a dog again\n\n'
          'Draw: 1 picture by GPT-4.1 (1 asked for). The model said: Woof',
        ),
        isTrue,
      );
      expect(llm.turn.startsUntrusted, isFalse);
    });

    testWidgets('detaching drops it from the next message', (tester) async {
      await tester.runAsync(
        () => seedChat('old', title: 'Old chat', updatedAt: 10),
      );
      await pump(tester, const WorkshopScreen());
      await openSheet(tester);
      await tap(tester, find.text('Old chat'));
      await tap(tester, attach);
      await tap(tester, findTooltip(_l10n.removeNamed('Old chat')));
      expect(chip('Old chat', 2), findsNothing);
      await send(tester, 'fix it');
      expect(_sends(llm.turn, 'old second prompt'), isFalse);
    });

    testWidgets('all of a chat: every turn sent but the reply the user hid, '
        'and its name follows the app language', (tester) async {
      await tester.runAsync(
        () => seedChat('old', title: 'Old chat', updatedAt: 10),
      );
      await pump(tester, const WorkshopScreen());
      await openSheet(tester);
      await tap(tester, find.text('Old chat'));
      await tap(tester, attach);
      await send(tester, 'fix it');
      expect(
        _sends(
          llm.turn,
          'User: old first prompt\n\nUser: old second prompt\n\n'
          'Agent: old shown reply',
        ),
        isTrue,
      );
      expect(_sends(llm.turn, 'old first reply'), isFalse, reason: 'hidden');

      // Saved as its parts: reopened in Chinese, the chip is Chinese.
      final saved = await tester.runAsync(
        () =>
            c.read(sessionRepoProvider).allSessions(kind: SessionKind.workshop),
      );
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
      await pump(
        tester,
        WorkshopScreen(sessionId: saved!.single.id),
        locale: const Locale('zh'),
      );
      expect(findTooltip('Old chat，聊天 · 2 轮对话'), findsOneWidget);
    });

    testWidgets("DATA-62 a summary's chat goes with its heading, and the "
        'title Buddy gave it, in English; its preview shows the heading as '
        'the chat does', (tester) async {
      // Written in a Chinese app: its heading and title are Chinese.
      const heading = '上一段对话的摘要';
      const summary = 'The user likes tea.';
      await tester.runAsync(() async {
        final sessions = c.read(sessionRepoProvider);
        await sessions.upsertSession(
          const SessionRow(
            id: 'sum',
            title: heading,
            defaultModelRef: 'p1/m1',
            createdAt: 10,
            updatedAt: 10,
          ),
        );
        await sessions.insertMessage(
          const StoredMessage(
            id: 'sum-1',
            sessionId: 'sum',
            createdAt: 10,
            message: Message(
              role: Role.assistant,
              parts: [TextPart('$heading\n\n$summary')],
            ),
          ),
        );
      });
      await pump(tester, const WorkshopScreen());
      await openSheet(tester);
      await tap(tester, find.widgetWithText(ListTile, heading));
      await tap(tester, attach);
      await send(tester, 'fix it');
      expect(
        _sends(
          llm.turn,
          'A chat titled "${_l10n.chatSummarySeed}": its only turn.\n\n'
          'Agent: ${_l10n.chatSummarySeed}\n\n$summary',
        ),
        isTrue,
      );
      expect(_sends(llm.turn, heading), isFalse);

      // Reopened in Chinese, the preview shows the heading as Chat does.
      final saved = await tester.runAsync(
        () =>
            c.read(sessionRepoProvider).allSessions(kind: SessionKind.workshop),
      );
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
      await pump(
        tester,
        WorkshopScreen(sessionId: saved!.single.id),
        locale: const Locale('zh'),
      );
      await tap(tester, find.byType(AttachedSessionChip).first);
      final reply = find.byWidgetPredicate(
        (w) => w is AppMarkdown && w.data.contains(summary),
      );
      expect(tester.widget<AppMarkdown>(reply).data, '$heading\n\n$summary');
    });

    // AGT-56 line 1: what the helper reads is English whatever the app's
    // language (DATA-59 line 11 A); the preview stays in the app's.
    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('AGT-56 an untitled Draw session by a removed model, '
          'attached in a ${locale.languageCode} app, is sent in English and '
          "previewed in the app's language", (tester) async {
        final l10n = lookupAppLocalizations(locale);
        await tester.runAsync(
          () => c
              .read(drawingsRepoProvider)
              .insert(
                const Drawing(
                  id: '20-a.0',
                  sessionId: 'd1',
                  sessionTitle: '',
                  prompt: '',
                  // A model since removed from Providers & models.
                  modelRef: 'gone/old-image-model',
                  attachmentId: 'img-1',
                  createdAt: 20,
                  request: {'n': 1},
                ),
              ),
        );
        await pump(tester, const WorkshopScreen(), locale: locale);
        await tap(tester, findTooltip(l10n.chatAddAttachment));
        await tap(tester, findTooltip(l10n.workshopAttachSession));
        await tap(tester, find.widgetWithText(Tab, l10n.workshopAttachTabDraw));
        await tap(tester, find.byType(ListTile).hitTestable().first);
        await tap(
          tester,
          find.widgetWithText(FilledButton, l10n.workshopAttachTurns),
        );
        await tester.enterText(find.byType(TextField).last, 'fix it');
        await tester.pump();
        await tap(tester, findTooltip(l10n.actionSend));
        expect(
          _sends(
            llm.turn,
            'A Draw session titled "Untitled": its only turn.\n\n'
            'Draw: 1 picture by Removed model (1 asked for).',
          ),
          isTrue,
        );
        expect(
          _sends(llm.turn, l10n.commonUntitled),
          locale.languageCode == 'en',
        );

        // The sent request's chip previews the line in the app's language.
        await tap(tester, find.byType(AttachedSessionChip).first);
        expect(
          find.textContaining(
            l10n.workshopAttachedDrawBy(
              l10n.workshopAttachedDrawPictures(1),
              l10n.removedModel,
            ),
          ),
          findsOneWidget,
        );
      });
    }

    testWidgets('an untitled chat is called by its kind in the app language, '
        'attached in English and reopened in Chinese', (tester) async {
      await tester.runAsync(() => seedChat('none', title: '', updatedAt: 10));
      await pump(tester, const WorkshopScreen());
      await openSheet(tester);
      await tap(tester, find.widgetWithText(ListTile, _l10n.navChat));
      await tap(tester, attach);
      // Already named by its kind, its tooltip gives the turns alone
      // (AGT-44 line 6 A).
      expect(
        findTooltip(_l10n.workshopAttachedSpoken(_l10n.navChat, '2 turns')),
        findsOneWidget,
      );
      await send(tester, 'fix it');
      final saved = await tester.runAsync(
        () =>
            c.read(sessionRepoProvider).allSessions(kind: SessionKind.workshop),
      );
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
      await pump(
        tester,
        WorkshopScreen(sessionId: saved!.single.id),
        locale: const Locale('zh'),
      );
      expect(findTooltip('聊天，2 轮对话'), findsOneWidget);
    });

    testWidgets('a 60-character title is cut in the chip, no wider than '
        'the box, its turns whole', (tester) async {
      const long =
          'Planning a relaxed three-day autumn trip to Kyoto and Nara!!';
      await tester.runAsync(() => seedChat('l', title: long, updatedAt: 10));
      await pump(tester, const WorkshopScreen());
      await openSheet(tester);
      await tap(tester, find.text(long));
      await tap(tester, attach);
      final attached = chip(long, 2);
      expect(attached, findsOneWidget);
      final title = tester.renderObject<RenderParagraph>(
        find.descendant(of: attached, matching: find.text(long)),
      );
      expect(title.didExceedMaxLines, isTrue, reason: 'cut with …');
      expect(
        tester.getSize(find.text(' · ${_l10n.shareTurnCount(2)}')).width,
        greaterThan(0),
      );
      // As wide as the box allows, as a file's chip (owner, 2026-11-18,
      // REG-276.14 A; it stopped at a 200 px label before).
      expect(
        tester.getRect(find.byType(InputChip)).right,
        lessThanOrEqualTo(
          tester
              .getRect(
                find.ancestor(of: attached, matching: find.byType(Wrap)).first,
              )
              .right,
        ),
      );
    });

    testWidgets('a chat or Draw session deleted with Undo still offered is '
        'left out, and back once undone', (tester) async {
      await tester.runAsync(() async {
        await seedChat('old', title: 'Old chat', updatedAt: 10);
        await seedDraw();
      });
      c.read(chatPendingDeletionIdsProvider.notifier).add('old');
      c.read(drawPendingDeletionIdsProvider.notifier).add('d1');
      await pump(tester, const WorkshopScreen());
      await openSheet(tester);
      expect(find.text(_l10n.workshopAttachChatsEmpty), findsOneWidget);
      await tap(tester, drawTab);
      expect(find.text(_l10n.workshopAttachDrawEmpty), findsOneWidget);
      c.read(chatPendingDeletionIdsProvider.notifier).remove('old');
      c.read(drawPendingDeletionIdsProvider.notifier).remove('d1');
      await settle(tester);
      expect(find.widgetWithText(ListTile, 'Cats'), findsOneWidget);
      await tap(tester, find.widgetWithText(Tab, _l10n.workshopAttachTabChats));
      expect(find.widgetWithText(ListTile, 'Old chat'), findsOneWidget);
    });

    testWidgets('a phone on its side with the keyboard up: the title and '
        'tabs fold, the results start right under the compact search '
        '(XC-50.9)', (tester) async {
      const landscape = Size(640, 360);
      const keyboard = 235.0;
      await tester.runAsync(() async {
        await seedChat('old', title: 'Old chat', updatedAt: 10);
        await seedChat('else', title: 'Else', updatedAt: 20);
      });
      await pump(tester, const WorkshopScreen());
      tester.view.physicalSize = landscape;
      await settle(tester);
      await openSheet(tester);
      final field = find.byType(TextField).hitTestable().last;
      await tester.tap(field);
      await tester.pump();
      tester.view.viewInsets = const FakeViewPadding(bottom: keyboard);
      addTearDown(tester.view.resetViewInsets);
      await settle(tester);
      expect(tester.takeException(), isNull, reason: 'no overflow');
      expect(find.byType(TabBar), findsNothing, reason: 'the tabs fold');
      expect(find.text(_l10n.workshopAttachSessionTitle), findsNothing);
      final keyboardTop = landscape.height - keyboard;
      final fieldRect = tester.getRect(field);
      final first = tester.getRect(find.widgetWithText(ListTile, 'Else'));
      expect(first.top, moreOrLessEquals(fieldRect.bottom, epsilon: 0.5));
      expect(first.top, lessThan(keyboardTop), reason: 'it shows');
      expect(
        tester
            .widget<EditableText>(
              find.descendant(of: field, matching: find.byType(EditableText)),
            )
            .focusNode
            .hasFocus,
        isTrue,
        reason: 'the field keeps the keyboard',
      );
      await tester.enterText(field, 'old');
      await settle(tester);
      expect(find.widgetWithText(ListTile, 'Else'), findsNothing);
      expect(find.widgetWithText(ListTile, 'Old chat'), findsOneWidget);
      tester.view.resetViewInsets();
      await settle(tester);
      expect(find.byType(TabBar), findsOneWidget, reason: 'tabs return');
    });

    testWidgets('going back from the turns attaches nothing', (tester) async {
      await tester.runAsync(
        () => seedChat('old', title: 'Old chat', updatedAt: 10),
      );
      await pump(tester, const WorkshopScreen());
      await openSheet(tester);
      await tap(tester, find.text('Old chat'));
      await tester.pageBack();
      await settle(tester);
      // No attached session's chip, of either turn count, and no Remove for
      // one: the box holds nothing from the chat.
      expect(chip('Old chat', 2), findsNothing);
      expect(chip('Old chat', 1), findsNothing);
      expect(findTooltip(_l10n.removeNamed('Old chat')), findsNothing);
    });

    for (final (cites, unchecked, untrusted) in const [
      (2, 'web second prompt', false),
      (1, 'web first prompt', true),
    ]) {
      testWidgets('outside content: a web source in turn $cites, turn '
          '${unchecked.contains('first') ? 1 : 2} left out, starts '
          '${untrusted ? '' : 'not '}untrusted', (tester) async {
        await tester.runAsync(
          () => seedChat('web', title: 'Web', updatedAt: 10, cites: cites),
        );
        await pump(tester, const WorkshopScreen());
        await openSheet(tester);
        await tap(tester, find.text('Web'));
        await tap(tester, find.text(unchecked));
        await tap(tester, attach);
        await send(tester, 'fix it');
        // A later reply can repeat what an earlier one found, so every
        // reply up to the last chosen one counts; a later one doesn't.
        expect(llm.turn.startsUntrusted, untrusted);
      });
    }
  });

  // With the fonts a phone draws: the test font's 1 em glyphs cut exactly
  // at the box, hiding a gap a real font leaves.
  group('with real fonts', () {
    setUpAll(loadRealFonts);
    testWidgets("a screen reader hears the chip's whole title, kind, turns "
        "and what a tap does, on the chip's own button", (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        ProviderScope(
          child: l10nHost(
            Center(
              child: AttachedSessionChip(
                label: const AttachedLabel.chat('Trip', 3).encoded,
                transcript: 'User: hi',
                onDeleted: () {},
              ),
            ),
            scaffold: true,
          ),
        ),
      );
      expect(
        tester.getSemantics(find.text('Trip')),
        isSemantics(
          label: 'Trip, Chat · 3 turns',
          hint: _l10n.workshopAttachedPreviewHint,
          isButton: true,
          hasTapAction: true,
        ),
      );
      handle.dispose();
    });

    for (final (locale, title) in const [
      (Locale('zh'), '规划一次轻松的京都和奈良秋季三日游，包括住宿、交通、美食和每天的行程安排，以及雨天的备选方案和预算明细哦'),
      (
        Locale('en'),
        'Planning a relaxed three-day autumn trip to Kyoto and Nara!!',
      ),
      (Locale('en'), 'Trip'),
    ]) {
      testWidgets('the chip\'s title ends right before "· N turns", cut or not '
          '($locale, ${title.length} characters)', (tester) async {
        final l10n = lookupAppLocalizations(locale);
        // A phone's width: the chip is as wide as the room it has (owner,
        // 2026-11-18, REG-276.14 A), so the long titles are cut there.
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          ProviderScope(
            child: l10nHost(
              Center(
                child: AttachedSessionChip(
                  label: AttachedLabel.chat(title, 3).encoded,
                  transcript: '',
                  onDeleted: () {},
                ),
              ),
              locale: locale,
              scaffold: true,
            ),
          ),
        );
        final name = tester.getRect(find.text(title));
        final detail = tester.getRect(
          find.text(' · ${l10n.shareTurnCount(3)}'),
        );
        expect(detail.left - name.right, lessThan(1));
        // What the title draws, "…" included, laid out as the chip lays it
        // out, in the room left beside "· N turns": its box is no wider, so
        // no gap opens before "· N turns" (the detail's own leading space is
        // the chip's spacing).
        final paragraph = tester.renderObject<RenderParagraph>(
          find.text(title),
        );
        expect(paragraph.didExceedMaxLines, title != 'Trip');
        final drawn = TextPainter(
          text: paragraph.text,
          maxLines: 1,
          ellipsis: '…',
          textDirection: TextDirection.ltr,
          textScaler: paragraph.textScaler,
          textWidthBasis: TextWidthBasis.longestLine,
        )..layout(maxWidth: paragraph.constraints.maxWidth);
        expect(paragraph.size.width - drawn.width, lessThan(1));
        drawn.dispose();
        // As wide as the room it has, and no wider (owner, 2026-11-18,
        // REG-276.14 A, in place of round 75's 200 px label).
        final chip = tester.getRect(find.byType(InputChip));
        expect(chip.left, greaterThanOrEqualTo(0));
        expect(chip.right, lessThanOrEqualTo(390));
      });
    }
  });

  testWidgets("the share screen's turn list, borrowed to pick: every turn "
      'checked and its button returns the checked ones', (tester) async {
    List<ShareTurn>? picked;
    await tester.pumpWidget(
      ProviderScope(
        child: l10nHost(
          Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                picked = await pickTurns(
                  context,
                  turns: const [
                    ShareTurn(messageIds: {'1'}, prompt: 'one'),
                    ShareTurn(messageIds: {'2'}, prompt: 'two'),
                  ],
                  pick: (label: 'Take', icon: Icons.check),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text(_l10n.shareSelectedCount(2)), findsOneWidget);
    await tester.tap(find.text('two'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Take'));
    await tester.pumpAndSettle();
    expect([for (final t in picked!) t.prompt], ['one']);
  });
}

/// Lets what the database loads land (it completes in real time) before the
/// frames settle, as r67's settle does.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(pumpEventQueue);
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}
