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
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/composer_shell.dart';
import 'package:drift/native.dart';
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

const _en = Locale('en');

/// A phone on its side with the on-screen keyboard up (DRAW-28 line 4,
/// AGT-30 line 2, Android 15 emulator with Gboard): Draw at 568×320, OS
/// text ×2 and Text size 20 had its prompt box wholly under the keyboard,
/// only the toolbar and the top of the model row above it. Chat got a
/// two-stage fold for this (CHK-13.3 / F0): while an on-screen keyboard is
/// up in a window too short for the header, the model row folds first, then
/// the toolbar if the box's field still wouldn't show whole. Draw and the
/// Workshop now follow the same rule ([KeyboardFold]); everything returns
/// when the keyboard closes, and a roomy window or a hardware keyboard folds
/// nothing. (Agent Test's cases went with agent Test: owner, 2026-11-16,
/// request 31.)
///
/// The windows are the emulators' (status bar 24 dp): 568×320 with Gboard
/// 210 dp tall, 640×360 with 235 dp. The fonts a phone draws with
/// (support/real_fonts.dart).
void main() {
  setUpAll(loadRealFonts);

  const statusBar = 24.0;
  const windows = [(Size(568, 320), 210.0), (Size(640, 360), 235.0)];
  const sizes = [(1.0, 14.0), (1.0, 20.0), (2.0, 14.0), (2.0, 20.0)];

  void setWindow(WidgetTester tester, Size size, double scale) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: statusBar);
    tester.view.viewPadding = const FakeViewPadding(top: statusBar);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  /// Focuses [field] and opens an on-screen keyboard [height] tall.
  Future<void> openKeyboard(
    WidgetTester tester,
    Finder field,
    double height,
  ) async {
    await tester.tap(field);
    await tester.pumpAndSettle();
    tester.view.viewInsets = FakeViewPadding(bottom: height);
    await tester.pumpAndSettle();
  }

  Future<void> closeKeyboard(WidgetTester tester) async {
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
  }

  Finder appBarOf(Type screen) => find
      .descendant(of: find.byType(screen), matching: find.byType(AppBar))
      .first;

  /// The text typed into [field], as drawn (its glyphs' boxes): whole below
  /// the app bar and above the keyboard.
  void expectTypedShows(
    WidgetTester tester,
    Type screen,
    Finder field,
    double keyboardTop,
  ) {
    final editable = tester
        .state<EditableTextState>(
          find.descendant(of: field, matching: find.byType(EditableText)).first,
        )
        .renderEditable;
    final text = editable.text!.toPlainText();
    expect(text, isNotEmpty);
    final drawn = editable
        .getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: text.length),
        )
        .map((b) => b.toRect())
        .reduce((a, b) => a.expandToInclude(b))
        .shift(editable.localToGlobal(Offset.zero));
    expect(
      drawn.top,
      greaterThanOrEqualTo(tester.getRect(appBarOf(screen)).bottom - 0.01),
      reason: 'the typed text is not under the header',
    );
    expect(
      drawn.bottom,
      lessThanOrEqualTo(keyboardTop + 0.01),
      reason: 'the typed text is not under the keyboard',
    );
  }

  /// The gap under a composer's box: its padding's foot.
  double footGap(WidgetTester tester, Type screen) {
    final padding = tester.widget<Padding>(
      find
          .ancestor(
            of: find.descendant(
              of: find.byType(screen),
              matching: find.byType(ComposerShell),
            ),
            matching: find.byType(Padding),
          )
          .first,
    );
    return padding.padding.resolve(TextDirection.ltr).bottom;
  }

  group('Draw', () {
    late ProviderContainer container;

    Future<void> pumpDraw(
      WidgetTester tester, {
      required Size size,
      required double scale,
      required double textSize,
      required bool pictures,
      String route = '/draw',
    }) async {
      setWindow(tester, size, scale);
      tester.platformDispatcher.localesTestValue = [_en];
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
          secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
        ],
      );
      addTearDown(container.dispose);
      if (pictures) {
        await db.customStatement(
          'INSERT INTO attachments (id, path, mime, bytes, created_at, '
          "ref_count) VALUES ('f1', 'data:image/png;base64,$_png', "
          "'image/png', 1, 0, 2)",
        );
        for (var i = 0; i < 2; i++) {
          await container
              .read(drawingsRepoProvider)
              .insert(
                Drawing(
                  id: 'att$i.0',
                  sessionId: 'd1',
                  prompt: 'a boat on the lake $i',
                  modelRef: 'p1/m2',
                  attachmentId: 'f1',
                  createdAt: 100 + i,
                  request: {'prompt': 'a boat on the lake $i', 'n': 1},
                ),
              );
        }
      }
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const BuddyApp(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => container.read(uiTextSizeProvider.notifier).set(textSize),
      );
      await tester.pumpAndSettle();
      container.read(routerProvider).go(route);
      await tester.pumpAndSettle();
      if (pictures) {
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
    }

    final field = find.descendant(
      of: find.byType(DrawScreen),
      matching: find.byType(TextField),
    );
    final l10n = lookupAppLocalizations(_en);
    final modelRow = find.descendant(
      of: appBarOf(DrawScreen),
      matching: find.text('GPT Image'),
    );
    final toolbar = find.descendant(
      of: appBarOf(DrawScreen),
      matching: findTooltip(l10n.chatHistory),
    );

    // At 568×320 with OS text ×2 and Text size 20 Gboard leaves 86 px under
    // the status bar, and the box with the 16 px gap under it is a few px
    // taller (Chat's and Draw's field top at 19 px, the Workshop's typed
    // text 6 px under the status bar): with the model row and the toolbar
    // folded, the gap folds too (coordinator, 2026-11-11).
    for (final (screen, route) in const [
      (ChatScreen, '/chat'),
      (DrawScreen, '/draw'),
    ]) {
      final box = find.descendant(
        of: find.byType(screen),
        matching: find.byType(TextField),
      );
      testWidgets('568×320, ×2 Text size 20: with a 210 px keyboard '
          '$screen\'s gap under the box folds and its field and typed text '
          'are wholly below the status bar; the gap returns when it closes', (
        tester,
      ) async {
        await pumpDraw(
          tester,
          size: const Size(568, 320),
          scale: 2,
          textSize: 20,
          pictures: true,
          route: route,
        );
        expect(footGap(tester, screen), AppSpacing.md);
        await openKeyboard(tester, box.first, 210);
        expect(tester.takeException(), isNull);
        expect(tester.getRect(appBarOf(screen)).bottom, statusBar);
        expect(footGap(tester, screen), 0);
        await tester.enterText(box.first, 'a boat');
        await tester.pumpAndSettle();
        expect(
          tester.getRect(box.first).top,
          greaterThanOrEqualTo(statusBar - 0.01),
        );
        expect(tester.getRect(box.first).bottom, lessThanOrEqualTo(110.01));
        expectTypedShows(tester, screen, box.first, 110);
        expect(footGap(tester, screen), 0);
        await closeKeyboard(tester);
        expect(footGap(tester, screen), AppSpacing.md);
        expect(tester.takeException(), isNull);
      });

      // Nothing else folds the gap: a keyboard that leaves the field room
      // (the toolbar folded or not), a hardware keyboard, a portrait phone.
      for (final (name, size, scale, textSize, keyboard) in const [
        ('640×360 ×1 Text size 14', Size(640, 360), 1.0, 14.0, 235.0),
        ('914×411 ×1 Text size 14', Size(914, 411), 1.0, 14.0, 261.0),
        ('390×844 ×2 Text size 20', Size(390, 844), 2.0, 20.0, 300.0),
        (
          '568×320 ×2 Text size 20, a hardware keyboard',
          Size(568, 320),
          2.0,
          20.0,
          0.0,
        ),
      ]) {
        testWidgets('$name: $screen keeps the gap under the box', (
          tester,
        ) async {
          await pumpDraw(
            tester,
            size: size,
            scale: scale,
            textSize: textSize,
            pictures: true,
            route: route,
          );
          await openKeyboard(tester, box.first, keyboard);
          expect(
            tester.widget<TextField>(box.first).focusNode!.hasFocus,
            isTrue,
          );
          expect(footGap(tester, screen), AppSpacing.md);
          expect(tester.takeException(), isNull);
        });
      }
    }

    for (final (size, keyboard) in windows) {
      final window = '${size.width.toInt()}×${size.height.toInt()}';
      for (final (scale, textSize) in sizes) {
        for (final pictures in const [false, true]) {
          final run =
              '$window, ×${scale.toInt()} Text size ${textSize.toInt()}, '
              '${pictures ? 'two pictures' : 'a new canvas'}';
          testWidgets('$run: with the keyboard up the prompt box shows above '
              'it; the header returns when it closes', (tester) async {
            await pumpDraw(
              tester,
              size: size,
              scale: scale,
              textSize: textSize,
              pictures: pictures,
            );
            expect(modelRow.hitTestable(), findsOneWidget);
            expect(toolbar.hitTestable(), findsOneWidget);
            final header = tester.getRect(appBarOf(DrawScreen)).bottom;

            await openKeyboard(tester, field.first, keyboard);
            expect(tester.takeException(), isNull);
            final top = size.height - keyboard;
            expect(modelRow.hitTestable(), findsNothing);
            await tester.enterText(field.first, 'a boat');
            await tester.pumpAndSettle();
            expectTypedShows(tester, DrawScreen, field.first, top);
            expect(
              tester.widget<TextField>(field.first).focusNode!.hasFocus,
              isTrue,
            );

            await closeKeyboard(tester);
            expect(modelRow.hitTestable(), findsOneWidget);
            expect(toolbar.hitTestable(), findsOneWidget);
            expect(tester.getRect(appBarOf(DrawScreen)).bottom, header);
            expect(find.text('a boat'), findsOneWidget);
            expect(tester.takeException(), isNull);
          });
        }
      }

      testWidgets('$window: the prompt box\'s focus without a keyboard (a '
          'hardware keyboard) folds nothing', (tester) async {
        await pumpDraw(
          tester,
          size: size,
          scale: 2,
          textSize: 20,
          pictures: true,
        );
        final header = tester.getRect(appBarOf(DrawScreen)).bottom;
        await tester.tap(field.first);
        await tester.pumpAndSettle();
        expect(modelRow.hitTestable(), findsOneWidget);
        expect(tester.getRect(appBarOf(DrawScreen)).bottom, header);
      });
    }

    testWidgets('a 390×844 phone in portrait keeps Draw\'s header with the '
        'keyboard up', (tester) async {
      await pumpDraw(
        tester,
        size: const Size(390, 844),
        scale: 2,
        textSize: 20,
        pictures: true,
      );
      final header = tester.getRect(appBarOf(DrawScreen)).bottom;
      await openKeyboard(tester, field.first, 300);
      expect(modelRow.hitTestable(), findsOneWidget);
      expect(toolbar.hitTestable(), findsOneWidget);
      expect(tester.getRect(appBarOf(DrawScreen)).bottom, header);
      await tester.enterText(field.first, 'a boat');
      await tester.pumpAndSettle();
      expectTypedShows(tester, DrawScreen, field.first, 844 - 300);
    });
  });

  group('the Workshop', () {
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

    Future<void> pump(
      WidgetTester tester,
      Widget screen, {
      required Size size,
      required double scale,
      required double textSize,
    }) async {
      setWindow(tester, size, scale);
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
        await c.read(providersControllerProvider.future);
        await c.read(agentRegistryProvider.future);
      });
      await tester.pumpWidget(
        l10nProviderHost(c, screen, theme: l10nTheme(themeSize: textSize)),
      );
      await tester.pumpAndSettle();
    }

    final workshopField = find.descendant(
      of: find.byType(ChatInputBar),
      matching: find.byType(TextField),
    );
    final l10n = lookupAppLocalizations(_en);

    for (final (size, keyboard) in windows) {
      final window = '${size.width.toInt()}×${size.height.toInt()}';
      for (final (scale, textSize) in sizes) {
        final run = '$window, ×${scale.toInt()} Text size ${textSize.toInt()}';
        testWidgets('$run: with the keyboard up the Workshop\'s typed line '
            'shows below its header and above the keyboard; the toolbar '
            'returns when it closes', (tester) async {
          await pump(
            tester,
            const WorkshopScreen(sessionId: 'w1'),
            size: size,
            scale: scale,
            textSize: textSize,
          );
          // The toolbar, by its New session button: the Workshop has no
          // title, as Chat (owner, 2026-11-16).
          final toolbar = find.descendant(
            of: appBarOf(WorkshopScreen),
            matching: findTooltip(l10n.workshopNewSession),
          );
          expect(toolbar, findsOneWidget);
          final header = tester.getRect(appBarOf(WorkshopScreen)).bottom;

          await openKeyboard(tester, workshopField, keyboard);
          expect(tester.takeException(), isNull);
          final top = size.height - keyboard;
          await tester.enterText(workshopField, 'Shorter?');
          await tester.pumpAndSettle();
          expectTypedShows(tester, WorkshopScreen, workshopField, top);
          expect(
            tester.widget<TextField>(workshopField).focusNode!.hasFocus,
            isTrue,
          );

          await closeKeyboard(tester);
          expect(toolbar, findsOneWidget);
          expect(tester.getRect(appBarOf(WorkshopScreen)).bottom, header);
          expect(find.text('Shorter?'), findsOneWidget);
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('568×320, ×2 Text size 20: with a 210 px keyboard the '
        'Workshop\'s gap under the box folds and its field and typed text are '
        'wholly below the status bar; the gap returns when it closes', (
      tester,
    ) async {
      await pump(
        tester,
        const WorkshopScreen(sessionId: 'w1'),
        size: const Size(568, 320),
        scale: 2,
        textSize: 20,
      );
      expect(footGap(tester, WorkshopScreen), AppSpacing.md);
      await openKeyboard(tester, workshopField, 210);
      await tester.enterText(workshopField, 'Shorter?');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.getRect(appBarOf(WorkshopScreen)).bottom, statusBar);
      expect(footGap(tester, WorkshopScreen), 0);
      expect(
        tester.getRect(workshopField).top,
        greaterThanOrEqualTo(statusBar - 0.01),
      );
      expect(tester.getRect(workshopField).bottom, lessThanOrEqualTo(110.01));
      expectTypedShows(tester, WorkshopScreen, workshopField, 110);
      await closeKeyboard(tester);
      expect(footGap(tester, WorkshopScreen), AppSpacing.md);
      expect(tester.takeException(), isNull);
    });

    for (final (name, size, scale, textSize, keyboard) in const [
      ('640×360 ×1 Text size 14', Size(640, 360), 1.0, 14.0, 235.0),
      ('390×844 ×2 Text size 20', Size(390, 844), 2.0, 20.0, 300.0),
      (
        '568×320 ×2 Text size 20, a hardware keyboard',
        Size(568, 320),
        2.0,
        20.0,
        0.0,
      ),
    ]) {
      testWidgets('$name: the Workshop keeps the gap under the box', (
        tester,
      ) async {
        await pump(
          tester,
          const WorkshopScreen(sessionId: 'w1'),
          size: size,
          scale: scale,
          textSize: textSize,
        );
        await openKeyboard(tester, workshopField, keyboard);
        expect(
          tester.widget<TextField>(workshopField).focusNode!.hasFocus,
          isTrue,
        );
        expect(footGap(tester, WorkshopScreen), AppSpacing.md);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
