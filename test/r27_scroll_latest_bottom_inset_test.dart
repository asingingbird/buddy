import 'dart:async';

import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/idle_call_speech.dart';
import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';

class _Llm extends Fake implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    yield const TextDelta('A short reply about the boat.');
    yield const StreamDone(FinishReason.stop);
  }
}

class _Call extends CallController {
  @override
  CallState build() => CallState(
    turns: [
      for (var i = 0; i < 24; i++)
        CallTurn(
          id: 'turn$i',
          role: Role.assistant,
          text: 'A short turn about the boat, number $i.',
        ),
    ],
  );

  @override
  Future<void> start({String language = 'en'}) async {}
}

const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==';

ThemeData _theme([double size = 14]) {
  final t = AppTheme.light(themeSize: size);
  final text = t.textTheme.apply(
    fontFamily: 'Roboto',
    fontFamilyFallback: const ['Noto Sans CJK SC'],
  );
  return t.copyWith(
    textTheme: text,
    appBarTheme: t.appBarTheme.copyWith(titleTextStyle: text.titleMedium),
  );
}

void main() {
  setUpAll(loadRealFonts);

  Future<ProviderContainer> pump(
    WidgetTester tester,
    Size size,
    Locale locale, {
    bool dense = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
    addTearDown(tester.view.reset);
    if (dense) {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    }
    FlutterSecureStorage.setMockInitialValues({'k1': 'sk-test'});
    final db = await returningUserDatabase();
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'P',
        kind: ProviderKind.openai,
        baseUrl: 'https://example.test',
        keyRef: 'k1',
      ),
    );
    for (final (id, name, caps) in [
      ('m1', 'Chat model', const ent.ModelCapabilities(tools: true)),
      ('m2', 'Image model', const ent.ModelCapabilities(imageGen: true)),
    ]) {
      await repo.upsertModel(
        ent.Model(
          id: id,
          providerId: 'p1',
          apiName: name,
          displayName: name,
          caps: caps,
        ),
      );
    }
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
        llmServiceProvider.overrideWithValue(_Llm()),
        callProvider.overrideWith(_Call.new),
        speechServiceProvider.overrideWithValue(IdleCallSpeech()),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      await db.close();
    });
    await tester.runAsync(() async {
      if (dense) await c.read(uiTextSizeProvider.notifier).set(20);
      final sessions = c.read(sessionRepoProvider);
      for (final (id, kind) in [
        ('c1', SessionKind.chat),
        ('w1', SessionKind.workshop),
      ]) {
        await sessions.upsertSession(
          SessionRow(
            id: id,
            kind: kind,
            title: 'Boat questions',
            defaultModelRef: 'p1/m1',
            createdAt: 1,
            updatedAt: 1,
          ),
        );
        for (var i = 0; i < 24; i++) {
          await sessions.insertMessage(
            StoredMessage(
              id: '$id-$i',
              sessionId: id,
              createdAt: i,
              message: Message(
                role: i.isEven ? Role.user : Role.assistant,
                parts: [TextPart('A short turn about the boat, number $i.')],
              ),
            ),
          );
        }
      }
      await db.customStatement(
        'INSERT INTO attachments (id, path, mime, bytes, created_at, ref_count) '
        "VALUES ('f1', 'data:image/png;base64,$_png', 'image/png', 1, 0, 4)",
      );
      for (var i = 0; i < 4; i++) {
        await c
            .read(drawingsRepoProvider)
            .insert(
              Drawing(
                id: 'att$i.0',
                sessionId: 'd1',
                prompt: 'A boat on the lake $i',
                modelRef: 'p1/m2',
                attachmentId: 'f1',
                createdAt: i,
                request: {'prompt': 'A boat on the lake $i', 'n': 1},
              ),
            );
      }
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: l10nRouterHost(
          c.read(routerProvider),
          theme: _theme(dense ? 20 : 14),
          locale: locale,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return c;
  }

  Finder conversation(Type screen) => find.descendant(
    of: find.byType(screen),
    matching: find.byWidgetPredicate((w) => w is FollowingListView),
  );
  Finder viewport(Type screen) => find.descendant(
    of: conversation(screen),
    matching: find.byType(Viewport),
  );
  Finder arrow(Type screen) => find.descendant(
    of: conversation(screen),
    matching: find.byType(ScrollToBottomButton),
  );

  Future<void> open(
    WidgetTester tester,
    ProviderContainer c,
    Type screen,
  ) async {
    final router = c.read(routerProvider);
    Future<void> complete(Future<void> action) async {
      var done = false;
      unawaited(action.then((_) => done = true));
      for (var i = 0; i < 200 && !done; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(done, isTrue, reason: 'the stored conversation opened');
    }

    if (screen == ChatScreen) {
      await complete(c.read(chatControllerProvider.notifier).openSession('c1'));
    } else if (screen == DrawScreen) {
      router.go('/draw');
      await tester.pumpAndSettle();
      await complete(c.read(drawControllerProvider.notifier).openSession('d1'));
    } else if (screen == CallScreen) {
      router.go('/call');
    } else {
      router.routerDelegate.navigatorKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const WorkshopScreen(sessionId: 'w1'),
        ),
      );
    }
    await tester.pumpAndSettle();
  }

  // Real shell for its tabs, real root-pushed Workshop. Portrait includes the
  // navigation bar below lists; landscape includes one-page lists.
  for (final screen in [ChatScreen, DrawScreen, CallScreen, WorkshopScreen]) {
    for (final (size, dense) in [
      (const Size(390, 844), false),
      (const Size(640, 360), false),
      if ([ChatScreen, DrawScreen, CallScreen].contains(screen))
        (const Size(914, 411), screen != CallScreen),
      if (screen != CallScreen) (const Size(390, 640), true),
    ]) {
      testWidgets(
        '$screen $size ${dense ? "large text, one page" : "default text"} keeps Scroll to latest 16 px above its visible bottom',
        (tester) async {
          final c = await pump(tester, size, const Locale('en'), dense: dense);
          await open(tester, c, screen);
          if (dense && size.height > size.width) {
            final field = find
                .descendant(
                  of: find.byType(screen),
                  matching: find.byType(TextField),
                )
                .last;
            await tester.ensureVisible(field);
            await tester.pumpAndSettle();
            await tester.enterText(
              field,
              List.filled(8, 'A draft line').join('\n'),
            );
            await tester.pumpAndSettle();
            FocusManager.instance.primaryFocus?.unfocus();
            await tester.pumpAndSettle();
          }
          if (dense) {
            expect(
              tester
                  .widget<FollowingListView<Object?>>(conversation(screen))
                  .controller
                  .onePage
                  .value,
              isTrue,
              reason: 'exercise a list whose composer has joined its page',
            );
          }
          // A reader's drag, not a programmatic jump, disarms following.
          await tester.dragFrom(
            tester.getRect(viewport(screen)).centerLeft + const Offset(4, 0),
            const Offset(0, 180),
          );
          await tester.pumpAndSettle();
          final list = tester.getRect(viewport(screen));
          final visibleFoot = list.bottom < size.height - 24
              ? list.bottom
              : size.height - 24;
          final context = tester.element(conversation(screen));
          final lineRoom =
              threeConversationLines(
                context,
                Theme.of(context).textTheme.bodyMedium!.fontSize!,
              ) *
              2 /
              3;
          if (visibleFoot - list.top < 40 + 16 + lineRoom) {
            expect(
              arrow(screen),
              findsNothing,
              reason: 'the short-strip rule still applies',
            );
          } else {
            expect(arrow(screen), findsOneWidget);
            expect(
              tester.getRect(arrow(screen)).bottom,
              closeTo(visibleFoot - 16, 0.1),
              reason: 'list=$list, bar=${size.height - 24}–${size.height}',
            );
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'the button counts only actual overlap: a footer below the list, '
    'a consumed inset and the keyboard add no extra gap; room counts overlap',
    (tester) async {
      tester.view.physicalSize = const Size(400, 500);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(bottom: 24);
      tester.view.viewPadding = const FakeViewPadding(bottom: 24);
      addTearDown(tester.view.reset);
      final controller = FollowingListController();
      final items = List.generate(20, (i) => 'Message $i');
      Future<void> show({
        double gap = 0,
        bool safe = false,
        double height = 500,
      }) async {
        Widget child = Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(
            height: height,
            child: Column(
              children: [
                Expanded(
                  child: FollowingListView<String>(
                    items: items,
                    idOf: (s) => s,
                    controller: controller,
                    itemBuilder: (_, text, _) =>
                        SizedBox(height: 80, child: Text(text)),
                  ),
                ),
                SizedBox(height: gap),
              ],
            ),
          ),
        );
        child = SafeArea(top: false, bottom: safe, child: child);
        await tester.pumpWidget(
          l10nHost(Scaffold(body: child), theme: _theme()),
        );
        await tester.pumpAndSettle();
      }

      final view = find.byType(Viewport);
      final button = find.byType(ScrollToBottomButton);
      await show();
      await tester.drag(view, const Offset(0, 200));
      await tester.pumpAndSettle();
      expect(tester.getRect(button).bottom, closeTo(460, 0.1));
      await show(gap: 12);
      expect(
        tester.getRect(button).bottom,
        closeTo(460, 0.1),
        reason: 'only 12 px of the bar overlap',
      );
      await show(gap: 60);
      expect(
        tester.getRect(button).bottom,
        closeTo(424, 0.1),
        reason: 'the lower bar already clears the inset',
      );
      await show(safe: true);
      expect(
        tester.getRect(button).bottom,
        closeTo(460, 0.1),
        reason: 'SafeArea consumed the inset',
      );
      await show(height: 110);
      expect(
        button,
        findsNothing,
        reason:
            '110 px fits the button and two lines, but not the 24 px overlap',
      );
      await show(height: 134, gap: 24);
      expect(
        button,
        findsOneWidget,
        reason: 'the same list clears the bar with a footer below it',
      );
      tester.view.padding = const FakeViewPadding();
      tester.view.viewInsets = const FakeViewPadding(bottom: 200);
      await show(height: 300);
      expect(
        tester.getRect(button).bottom,
        closeTo(284, 0.1),
        reason: 'keyboard already reduces the Scaffold body',
      );
    },
  );
}
