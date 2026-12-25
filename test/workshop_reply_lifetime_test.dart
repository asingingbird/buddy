import 'dart:async';
import 'dart:convert';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_session_removals.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// A Workshop reply belongs to its session, not to the screen it was sent
/// from (owner, 2026-11-08, AGT-31.5): closing the Workshop or starting a new
/// session leaves the reply, its tool calls and its proposal running and saved
/// to the session, and reopening the session shows it finished or arriving.
void main() {
  late AppDatabase db;
  late ProviderContainer c;
  late _HeldLlm llm;
  late _HeldSessions sessions;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    llm = _HeldLlm();
    sessions = _HeldSessions(db);
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        sessionRepoProvider.overrideWithValue(sessions),
      ],
    );
    final repo = c.read(providerRepoProvider);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'P',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.com',
        keyRef: 'k',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'm1',
        displayName: 'M1',
        caps: ent.ModelCapabilities(tools: true),
      ),
    );
    await c.read(providersControllerProvider.future);
    await c.read(agentRegistryProvider.future);
    c.read(notificationServiceProvider);
  });

  tearDown(() async {
    for (final turn in llm.turns) {
      if (!turn.events.isClosed) await turn.events.close();
    }
    await pumpEventQueue();
    c.dispose();
    await db.close();
    ActivityRegistry.instance.reset();
  });

  WorkshopController ctl() => c.read(workshopControllerProvider.notifier);
  WorkshopState st() => c.read(workshopControllerProvider);

  /// A Workshop screen: its own controller, disposed when it closes.
  ProviderSubscription<WorkshopState> openScreen() =>
      c.listen(workshopControllerProvider, (_, _) {});

  Future<void> closeScreen(ProviderSubscription<WorkshopState> screen) async {
    screen.close();
    await pumpEventQueue();
  }

  Future<List<StoredMessage>> stored(String session) =>
      c.read(sessionRepoProvider).messagesFor(session);

  Map<String, Object?> newAgent(String name) => {
    'document': {
      'format': 'buddy.agent/2',
      'agent': {
        'identity': {'name': name},
      },
    },
    'summary': name,
  };

  test('a reply goes on after the Workshop closes and is saved to its '
      'session', () async {
    final screen = openScreen();
    ctl().start();
    final sending = ctl().send('Make an interview coach');
    await pumpEventQueue();
    final turn = llm.turns.single;
    turn.say('Sure. ');
    await pumpEventQueue();
    final session = st().sessionId!;

    await closeScreen(screen);
    expect(turn.cancel.isCancelled, isFalse);
    turn.say('Here is your coach.');
    await turn.end();
    await sending;

    final saved = await stored(session);
    expect(saved.map((m) => m.message.role), [Role.user, Role.assistant]);
    expect(saved.last.message.text, 'Sure. Here is your coach.');
    openScreen();
    await ctl().open(session);
    expect(st().messages.last.text, 'Sure. Here is your coach.');
    expect(st().messages.last.streaming, isFalse);
    expect(st().sending, isFalse);
  });

  test('a session reopened while its reply arrives shows it arriving, and '
      'Stop there stops it', () async {
    final screen = openScreen();
    ctl().start();
    final sending = ctl().send('Make an interview coach');
    await pumpEventQueue();
    final turn = llm.turns.single;
    turn.say('Sure. ');
    await pumpEventQueue();
    final session = st().sessionId!;
    await closeScreen(screen);

    openScreen();
    await ctl().open(session);
    expect(st().sending, isTrue);
    expect(st().messages.map((m) => m.role), [Role.user, Role.assistant]);
    expect(st().messages.last.streaming, isTrue);
    expect(st().messages.last.text, 'Sure. ');
    turn.say('I will read it first.');
    await pumpEventQueue();
    expect(st().messages.last.text, 'Sure. I will read it first.');

    ctl().stop();
    expect(turn.cancel.isCancelled, isTrue);
    expect(st().sending, isFalse);
    turn.say(' Late words.');
    await turn.end();
    await sending;
    expect(st().messages.last.text, 'Sure. I will read it first.');
    expect(
      (await stored(session)).last.message.text,
      'Sure. I will read it first.',
    );
  });

  test('New session leaves the reply running in the session it was sent '
      'in', () async {
    openScreen();
    ctl().start();
    final sending = ctl().send('Make an interview coach');
    await pumpEventQueue();
    final turn = llm.turns.single;
    turn.say('Half');
    await pumpEventQueue();
    final session = st().sessionId!;

    ctl().start();
    expect(turn.cancel.isCancelled, isFalse);
    expect(st().sessionId, isNull);
    turn.say(' and the rest.');
    await turn.end();
    await sending;
    expect(st().messages, isEmpty, reason: 'the new session stays empty');
    expect(st().sending, isFalse);
    expect((await stored(session)).last.message.text, 'Half and the rest.');
  });

  test('tool reads and a proposal made after the Workshop closed are filed in '
      'its session', () async {
    await c
        .read(agentLoaderProvider)
        .saveAgent(
          const Agent(id: 'coach', name: 'Coach', surface: AgentSurface.chat),
        );
    await c.read(agentRegistryProvider.notifier).refresh();
    final screen = openScreen();
    ctl().start();
    final first = ctl().send('Draft a coach');
    await pumpEventQueue();
    expect(
      (await llm.turns.single.call('document_propose', newAgent('Draft'))).ok,
      isTrue,
    );
    await llm.turns.single.end();
    await first;
    final session = st().sessionId!;
    expect(st().openProposal!.summary, 'Draft');

    final second = ctl().send('Improve my Coach instead');
    await pumpEventQueue();
    final turn = llm.turns.last;
    await closeScreen(screen);

    final read = await turn.call('agent_get', {'id': 'coach'});
    expect(read.ok, isTrue);
    final version = (jsonDecode(read.text) as Map)['version'];
    final proposed = await turn.call('document_propose', {
      'document': {
        'format': 'buddy.agent/2',
        'agent': {
          'id': 'coach',
          'identity': {'name': 'Coach'},
          'instructions': 'Ask one follow-up question after each answer.',
        },
      },
      'summary': 'Follow-ups',
      'baseVersion': version,
    });
    expect(proposed.ok, isTrue);
    turn.say('Proposed.');
    await turn.end();
    await second;

    final proposals = {
      for (final m in await stored(session))
        for (final p in m.message.parts.whereType<ProposalPart>())
          p.summary: p.state,
    };
    // The draft creates an agent and Follow-ups edits Coach, two items, so
    // the draft stays open beside it (owner, 2026-11-24, REG-307 A); Changes
    // shows Follow-ups, the latest, first.
    expect(proposals, {
      'Draft': ProposalState.open,
      'Follow-ups': ProposalState.open,
    });
    final row = await c.read(sessionRepoProvider).sessionById(session);
    expect(WorkshopTarget.decode(row!.target)?.id, 'coach');

    openScreen();
    await ctl().open(session);
    expect(st().openProposal!.summary, 'Follow-ups');
    expect(st().target?.id, 'coach');
    expect(st().messages.last.text, 'Proposed.');
  });

  // REG-307 A (owner, 2026-11-24): a proposal filed while its session is
  // being opened again supersedes only earlier ones for its own item, as
  // the filing in the stored session will; the draft, another item, stays
  // open beside it.
  test('a session opened again while a proposal for another item is being '
      'filed keeps the earlier one open', () async {
    await c
        .read(agentLoaderProvider)
        .saveAgent(
          const Agent(id: 'coach', name: 'Coach', surface: AgentSurface.chat),
        );
    await c.read(agentRegistryProvider.notifier).refresh();
    final screen = openScreen();
    ctl().start();
    final first = ctl().send('Draft a coach');
    await pumpEventQueue();
    expect(
      (await llm.turns.single.call('document_propose', newAgent('Draft'))).ok,
      isTrue,
    );
    await llm.turns.single.end();
    await first;
    final session = st().sessionId!;

    final second = ctl().send('Improve my Coach too');
    await pumpEventQueue();
    final turn = llm.turns.last;
    await closeScreen(screen);
    final read = await turn.call('agent_get', {'id': 'coach'});
    final version = (jsonDecode(read.text) as Map)['version'];

    // The session's reads held: the screen opening it waits in its read
    // of the messages while the proposal is filed, and the filing in the
    // stored session waits too, so the screen meets it still being filed.
    openScreen();
    sessions.hold = true;
    final opening = ctl().open(session);
    while (sessions.waiting.isEmpty) {
      await pumpEventQueue();
    }
    final proposed = await turn.call('document_propose', {
      'document': {
        'format': 'buddy.agent/2',
        'agent': {
          'id': 'coach',
          'identity': {'name': 'Coach'},
          'instructions': 'Ask one follow-up question after each answer.',
        },
      },
      'summary': 'Follow-ups',
      'baseVersion': version,
    });
    expect(proposed.ok, isTrue);
    while (sessions.waiting.length < 2) {
      await pumpEventQueue();
    }
    sessions.hold = false;
    sessions.waiting.removeAt(0).complete();
    await opening;
    Map<String, ProposalState> shown() => {
      for (final m in st().messages)
        for (final p in m.proposals) p.summary: p.state,
    };
    expect(shown(), {
      'Draft': ProposalState.open,
      'Follow-ups': ProposalState.open,
    });
    sessions.waiting.removeAt(0).complete();
    await pumpEventQueue();
    turn.say('Proposed.');
    await turn.end();
    await second;
    expect(shown(), {
      'Draft': ProposalState.open,
      'Follow-ups': ProposalState.open,
    });
  });

  test('an Apply on the reopened session while its reply still arrives is '
      'kept when the reply finishes', () async {
    final screen = openScreen();
    ctl().start();
    final sending = ctl().send('Make a coach');
    await pumpEventQueue();
    final turn = llm.turns.single;
    await turn.call('document_propose', newAgent('Coach'));
    await pumpEventQueue();
    final session = st().sessionId!;
    await closeScreen(screen);

    openScreen();
    await ctl().open(session);
    expect(st().sending, isTrue, reason: 'the reply is still arriving');
    final proposal = st().openProposal!;
    expect(
      await ctl().apply(proposal, ctl().sectionsOf(proposal).toSet()),
      isTrue,
    );
    turn.say('Done.');
    await turn.end();
    await sending;

    final reopened = openScreen();
    await ctl().open(session);
    expect(st().messages.last.text, 'Done.');
    expect(st().openProposal, isNull, reason: 'it cannot be applied twice');
    expect(st().messages.last.proposals.single.state, ProposalState.applied);
    expect(
      c.read(agentLibraryProvider).agents.where((a) => a.name == 'Coach'),
      hasLength(1),
    );
    reopened.close();
  });

  test('the reply holds back a backup after the Workshop closes until it and '
      'the session title finish', () async {
    final screen = openScreen();
    ctl().start();
    final sending = ctl().send('Make an interview coach');
    await pumpEventQueue();
    final turn = llm.turns.single;
    final session = st().sessionId!;
    await closeScreen(screen);

    expect(ActivityRegistry.instance.running, contains(Activity.workshop));
    llm.titleHold = Completer<void>();
    turn.say('Here is your coach.');
    await turn.end();
    await sending;
    await pumpEventQueue();
    expect(llm.titles, hasLength(1));
    expect(
      ActivityRegistry.instance.running,
      contains(Activity.workshop),
      reason: 'the title is still being made',
    );
    llm.titleHold!.complete();
    await pumpEventQueue();
    expect(
      ActivityRegistry.instance.running,
      isNot(contains(Activity.workshop)),
    );
    final row = await c.read(sessionRepoProvider).sessionById(session);
    expect(row!.title, 'Interview coach');
  });

  for (final undo in [false, true]) {
    test('deleting the session stops a reply left running, and nothing is '
        'written into it afterwards (${undo ? 'Undo' : 'deleted'})', () async {
      final screen = openScreen();
      ctl().start();
      final sending = ctl().send('Make an interview coach');
      await pumpEventQueue();
      final turn = llm.turns.single;
      turn.say('Sure. ');
      await pumpEventQueue();
      final session = st().sessionId!;
      await closeScreen(screen);
      expect(turn.cancel.isCancelled, isFalse);

      await c.read(workshopSessionRemovalsProvider.notifier).remove(session);
      expect(turn.cancel.isCancelled, isTrue);
      expect(
        (await turn.call('document_propose', newAgent('Late'))).ok,
        isFalse,
      );
      turn.say('Late words.');
      await turn.end();
      await sending;
      await pumpEventQueue();
      expect(
        ActivityRegistry.instance.running,
        isNot(contains(Activity.workshop)),
      );

      final toast = c.read(notificationServiceProvider.notifier).pendingToast!;
      if (undo) toast.action!.onPressed();
      toast.complete(
        undo ? ToastDismissReason.action : ToastDismissReason.dismissed,
      );
      await pumpEventQueue(times: 50);
      final sessions = c.read(sessionRepoProvider);
      if (!undo) {
        expect(await sessions.sessionById(session), isNull);
        expect(await stored(session), isEmpty);
        return;
      }
      // Undo brings back what had arrived, as Stop keeps it; the reply does
      // not resume.
      expect((await stored(session)).last.message.text, 'Sure. ');
      openScreen();
      await ctl().open(session);
      expect(st().sending, isFalse);
      expect(st().messages.last.text, 'Sure. ');
      expect(st().openProposal, isNull);
    });
  }
}

