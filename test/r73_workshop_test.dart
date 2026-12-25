import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/agents/workshop/workshop_session_removals.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// Round 73: the fifteenth review's Workshop lines (REG-267 lines 20-22).

/// One helper turn's answer: its text, and a proposal of a new agent named
/// [propose] (summary [propose]) made first.
class _Answer {
  const _Answer(this.text, {this.propose});
  final String text;
  final String? propose;
}

/// Answers the helper's turns from [script], in order; a title at once.
class _Llm extends Fake implements LlmService {
  final script = <_Answer>[];

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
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
    yield const StreamDone(FinishReason.stop);
  }
}

/// Attachments written under a temporary app directory.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

/// Reads session [id]'s messages only once [gate] completes (null: at once).
class _GatedSessions extends SessionRepo {
  _GatedSessions(super.db, this.id, this.gate);
  final String id;
  Completer<void>? gate;

  @override
  Future<List<StoredMessage>> messagesFor(String sessionId) async {
    if (sessionId == id && gate != null) await gate!.future;
    return super.messagesFor(sessionId);
  }
}

/// Saves an agent only once [gate] completes: an Apply still saving.
class _GatedLoader extends AgentLoader {
  _GatedLoader(super.repo, this.gate);
  final Completer<void> gate;

  @override
  Future<Agent> applyAgentDocument(
    Map<String, Object?> doc, {
    required RevisionSource source,
    String? targetId,
    String? modelRef,
    bool keepModelRef = true,
    String note = '',
    CheckMode mode = CheckMode.workshop,
    Map<String, SkillConflictChoice> conflicts = const {},
    AgentOrigin origin = AgentOrigin.user,
    String? promptPrefix,
  }) async {
    await gate.future;
    return super.applyAgentDocument(
      doc,
      source: source,
      targetId: targetId,
      modelRef: modelRef,
      keepModelRef: keepModelRef,
      note: note,
      mode: mode,
      conflicts: conflicts,
      origin: origin,
      promptPrefix: promptPrefix,
    );
  }
}

