import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/chat/chat_skills.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';

/// The owner's answers of 2026-11-16 on the Skills and Draw cards:
/// UNC-348 A (the Skills row's from-agent mark follows the agent's skills
/// still in the library, in Chat, the Workshop and Draw) and DRAW-30.1 A
/// (Draw's own words in both size boxes).

class _Llm extends Fake implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    yield const TextDelta('ok');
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

class _Images implements ImageService {
  @override
  Stream<ImageServiceEvent> generate(
    ImageRequest req, {
    LlmCancelToken? cancel,
  }) => Stream.fromIterable(const [ImageServiceDone()]);

  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Draw extends DrawController {
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(
      modelRef: 'p1/img',
      aspectRatio: kAutoImageOption,
      imageSize: kAutoImageOption,
    ),
    capabilities: ImageCapabilities(
      aspectRatios: ['1:1', '16:9'],
      imageSizes: ['1K', '2K'],
      maxReferences: 4,
    ),
  );
}

class _History extends DrawHistoryController {
  @override
  Future<List<DrawSessionEntry>> build() async => const [];
}

const _rubric = Skill(
  id: 'rubric',
  name: 'Rubric',
  description: 'Score the picture',
  instructions: 'Score it.',
);
const _ink = Skill(
  id: 'ink',
  name: 'Ink',
  description: 'Line work',
  instructions: 'Use ink lines.',
);

final _en = lookupAppLocalizations(const Locale('en'));

