import 'dart:convert';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/agents/workshop/workshop_session_removals.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';

/// Round 78: the seventeenth review's Workshop lines (AGT-46, AGT-47 line 5,
/// REG-284 line 1, XC-61 lines 8 and 9).

/// One helper turn: an optional [document] proposed first (with
/// [summary]), then [text].
class _Answer {
  const _Answer(this.text, {this.document, this.summary = ''});
  final String text;
  final Map<String, Object?>? document;
  final String summary;
}

/// Answers the helper's turns from [script], in order; each session title at
/// once, numbered.
class _Llm extends Fake implements LlmService {
  final script = <_Answer>[];
  var titles = 0;

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    if (req.extraTools.isEmpty) {
      yield TextDelta('Title ${++titles}');
      yield const StreamDone(FinishReason.stop);
      return;
    }
    final a = script.isEmpty ? const _Answer('Again.') : script.removeAt(0);
    if (a.document case final doc?) {
      // An edit reads the agent first, as the helper must.
      final id = (doc['agent'] as Map?)?['id'];
      String? version;
      if (id != null) {
        final read = req.extraTools.singleWhere(
          (t) => t.name.endsWith('__agent_get'),
        );
        final got = await read.run({'id': id}, const ToolContext());
        version = (jsonDecode(got.text) as Map)['version'] as String;
      }
      final tool = req.extraTools.singleWhere(
        (t) => t.name.endsWith('__document_propose'),
      );
      final result = await tool.run({
        'document': doc,
        'summary': a.summary,
        'baseVersion': ?version,
      }, const ToolContext());
      expect(result.ok, isTrue, reason: result.text);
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
  final containers = <ProviderContainer>[];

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
    ActivityRegistry.instance.reset();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(pumpEventQueue);
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Opens session w1 in the Workshop of a fresh Buddy.
  Future<void> open(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('workshop-shot'),
        child: l10nProviderHost(
          buddy(),
          const WorkshopScreen(sessionId: 'w1'),
          locale: locale,
          theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
        ),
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

  /// Deletes session w1 from History, as its ⋮ → Delete session does.
  Future<NotificationToast> delete(WidgetTester tester) async {
    final c = screen(tester);
    await tester.runAsync(
      () => c.read(workshopSessionRemovalsProvider.notifier).remove('w1'),
    );
    final toast = c.read(notificationServiceProvider.notifier).pendingToast!;
    await settle(tester);
    return toast;
  }

  Future<void> pressUndo(WidgetTester tester, NotificationToast toast) async {
    toast.action!.onPressed();
    toast.complete(ToastDismissReason.action);
    await settle(tester);
    await tester.pumpAndSettle();
  }

  Future<SessionRow?> row(WidgetTester tester, String id) =>
      tester.runAsync<SessionRow?>(() => SessionRepo(db).sessionById(id));

  // R79's tests of Buddy's own revert and its changed-since warning
  // (REG-279) went with the owner's UNDO-AI A2 (2026-11-20): Undo under an
  // applied round asks the helper instead (test/r87_workshop_test.dart).
  group('AGT-46: deleting the shown session leaves a usable session', () {
    testWidgets('the new session in its place keeps the model, and Send '
        'sends and finishes', (tester) async {
      // The session is on a second model that takes tools: not the one a
      // new session would start on.
      await tester.runAsync(() async {
        await ProviderRepo(db).upsertModel(
          const ent.Model(
            id: 'm2',
            providerId: 'p1',
            apiName: 'm2',
            displayName: 'M2',
            caps: ent.ModelCapabilities(tools: true),
          ),
        );
        await SessionRepo(db).updateDefaultModel('w1', 'p1/m2');
      });
      await open(tester);
      expect(st(tester).modelRef, 'p1/m2');
      await send(tester, 'Make it kinder');
      expect(st(tester).messages, hasLength(2));
      final toast = await delete(tester);

      expect(st(tester).sessionId, isNull);
      expect(st(tester).messages, isEmpty);
      expect(st(tester).modelRef, 'p1/m2');

      await send(tester, 'Make it patient');
      final s = st(tester);
      expect(s.sending, isFalse);
      expect(s.messages.map((m) => m.text), ['Make it patient', 'Again.']);
      expect(s.sessionId, isNot('w1'));
      expect(s.sessionId, isNotNull);
      toast.complete(ToastDismissReason.dismissed);
      await settle(tester);
      expect(await row(tester, 'w1'), isNull);
    });
  });

  group('XC-61 line 8: Undo of a deleted shown session shows it again', () {
    testWidgets('while nothing was done in its replacement', (tester) async {
      await open(tester);
      await send(tester, 'Make it kinder');
      final toast = await delete(tester);
      expect(st(tester).messages, isEmpty);

      await pressUndo(tester, toast);
      final s = st(tester);
      expect(s.sessionId, 'w1');
      expect(s.messages.map((m) => m.text), ['Make it kinder', 'Again.']);
      expect(s.modelRef, 'p1/m1');
    });

    testWidgets('not once a message was sent in the replacement', (
      tester,
    ) async {
      await open(tester);
      await send(tester, 'Make it kinder');
      final toast = await delete(tester);
      await send(tester, 'Something else');
      final replacement = st(tester).sessionId;
      expect(replacement, isNotNull);

      await pressUndo(tester, toast);
      expect(st(tester).sessionId, replacement);
      expect(st(tester).messages.first.text, 'Something else');
      // The deleted one is back in History all the same.
      expect(await row(tester, 'w1'), isNotNull);
    });

    testWidgets('not after New session in the replacement', (tester) async {
      await open(tester);
      await send(tester, 'Make it kinder');
      final toast = await delete(tester);
      ctl(tester).start();
      await settle(tester);

      await pressUndo(tester, toast);
      expect(st(tester).sessionId, isNull);
      expect(st(tester).messages, isEmpty);
    });
  });

  group("AGT-47 line 5: an Apply's version note is the request the proposal "
      'answered', () {
    testWidgets('applied after a later text-only request', (tester) async {
      llm.script.addAll([
        const _Answer(
          'More patient.',
          summary: 'More patient',
          document: {
            'format': AgentSchema.agentFormat,
            'agent': {
              'id': 'a1',
              'identity': {'name': 'Coach'},
              'instructions': 'Be patient.',
            },
          },
        ),
        const _Answer('Nothing else.'),
      ]);
      await open(tester);
      await send(tester, 'Make the coach more patient');
      await send(tester, 'What else would you change?');
      final p = st(tester).openProposal!;
      expect(
        await tester.runAsync(
          () => ctl(tester).apply(p, ctl(tester).sectionsOf(p).toSet()),
        ),
        isTrue,
      );
      await settle(tester);
      final history = (await tester.runAsync(
        () => AgentRepo(db).revisionsFor('agent', 'a1'),
      ))!;
      expect(history.map((r) => (r.source, r.note)), [
        ('ai', 'Make the coach more patient'),
      ]);
    });
  });

  group('REG-284 line 1: Undo of the only round lets the next request name '
      'the session', () {
    /// A new session's first round, named Title 1; returns its id.
    Future<String> firstRound(WidgetTester tester) async {
      await open(tester);
      ctl(tester).start();
      await send(tester, 'A trip planner agent');
      final id = st(tester).sessionId!;
      expect((await row(tester, id))!.title, 'Title 1');
      return id;
    }

    testWidgets('the next first exchange gets a new title', (tester) async {
      final id = await firstRound(tester);
      expect(ctl(tester).undo(), isNotNull);
      await settle(tester);
      expect(st(tester).messages, isEmpty);
      expect(st(tester).sessionId, id);

      await send(tester, 'Actually, a recipe helper agent');
      expect(llm.titles, 2);
      expect((await row(tester, id))!.title, 'Title 2');
    });

    testWidgets('a later round leaves the title alone', (tester) async {
      final id = await firstRound(tester);
      await send(tester, 'Make it terse');
      expect(ctl(tester).undo(), isNotNull);
      await settle(tester);
      await send(tester, 'Make it chatty');
      expect(llm.titles, 1);
      expect((await row(tester, id))!.title, 'Title 1');
    });

    testWidgets('a renamed session keeps its name', (tester) async {
      final id = await firstRound(tester);
      // As History's Rename does.
      await tester.runAsync(() => SessionRepo(db).updateTitle(id, 'My trip'));
      expect(ctl(tester).undo(), isNotNull);
      await settle(tester);
      await send(tester, 'Actually, a recipe helper agent');
      expect(llm.titles, 1);
      expect((await row(tester, id))!.title, 'My trip');
    });
  });

  group("XC-61 line 9: the Workshop's Copy leaves out citation numbers", () {
    testWidgets("as Chat's Copy does, keeping other brackets", (tester) async {
      await tester.runAsync(() async {
        final sessions = SessionRepo(db);
        await sessions.insertMessage(
          const StoredMessage(
            id: 'u1',
            sessionId: 'w1',
            createdAt: 1,
            message: Message(
              role: Role.user,
              parts: [TextPart('What is the capital [draft]?')],
            ),
          ),
        );
        await sessions.insertMessage(
          const StoredMessage(
            id: 'a1',
            sessionId: 'w1',
            createdAt: 2,
            citations: {1: Citation(title: 'Atlas', url: 'https://a.invalid')},
            message: Message(
              role: Role.assistant,
              parts: [TextPart('Paris is the capital [1]. See [2].')],
              modelRef: 'p1/m1',
            ),
          ),
        );
      });
      await open(tester);
      final copied = [
        for (final b in tester.widgetList<CopyButton>(find.byType(CopyButton)))
          b.text,
      ];
      expect(copied, [
        'What is the capital [draft]?',
        'Paris is the capital. See [2].',
      ]);
    });
  });
}
