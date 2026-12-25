import 'dart:math';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart' show ChatMessage;
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/voice/mic_button.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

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

final _en = lookupAppLocalizations(const Locale('en'));

/// CHAT-31.4 (owner, 2026-11-08): with room for three lines of conversation
/// above the message box Chat looks as before; without it the conversation
/// and the box scroll as one page, which opens at the box.
///
/// The fonts a phone draws with (support/real_fonts.dart), so each window,
/// keyboard and text below reaches its layout as on a phone (IMP-14).
void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  setUpAll(() => loadRealFonts(materialIcons: true));

  /// The app (real router and shell) with one chat model, in a [size] window
  /// under a 24 px status bar, at OS text [scale] and Buddy's Text size
  /// [textSize], in the OS language [locale].
  Future<void> pumpChat(
    WidgetTester tester, {
    required Size size,
    double scale = 1.0,
    double? textSize,
    Locale locale = const Locale('en'),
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
        llmServiceProvider.overrideWithValue(_FakeLlm()),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    if (textSize != null) {
      await tester.runAsync(
        () => container.read(uiTextSizeProvider.notifier).set(textSize),
      );
      await tester.pumpAndSettle();
    }
  }

  final composer = find.byType(ChatInputBar);
  final field = find.descendant(of: composer, matching: find.byType(TextField));
  final conversation = find.byType(FollowingListView<ChatMessage>);
  final page = find.descendant(
    of: conversation,
    matching: find.byType(CustomScrollView),
  );

  /// The body below Chat's header.
  Rect body(WidgetTester tester) {
    final scaffold = find
        .descendant(
          of: find.byType(ChatScreen),
          matching: find.byType(Scaffold),
        )
        .first;
    final bar = find.descendant(of: scaffold, matching: find.byType(AppBar));
    final rect = tester.getRect(scaffold);
    return Rect.fromLTRB(
      rect.left,
      tester.getRect(bar).bottom,
      rect.right,
      rect.bottom,
    );
  }

  /// Whether all of [finder] shows between [top] (Chat's header) and the
  /// bottom of Chat's body; with [start], only its first line need show.
  bool shows(
    WidgetTester tester,
    Finder finder, {
    double? top,
    bool start = false,
  }) {
    if (finder.evaluate().isEmpty) return false;
    final rect = tester.getRect(finder);
    final area = body(tester);
    final bottom = start ? rect.top + 1 : rect.bottom;
    return rect.top >= (top ?? area.top) - 0.01 && bottom <= area.bottom + 0.01;
  }

  /// Whether the message box is part of the conversation's scroll.
  bool onePage() => find
      .ancestor(
        of: find.byType(ChatInputBar, skipOffstage: false),
        matching: find.byType(CustomScrollView, skipOffstage: false),
      )
      .evaluate()
      .isNotEmpty;

  Future<void> send(WidgetTester tester, String text) async {
    await tester.enterText(field, text);
    await tester.pumpAndSettle();
    final button = findTooltip(_en.actionSend);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 15));
    }
    await tester.pumpAndSettle();
  }

  /// Drags the page down by [dy], toward the conversation's start.
  Future<void> scrollUp(WidgetTester tester, double dy) async {
    await tester.drag(page, Offset(0, dy));
    await tester.pumpAndSettle();
  }

  for (final textSize in [null, UiTextSizeNotifier.maxSize]) {
    testWidgets('CHAT-31.4: a phone on its side at the largest system text '
        '${textSize == null ? '' : 'and Text size 20 '}scrolls Chat as one '
        'page that opens at the message box, with nothing cut', (tester) async {
      await pumpChat(
        tester,
        size: const Size(568, 320),
        scale: 2.0,
        textSize: textSize,
      );
      // The conversation not started yet fits the same way.
      expect(tester.takeException(), isNull);
      expect(
        tester.getRect(composer).bottom,
        moreOrLessEquals(body(tester).bottom),
      );

      await send(tester, 'How do I say good morning?');
      expect(tester.takeException(), isNull);
      expect(onePage(), isTrue);
      // The box shows first, at the foot of the window…
      expect(
        tester.getRect(composer).bottom,
        moreOrLessEquals(body(tester).bottom),
      );
      // …and scrolling up reads the conversation from its start.
      await scrollUp(tester, 2000);
      expect(
        shows(tester, find.text('How do I say good morning?'), start: true),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('CHAT-31.4: a phone on its side at the default text scrolls as '
      'one page too, and a tall window keeps the box below the conversation', (
    tester,
  ) async {
    await pumpChat(tester, size: const Size(568, 320));
    await send(tester, 'How do I say good morning?');
    expect(onePage(), isTrue);
    expect(
      tester.getRect(composer).bottom,
      moreOrLessEquals(body(tester).bottom),
    );
    expect(shows(tester, composer), isTrue);

    // The same Chat in a phone's tall window: the box below the conversation,
    // which fills the rest and scrolls on its own.
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    expect(onePage(), isFalse);
    expect(
      tester.getRect(composer).bottom,
      moreOrLessEquals(body(tester).bottom),
    );
    // The list ends 8 px above the box, where the gap was.
    expect(
      tester.getRect(page).bottom,
      moreOrLessEquals(tester.getRect(composer).top - 8),
    );
    expect(tester.getRect(page).top, moreOrLessEquals(body(tester).top));
    expect(tester.takeException(), isNull);
  });

  group('CHAT-31.4: in the one page of a phone on its side', () {
    Future<void> pumpConversation(WidgetTester tester) async {
      await pumpChat(tester, size: const Size(568, 320));
      await send(tester, 'First: are apples sweet?');
      await send(tester, 'Second: and pears?');
      await send(tester, 'Third: apples again, the green ones.');
      expect(onePage(), isTrue);
    }

    testWidgets('Search finds and shows each match', (tester) async {
      await pumpConversation(tester);
      await tester.tap(findTooltip(_en.commonSearch));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(FindBar),
          matching: find.byType(TextField),
        ),
        'apples',
      );
      await tester.pumpAndSettle();
      final top = tester.getRect(find.byType(FindBar)).bottom;
      expect(find.text('2/2'), findsOneWidget);
      expect(onePage(), isTrue);
      expect(
        shows(
          tester,
          find.text('Third: apples again, the green ones.'),
          top: top,
        ),
        isTrue,
      );

      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('1/2'), findsOneWidget);
      expect(
        shows(tester, find.text('First: are apples sweet?'), top: top),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('Outline goes to the prompt chosen', (tester) async {
      await pumpConversation(tester);
      await tester.tap(findTooltip(_en.chatOutline));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(ListTile),
          matching: find.text('First: are apples sweet?'),
        ),
      );
      await tester.pumpAndSettle();
      expect(shows(tester, find.text('First: are apples sweet?')), isTrue);
      expect(shows(tester, composer), isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Scroll to latest message returns to the end of the page and '
        'its box', (tester) async {
      await pumpConversation(tester);
      final latest = findTooltip(_en.conversationScrollToBottom);
      final position = tester
          .state<ScrollableState>(
            find.descendant(of: page, matching: find.byType(Scrollable)).first,
          )
          .position;
      expect(latest, findsNothing);

      await scrollUp(tester, 300);
      expect(shows(tester, composer), isFalse);
      expect(latest, findsOneWidget);

      await tester.tap(latest);
      await tester.pumpAndSettle();
      expect(latest, findsNothing);
      expect(position.pixels, position.maxScrollExtent);
      expect(shows(tester, composer), isTrue);
      expect(
        tester.getRect(composer).bottom,
        moreOrLessEquals(body(tester).bottom),
      );
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('CHAT-31.4: a keyboard that leaves too little room makes Chat '
      'one page; the box keeps its focus and text, and shows', (tester) async {
    await pumpChat(tester, size: const Size(320, 568));
    await send(tester, 'How do I say good morning?');
    expect(onePage(), isFalse);
    await tester.tap(field);
    await tester.enterText(field, 'And good night?');
    await tester.pumpAndSettle();
    final focus = tester.widget<TextField>(field).focusNode!;
    expect(focus.hasFocus, isTrue);

    // A 340 px keyboard leaves the conversation 70 px above the box, less
    // than its three lines (a 300 px one leaves 112, enough).
    tester.view.viewInsets = const FakeViewPadding(bottom: 340);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(onePage(), isTrue);
    expect(focus.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);
    expect(find.text('And good night?'), findsOneWidget);
    expect(shows(tester, field), isTrue);

    // Closing it puts the box back below the conversation, still focused.
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(onePage(), isFalse);
    expect(focus.hasFocus, isTrue);
    expect(find.text('And good night?'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('CHAT-31.4: after a search, a keyboard opening for the message '
      'box shows the box\'s foot in the one page (AGT-31.10)', (tester) async {
    await pumpChat(
      tester,
      size: const Size(320, 568),
      textSize: UiTextSizeNotifier.maxSize,
    );
    await send(tester, 'First: are apples sweet?');
    await send(tester, 'Second: and pears?');
    await tester.tap(findTooltip(_en.commonSearch));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byType(FindBar),
        matching: find.byType(TextField),
      ),
      'apples',
    );
    await tester.pumpAndSettle();
    // The match is read back, so the conversation no longer follows its end.
    final box = find.descendant(
      of: find.byType(ChatInputBar, skipOffstage: false),
      matching: find.byType(TextField, skipOffstage: false),
    );
    await tester.ensureVisible(box);
    await tester.pumpAndSettle();
    await tester.tap(box);
    await tester.pumpAndSettle();

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(onePage(), isTrue);
    expect(tester.widget<TextField>(box).focusNode!.hasFocus, isTrue);
    expect(
      tester.getRect(composer).bottom,
      moreOrLessEquals(body(tester).bottom),
    );
    expect(tester.takeException(), isNull);
  });

  group('REG-235: in the one page of a phone on its side', () {
    final latest = findTooltip(_en.conversationScrollToBottom);
    // Found while scrolled out of view too.
    final mic = find.descendant(
      of: find.byType(ChatInputBar, skipOffstage: false),
      matching: find.byType(MicButton, skipOffstage: false),
    );
    final box = find.descendant(
      of: find.byType(ChatInputBar, skipOffstage: false),
      matching: find.byType(TextField, skipOffstage: false),
    );

    /// Whether the message box's foot is at the body's foot, with all of its
    /// field showing unless [wholeField] is false (a box taller than the page
    /// shows its foot, where its field's newest line is).
    void expectBoxAtFoot(WidgetTester tester, {bool wholeField = true}) {
      expect(
        tester.getRect(composer).bottom,
        moreOrLessEquals(body(tester).bottom),
      );
      if (wholeField) expect(shows(tester, field), isTrue);
    }

    /// The microphone's Pause/Language/Stop row, published to the box's panel
    /// as [MicButton] publishes it while recording, or none.
    Future<void> recordingRow(WidgetTester tester, {required bool show}) async {
      final button = tester.widget<MicButton>(mic);
      button.controlsNotifier!.value = show
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final icon in [Icons.pause, Icons.language, Icons.stop])
                  IconButton(onPressed: () {}, icon: Icon(icon)),
              ],
            )
          : null;
      await tester.pumpAndSettle();
    }

    /// 30 dictated words, written into the box one at a time as [MicButton]
    /// writes them.
    Future<void> dictate(WidgetTester tester) async {
      final button = tester.widget<MicButton>(mic);
      final words = <String>[];
      for (var i = 1; i <= 30; i++) {
        words.add('word$i');
        final text = words.join(' ');
        button.controller.text = text;
        button.controller.selection = TextSelection.collapsed(
          offset: text.length,
        );
        button.onRevealCaret!();
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
    }

    /// Searches and closes the search: the match is read back, so the
    /// conversation no longer follows its end.
    Future<void> readBack(WidgetTester tester) async {
      await tester.tap(findTooltip(_en.commonSearch));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(FindBar),
          matching: find.byType(TextField),
        ),
        'apples',
      );
      await tester.pumpAndSettle();
      await tester.tap(findTooltip(_en.commonSearch));
      await tester.pumpAndSettle();
    }

    for (final scale in [1.0, 2.0]) {
      testWidgets('the message box keeps its foot at the window\'s foot as + '
          'opens and closes, the recording row comes and goes and dictation '
          'adds lines (OS text x$scale)', (tester) async {
        await pumpChat(tester, size: const Size(568, 320), scale: scale);
        await send(tester, 'How do I say good morning?');
        expect(onePage(), isTrue);
        expectBoxAtFoot(tester);

        await tester.tap(findTooltip(_en.chatAddAttachment));
        await tester.pumpAndSettle();
        expectBoxAtFoot(tester);
        final close = findTooltip(_en.chatCloseAttachmentMenu);
        expect(shows(tester, close), isTrue);
        await tester.tap(close);
        await tester.pumpAndSettle();
        expectBoxAtFoot(tester);

        await tester.tap(field);
        await tester.pumpAndSettle();
        await recordingRow(tester, show: true);
        expectBoxAtFoot(tester);
        await dictate(tester);
        expectBoxAtFoot(tester, wholeField: false);
        expect(find.textContaining('word30'), findsOneWidget);
        await recordingRow(tester, show: false);
        expectBoxAtFoot(tester, wholeField: false);
        expect(latest, findsNothing);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('after a search, + growing the box into the page of a window '
        'with room for the conversation without it shows the box\'s foot', (
      tester,
    ) async {
      await pumpChat(tester, size: const Size(568, 400));
      await send(tester, 'First: are apples sweet?');
      await send(tester, 'Second: and pears?');
      expect(onePage(), isFalse);
      await readBack(tester);

      await tester.tap(findTooltip(_en.chatAddAttachment));
      await tester.pumpAndSettle();
      expect(onePage(), isTrue);
      expectBoxAtFoot(tester);
      expect(shows(tester, findTooltip(_en.chatCloseAttachmentMenu)), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a reader who scrolled up stays where they are as the box '
        'grows', (tester) async {
      await pumpChat(tester, size: const Size(568, 320));
      await send(tester, 'First: are apples sweet?');
      await send(tester, 'Second: and pears?');
      await tester.tap(field);
      await tester.pumpAndSettle();
      await scrollUp(tester, 300);
      expect(shows(tester, composer), isFalse);
      expect(latest, findsOneWidget);
      final position = tester
          .state<ScrollableState>(
            find.descendant(of: page, matching: find.byType(Scrollable)).first,
          )
          .position;
      final offset = position.pixels;

      await recordingRow(tester, show: true);
      await dictate(tester);
      expect(position.pixels, offset);
      expect(latest, findsOneWidget);

      await tester.tap(latest);
      await tester.pumpAndSettle();
      expectBoxAtFoot(tester, wholeField: false);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Scroll to latest message shows when the page\'s end moves '
        'below the window without a scroll, unless its strip is too short', (
      tester,
    ) async {
      await pumpChat(tester, size: const Size(568, 360));
      await send(tester, 'First: are apples sweet?');
      await send(tester, 'Second: and pears?');
      expect(onePage(), isTrue);
      await readBack(tester);
      // Going back to the box doesn't make the page follow again.
      await tester.ensureVisible(box);
      await tester.pumpAndSettle();
      expectBoxAtFoot(tester);
      expect(latest, findsNothing);

      tester.view.physicalSize = const Size(568, 300);
      await tester.pumpAndSettle();
      expect(onePage(), isTrue);
      expect(
        tester.getRect(composer).bottom,
        greaterThan(body(tester).bottom + 1),
      );
      // AGT-38.18 A: this strip no longer has room for the button and two
      // lines. Restore enough height, still below the original page's foot,
      // to keep REG-235's no-scroll affordance check in a roomy strip.
      expect(latest, findsNothing);
      tester.view.physicalSize = const Size(568, 330);
      await tester.pumpAndSettle();
      expect(latest, findsOneWidget);
      await tester.tap(latest);
      await tester.pumpAndSettle();
      expectBoxAtFoot(tester);
      expect(tester.takeException(), isNull);
    });
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('CHAT-32.4: on a 320 px phone at OS text x2 the empty '
        'greeting keeps 32 px from the edges and centres its lines '
        '(${locale.languageCode})', (tester) async {
      await pumpChat(
        tester,
        size: const Size(320, 568),
        scale: 2.0,
        locale: locale,
      );
      final greeting = find.text(
        lookupAppLocalizations(locale).chatEmptyGreeting,
      );
      final rect = tester.getRect(greeting);
      expect(rect.left, greaterThanOrEqualTo(32));
      expect(rect.right, lessThanOrEqualTo(320 - 32));

      // Each line's glyphs, whitespace aside, sit as far from the
      // paragraph's left as from its right.
      final paragraph = tester.renderObject<RenderParagraph>(greeting);
      final text = paragraph.text.toPlainText();
      final lines = <double, (double, double)>{};
      for (var i = 0; i < text.length; i++) {
        if (text[i].trim().isEmpty) continue;
        final glyph = paragraph
            .getBoxesForSelection(
              TextSelection(baseOffset: i, extentOffset: i + 1),
            )
            .first;
        final line = lines[glyph.top];
        lines[glyph.top] = line == null
            ? (glyph.left, glyph.right)
            : (min(line.$1, glyph.left), max(line.$2, glyph.right));
      }
      expect(lines.length, greaterThan(1));
      for (final (left, right) in lines.values) {
        expect(left, moreOrLessEquals(paragraph.size.width - right));
      }
      expect(tester.takeException(), isNull);
    });
  }
}
