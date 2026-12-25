import 'dart:async';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/widgets/composer_shell.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:buddy/ui/widgets/growing_input_field.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// A real, decodable 1×1 greyscale PNG.
const String onePixelPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==';

const _prompts = [
  'First: a fox in the snow',
  'Second: a hare on the hill',
  'Third: a fox by the river',
];

final _en = lookupAppLocalizations(const Locale('en'));

/// DRAW-28.1 (owner, 2026-11-10): with room for three lines above the prompt
/// box Draw looks as before; without it the pictures and the box scroll as
/// one page, which opens at the box, as Chat does (CHAT-31.4).
void main() {
  /// The app (real router and shell) on Draw, with one image model and a
  /// canvas of [prompts] (opened when there are any), in a [size] window under
  /// a 24 px status bar, at OS text [scale] and Buddy's Text size [textSize],
  /// in the OS language [locale].
  Future<void> pumpDraw(
    WidgetTester tester, {
    required Size size,
    double scale = 1.0,
    double textSize = UiTextSizeNotifier.defaultSize,
    Locale locale = const Locale('en'),
    List<String> prompts = _prompts,
    bool imageModel = true,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24);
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
    if (imageModel) {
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
    }
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        // The mocked secure storage, not Linux's key file: Draw reads the
        // image model's key for its options.
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    addTearDown(container.dispose);
    await db.customStatement(
      'INSERT INTO attachments (id, path, mime, bytes, created_at, ref_count) '
      "VALUES ('f1', 'data:image/png;base64,$onePixelPngBase64', "
      "'image/png', 1, 0, ${prompts.length})",
    );
    for (var i = 0; i < prompts.length; i++) {
      await container
          .read(drawingsRepoProvider)
          .insert(
            Drawing(
              id: 'att$i.0',
              sessionId: 'd1',
              prompt: prompts[i],
              modelRef: 'p1/m2',
              attachmentId: 'f1',
              createdAt: 100 + i,
              request: {'prompt': prompts[i], 'n': 1},
            ),
          );
    }
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    if (textSize != UiTextSizeNotifier.defaultSize) {
      await tester.runAsync(
        () => container.read(uiTextSizeProvider.notifier).set(textSize),
      );
      await tester.pumpAndSettle();
    }
    container.read(routerProvider).go('/draw');
    await tester.pumpAndSettle();
    if (prompts.isNotEmpty) {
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

  final screen = find.byType(DrawScreen);
  // Draw's prompt box (its field, +, mic and Generate): Chat's message box
  // stays built on its own tab.
  final box = find.descendant(
    of: screen,
    matching: find.byType(ComposerShell, skipOffstage: false),
    skipOffstage: false,
  );
  final field = find.descendant(
    of: box,
    matching: find.byType(TextField, skipOffstage: false),
    skipOffstage: false,
  );
  final pictures = find.byType(FollowingListView<DrawAttempt>);
  final page = find.descendant(
    of: pictures,
    matching: find.byType(CustomScrollView),
  );

  /// What shows of Draw's body: below its header, above its foot and an open
  /// keyboard.
  Rect body(WidgetTester tester) {
    final scaffold = find
        .descendant(of: screen, matching: find.byType(Scaffold))
        .first;
    final bar = find.descendant(of: scaffold, matching: find.byType(AppBar));
    final rect = tester.getRect(scaffold);
    final view = tester.view;
    final keyboard =
        (view.physicalSize.height - view.viewInsets.bottom) /
        view.devicePixelRatio;
    return Rect.fromLTRB(
      rect.left,
      tester.getRect(bar).bottom,
      rect.right,
      rect.bottom < keyboard ? rect.bottom : keyboard,
    );
  }

  /// Whether all of [finder] shows between [top] (Draw's header) and the
  /// bottom of what shows of Draw's body; with [start], only its first line
  /// need show.
  bool shows(
    WidgetTester tester,
    Finder finder, {
    double? top,
    bool start = false,
  }) {
    if (finder.evaluate().isEmpty) return false;
    final rect = tester.getRect(finder.first);
    final area = body(tester);
    final bottom = start ? rect.top + 1 : rect.bottom;
    return rect.top >= (top ?? area.top) - 0.01 && bottom <= area.bottom + 0.01;
  }

  /// Whether the prompt box is on screen: all of it, or, in a page too short
  /// for it and the composer's own 16 px below it, its foot at the foot of
  /// the page with the rest above (a box taller than the page shows its foot
  /// first, CHAT-31.4). Where an on-screen keyboard has folded the header and
  /// the field still can't show whole, that gap folds too, with the box's
  /// hint on one line (KeyboardFold.foldsFootGap, coordinator, 2026-11-11):
  /// then the foot sits on the keyboard.
  bool boxShows(WidgetTester tester) {
    if (shows(tester, box)) return true;
    final rect = tester.getRect(box);
    final area = body(tester);
    final gapFolded = tester
        .widget<GrowingInputField>(
          find.descendant(of: box, matching: find.byType(GrowingInputField)),
        )
        .oneLineHint;
    final gap = gapFolded ? 0.0 : 16.0;
    return rect.height + gap > area.height &&
        (rect.bottom - (area.bottom - gap)).abs() < 0.01;
  }

  /// Whether the prompt box is part of the pictures' scroll.
  bool onePage() => find
      .ancestor(
        of: box,
        matching: find.byType(CustomScrollView, skipOffstage: false),
      )
      .evaluate()
      .isNotEmpty;

  /// Drags the page down by [dy], toward the first picture.
  Future<void> scrollUp(WidgetTester tester, double dy) async {
    await tester.drag(page, Offset(0, dy));
    await tester.pumpAndSettle();
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final textSize in const [14.0, 20.0]) {
      testWidgets('DRAW-28.2: foot-first prompt keeps all buttons above the '
          'keyboard (${locale.languageCode}, OS ×2, Text size $textSize)', (
        tester,
      ) async {
        await pumpDraw(
          tester,
          size: const Size(320, 568),
          scale: 2,
          textSize: textSize,
          locale: locale,
        );
        await tester.tap(field);
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        await tester.pumpAndSettle();
        expect(onePage(), isTrue);
        expect(boxShows(tester), isTrue);
        final buttons = find.descendant(
          of: box,
          matching: find.byType(IconButton),
        );
        expect(buttons, findsNWidgets(3));
        for (final button in buttons.evaluate()) {
          expect(
            shows(tester, find.byElementPredicate((e) => e == button)),
            isTrue,
            reason: 'Every Draw button must fit above the keyboard',
          );
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final scale in const [1.0, 2.0]) {
      for (final textSize in const [
        UiTextSizeNotifier.defaultSize,
        UiTextSizeNotifier.maxSize,
      ]) {
        final tag =
            '${locale.languageCode}, OS text ×${scale.toInt()}, Text size '
            '${textSize.toInt()}';

        testWidgets('DRAW-28.1: a phone on its side ($tag) opens Draw at the '
            'prompt box, with the pictures above it and nothing cut', (
          tester,
        ) async {
          await pumpDraw(
            tester,
            size: const Size(568, 320),
            scale: scale,
            textSize: textSize,
            locale: locale,
          );
          expect(tester.takeException(), isNull);
          expect(boxShows(tester), isTrue);
          // The pictures and the box make one page, open at its end.
          expect(onePage(), isTrue);
          final position = tester
              .state<ScrollableState>(
                find
                    .descendant(of: page, matching: find.byType(Scrollable))
                    .first,
              )
              .position;
          expect(position.pixels, moreOrLessEquals(position.maxScrollExtent));

          // Scrolling up reads the pictures from the first.
          await scrollUp(tester, 4000);
          expect(shows(tester, find.text(_prompts.first), start: true), isTrue);
          expect(tester.takeException(), isNull);
        });

        testWidgets('DRAW-28.1: a keyboard on a 320×568 phone ($tag) leaves '
            'the prompt box on screen, with its focus and text', (
          tester,
        ) async {
          await pumpDraw(
            tester,
            size: const Size(320, 568),
            scale: scale,
            textSize: textSize,
            locale: locale,
          );
          await tester.tap(field);
          await tester.enterText(field, 'A fox at night');
          await tester.pumpAndSettle();
          final focus = tester.widget<TextField>(field).focusNode!;
          expect(focus.hasFocus, isTrue);

          tester.view.viewInsets = const FakeViewPadding(bottom: 300);
          addTearDown(tester.view.resetViewInsets);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(boxShows(tester), isTrue);
          // The box's buttons and the newest line, where the caret is, show
          // whole below the header and above the keyboard (DRAW-28.2).
          final buttons = find.descendant(
            of: box,
            matching: find.byType(IconButton),
          );
          expect(buttons, findsNWidgets(3));
          for (final button in buttons.evaluate()) {
            expect(
              shows(tester, find.byElementPredicate((e) => e == button)),
              isTrue,
              reason: 'Every Draw button must fit above the keyboard',
            );
          }
          final editable = tester
              .state<EditableTextState>(
                find.descendant(of: field, matching: find.byType(EditableText)),
              )
              .renderEditable;
          final caret = MatrixUtils.transformRect(
            editable.getTransformTo(null),
            editable.getLocalRectForCaret(
              const TextPosition(offset: 'A fox at night'.length),
            ),
          );
          final area = body(tester);
          expect(
            caret.top >= area.top - 0.01 && caret.bottom <= area.bottom + 0.01,
            isTrue,
            reason: 'The newest line $caret must show in $area',
          );
          expect(focus.hasFocus, isTrue);
          expect(tester.testTextInput.hasAnyClients, isTrue);
          expect(find.text('A fox at night'), findsOneWidget);
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  for (final imageModel in [true, false]) {
    testWidgets('DRAW-28.1: a Draw with no pictures '
        '${imageModel ? '' : 'and no image model '}places its '
        '${imageModel ? 'greeting' : 'setup'} in the same page on a phone on '
        'its side at the largest text', (tester) async {
      await pumpDraw(
        tester,
        size: const Size(568, 320),
        scale: 2.0,
        textSize: UiTextSizeNotifier.maxSize,
        prompts: const [],
        imageModel: imageModel,
      );
      expect(tester.takeException(), isNull);
      expect(onePage(), isTrue);
      expect(boxShows(tester), isTrue);
      final empty = find.descendant(
        of: screen,
        matching: find.byType(EmptyConversationPage),
      );
      await tester.drag(empty, const Offset(0, 4000));
      await tester.pumpAndSettle();
      expect(
        shows(
          tester,
          find.text(imageModel ? _en.drawEmptyState : _en.drawNoModelTitle),
          start: true,
        ),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('DRAW-28.1: a tall window keeps the prompt box below the '
      'pictures, as before', (tester) async {
    await pumpDraw(tester, size: const Size(390, 844));
    expect(onePage(), isFalse);
    expect(shows(tester, box), isTrue);
    final list = find
        .descendant(of: pictures, matching: find.byType(Scrollable))
        .first;
    // The list fills the body above the 8 px gap and the box.
    expect(tester.getRect(list).top, moreOrLessEquals(body(tester).top));
    expect(
      tester.getRect(list).bottom,
      moreOrLessEquals(tester.getRect(box).top - 8),
    );
    expect(tester.takeException(), isNull);
  });

  group('DRAW-28.1: in the one page of a phone on its side', () {
    Future<void> pumpPage(WidgetTester tester) async {
      await pumpDraw(tester, size: const Size(568, 320));
      expect(onePage(), isTrue);
    }

    testWidgets('Search finds and shows each match', (tester) async {
      await pumpPage(tester);
      await tester.tap(findTooltip(_en.commonSearch));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(FindBar),
          matching: find.byType(TextField),
        ),
        'fox',
      );
      await tester.pumpAndSettle();
      final top = tester.getRect(find.byType(FindBar)).bottom;
      expect(find.text('2/2'), findsOneWidget);
      expect(onePage(), isTrue);
      expect(shows(tester, find.text(_prompts[2]), top: top), isTrue);

      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('1/2'), findsOneWidget);
      expect(shows(tester, find.text(_prompts[0]), top: top), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Outline goes to the prompt chosen', (tester) async {
      await pumpPage(tester);
      await tester.tap(findTooltip(_en.chatOutline));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(ListTile),
          matching: find.text(_prompts[0]),
        ),
      );
      await tester.pumpAndSettle();
      expect(shows(tester, find.text(_prompts[0])), isTrue);
      expect(shows(tester, box), isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Scroll to latest message returns to the end of the page and '
        'its prompt box', (tester) async {
      await pumpPage(tester);
      final latest = findTooltip(_en.conversationScrollToBottom);
      final position = tester
          .state<ScrollableState>(
            find.descendant(of: page, matching: find.byType(Scrollable)).first,
          )
          .position;
      expect(latest, findsNothing);

      await scrollUp(tester, 300);
      expect(shows(tester, box), isFalse);
      expect(latest, findsOneWidget);

      await tester.tap(latest);
      await tester.pumpAndSettle();
      expect(latest, findsNothing);
      expect(position.pixels, position.maxScrollExtent);
      expect(boxShows(tester), isTrue);
      expect(tester.takeException(), isNull);
    });
  });
}
