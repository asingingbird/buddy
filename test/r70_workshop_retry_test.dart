import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/changes_pane.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// The Workshop's Retry and Undo, as Chat's reply actions (owner,
/// 2026-11-15): "the retry means 2 things, restart a stopped / cut off reply
/// (no "1/2" as the first proposal is not complete), or retry a unsatisfied
/// proposal, and show "1/2", let user switch between each, but if user
/// continues the conversation and enter another user prompt, lock the user's
/// selection, and grey the "1/2" / "2/2" switch, but do not delete other
/// proposals, just disable selection, the retry should only available at the
/// last model reply. also add a undo button that undo the last round and
/// insert this round's user prompt to the input box".

/// One helper turn's answer: its text, a proposal of a new agent named
/// [propose] (summary [propose]) made first, and whether it is cut off.
class _Answer {
  const _Answer(this.text, {this.propose, this.cutOff = false});
  final String text;
  final String? propose;
  final bool cutOff;
}

/// Answers the helper's turns from [script], in order; a title at once.
class _Llm extends Fake implements LlmService {
  final requests = <ChatTurnRequest>[];
  final script = <_Answer>[];

  /// The helper's last turn (an automatic title has no tools).
  ChatTurnRequest get turn =>
      requests.lastWhere((r) => r.extraTools.isNotEmpty);

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(req);
    if (req.extraTools.isEmpty) {
      yield const TextDelta('A title');
      yield const StreamDone(FinishReason.stop);
      return;
    }
    final a = script.isEmpty ? const _Answer('Again.') : script.removeAt(0);
    if (a.propose case final name?) {
      final tool = req.extraTools.singleWhere(
        (t) => t.name.endsWith('__document_propose'),
      );
      final result = await tool.run({
        'document': {
          'format': AgentSchema.agentFormat,
          'agent': {
            'identity': {'name': name},
            'instructions': 'Be $name.',
          },
        },
        'summary': name,
      }, const ToolContext());
      yield ToolRan(
        tool.name,
        query: '',
        ok: result.ok,
        engineId: '',
        detail: result.text,
      );
    }
    yield TextDelta(a.text);
    yield StreamDone(a.cutOff ? FinishReason.length : FinishReason.stop);
  }
}

