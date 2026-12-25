import 'dart:async';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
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
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:buddy/ui/widgets/top_bar.dart' show TopBarBackButton;
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart' show RenderEditable, RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// A real, decodable 1×1 greyscale PNG.
const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==';

const _prompts = [
  'a boat on the lake',
  'a lighthouse at dusk',
  'a boat in the harbour',
];

/// Answers every prompt with the same short reply.
class _FakeLlm implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    await Future<void>.delayed(const Duration(milliseconds: 10));
    yield const TextDelta('Noted.');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// DRAW-28 line 3 (Android 15 emulator, a phone on its side, 568×320 dp):
/// Draw's Search bar sat between the header (toolbar and model row) and the
/// bottom bar and left the page under it 0-13 dp, so Previous/Next match
/// moved through pictures nobody could see; Chat the same; with the keyboard
/// up for the search the field itself was under it. Now, while Search is
/// open in a window too short to show one line of the page under its bar,
/// the model row folds, and the toolbar too if that still isn't enough, as
/// Chat's keyboard fold does (coordinator, 2026-11-11); both return when
/// Search closes. A roomy phone keeps its header.
///
/// The fonts a phone draws with (support/real_fonts.dart): the header's and
/// the bar's heights are theirs.
void main() {
  setUpAll(loadRealFonts);

  const statusBar = 24.0;
  late ProviderContainer container;

  /// The app in a [size] window under a status bar, at OS text [scale],
  /// Buddy's Text size [textSize], in [locale], with a chat model, an image
  /// model and a canvas of [_prompts].
  Future<void> pumpApp(
    WidgetTester tester, {
    required Size size,
    required double scale,
    required double textSize,
    required Locale locale,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: statusBar);
    tester.view.viewPadding = const FakeViewPadding(top: statusBar);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.localesTestValue = [locale];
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
    await repo.upsertModel(
      const ent.Model(
        id: 'm2',
        providerId: 'p1',
        apiName: 'gpt-image-1',
        displayName: 'GPT Image',
        caps: ent.ModelCapabilities(imageGen: true, imageEdit: true),
        tagIds: [],
      ),
    );
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        llmServiceProvider.overrideWithValue(_FakeLlm()),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    addTearDown(container.dispose);
    await db.customStatement(
      'INSERT INTO attachments (id, path, mime, bytes, created_at, ref_count) '
      "VALUES ('f1', 'data:image/png;base64,$_png', 'image/png', 1, 0, "
      '${_prompts.length})',
    );
    for (var i = 0; i < _prompts.length; i++) {
      await container
          .read(drawingsRepoProvider)
          .insert(
            Drawing(
              id: 'att$i.0',
              sessionId: 'd1',
              prompt: _prompts[i],
              modelRef: 'p1/m2',
              attachmentId: 'f1',
              createdAt: 100 + i,
              request: {'prompt': _prompts[i], 'n': 1},
            ),
          );
    }
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => container.read(uiTextSizeProvider.notifier).set(textSize),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openDrawCanvas(WidgetTester tester) async {
    container.read(routerProvider).go('/draw');
    await tester.pumpAndSettle();
    var opened = false;
    unawaited(
      container
          .read(drawControllerProvider.notifier)
          .openSession('d1')
          .then((_) => opened = true),
    );
    for (var i = 0; i < 100 && !opened; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(opened, isTrue);
    await tester.pumpAndSettle();
  }

  Future<void> chatAboutBoats(
    WidgetTester tester,
    AppLocalizations l10n,
  ) async {
    final field = find.descendant(
      of: find.byType(ChatInputBar),
      matching: find.byType(TextField),
    );
    for (final prompt in _prompts) {
      await tester.enterText(field, prompt);
      await tester.pumpAndSettle();
      final send = findTooltip(l10n.actionSend);
      await tester.ensureVisible(send);
      await tester.pumpAndSettle();
      await tester.tap(send);
      await tester.pump();
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 15));
      }
      await tester.pumpAndSettle();
    }
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
  }

  final findBar = find.byType(FindBar);
  final findField = find.descendant(
    of: findBar,
    matching: find.byType(TextField),
  );

  /// The screen's app bar, and the model row's button in it by its model.
  Finder appBar(Type screen) =>
      find.descendant(of: find.byType(screen), matching: find.byType(AppBar));
  Finder modelRow(Type screen, String model) =>
      find.descendant(of: appBar(screen), matching: find.text(model));
  Finder toolbar(Type screen, AppLocalizations l10n) => find.descendant(
    of: appBar(screen),
    matching: findTooltip(l10n.chatHistory),
  );

  /// How much of the page shows under the search bar: to the foot of the
  /// screen's body, or the keyboard's top.
  double pageUnderBar(WidgetTester tester, Type screen) {
    final scaffold = find
        .descendant(of: find.byType(screen), matching: find.byType(Scaffold))
        .first;
    final view = tester.view;
    final keyboardTop =
        (view.physicalSize.height - view.viewInsets.bottom) /
        view.devicePixelRatio;
    final foot = tester.getRect(scaffold).bottom;
    return (foot < keyboardTop ? foot : keyboardTop) -
        tester.getRect(findBar).bottom;
  }

  /// One line of the conversation at the screen's text size.
  double oneLine(WidgetTester tester, Type screen) =>
      threeConversationLines(
        tester.element(find.byType(screen)),
        container.read(uiTextSizeProvider),
      ) /
      3;

  bool visible(WidgetTester tester, Finder finder) =>
      finder.hitTestable().evaluate().isNotEmpty;

  Future<void> openSearch(WidgetTester tester, AppLocalizations l10n) async {
    await tester.tap(findTooltip(l10n.commonSearch).hitTestable());
    await tester.pumpAndSettle();
    await tester.enterText(findField, 'boat');
    await tester.pumpAndSettle();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
  }

  /// Where the current match is drawn.
  Rect currentMatch(WidgetTester tester) {
    for (final o in tester.allRenderObjects) {
      final text = switch (o) {
        RenderParagraph(:final text) => text,
        RenderEditable(:final text) => text,
        _ => null,
      };
      if (text == null) continue;
      var offset = 0;
      TextSelection? match;
      void walk(InlineSpan span) {
        if (match != null || span is! TextSpan) return;
        if (span.style?.backgroundColor == SearchMarks.current) {
          match = TextSelection(
            baseOffset: offset,
            extentOffset: offset + span.toPlainText().length,
          );
          return;
        }
        offset += span.text?.length ?? 0;
        span.children?.forEach(walk);
      }

      walk(text);
      final selection = match;
      if (selection == null) continue;
      final boxes = o is RenderParagraph
          ? o.getBoxesForSelection(selection)
          : (o as RenderEditable).getBoxesForSelection(selection);
      return boxes
          .map((b) => b.toRect())
          .reduce((a, b) => a.expandToInclude(b))
          .shift((o as RenderBox).localToGlobal(Offset.zero));
    }
    throw StateError('No current match');
  }

  /// The list of the page under the search bar, where its items show.
  Rect listRect(WidgetTester tester) => tester.getRect(
    find
        .descendant(
          of: find.byWidgetPredicate((w) => w is FollowingListView),
          matching: find.byWidgetPredicate(
            (w) =>
                w is Scrollable &&
                axisDirectionToAxis(w.axisDirection) == Axis.vertical,
          ),
        )
        .first,
  );

  for (final (scale, textSize, lang) in const [
    (1.0, 14.0, 'en'),
    (2.0, 14.0, 'zh'),
    (2.0, 20.0, 'zh'),
    (2.0, 20.0, 'en'),
  ]) {
    final locale = Locale(lang);
    final l10n = lookupAppLocalizations(locale);
    final run = '×${scale.toInt()} Text size ${textSize.toInt()} $lang';

    for (final screen in const [DrawScreen, ChatScreen]) {
      final model = screen == DrawScreen ? 'GPT Image' : 'GPT Test';
      testWidgets('568×320, $run: $screen\'s open Search leaves a line of the '
          'page under it; the header returns when Search closes', (
        tester,
      ) async {
        await pumpApp(
          tester,
          size: const Size(568, 320),
          scale: scale,
          textSize: textSize,
          locale: locale,
        );
        if (screen == DrawScreen) {
          await openDrawCanvas(tester);
        } else {
          await chatAboutBoats(tester, l10n);
        }
        expect(visible(tester, modelRow(screen, model)), isTrue);

        await openSearch(tester, l10n);
        expect(
          pageUnderBar(tester, screen),
          greaterThanOrEqualTo(oneLine(tester, screen)),
          reason: 'a match found can be read under the bar',
        );
        expect(find.text('2/2'), findsOneWidget);
        await tester.tap(findTooltip(l10n.searchNextMatch));
        await tester.pumpAndSettle();
        expect(find.text('1/2'), findsOneWidget);

        // A folded toolbar takes the Search button with it; the bar then
        // has its own Close.
        final close = find.descendant(
          of: findBar,
          matching: findTooltip(l10n.actionClose),
        );
        final toolbarShows = visible(tester, toolbar(screen, l10n));
        expect(close.evaluate().isNotEmpty, !toolbarShows);
        await tester.tap(
          toolbarShows ? findTooltip(l10n.commonSearch).hitTestable() : close,
        );
        await tester.pumpAndSettle();
        expect(findBar, findsNothing);
        expect(visible(tester, modelRow(screen, model)), isTrue);
        expect(visible(tester, toolbar(screen, l10n)), isTrue);
        expect(tester.takeException(), isNull);
      });

      testWidgets('568×320, $run, keyboard up for $screen\'s Search: the '
          'search field shows above the keyboard', (tester) async {
        await pumpApp(
          tester,
          size: const Size(568, 320),
          scale: scale,
          textSize: textSize,
          locale: locale,
        );
        if (screen == DrawScreen) {
          await openDrawCanvas(tester);
        } else {
          await chatAboutBoats(tester, l10n);
        }
        await tester.tap(findTooltip(l10n.commonSearch).hitTestable());
        await tester.pumpAndSettle();
        // Gboard on its side, as buddy_e6 measured it: its top at 110 dp.
        tester.view.viewInsets = const FakeViewPadding(bottom: 210);
        await tester.pumpAndSettle();
        expect(findField, findsOneWidget);
        // The line typed into, and the field's top: at ×2 Text size 20 the
        // 86 px above the keyboard are the field's own height, so its
        // bottom padding may meet the keyboard.
        final line = tester.getRect(
          find.descendant(of: findField, matching: find.byType(EditableText)),
        );
        expect(
          tester.getRect(findField).top,
          greaterThanOrEqualTo(statusBar - 0.01),
        );
        expect(line.bottom, lessThanOrEqualTo(110.01));
        expect(tester.takeException(), isNull);
      });

      // On buddy_e6 the match found while Gboard was up (under a line of
      // room at ×2) stayed above the page's top, under the bar, once the
      // keyboard closed and the page grew, until Next was tapped.
      testWidgets('568×320, $run: $screen\'s match found with the keyboard '
          'up shows once the keyboard closes', (tester) async {
        await pumpApp(
          tester,
          size: const Size(568, 320),
          scale: scale,
          textSize: textSize,
          locale: locale,
        );
        if (screen == DrawScreen) {
          await openDrawCanvas(tester);
        } else {
          await chatAboutBoats(tester, l10n);
        }
        await tester.tap(findTooltip(l10n.commonSearch).hitTestable());
        await tester.pumpAndSettle();
        tester.view.viewInsets = const FakeViewPadding(bottom: 210);
        await tester.pumpAndSettle();
        await tester.enterText(findField, 'boat');
        await tester.pumpAndSettle();
        tester.view.resetViewInsets();
        await tester.pumpAndSettle();
        expect(find.text('2/2'), findsOneWidget);
        final match = currentMatch(tester);
        final list = listRect(tester);
        expect(
          match.top,
          greaterThanOrEqualTo(tester.getRect(findBar).bottom - 0.01),
        );
        expect(match.top, greaterThanOrEqualTo(list.top - 0.01));
        expect(match.bottom, lessThanOrEqualTo(list.bottom + 0.01));
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final screen in const [DrawScreen, ChatScreen]) {
    final model = screen == DrawScreen ? 'GPT Image' : 'GPT Test';
    testWidgets('a roomy phone (390×844) keeps $screen\'s header with Search '
        'open', (tester) async {
      const locale = Locale('en');
      final l10n = lookupAppLocalizations(locale);
      await pumpApp(
        tester,
        size: const Size(390, 844),
        scale: 2,
        textSize: 20,
        locale: locale,
      );
      if (screen == DrawScreen) {
        await openDrawCanvas(tester);
      } else {
        await chatAboutBoats(tester, l10n);
      }
      await openSearch(tester, l10n);
      expect(visible(tester, modelRow(screen, model)), isTrue);
      expect(visible(tester, toolbar(screen, l10n)), isTrue);
    });
  }

  // The Workshop on a phone on its side already folds its header rows to
  // the toolbar while a keyboard is up (AGT-30), and with the keyboard down
  // its Search leaves the page plenty, but the toolbar alone left Search's
  // field under Gboard: it folds too while Search has that keyboard.
  group('Workshop', () {
    late AppDatabase db;
    late ProviderContainer c;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      await markWorkshopIntroSeen(db);
      c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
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

    for (final (scale, textSize) in const [(1.0, 14.0), (2.0, 20.0)]) {
      testWidgets('568×320, ×${scale.toInt()} Text size ${textSize.toInt()}: '
          'with the keyboard up for its Search the field shows above it; the '
          'toolbar returns with the keyboard', (tester) async {
        tester.view.physicalSize = const Size(568, 320);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: statusBar);
        tester.view.viewPadding = const FakeViewPadding(top: statusBar);
        addTearDown(tester.view.reset);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.runAsync(() async {
          await c.read(uiTextSizeProvider.notifier).set(textSize);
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
            (1, Role.user, 'Keep the boat questions short.'),
            (2, Role.assistant, 'Done: each boat question stays short.'),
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
          await c.read(providersControllerProvider.future);
          await c.read(agentRegistryProvider.future);
        });
        await tester.pumpWidget(
          l10nProviderHost(c, const WorkshopScreen(sessionId: 'w1')),
        );
        await tester.pumpAndSettle();
        final l10n = lookupAppLocalizations(const Locale('en'));
        final back = find.byType(TopBarBackButton);
        expect(back, findsOneWidget);
        await tester.tap(findTooltip(l10n.commonSearch));
        await tester.pumpAndSettle();
        tester.view.viewInsets = const FakeViewPadding(bottom: 210);
        await tester.pumpAndSettle();
        await tester.enterText(findField, 'boat');
        await tester.pumpAndSettle();
        final line = tester.getRect(
          find.descendant(of: findField, matching: find.byType(EditableText)),
        );
        expect(line.top, greaterThanOrEqualTo(statusBar - 0.01));
        expect(line.bottom, lessThanOrEqualTo(110.01));
        expect(back, findsNothing, reason: 'the toolbar folded');
        expect(
          find.descendant(of: findBar, matching: findTooltip(l10n.actionClose)),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        tester.view.resetViewInsets();
        await tester.pumpAndSettle();
        expect(back, findsOneWidget);
        expect(findBar, findsOneWidget, reason: 'Search stays open');
      });
    }
  });
}
