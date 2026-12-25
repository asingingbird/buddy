import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/features/agents/workshop/changes_pane.dart';
import 'package:buddy/features/agents/workshop/workshop_options_bar.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/models/model_setup_button.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart' show RenderEditable, RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// AGT-31.11 (owner, 2026-11-09): in a window too short for the narrow
/// Workshop's Conversation/Changes row, three lines of conversation and its
/// message box, everything below the top bar scrolls as one page that opens
/// at the box; the Changes tab follows the same rule; a roomy window looks as
/// before. A new session's page opens at its top (owner, 2026-11-15); a saved
/// one still opens at the box. The options and model bars are in the top bar,
/// as in Chat, and the Working on line over the box (owner, 2026-11-16).
void main() {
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

  /// A saved session whose request and reply mention follow-ups, for Search
  /// to find; with [proposal], the reply proposes an agent.
  Future<void> seedSession(WidgetTester tester, {bool proposal = false}) =>
      tester.runAsync(() async {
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
              message: Message(
                role: role,
                parts: [
                  TextPart(text),
                  if (proposal && role == Role.assistant)
                    const ProposalPart(
                      id: 'w1_p1',
                      summary: 'A coach that keeps follow-ups short.',
                      document: {
                        'format': 'buddy.agent/2',
                        'agent': {
                          'identity': {'name': 'Coach'},
                          'instructions': 'Ask one short follow-up at a time.',
                        },
                      },
                    ),
                ],
              ),
            ),
          );
        }
      });

  /// [screen] in a [size] window under a 24 px status bar, at OS text [scale]
  /// and Buddy's Text size [textSize].
  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    required Locale locale,
    Size size = const Size(568, 320),
    double scale = 2,
    double textSize = UiTextSizeNotifier.defaultSize,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.runAsync(() async {
      await c.read(uiTextSizeProvider.notifier).set(textSize);
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
    });
    await tester.pumpWidget(l10nProviderHost(c, screen, locale: locale));
    await tester.pumpAndSettle();
  }

  final box = find.byType(ChatInputBar);
  final options = find.byType(WorkshopOptionsBar);
  final model = find.text('Cloud Model');
  // The same, shown or scrolled away, in either tab.
  final anyBox = find.byType(ChatInputBar, skipOffstage: false);
  final anyOptions = find.byType(WorkshopOptionsBar, skipOffstage: false);
  final anyModel = find.text('Cloud Model', skipOffstage: false);

  /// Whether [finder] is in the Workshop's top bar.
  bool inBar(Finder finder) => find
      .descendant(of: find.byType(AppBar), matching: finder)
      .evaluate()
      .isNotEmpty;

  /// The window below the Workshop's toolbar.
  Rect body(WidgetTester tester) {
    final scaffold = find
        .descendant(
          of: find.byType(WorkshopScreen),
          matching: find.byType(Scaffold),
        )
        .first;
    return Rect.fromLTRB(
      0,
      tester.getRect(find.byType(AppBar)).bottom,
      tester.getRect(scaffold).right,
      tester.getRect(scaffold).bottom,
    );
  }

  /// Whether all of [finder] shows in [body], below [top] when given; with
  /// [start], only its first line need show.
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

  /// Whether [finder]'s widget in the conversation tab, or with [changes] in
  /// the Changes tab, is part of a scroll, shown or not.
  bool inPage(Finder finder, {bool changes = false}) {
    for (final element in finder.evaluate()) {
      var inChanges = false;
      var inScroll = false;
      element.visitAncestorElements((ancestor) {
        inChanges |= ancestor.widget is ChangesPane;
        inScroll |= ancestor.widget is ScrollView;
        return true;
      });
      if (inChanges == changes) return inScroll;
    }
    return false;
  }

  /// Drags the shown page by [dy] from its left edge, clear of the message
  /// box's field: down, toward its start, or with a negative [dy] up.
  Future<void> drag(WidgetTester tester, double dy) async {
    final area = body(tester);
    await tester.dragFrom(Offset(4, area.center.dy), Offset(0, dy));
    await tester.pumpAndSettle();
  }

  /// Drags the shown page down in short steps until [finder] shows (with
  /// [start], its first line).
  Future<void> scrollUpTo(
    WidgetTester tester,
    Finder finder, {
    bool start = false,
  }) async {
    for (var i = 0; i < 80 && !shows(tester, finder, start: start); i++) {
      await drag(tester, 24);
    }
    expect(shows(tester, finder, start: start), isTrue, reason: '$finder');
  }

  /// Drags the shown page up in short steps until [finder] shows: from the
  /// page's top, where it opens, toward the box.
  Future<void> scrollDownTo(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 80 && !shows(tester, finder); i++) {
      await drag(tester, -24);
    }
    expect(shows(tester, finder), isTrue, reason: '$finder');
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    final conversationTab = find.text(l10n.workshopConversation);
    final changesTab = find.text(l10n.workshopChanges);
    final anyConversationTab = find.text(
      l10n.workshopConversation,
      skipOffstage: false,
    );

    for (final textSize in const [
      UiTextSizeNotifier.defaultSize,
      UiTextSizeNotifier.maxSize,
    ]) {
      for (final saved in [false, true]) {
        testWidgets('AGT-31.11 a phone on its side at OS text x2 and Text size '
            '$textSize scrolls the Workshop\'s Conversation/Changes row and '
            'its ${saved ? 'saved' : 'new'} conversation with the message '
            'box as one page that opens at '
            '${saved ? 'the box' : 'its top'} (${locale.languageCode})', (
          tester,
        ) async {
          if (saved) await seedSession(tester);
          await pump(
            tester,
            saved
                ? const WorkshopScreen(sessionId: 'w1')
                : const WorkshopScreen(),
            locale: locale,
            textSize: textSize,
          );
          expect(tester.takeException(), isNull);
          // The top bar keeps the options and model bars, as Chat's; the row,
          // the conversation and the box with the Working on line over it
          // are the page. A saved conversation shows the box first, at the
          // foot of the window; a new session its top, the row whole below
          // the top bar (owner, 2026-11-15), and scrolling down reaches the
          // box.
          expect(body(tester).top, greaterThan(24 + kToolbarHeight));
          expect(inBar(options), isTrue);
          expect(inBar(model), isTrue);
          expect(inPage(anyOptions), isFalse);
          expect(inPage(anyConversationTab), isTrue);
          expect(inPage(anyBox), isTrue);
          expect(
            inPage(
              find.text(
                l10n.workshopWorkingOn(l10n.workshopNewAgent),
                skipOffstage: false,
              ),
            ),
            isTrue,
          );
          // At OS text ×2 the box may be taller than the room under the top
          // bar, as Chat's: its foot is at the window's foot.
          expect(shows(tester, conversationTab), !saved);
          // Down the page until the box's foot is at the window's foot (it
          // is not built while far below).
          bool boxAtFoot() =>
              anyBox.evaluate().isNotEmpty &&
              tester.getRect(anyBox).bottom <= 320.01;
          for (var i = 0; i < 80 && !saved && !boxAtFoot(); i++) {
            await drag(tester, -24);
          }
          expect(tester.getRect(box).bottom, moreOrLessEquals(320));
          // Scrolling up reaches the conversation, then the row.
          if (saved) {
            await scrollUpTo(
              tester,
              find.text('Keep the follow-up questions short.'),
              start: true,
            );
          }
          await scrollUpTo(tester, changesTab);
          await scrollUpTo(tester, conversationTab);
          // Changes, and back, from the row in the page.
          await tester.tap(changesTab);
          await tester.pumpAndSettle();
          expect(find.byType(ChangesPane), findsOneWidget);
          expect(inPage(anyConversationTab, changes: true), isTrue);
          expect(box, findsNothing);
          expect(tester.takeException(), isNull);
          // Changes opens at its top, its note below the row.
          expect(shows(tester, changesTab), isTrue);
          final note = find.text(l10n.workshopNoProposal);
          for (var i = 0; i < 60 && !shows(tester, note, start: true); i++) {
            await drag(tester, -24);
          }
          expect(shows(tester, note, start: true), isTrue);
          await scrollUpTo(tester, conversationTab);
          await tester.tap(conversationTab);
          await tester.pumpAndSettle();
          expect(find.byType(ChangesPane), findsNothing);
          // The conversation's page is where it was left.
          expect(shows(tester, changesTab), isTrue);
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('AGT-31.11 the Changes tab of a phone on its side at OS text '
        'x2 scrolls its proposal and buttons with the header rows and the '
        'Conversation/Changes row as one page (${locale.languageCode})', (
      tester,
    ) async {
      await seedSession(tester, proposal: true);
      await pump(
        tester,
        const WorkshopScreen(sessionId: 'w1'),
        locale: locale,
        textSize: UiTextSizeNotifier.maxSize,
      );
      await scrollUpTo(tester, changesTab);
      await tester.tap(changesTab);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final apply = find.text(l10n.workshopApply(3));
      final summary = find.text(
        l10n.workshopWhy('A coach that keeps follow-ups short.'),
      );
      // The page opens at its top, the row it was chosen in.
      expect(inPage(anyConversationTab, changes: true), isTrue);
      expect(
        inPage(
          find.text(l10n.workshopProfile, skipOffstage: false),
          changes: true,
        ),
        isTrue,
      );
      expect(shows(tester, changesTab), isTrue);
      expect(shows(tester, apply), isFalse);
      // Down the page: Profile/Skills, the proposal, its reason, the buttons.
      for (final part in [find.text(l10n.workshopProfile), summary, apply]) {
        for (var i = 0; i < 60 && !shows(tester, part); i++) {
          await drag(tester, -24);
        }
        expect(shows(tester, part), isTrue, reason: '$part');
      }
      // And back up to Conversation.
      await scrollUpTo(tester, conversationTab);
      await tester.tap(conversationTab);
      await tester.pumpAndSettle();
      expect(find.byType(ChangesPane), findsNothing);
      expect(tester.takeException(), isNull);
    });

    // The model picker it opens fits there too (XC-41.18). The model bar is
    // in the top bar now, as Chat's (owner, 2026-11-16).
    testWidgets('AGT-31.11 the model bar stays in the top bar of a phone on '
        'its side (${locale.languageCode})', (tester) async {
      await seedSession(tester);
      await pump(
        tester,
        const WorkshopScreen(sessionId: 'w1'),
        locale: locale,
        textSize: UiTextSizeNotifier.maxSize,
      );
      expect(tester.takeException(), isNull);
      expect(inPage(anyModel), isFalse);
      expect(inBar(model), isTrue);
      await tester.tap(model);
      await tester.pumpAndSettle();
      expect(find.byType(ModelPickerSheet), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('AGT-31.11 in the one page of a phone on its side Scroll to '
        'latest message stays off the Conversation/Changes row and returns '
        'to the box (${locale.languageCode})', (tester) async {
      await seedSession(tester);
      await pump(tester, const WorkshopScreen(sessionId: 'w1'), locale: locale);
      final latest = findTooltip(l10n.conversationScrollToBottom);
      // Up to the page's top, then down until the button is back: it shows
      // below the row, never over it.
      await scrollUpTo(tester, conversationTab);
      for (var i = 0; i < 60 && latest.evaluate().isEmpty; i++) {
        await drag(tester, -24);
      }
      expect(latest, findsOneWidget);
      expect(
        tester.getRect(find.byType(SegmentedButton<bool>)).bottom,
        lessThanOrEqualTo(tester.getRect(latest).top),
      );
      await tester.tap(latest);
      await tester.pumpAndSettle();
      expect(tester.getRect(box).bottom, moreOrLessEquals(320));
      expect(tester.takeException(), isNull);
    });

    testWidgets('AGT-31.11 Search steps through the matches in the one page of '
        'a phone on its side, below the fixed toolbar and search bar '
        '(${locale.languageCode})', (tester) async {
      await seedSession(tester);
      await pump(tester, const WorkshopScreen(sessionId: 'w1'), locale: locale);
      await tester.tap(findTooltip(l10n.commonSearch));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(FindBar),
          matching: find.byType(TextField),
        ),
        'follow',
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(inPage(anyConversationTab), isTrue);
      // The search bar stays under the toolbar; the page scrolls below it.
      final bar = tester.getRect(find.byType(FindBar));
      expect(inPage(find.byType(FindBar, skipOffstage: false)), isFalse);
      expect(bar.top, greaterThanOrEqualTo(body(tester).top));

      /// The text holding the current match (a request's or a reply's), and
      /// where the match is drawn.
      (String, Rect) currentMatch() {
        for (final o in tester.allRenderObjects) {
          final text = o is RenderParagraph
              ? o.text
              : o is RenderEditable
              ? o.text
              : null;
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
          final rect = boxes
              .map((b) => b.toRect())
              .reduce((a, b) => a.expandToInclude(b));
          return (
            text.toPlainText(),
            rect.shift((o as RenderBox).localToGlobal(Offset.zero)),
          );
        }
        throw StateError('No current match');
      }

      for (final (step, count, text) in [
        (null, '2/2', 'Done: each follow-up stays on the topic.'),
        (
          l10n.searchPreviousMatch,
          '1/2',
          'Keep the follow-up questions short.',
        ),
        (
          l10n.searchNextMatch,
          '2/2',
          'Done: each follow-up stays on the topic.',
        ),
      ]) {
        if (step != null) {
          await tester.tap(findTooltip(step));
          await tester.pumpAndSettle();
        }
        expect(find.text(count), findsOneWidget);
        final (holder, rect) = currentMatch();
        expect(holder, text);
        // Drawn between the search bar and the foot of the window.
        expect(
          rect.top,
          greaterThanOrEqualTo(bar.bottom - 0.01),
          reason: count,
        );
        expect(rect.bottom, lessThanOrEqualTo(320.01), reason: count);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('AGT-31.11 with the keyboard up the one page of a phone on its '
        'side folds its model row and tabs row first, and they come back when '
        'it closes (${locale.languageCode})', (tester) async {
      await seedSession(tester);
      await pump(tester, const WorkshopScreen(sessionId: 'w1'), locale: locale);
      final field = find.descendant(of: box, matching: find.byType(TextField));
      await tester.tap(field);
      await tester.pumpAndSettle();
      tester.view.viewInsets = const FakeViewPadding(bottom: 120);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(model, findsNothing);
      expect(
        find.text(l10n.workshopConversation, skipOffstage: false),
        findsNothing,
      );
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      expect(tester.getRect(box).bottom, lessThanOrEqualTo(200));
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(inBar(model), isTrue);
      expect(inPage(anyConversationTab), isTrue);
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      expect(tester.getRect(box).bottom, moreOrLessEquals(320));
    });

    // The test font draws every glyph a full em wide, so Chinese measures as
    // on a device but English wraps far more than it does in Roboto: English
    // is checked at the default text size, Chinese at the largest.
    final textSize = locale.languageCode == 'en'
        ? UiTextSizeNotifier.defaultSize
        : UiTextSizeNotifier.maxSize;
    for (final size in const [Size(390, 844), Size(320, 568)]) {
      testWidgets('AGT-31.11 a ${size.width.toInt()}x${size.height.toInt()} '
          'portrait Workshop at Text size $textSize keeps its row above the '
          'conversation and its box below it, and on its side at OS '
          'text x2 the same session becomes one page '
          '(${locale.languageCode})', (tester) async {
        await seedSession(tester, proposal: true);
        await pump(
          tester,
          const WorkshopScreen(sessionId: 'w1'),
          locale: locale,
          size: size,
          scale: 1,
          textSize: textSize,
        );
        final list = find.byKey(const ValueKey('following-list'));
        void expectAsBefore() {
          expect(tester.takeException(), isNull);
          expect(inPage(anyOptions), isFalse);
          expect(inPage(anyConversationTab), isFalse);
          expect(inPage(anyBox), isFalse);
          // Top bar (the options in its toolbar row, the model under it),
          // row, conversation, box: one under the other.
          expect(inBar(options), isTrue);
          expect(
            tester.getRect(model).top,
            greaterThan(tester.getRect(options).bottom),
          );
          expect(
            tester.getRect(conversationTab).top,
            greaterThan(tester.getRect(model).bottom),
          );
          expect(
            tester.getRect(list).top,
            greaterThan(tester.getRect(conversationTab).bottom),
          );
          expect(tester.getRect(box).bottom, moreOrLessEquals(size.height));
        }

        expectAsBefore();
        // Changes too: the header rows and the row stay where they were, and
        // the proposal's buttons show below it.
        final header = [
          for (final part in [options, model, conversationTab])
            tester.getRect(part),
        ];
        await tester.tap(changesTab);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect([
          for (final part in [options, model, conversationTab])
            tester.getRect(part),
        ], header);
        expect(shows(tester, find.text(l10n.workshopApply(3))), isTrue);
        expect(
          tester.getRect(find.text(l10n.workshopProfile)).top,
          greaterThan(header.last.bottom),
        );
        // Turned on its side while Changes shows: both tabs become one page
        // in the same frame, nothing overflowing on the way.
        tester.view.physicalSize = const Size(568, 320);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        await tester.pump();
        expect(tester.takeException(), isNull);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(inPage(anyConversationTab, changes: true), isTrue);
        expect(shows(tester, changesTab), isTrue);
        expect(shows(tester, find.text(l10n.workshopApply(3))), isFalse);
        await tester.ensureVisible(conversationTab);
        await tester.pumpAndSettle();
        await tester.tap(conversationTab);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(inPage(anyConversationTab), isTrue);
        expect(inPage(anyBox), isTrue);

        tester.view.physicalSize = size;
        tester.platformDispatcher.textScaleFactorTestValue = 1;
        await tester.pumpAndSettle();
        expectAsBefore();
      });
    }

    testWidgets('AGT-31.11 with no tool-capable model a phone on its side at '
        'OS text x2 scrolls the row and the setup note as one page '
        '(${locale.languageCode})', (tester) async {
      await tester.runAsync(
        () => c.read(providerRepoProvider).deleteModel('m1'),
      );
      await pump(
        tester,
        const WorkshopScreen(),
        locale: locale,
        textSize: UiTextSizeNotifier.maxSize,
      );
      expect(tester.takeException(), isNull);
      expect(body(tester).top, greaterThan(24 + kToolbarHeight));
      expect(inPage(anyConversationTab), isTrue);
      // The page opens at its top, the row (the top bar has the model button
      // alone, no options without a model); below it the note, then the
      // setup button.
      expect(shows(tester, conversationTab), isTrue);
      expect(shows(tester, find.byType(ModelSetupButton)), isFalse);
      await scrollDownTo(tester, find.byType(ModelSetupButton));
      await scrollUpTo(tester, find.text(l10n.workshopNeedsTools), start: true);
      await scrollUpTo(tester, conversationTab);
      expect(tester.takeException(), isNull);
    });
  }

  for (final scale in const [1.0, 2.0]) {
    testWidgets('REG-235 in the one page of a phone on its side the '
        'Workshop\'s message box keeps its foot at the window\'s foot as + '
        'opens (OS text x$scale)', (tester) async {
      await seedSession(tester);
      await pump(
        tester,
        const WorkshopScreen(sessionId: 'w1'),
        locale: const Locale('en'),
        scale: scale,
      );
      expect(tester.getRect(box).bottom, moreOrLessEquals(320));
      final l10n = lookupAppLocalizations(const Locale('en'));
      await tester.tap(findTooltip(l10n.chatAddAttachment));
      await tester.pumpAndSettle();
      expect(tester.getRect(box).bottom, moreOrLessEquals(320));
      expect(
        shows(
          tester,
          find.descendant(of: box, matching: find.byType(TextField)),
        ),
        isTrue,
      );
      expect(shows(tester, findTooltip(l10n.chatCloseAttachmentMenu)), isTrue);
      expect(tester.takeException(), isNull);
    });
  }
}