void main() {
  late AppDatabase db;
  late ProviderContainer c;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    // The Workshop's first-open introduction would cover its options.
    await markWorkshopIntroSeen(db);
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(_Llm()),
        streamBackgroundCoordinatorProvider.overrideWithValue(_Background()),
        imageServiceProvider.overrideWithValue(_Images()),
        drawControllerProvider.overrideWith(_Draw.new),
        drawHistoryProvider.overrideWith(_History.new),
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
        caps: ent.ModelCapabilities(tools: true, contextWindow: 128000),
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'img',
        providerId: 'p1',
        apiName: 'gpt-image-1',
        displayName: 'GPT Image 1',
        caps: ent.ModelCapabilities(imageGen: true, imageEdit: true),
      ),
    );
    await c.read(providersControllerProvider.future);
    await c.read(agentRegistryProvider.notifier).refresh();
  });

  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
  });

  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    Size size = const Size(1280, 800),
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(c, screen, locale: locale));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openOptions(WidgetTester tester) async {
    final bar = find.byType(CapabilityBar);
    await tester.tap(
      bar.evaluate().isNotEmpty
          ? bar.first
          : find.byType(FoldedCapabilityButton).first,
    );
    await tester.pumpAndSettle();
  }

  Finder rowOf(String title) => find
      .ancestor(of: find.text(title), matching: find.byType(ListTile))
      .first;

  group('UNC-348 the Skills row\'s from-agent mark', () {
    // A chat agent Tutor and a Draw agent Painter whose only skill is Ink.
    Future<void> seed(WidgetTester tester) => tester.runAsync(() async {
      await c.read(agentRepoProvider).upsertSkill(_ink);
      final agents = c.read(agentsProvider.notifier);
      await agents.save(
        const Agent(
          id: 'tutor',
          name: 'Tutor',
          surface: AgentSurface.chat,
          systemPrompt: 'Teach step by step.',
          skillIds: ['ink'],
        ),
      );
      await agents.save(
        const Agent(
          id: 'painter',
          name: 'Painter',
          surface: AgentSurface.draw,
          promptPrefix: 'watercolor style',
          skillIds: ['ink'],
        ),
      );
      await c.read(agentRegistryProvider.notifier).refresh();
    });

    bool marked() => find
        .descendant(
          of: rowOf(_en.chatSkills),
          matching: find.byType(FromAgentMark),
        )
        .evaluate()
        .isNotEmpty;

    Future<void> closeOptions(WidgetTester tester) async {
      await tester.tapAt(const Offset(1200, 780));
      await tester.pumpAndSettle();
    }

    final surfaces = <String, Future<void> Function(WidgetTester)>{
      'Chat': (tester) async {
        c.read(chatControllerProvider.notifier).setModel('p1/m1');
        await pump(tester, const ChatScreen());
        c.read(chatControllerProvider.notifier).setAgent('tutor');
        await tester.pumpAndSettle();
      },
      'the Workshop': (tester) async {
        c.read(chatControllerProvider.notifier).setModel('p1/m1');
        await pump(tester, WorkshopScreen.forAgent(targetId: 'tutor'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await tester.pumpAndSettle();
      },
      'Draw': (tester) async {
        await pump(tester, const DrawScreen());
        unawaited(c.read(drawAgentIdProvider.notifier).set('painter'));
        await tester.pumpAndSettle();
      },
    };

    for (final MapEntry(key: name, value: open) in surfaces.entries) {
      for (final undo in [false, true]) {
        testWidgets(
          '$name: gone while a deleted skill\'s Undo is offered, '
          '${undo ? 'back with Undo' : 'still gone once the delete is done'}',
          (tester) async {
            await seed(tester);
            await open(tester);
            await openOptions(tester);
            expect(marked(), isTrue, reason: 'the agent brings Ink');
            await closeOptions(tester);

            // Settings › Skills' delete: the skill leaves the library at
            // once; the agent keeps its link until the Undo window closes.
            c.read(agentRegistryProvider.notifier).removeSkill('ink');
            final toast = c
                .read(notificationServiceProvider.notifier)
                .pendingToast!;
            await tester.pump();
            expect(c.read(agentLibraryProvider).skill('ink'), isNull);
            expect(c.read(agentLibraryProvider).agent('tutor')!.skillIds, [
              'ink',
            ]);
            await openOptions(tester);
            expect(
              find.descendant(
                of: rowOf(_en.chatSkills),
                matching: find.text(_en.chatSkillsOff),
              ),
              findsOneWidget,
            );
            expect(marked(), isFalse, reason: 'no skill of the agent is left');
            await closeOptions(tester);

            await tester.runAsync(() async {
              if (undo) {
                toast.action!.onPressed();
                toast.complete(ToastDismissReason.action);
              } else {
                c.read(notificationServiceProvider.notifier).closeUndoWindows();
              }
              await Future<void>.delayed(const Duration(milliseconds: 200));
            });
            await tester.pumpAndSettle();
            expect(
              c.read(agentLibraryProvider).skill('ink') != null,
              undo,
              reason: undo ? 'Undo brings Ink back' : 'the delete is done',
            );
            await openOptions(tester);
            expect(marked(), undo);
          },
        );
      }
    }
  });

  group('DRAW-30.1 Draw\'s words in both size boxes', () {
    // The card's text, en and zh.
    const sheetExplain = {
      'en': "The agent's prompt prefix plus the skills that are on",
      'zh': '智能体的提示词前缀加已开启的技能',
    };
    const editorEvery = {
      'en': 'Added to every image prompt: ~',
      'zh': '每次生成图片都会加入：约',
    };
    const editorExplain = {
      'en': 'Prompt prefix plus all skills',
      'zh': '提示词前缀加全部技能',
    };

    Future<void> seed(WidgetTester tester) => tester.runAsync(() async {
      final repo = c.read(agentRepoProvider);
      for (final s in const [_rubric, _ink]) {
        await repo.upsertSkill(s);
      }
      final agents = c.read(agentsProvider.notifier);
      await agents.save(
        const Agent(
          id: 'painter',
          name: 'Painter',
          surface: AgentSurface.draw,
          promptPrefix: 'watercolor style',
          skillIds: ['rubric'],
        ),
      );
      await agents.save(
        const Agent(
          id: 'tutor',
          name: 'Tutor',
          surface: AgentSurface.chat,
          systemPrompt: 'Teach step by step.',
          skillIds: ['rubric'],
        ),
      );
      await c.read(agentRegistryProvider.notifier).refresh();
    });

    for (final lc in ['en', 'zh']) {
      final locale = Locale(lc);
      final l = lookupAppLocalizations(locale);

      testWidgets('Draw\'s Skills sheet says the agent\'s prompt prefix '
          'plus the skills on ($lc)', (tester) async {
        await seed(tester);
        await pump(
          tester,
          const DrawScreen(),
          size: const Size(1280, 2400),
          locale: locale,
        );
        unawaited(c.read(drawAgentIdProvider.notifier).set('painter'));
        await tester.pumpAndSettle();
        await openOptions(tester);
        await tester.tap(rowOf(l.chatSkills));
        await tester.pumpAndSettle();
        final sheet = find.byType(SkillsSheet);
        expect(sheet, findsOneWidget);
        expect(
          find.descendant(of: sheet, matching: find.text(sheetExplain[lc]!)),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: sheet,
            matching: find.text(l.chatSkillsSizeExplain),
          ),
          findsNothing,
        );
      });

      testWidgets('Chat\'s Skills sheet keeps its words ($lc)', (tester) async {
        await seed(tester);
        c.read(chatControllerProvider.notifier).setModel('p1/m1');
        await pump(
          tester,
          const ChatScreen(),
          size: const Size(1280, 2400),
          locale: locale,
        );
        c.read(chatControllerProvider.notifier).setAgent('tutor');
        await tester.pumpAndSettle();
        await openOptions(tester);
        await tester.tap(rowOf(l.chatSkills));
        await tester.pumpAndSettle();
        final sheet = find.byType(SkillsSheet);
        expect(
          find.descendant(
            of: sheet,
            matching: find.text(l.chatSkillsSizeExplain),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text(sheetExplain[lc]!)),
          findsNothing,
        );
      });

      testWidgets('a Draw agent\'s editor counts every image prompt\'s '
          'prompt prefix plus all skills; a Chat agent\'s keeps its words '
          '($lc)', (tester) async {
        await seed(tester);
        for (final id in ['painter', 'tutor']) {
          final agent = agentById(c.read(agentsProvider).value!, id)!;
          await pump(
            tester,
            AgentEditorScreen(agent: agent),
            size: const Size(1280, 2400),
            locale: locale,
          );
          final draw = id == 'painter';
          expect(
            find.textContaining(editorEvery[lc]!),
            draw ? findsOneWidget : findsNothing,
            reason: id,
          );
          expect(
            find.text(editorExplain[lc]!),
            draw ? findsOneWidget : findsNothing,
            reason: id,
          );
          expect(
            find.textContaining(
              l.agentSizeEveryMessage('\u{E000}').split('\u{E000}').first,
            ),
            draw ? findsNothing : findsOneWidget,
            reason: id,
          );
          expect(
            find.text(l.agentSizeExplain),
            draw ? findsNothing : findsOneWidget,
            reason: id,
          );
          await tester.pumpWidget(const SizedBox());
        }
      });
    }
  });
}