void main() {
  late AppDatabase db;
  late _Llm llm;
  late Directory root;
  final containers = <ProviderContainer>[];

  ProviderContainer buddy({
    Completer<void>? applyGate,
    SessionRepo Function()? sessions,
  }) {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        if (applyGate != null)
          agentLoaderProvider.overrideWith(
            (ref) => _GatedLoader(ref.watch(agentRepoProvider), applyGate),
          ),
        if (sessions != null)
          sessionRepoProvider.overrideWith((ref) => sessions()),
      ],
    );
    containers.add(c);
    return c;
  }

  setUp(() async {
    root = Directory.systemTemp.createTempSync('r73-workshop');
    PathProviderPlatform.instance = _FakePathProvider(root.path);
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
    root.deleteSync(recursive: true);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(pumpEventQueue);
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Opens session w1 (with [saved] false, a new session) in a Workshop of
  /// [c] (a fresh Buddy by default), in a [size] window under a 24 px status
  /// bar.
  Future<ProviderContainer> open(
    WidgetTester tester, {
    ProviderContainer? c,
    bool inTab = false,
    bool saved = true,
    Size size = const Size(1200, 1600),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    c ??= buddy();
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        WorkshopScreen(sessionId: saved ? 'w1' : null, inTab: inTab),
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

  Future<List<StoredMessage>> stored(WidgetTester tester) async =>
      (await tester.runAsync(() => SessionRepo(db).messagesFor('w1')))!;

  ProviderContainer screen(WidgetTester tester) => ProviderScope.containerOf(
    tester.element(find.byType(ChatInputBar, skipOffstage: false)),
  );

  WorkshopController ctl(WidgetTester tester) =>
      screen(tester).read(workshopControllerProvider.notifier);

  WorkshopState st(WidgetTester tester) =>
      screen(tester).read(workshopControllerProvider);

  /// Each version's proposals of the last reply, `summary=state`.
  List<List<String>> versionStates(WorkshopMessage m) => [
    for (final v in m.allVersions)
      [for (final p in v.proposals) '${p.summary}=${p.state.name}'],
  ];

  /// The same, as the session keeps them.
  Future<List<List<String>>> storedStates(WidgetTester tester, int i) async {
    final s = (await stored(tester))[i];
    return [
      for (final (n, v) in s.versions!.indexed)
        [
          for (final p
              in n == s.selectedVersion
                  ? s.message.parts.whereType<ProposalPart>()
                  : v.proposals)
            '${p.summary}=${p.state.name}',
        ],
    ];
  }

  Future<int> agentsNamed(ProviderContainer c, String name) async =>
      c.read(agentLibraryProvider).agents.where((a) => a.name == name).length;

  group('REG-267 line 20: an Apply still saving when the version changes', () {
    testWidgets('switching the version marks it Applied in the version it '
        'was in, shown and saved, and no second Apply is offered', (
      tester,
    ) async {
      llm.script.addAll(const [
        _Answer('Here is Almanac.', propose: 'Almanac'),
        _Answer('Here is Bookworm.', propose: 'Bookworm'),
      ]);
      final c = await open(tester);
      await send(tester, 'Make a coach');
      await tapRetry(tester);
      final id = st(tester).lastReply!.id;
      ctl(tester).selectVersion(id, 0);
      // Its save lands before Apply waits behind it in a real zone.
      await settle(tester);
      final p = st(tester).openProposal!;
      expect(p.summary, 'Almanac');

      await tester.runAsync(() async {
        final applying = ctl(
          tester,
        ).apply(p, ctl(tester).sectionsOf(p).toSet());
        // While the agent is still being saved.
        ctl(tester).selectVersion(id, 1);
        expect(await applying, isTrue);
      });
      await settle(tester);

      expect(versionStates(st(tester).lastReply!), [
        ['Almanac=applied'],
        ['Bookworm=open'],
      ]);
      expect(await storedStates(tester, 1), [
        ['Almanac=applied'],
        ['Bookworm=open'],
      ]);
      ctl(tester).selectVersion(id, 0);
      await settle(tester);
      expect(st(tester).openProposal, isNull);
      expect(await agentsNamed(c, 'Almanac'), 1);

      // Reopened, as the session keeps it.
      await open(tester);
      expect(versionStates(st(tester).lastReply!), [
        ['Almanac=applied'],
        ['Bookworm=open'],
      ]);
    });

    testWidgets('Retry marks it Applied in the version it was in', (
      tester,
    ) async {
      llm.script.add(const _Answer('Here is Almanac.', propose: 'Almanac'));
      final c = await open(tester);
      await send(tester, 'Make a coach');
      final p = st(tester).openProposal!;

      await tester.runAsync(() async {
        final applying = ctl(
          tester,
        ).apply(p, ctl(tester).sectionsOf(p).toSet());
        final retried = ctl(tester).retry();
        expect(await applying, isTrue);
        await retried;
      });
      await settle(tester);

      expect(versionStates(st(tester).lastReply!), [
        ['Almanac=applied'],
        <String>[],
      ]);
      expect(await storedStates(tester, 1), [
        ['Almanac=applied'],
        <String>[],
      ]);
      ctl(tester).selectVersion(st(tester).lastReply!.id, 0);
      await settle(tester);
      expect(st(tester).openProposal, isNull);
      expect(await agentsNamed(c, 'Almanac'), 1);
    });

    testWidgets('switching the version and closing the Workshop before the '
        'save ends still records it Applied in its version', (tester) async {
      llm.script.addAll(const [
        _Answer('Here is Almanac.', propose: 'Almanac'),
        _Answer('Here is Bookworm.', propose: 'Bookworm'),
      ]);
      final gate = Completer<void>();
      final c = buddy(applyGate: gate);
      await open(tester, c: c);
      await send(tester, 'Make a coach');
      await tapRetry(tester);
      final id = st(tester).lastReply!.id;
      ctl(tester).selectVersion(id, 0);
      await settle(tester);
      final p = st(tester).openProposal!;
      final applying = ctl(tester).apply(p, ctl(tester).sectionsOf(p).toSet());
      ctl(tester).selectVersion(id, 1);
      // Only the replies' markApplied is left to record it.
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
      await tester.runAsync(() async {
        gate.complete();
        expect(await applying, isTrue);
      });
      await settle(tester);
      expect(await storedStates(tester, 1), [
        ['Almanac=applied'],
        ['Bookworm=open'],
      ]);
      await open(tester, c: c);
      ctl(tester).selectVersion(id, 0);
      await settle(tester);
      expect(st(tester).openProposal, isNull);
      expect(await agentsNamed(c, 'Almanac'), 1);
    });
  });

  testWidgets('REG-267 line 21: a proposal superseded only by a version not '
      'shown is open again, and superseded again when that version shows', (
    tester,
  ) async {
    llm.script.addAll(const [
      _Answer('Here is Almanac.', propose: 'Almanac'),
      _Answer('Here is Bookworm.', propose: 'Bookworm'),
      _Answer('Nothing new this time.'),
    ]);
    await open(tester);
    await send(tester, 'Make a coach');
    await send(tester, 'Another one');
    expect(st(tester).openProposal!.summary, 'Bookworm');

    await tapRetry(tester);
    final id = st(tester).lastReply!.id;
    expect(st(tester).lastReply!.selectedVersion, 1);
    expect(st(tester).openProposal?.summary, 'Almanac');
    expect(versionStates(st(tester).messages[1]), [
      ['Almanac=open'],
    ]);
    expect(await storedStates(tester, 1), [
      ['Almanac=open'],
    ]);

    ctl(tester).selectVersion(id, 0);
    await settle(tester);
    expect(st(tester).openProposal?.summary, 'Bookworm');
    expect(versionStates(st(tester).messages[1]), [
      ['Almanac=superseded'],
    ]);
    expect(await storedStates(tester, 1), [
      ['Almanac=superseded'],
    ]);

    ctl(tester).selectVersion(id, 1);
    await settle(tester);
    expect(st(tester).openProposal?.summary, 'Almanac');
    await open(tester);
    expect(st(tester).openProposal?.summary, 'Almanac');
  });

  group('REG-267 line 22: what Undo gives back stays with the draft', () {
    late String fileId;

    Future<void> seed(WidgetTester tester, ProviderContainer c) async {
      await tester.runAsync(() async {
        final store = c.read(attachmentStoreProvider);
        fileId = await store.save(
          bytes: Uint8List.fromList([1, 2, 3]),
          mime: 'text/plain',
        );
        // Pinned by the request it was sent with.
        await store.incRef(fileId);
        final sessions = SessionRepo(db);
        for (final (i, (role, parts)) in [
          (Role.user, const [TextPart('One')]),
          (Role.assistant, const [TextPart('First answer.')]),
          (
            Role.user,
            [
              const TextPart('\u0000buddy-attached-chat\nUser: hi'),
              const TextPart('\u0000\u0002Nov 1 9:00'),
              const TextPart('Two'),
              FilePart(fileId, 'text/plain', 'notes.txt'),
            ],
          ),
          (Role.assistant, const [TextPart('Second.')]),
        ].indexed) {
          await sessions.insertMessage(
            StoredMessage(
              id: 'm$i',
              sessionId: 'w1',
              createdAt: i + 1,
              message: Message(
                role: role,
                parts: parts,
                modelRef: role == Role.assistant ? 'p1/m1' : null,
              ),
            ),
          );
        }
      });
    }

    Future<void> undo(WidgetTester tester) async {
      await tester.tap(findTooltip('Undo'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Undo'));
      await settle(tester);
      await tester.pumpAndSettle();
    }

    Finder chip(String text) => find.descendant(
      of: find.byType(ChatInputBar),
      matching: find.text(text),
    );

    Future<bool> fileKept(WidgetTester tester, ProviderContainer c) async =>
        (await tester.runAsync(
          () => c.read(attachmentStoreProvider).metadata(fileId),
        )) !=
        null;

    testWidgets('closing the Workshop after Undo keeps the files and the '
        'chat with the text, and reopening the session shows them again', (
      tester,
    ) async {
      final c = buddy();
      await seed(tester, c);
      await open(tester, c: c, inTab: true);
      await undo(tester);
      expect(chip('notes.txt'), findsOneWidget);
      expect(find.text('Chat from Nov 1 9:00'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await settle(tester);
      expect(await fileKept(tester, c), isTrue);

      await open(tester, c: c, inTab: true);
      expect(tester.widget<TextField>(box()).controller!.text, 'Two');
      expect(chip('notes.txt'), findsOneWidget);
      expect(find.text('Chat from Nov 1 9:00'), findsOneWidget);
    });

    testWidgets('deleting the session afterwards removes the files kept with '
        'its draft', (tester) async {
      final c = buddy();
      await seed(tester, c);
      await open(tester, c: c, inTab: true);
      await undo(tester);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
      expect(await fileKept(tester, c), isTrue);

      await tester.runAsync(
        () => c.read(workshopSessionRemovalsProvider.notifier).remove('w1'),
      );
      final toast = c.read(notificationServiceProvider.notifier).pendingToast!;
      toast.complete(ToastDismissReason.dismissed);
      await settle(tester);
      expect(await fileKept(tester, c), isFalse);
    });

    testWidgets('New session in place leaves them with the session, not in '
        "the new one's box", (tester) async {
      final c = buddy();
      await seed(tester, c);
      await open(tester, c: c, inTab: true);
      await undo(tester);
      expect(chip('notes.txt'), findsOneWidget);
      await tester.tap(findTooltip('New session'));
      await settle(tester);
      await tester.pumpAndSettle();
      expect(chip('notes.txt'), findsNothing);
      // Closing the new, unsaved session discards only its own files.
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
      expect(await fileKept(tester, c), isTrue);
      await open(tester, c: c, inTab: true);
      expect(tester.widget<TextField>(box()).controller!.text, 'Two');
      expect(chip('notes.txt'), findsOneWidget);
      expect(find.text('Chat from Nov 1 9:00'), findsOneWidget);
    });

    testWidgets('closing the Workshop while a History pick still loads keeps '
        'them with the session', (tester) async {
      final gate = Completer<void>();
      final sessions = _GatedSessions(db, 'w2', gate);
      final c = buddy(sessions: () => sessions);
      await seed(tester, c);
      await tester.runAsync(
        () => SessionRepo(db).upsertSession(
          const SessionRow(
            id: 'w2',
            title: 'Second one',
            defaultModelRef: 'p1/m1',
            createdAt: 2,
            updatedAt: 2,
            kind: SessionKind.workshop,
          ),
        ),
      );
      await open(tester, c: c, inTab: true);
      await undo(tester);
      await tester.tap(findTooltip('History'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Second one').last);
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
      await tester.runAsync(() async => gate.complete());
      await settle(tester);
      expect(await fileKept(tester, c), isTrue);
      sessions.gate = null;
      await open(tester, c: c, inTab: true);
      expect(tester.widget<TextField>(box()).controller!.text, 'Two');
      expect(chip('notes.txt'), findsOneWidget);
    });

    testWidgets('deleting the session shown, with them in its box, then '
        'closing the Workshop discards them', (tester) async {
      final c = buddy();
      await seed(tester, c);
      await open(tester, c: c, inTab: true);
      await undo(tester);
      await tester.runAsync(
        () => c.read(workshopSessionRemovalsProvider.notifier).remove('w1'),
      );
      final toast = c.read(notificationServiceProvider.notifier).pendingToast!;
      toast.complete(ToastDismissReason.dismissed);
      await settle(tester);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
      expect(await fileKept(tester, c), isFalse);
    });
  });

  group('UNC-333: a saved session with no messages opens at its box', () {
    const short = Size(844, 390);

    /// Too short for the tabs row, three lines and the box, so a new
    /// session's page scrolls as one and opens at its top. 844×390 was
    /// until the layer rule took the 8 px under the tabs row away
    /// (2026-11-24).
    const tooShort = Size(844, 370);

    /// Whether all of [finder] is built and shows in the window.
    bool onScreen(WidgetTester tester, Finder finder) {
      if (finder.evaluate().isEmpty) return false;
      final r = tester.getRect(finder.first);
      final window =
          tester.view.physicalSize.height / tester.view.devicePixelRatio;
      return r.top >= 0 && r.bottom <= window + 0.5;
    }

    final sendButton = findTooltip('Send', skipOffstage: false);
    final bar = find.byType(ChatInputBar, skipOffstage: false);

    testWidgets('after Undo of its only round the box, with the request back '
        'in it, and Send show at 844x390', (tester) async {
      await tester.runAsync(() async {
        final sessions = SessionRepo(db);
        await sessions.insertMessage(
          const StoredMessage(
            id: 'u1',
            sessionId: 'w1',
            createdAt: 1,
            message: Message(
              role: Role.user,
              parts: [TextPart('Make a coach')],
            ),
          ),
        );
        await sessions.insertMessage(
          const StoredMessage(
            id: 'a1',
            sessionId: 'w1',
            createdAt: 2,
            message: Message(
              role: Role.assistant,
              parts: [TextPart('Done.')],
              modelRef: 'p1/m1',
            ),
          ),
        );
      });
      await open(tester, size: short);
      await tester.tap(findTooltip('Undo'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Undo'));
      await settle(tester);
      await tester.pumpAndSettle();
      expect(st(tester).messages, isEmpty);
      expect(tester.widget<TextField>(box()).controller!.text, 'Make a coach');
      expect(onScreen(tester, bar), isTrue);
      expect(onScreen(tester, sendButton), isTrue);
    });

    testWidgets('reopened, it opens at the box', (tester) async {
      await open(tester, size: short);
      expect(st(tester).sessionId, 'w1');
      expect(st(tester).messages, isEmpty);
      expect(onScreen(tester, bar), isTrue);
      expect(onScreen(tester, sendButton), isTrue);
    });

    // Its top: the Conversation/Changes row whole below the top bar, which
    // holds the options bar now, as Chat's (owner, 2026-11-16).
    testWidgets('a new session still opens at its top, the tabs row whole '
        'below the top bar', (tester) async {
      await open(tester, size: tooShort, saved: false);
      final row = tester.getRect(find.byType(SegmentedButton<bool>));
      expect(
        row.top,
        greaterThanOrEqualTo(tester.getRect(find.byType(AppBar)).bottom),
      );
      expect(onScreen(tester, bar), isFalse);
    });

    testWidgets('New session from it opens at its top again', (tester) async {
      await open(tester, size: tooShort, inTab: true);
      expect(onScreen(tester, bar), isTrue);
      await tester.tap(findTooltip('New session'));
      await settle(tester);
      await tester.pumpAndSettle();
      final row = tester.getRect(find.byType(SegmentedButton<bool>));
      expect(
        row.top,
        greaterThanOrEqualTo(tester.getRect(find.byType(AppBar)).bottom),
      );
      expect(onScreen(tester, bar), isFalse);
    });
  });
}
