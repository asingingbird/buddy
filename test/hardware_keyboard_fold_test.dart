import 'package:buddy/app/app.dart';
import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_options_bar.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// Answers every turn at once.
class _Llm extends Fake implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    await Future<void>.delayed(const Duration(milliseconds: 10));
    yield const TextDelta('Noted.');
    yield const StreamDone(FinishReason.stop);
  }
}

final _en = lookupAppLocalizations(const Locale('en'));

/// The bottom of the window as Android reports it to Flutter, in dp.
typedef _Bottom = ({String name, double bar, double inset});

/// With a hardware keyboard Gboard keeps only its 48 dp navigation strip
/// (buddy_e3, Android 15, 2026-11-11): an IME inset of 48 dp over a 24 dp
/// gesture bar, or over a 48 dp three-button bar the same height as the bar.
const List<_Bottom> _hardware = [
  (name: 'gesture navigation', bar: 24, inset: 48),
  (name: 'three-button navigation', bar: 48, inset: 48),
];

/// AGT-30 line 1 (CHK-19 run (b)): a hardware keyboard folds
/// nothing. Gboard's strip used to count as a keyboard, since the fold
/// tested only for an inset above zero, and folded the Workshop's header and
/// Conversation/Changes row and Chat's header as the on-screen keyboard
/// does. (Its agent Test case went with agent Test: owner, 2026-11-16,
/// request 31.)
void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  setUpAll(loadRealFonts);

  /// A [size] window under a [statusBar], above a [bar] tall navigation bar.
  void window(
    WidgetTester tester, {
    required Size size,
    double statusBar = 24,
    double bar = 24,
  }) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = FakeViewPadding(top: statusBar, bottom: bar);
    tester.view.viewPadding = FakeViewPadding(top: statusBar, bottom: bar);
    addTearDown(tester.view.reset);
  }

  /// An IME window [inset] tall over the navigation bar: as on Android it
  /// covers the bar, which leaves `padding` but not `viewPadding`.
  Future<void> ime(
    WidgetTester tester, {
    required double inset,
    double statusBar = 24,
  }) async {
    tester.view.padding = FakeViewPadding(top: statusBar);
    tester.view.viewInsets = FakeViewPadding(bottom: inset);
    await tester.pumpAndSettle();
  }

  group('the Workshop', () {
    late AppDatabase db;
    late ProviderContainer c;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      await markWorkshopIntroSeen(db);
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(_Llm()),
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
          displayName: 'Cloud Model',
          caps: ent.ModelCapabilities(tools: true, contextWindow: 128000),
        ),
      );
    });

    tearDown(() async {
      c.dispose();
      await db.close();
    });

    Future<void> seedSession(WidgetTester tester) => tester.runAsync(() async {
      final sessions = c.read(sessionRepoProvider);
      await sessions.upsertSession(
        const SessionRow(
          id: 'w1',
          kind: SessionKind.workshop,
          title: 'Coach',
          defaultModelRef: 'p1/m1',
          createdAt: 1,
          updatedAt: 1,
        ),
      );
      for (final (i, role, text) in const [
        (1, Role.user, 'Keep the follow-up questions short.'),
        (2, Role.assistant, 'Done: each follow-up stays on the topic.'),
      ]) {
        await sessions.insertMessage(
          StoredMessage(
            id: 'w1_$i',
            sessionId: 'w1',
            createdAt: i,
            message: Message(role: role, parts: [TextPart(text)]),
          ),
        );
      }
    });

    Future<void> pump(
      WidgetTester tester,
      Widget screen,
      _Bottom bottom,
    ) async {
      window(tester, size: const Size(411, 914), bar: bottom.bar);
      await tester.runAsync(() async {
        await c.read(providersControllerProvider.future);
        await c.read(agentRegistryProvider.future);
      });
      await tester.pumpWidget(l10nProviderHost(c, screen));
      await tester.pumpAndSettle();
    }

    for (final bottom in _hardware) {
      testWidgets('with ${bottom.name}, a hardware keyboard\'s IME strip '
          'leaves the Workshop\'s model row and Conversation/Changes row; the '
          'on-screen keyboard folds them', (tester) async {
        await seedSession(tester);
        await pump(tester, const WorkshopScreen(sessionId: 'w1'), bottom);
        // The model row folds as Chat's; the options stay in the toolbar
        // (owner, 2026-11-16).
        final model = find.text('Cloud Model');
        final row = find.text(_en.workshopConversation);
        final field = find.descendant(
          of: find.byType(ChatInputBar),
          matching: find.byType(TextField),
        );
        expect(model, findsOneWidget);
        expect(row, findsOneWidget);
        await tester.tap(field);
        await tester.pumpAndSettle();

        await ime(tester, inset: bottom.inset);
        expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
        expect(model, findsOneWidget);
        expect(row, findsOneWidget);
        expect(tester.takeException(), isNull);

        await ime(tester, inset: bottom.bar + 300);
        expect(model, findsNothing);
        expect(find.byType(WorkshopOptionsBar), findsOneWidget);
        expect(row, findsNothing);
        expect(tester.takeException(), isNull);
      });
    }
  });

  for (final (size, keyboard) in const [
    // A Pixel 7 on its side (buddy_e3: 28 dp status bar, 261 dp Gboard).
    (Size(914, 411), 261.0),
    // A 360 dp phone on its side (buddy_e4: 235 dp Gboard).
    (Size(640, 360), 235.0),
  ]) {
    for (final scale in const [1.0, 2.0]) {
      for (final bottom in _hardware) {
        final window_ = '${size.width.toInt()}x${size.height.toInt()}';
        testWidgets('with ${bottom.name}, on a $window_ phone on its side at '
            'OS text ×$scale, a hardware keyboard\'s IME strip leaves Chat\'s '
            'header; the on-screen keyboard folds its model row', (
          tester,
        ) async {
          window(tester, size: size, statusBar: 28, bar: bottom.bar);
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          tester.platformDispatcher.localesTestValue = [const Locale('en')];
          addTearDown(tester.platformDispatcher.clearLocalesTestValue);
          FlutterSecureStorage.setMockInitialValues({'k1': 'sk-test'});
          final db = await returningUserDatabase();
          addTearDown(db.close);
          final repo = ProviderRepo(db);
          await repo.upsertProvider(
            const ent.Provider(
              id: 'p1',
              name: 'Test',
              kind: ProviderKind.openai,
              baseUrl: 'https://example.test',
              extraHeaders: {},
              keyRef: 'k1',
              enabled: true,
            ),
          );
          await repo.upsertModel(
            const ent.Model(
              id: 'm1',
              providerId: 'p1',
              apiName: 'gpt-test',
              displayName: 'GPT Test',
              caps: ent.ModelCapabilities(),
              tagIds: [],
            ),
          );
          final container = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              providerRepoProvider.overrideWithValue(repo),
              llmServiceProvider.overrideWithValue(_Llm()),
            ],
          );
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const BuddyApp(),
            ),
          );
          await tester.pumpAndSettle();
          final field = find.descendant(
            of: find.byType(ChatInputBar, skipOffstage: false),
            matching: find.byType(TextField, skipOffstage: false),
          );
          final appBar = find.descendant(
            of: find.byType(ChatScreen),
            matching: find.byType(AppBar),
          );
          final modelRow = find.descendant(
            of: appBar,
            matching: find.text('GPT Test'),
          );
          final toolbar = findTooltip(_en.chatHistory);
          final header = tester.getRect(appBar).bottom;
          expect(modelRow, findsOneWidget);
          await tester.tap(field);
          await tester.pumpAndSettle();

          await ime(tester, inset: bottom.inset, statusBar: 28);
          expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
          expect(modelRow, findsOneWidget);
          expect(toolbar, findsOneWidget);
          expect(tester.getRect(appBar).bottom, header);
          expect(tester.takeException(), isNull);

          await ime(tester, inset: keyboard, statusBar: 28);
          expect(modelRow, findsNothing);
          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}