void main() {
  late AppDatabase db;
  late _Llm llm;
  final containers = <ProviderContainer>[];

  /// A Buddy on the same database; a fresh one stands for a reopen.
  ProviderContainer buddy() {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    containers.add(c);
    return c;
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    llm = _Llm();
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
    await SessionRepo(db).upsertSession(
      const SessionRow(
        id: 'w1',
        title: 'Coach',
        defaultModelRef: 'p1/m1',
        createdAt: 1,
        updatedAt: 1,
        kind: SessionKind.workshop,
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

  /// Lets replies, their saves and the screen catch up.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(pumpEventQueue);
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Opens session w1 in a Workshop of a fresh Buddy, wide enough to show
  /// Changes beside the conversation.
  Future<ProviderContainer> open(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    final c = buddy();
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const WorkshopScreen(sessionId: 'w1'),
        locale: locale,
      ),
    );
    await settle(tester);
    await tester.pumpAndSettle();
    return c;
  }

  Finder box() => find.descendant(
    of: find.byType(ChatInputBar),
    matching: find.byType(TextField),
  );

  Future<void> send(WidgetTester tester, String text) async {
    await tester.enterText(box(), text);
    await tester.pump();
    await tester.tap(findTooltip('Send'));
    await settle(tester);
    await tester.pumpAndSettle();
  }

  Future<void> tapRetry(WidgetTester tester) async {
    await tester.tap(findTooltip('Retry'));
    await settle(tester);
    await tester.pumpAndSettle();
  }

  IconButton arrow(WidgetTester tester, IconData icon) => tester.widget(
    find.ancestor(of: find.byIcon(icon), matching: find.byType(IconButton)),
  );

  Future<List<StoredMessage>> stored(WidgetTester tester) async =>
      (await tester.runAsync(() => SessionRepo(db).messagesFor('w1')))!;

  /// The Workshop route's own provider scope, where its controller is.
  ProviderContainer screen(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(ChangesPane)));

  /// What Changes says the proposal shown is for.
  Finder why(String summary) => find.descendant(
    of: find.byType(ChangesPane),
    matching: find.text('Why: $summary'),
  );

  testWidgets('Retry and Undo are under the last reply only, and Retry asks '
      'again for the last request', (tester) async {
    llm.script.addAll(const [_Answer('First answer.'), _Answer('Second.')]);
    await open(tester);
    await send(tester, 'One');
    await send(tester, 'Two');
    expect(findTooltip('Retry'), findsOneWidget);
    expect(findTooltip('Undo'), findsOneWidget);
    expect(
      tester.getTopLeft(findTooltip('Retry')).dy,
      greaterThan(tester.getTopLeft(find.text('Second.')).dy),
    );

    llm.script.add(const _Answer('Second, again.'));
    await tapRetry(tester);
    final asked = [for (final m in llm.turn.messages.skip(1)) m.text];
    expect(asked, ['One', 'First answer.', 'Two']);
  });

  testWidgets('Retry of a cut-off reply starts it again in its place, with '
      'no 1/2', (tester) async {
    llm.script.addAll(const [_Answer('Half a co', cutOff: true)]);
    await open(tester);
    await send(tester, 'Make a coach');
    expect(find.text('Half a co'), findsOneWidget);

    llm.script.add(const _Answer('A whole coach.'));
    await tapRetry(tester);
    expect(find.text('Half a co'), findsNothing);
    expect(find.text('A whole coach.'), findsOneWidget);
    expect(find.text('1/2'), findsNothing);
    expect(find.text('2/2'), findsNothing);
    final saved = await stored(tester);
    expect(saved, hasLength(2));
    expect(saved.last.versions, hasLength(1));
    expect(saved.last.versions!.single.text, 'A whole coach.');
    expect(saved.last.incomplete, isFalse);
  });

  testWidgets('Retry of a complete reply makes version 2 (2/2); switching '
      'shows each version\'s proposal in Changes, an applied one applied', (
    tester,
  ) async {
    llm.script.add(const _Answer('Here is Almanac.', propose: 'Almanac'));
    final c = await open(tester);
    await send(tester, 'Make a coach');
    expect(why('Almanac'), findsOneWidget);

    llm.script.add(const _Answer('Here is Bookworm.', propose: 'Bookworm'));
    await tapRetry(tester);
    expect(find.text('2/2'), findsOneWidget);
    expect(find.text('Here is Bookworm.'), findsOneWidget);
    expect(find.text('Here is Almanac.'), findsNothing);
    expect(why('Bookworm'), findsOneWidget);

    await tester.tap(find.byIcon(AppIcons.navPrev));
    await settle(tester);
    await tester.pumpAndSettle();
    expect(find.text('1/2'), findsOneWidget);
    expect(find.text('Here is Almanac.'), findsOneWidget);
    expect(why('Almanac'), findsOneWidget);

    // Version 1's proposal applied stays applied in it.
    final ctl = screen(tester).read(workshopControllerProvider.notifier);
    final p = screen(tester).read(workshopControllerProvider).openProposal!;
    expect(
      await tester.runAsync(() => ctl.apply(p, ctl.sectionsOf(p).toSet())),
      isTrue,
    );
    await settle(tester);
    await tester.tap(find.byIcon(AppIcons.navNext));
    await settle(tester);
    await tester.pumpAndSettle();
    expect(why('Bookworm'), findsOneWidget);
    await tester.tap(find.byIcon(AppIcons.navPrev));
    await settle(tester);
    await tester.pumpAndSettle();
    expect(find.text('Proposal: Applied'), findsOneWidget);
    final names = c.read(agentLibraryProvider).agents.map((a) => a.name);
    expect(names, contains('Almanac'));
  });

  testWidgets('a request sent after a reply with versions greys its switcher '
      'and keeps both versions and their proposals, also after reopening', (
    tester,
  ) async {
    llm.script.addAll(const [
      _Answer('Here is Almanac.', propose: 'Almanac'),
      _Answer('Here is Bookworm.', propose: 'Bookworm'),
      _Answer('Done.'),
    ]);
    await open(tester);
    await send(tester, 'Make a coach');
    await tapRetry(tester);
    expect(arrow(tester, AppIcons.navPrev).onPressed, isNotNull);

    await send(tester, 'Thanks');
    void locked() {
      expect(find.text('2/2'), findsOneWidget);
      expect(find.text('Here is Bookworm.'), findsOneWidget);
      expect(arrow(tester, AppIcons.navPrev).onPressed, isNull);
      expect(arrow(tester, AppIcons.navNext).onPressed, isNull);
      expect(findTooltip('Retry'), findsOneWidget, reason: 'the last only');
    }

    locked();
    final reply = (await stored(tester))[1];
    expect(reply.versions!.map((v) => v.text), [
      'Here is Almanac.',
      'Here is Bookworm.',
    ]);
    // Version 1 keeps its proposal (read as the database keeps it).
    final kept = reply.versions!.first.toJson()['proposals'] as List;
    expect((kept.single as Map)['summary'], 'Almanac');
    expect(reply.selectedVersion, 1);

    await open(tester);
    locked();
    await tester.tap(find.byIcon(AppIcons.navPrev), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('Here is Bookworm.'), findsOneWidget);
  });

  testWidgets('Retry of a proposal that no longer applies tells the helper '
      'why with the request, and no request is shown or kept', (tester) async {
    final sessions = SessionRepo(db);
    await sessions.insertMessage(
      const StoredMessage(
        id: 'w1_u1',
        sessionId: 'w1',
        createdAt: 1,
        message: Message(
          role: Role.user,
          parts: [TextPart('Rename my coach to Almanac.')],
        ),
      ),
    );
    await sessions.insertMessage(
      const StoredMessage(
        id: 'w1_a1',
        sessionId: 'w1',
        createdAt: 2,
        message: Message(
          role: Role.assistant,
          parts: [
            TextPart('Here is the rename.'),
            // Agent a1 is gone.
            ProposalPart(
              id: 'w1_p1',
              summary: 'Rename the coach to Almanac.',
              document: {
                'format': 'buddy.agent/2',
                'agent': {
                  'id': 'a1',
                  'identity': {'name': 'Almanac'},
                },
              },
            ),
          ],
          modelRef: 'p1/m1',
        ),
      ),
    );
    await open(tester);
    final retry = find.descendant(
      of: find.byType(ChangesPane),
      matching: find.widgetWithText(TextButton, 'Retry'),
    );
    expect(retry, findsOneWidget);
    expect(find.text('Ask to redo it'), findsNothing);

    llm.script.add(const _Answer('A new Almanac, then.'));
    await tester.tap(retry);
    await settle(tester);
    await tester.pumpAndSettle();
    final request = llm.turn.messages.last;
    expect(request.role, Role.user);
    expect(request.text, startsWith('Rename my coach to Almanac.'));
    expect(request.text, contains('"Rename the coach to Almanac."'));
    expect(
      request.text,
      contains(
        'The target was deleted. Propose a new item or choose an existing id.',
      ),
    );
    expect(
      llm.turn.messages.where((m) => m.role == Role.user),
      hasLength(1),
      reason: 'no request of its own',
    );
    expect(find.text('2/2'), findsOneWidget);
    expect(find.textContaining('redo', findRichText: true), findsNothing);
    expect(
      find.textContaining('no longer applies', findRichText: true),
      findsNothing,
    );
    final saved = await stored(tester);
    expect(saved.map((s) => s.id), ['w1_u1', 'w1_a1']);
    expect(saved.first.message.text, 'Rename my coach to Almanac.');
  });

  testWidgets('Undo asks first: Cancel keeps the round; Undo takes it out '
      'and puts its request back in the message box, with its file', (
    tester,
  ) async {
    final sessions = SessionRepo(db);
    for (final (i, (role, part)) in [
      (Role.user, const TextPart('One')),
      (Role.assistant, const TextPart('First answer.')),
      (Role.user, const TextPart('Two')),
      (Role.assistant, const TextPart('Second.')),
    ].indexed) {
      await sessions.insertMessage(
        StoredMessage(
          id: 'm$i',
          sessionId: 'w1',
          createdAt: i + 1,
          message: Message(
            role: role,
            parts: [
              part,
              if (i == 2) const FilePart('f1', 'text/plain', 'notes.txt'),
            ],
            modelRef: role == Role.assistant ? 'p1/m1' : null,
          ),
        ),
      );
    }
    await open(tester);
    await tester.enterText(box(), 'and more');
    await tester.pump();
    await tester.tap(findTooltip('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('Undo this round?'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await settle(tester);
    await tester.pumpAndSettle();
    expect(find.text('Second.'), findsOneWidget);
    expect(tester.widget<TextField>(box()).controller!.text, 'and more');
    expect(await stored(tester), hasLength(4));

    await tester.tap(findTooltip('Undo'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Undo'));
    await settle(tester);
    await tester.pumpAndSettle();

    expect(find.text('Second.'), findsNothing);
    expect(tester.widget<TextField>(box()).controller!.text, 'Two\nand more');
    expect(
      find.descendant(
        of: find.byType(ChatInputBar),
        matching: find.text('notes.txt'),
      ),
      findsOneWidget,
    );
    // Undo moves to the reply now last.
    expect(findTooltip('Undo'), findsOneWidget);
    expect(
      tester.getTopLeft(findTooltip('Undo')).dy,
      greaterThan(tester.getTopLeft(find.text('First answer.')).dy),
    );
    expect((await stored(tester)).map((s) => s.id), ['m0', 'm1']);
  });

  // The owner (2026-11-20, UNDO-AI A2): Undo under a round that applied
  // something asks the helper to undo it, and Buddy reverts nothing; a
  // round that applied nothing keeps today's Undo.
  testWidgets('Undo of a round that applied something asks the helper and '
      'keeps the round', (tester) async {
    llm.script.addAll(const [
      _Answer('Here is Almanac.', propose: 'Almanac'),
      _Answer('Here is Bookworm.', propose: 'Bookworm'),
    ]);
    final c = await open(tester);
    await send(tester, 'Make a coach');
    await send(tester, 'Another one');
    final ctl = screen(tester).read(workshopControllerProvider.notifier);
    final p = screen(tester).read(workshopControllerProvider).openProposal!;
    expect(p.summary, 'Bookworm');
    await tester.runAsync(() => ctl.apply(p, ctl.sectionsOf(p).toSet()));
    await settle(tester);

    await tester.tap(findTooltip('Undo'));
    await settle(tester);
    await tester.pumpAndSettle();
    expect(find.text('Undo this round?'), findsNothing);
    expect(llm.turn.messages.last.text, startsWith('[App]'));
    expect(
      c.read(agentLibraryProvider).agents.map((a) => a.name),
      contains('Bookworm'),
    );
    expect(find.text('Here is Bookworm.'), findsOneWidget);
  });

  testWidgets('Undo of a round that applied nothing opens the proposal the '
      'round superseded again', (tester) async {
    llm.script.addAll(const [
      _Answer('Here is Almanac.', propose: 'Almanac'),
      _Answer('Here is Bookworm.', propose: 'Bookworm'),
    ]);
    await open(tester);
    await send(tester, 'Make a coach');
    await send(tester, 'Another one');
    await tester.tap(findTooltip('Undo'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Undo'));
    await settle(tester);
    await tester.pumpAndSettle();
    expect(why('Almanac'), findsOneWidget);
    expect(tester.widget<TextField>(box()).controller!.text, 'Another one');
  });

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets('AGT-33.3 the Conversation\'s line for a proposal whose agent '
        'was deleted gives the red line\'s reason, not "Ready to apply", in '
        '${locale.languageCode}', (tester) async {
      final l10n = lookupAppLocalizations(locale);
      await SessionRepo(db).insertMessage(
        const StoredMessage(
          id: 'w1_a1',
          sessionId: 'w1',
          createdAt: 2,
          message: Message(
            role: Role.assistant,
            parts: [
              TextPart('Here is the rename.'),
              ProposalPart(
                id: 'w1_p1',
                summary: 'Rename the coach to Almanac.',
                document: {
                  'format': 'buddy.agent/2',
                  'agent': {
                    'id': 'a1',
                    'identity': {'name': 'Almanac'},
                  },
                },
              ),
            ],
            modelRef: 'p1/m1',
          ),
        ),
      );
      await open(tester, locale: locale);
      expect(
        find.text(l10n.workshopProposalState(l10n.workshopTargetDeleted)),
        findsOneWidget,
      );
      expect(
        find.text(l10n.workshopProposalState(l10n.workshopStateOpen)),
        findsNothing,
      );
    });
  }
}