/// A helper model whose turns answer only as the test says: each turn is an
/// open stream in [turns]. A session title is answered at once, unless
/// [titleHold] holds it.
class _HeldLlm implements LlmService {
  final turns = <_Turn>[];
  final titles = <LlmCancelToken?>[];
  Completer<void>? titleHold;

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    if (req.messages.last.text == 'Title:') {
      titles.add(cancel);
      return _title();
    }
    final turn = _Turn(req, cancel!);
    turns.add(turn);
    return turn.events.stream;
  }

  Stream<LlmStreamEvent> _title() async* {
    if (titleHold != null) await titleHold!.future;
    yield const TextDelta('Interview coach');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Turn {
  _Turn(this.request, this.cancel);
  final ChatTurnRequest request;
  final LlmCancelToken cancel;
  final events = StreamController<LlmStreamEvent>();

  void say(String text) => events.add(TextDelta(text));

  /// Runs the helper tool [name] as the tool loop does, and reports it.
  Future<ToolResult> call(String name, Map<String, Object?> args) async {
    final tool = request.extraTools.singleWhere(
      (t) => t.name == 'workshop__$name',
    );
    // Round-tripped through JSON, as a real model's arguments are.
    final input = jsonDecode(jsonEncode(args)) as Map<String, dynamic>;
    final out = await tool.run(input, const ToolContext());
    if (!events.isClosed) {
      events.add(
        ToolRan(
          tool.name,
          query: out.summary,
          ok: out.ok,
          engineId: '',
          detail: out.text,
          input: input,
        ),
      );
    }
    return out;
  }

  Future<void> end() async {
    events.add(const StreamDone(FinishReason.stop));
    await events.close();
  }
}

/// The session store, whose reads of a session's messages wait while [hold]
/// is on, each until the test completes its entry in [waiting].
class _HeldSessions extends SessionRepo {
  _HeldSessions(super.db);

  bool hold = false;
  final waiting = <Completer<void>>[];

  @override
  Future<List<StoredMessage>> messagesFor(String sessionId) async {
    if (hold) {
      final wait = Completer<void>();
      waiting.add(wait);
      await wait.future;
    }
    return super.messagesFor(sessionId);
  }
}
