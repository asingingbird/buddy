import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_avatar.dart';
import 'package:buddy/features/agents/agent_chat_extras.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agent_picker.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/agents_search_row.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/agents/skills_screen.dart';
import 'package:buddy/features/agents/workshop/changes_pane.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/composer_shell.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:buddy/ui/widgets/more_actions_menu.dart';
import 'package:buddy/ui/widgets/reasoning_block.dart';
import 'package:buddy/ui/widgets/speed_dial_button.dart';
import 'package:buddy/ui/widgets/top_bar.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// The tenth review's UI cards on the agents area, each built with its
/// recommended option (owner, 2026-11-11: "the rest just use your
/// recommanded options"): AGT-34, AGT-35, AGT-37, AGT-38.3, AGT-38.5 to
/// AGT-38.14 and AGT-38.16. Each test checks what the user sees, with
/// Roboto and Noto Sans CJK SC (support/real_fonts.dart), in the real screen,
/// phones' status and gesture bars and keyboards as view insets.
void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadRealFonts(materialIcons: true);
  });

  const statusBar = 24.0;
  const gestureBar = 24.0;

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
        caps: ent.ModelCapabilities(
          tools: true,
          vision: true,
          contextWindow: 128000,
        ),
      ),
    );
  });

  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
  });

  /// The app's light theme at Buddy's Text size [size], in Roboto with
  /// Noto Sans CJK SC behind it, as a device draws it.
  ThemeData theme({double size = 14}) {
    final t = AppTheme.light(themeSize: size);
    TextStyle? r(TextStyle? s) => s?.copyWith(
      fontFamily: 'Roboto',
      fontFamilyFallback: const ['Noto Sans CJK SC'],
    );
    final tiles = t.listTileTheme;
    final segmented = t.segmentedButtonTheme.style;
    return t.copyWith(
      textTheme: t.textTheme.apply(
        fontFamily: 'Roboto',
        fontFamilyFallback: const ['Noto Sans CJK SC'],
      ),
      appBarTheme: t.appBarTheme.copyWith(
        titleTextStyle: r(t.appBarTheme.titleTextStyle),
      ),
      listTileTheme: tiles.copyWith(
        titleTextStyle: r(tiles.titleTextStyle),
        subtitleTextStyle: r(tiles.subtitleTextStyle),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: segmented?.copyWith(
          textStyle: WidgetStateProperty.resolveWith(
            (states) => r(segmented.textStyle?.resolve(states)),
          ),
        ),
        selectedIcon: t.segmentedButtonTheme.selectedIcon,
      ),
    );
  }

  /// A phone's window [size] with its status bar and gesture bar, or a
  /// computer's with none ([bars] false), at OS text [scale].
  void window(
    WidgetTester tester,
    Size size, {
    double scale = 1,
    bool bars = true,
  }) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    if (bars) {
      tester.view.padding = const FakeViewPadding(
        top: statusBar,
        bottom: gestureBar,
      );
      tester.view.viewPadding = const FakeViewPadding(
        top: statusBar,
        bottom: gestureBar,
      );
    }
    addTearDown(tester.view.reset);
    if (scale != 1) {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    }
  }

  /// Opens an on-screen keyboard [height] tall from the window's foot, over
  /// the gesture bar, as Android reports it.
  Future<void> openKeyboard(WidgetTester tester, double height) async {
    tester.view.padding = const FakeViewPadding(top: statusBar);
    tester.view.viewInsets = FakeViewPadding(bottom: height);
    await tester.pumpAndSettle();
  }

  Future<void> closeKeyboard(WidgetTester tester) async {
    tester.view.resetViewInsets();
    tester.view.padding = const FakeViewPadding(
      top: statusBar,
      bottom: gestureBar,
    );
    await tester.pumpAndSettle();
  }

  Future<void> host(
    WidgetTester tester,
    Widget home, {
    Locale locale = const Locale('en'),
    double textSize = 14,
    bool scaffold = false,
  }) async {
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        home,
        locale: locale,
        theme: theme(size: textSize),
        scaffold: scaffold,
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Three agents, two skills and three Workshop sessions, or nothing.
  Future<void> seedLibrary(WidgetTester tester) => tester.runAsync(() async {
    await c.read(agentRegistryProvider.future);
    final loader = c.read(agentLoaderProvider);
    await loader.saveSkill(
      const Skill(id: 's1', name: 'Cite sources', instructions: 'Cite.'),
    );
    await loader.saveSkill(
      const Skill(id: 's2', name: 'Plain words', instructions: 'Plain.'),
    );
    for (final (id, name) in const [
      ('a1', 'Researcher'),
      ('a2', 'Painter'),
      ('a3', '翻译助手'),
    ]) {
      await loader.saveAgent(
        Agent(id: id, name: name, surface: AgentSurface.chat),
      );
    }
    await c.read(agentRegistryProvider.notifier).refresh();
    final sessions = c.read(sessionRepoProvider);
    for (final (i, title) in const ['Coach', 'Translator', 'Poet'].indexed) {
      await sessions.upsertSession(
        SessionRow(
          id: 'w$i',
          kind: SessionKind.workshop,
          title: title,
          createdAt: 1 + i,
          updatedAt: 1 + i,
        ),
      );
    }
  });

  Future<void> ready(WidgetTester tester) => tester.runAsync(() async {
    await c.read(providersControllerProvider.future);
    await c.read(agentRegistryProvider.future);
  });

  /// The vertical centre of [text]'s first line, in the window.
  double firstLineCentre(WidgetTester tester, Finder text) {
    final paragraph = tester.renderObject<RenderParagraph>(text);
    final box = paragraph
        .getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: 1),
        )
        .first;
    return paragraph.localToGlobal(Offset(0, (box.top + box.bottom) / 2)).dy;
  }

  /// Whether one-line [text] is drawn whole, not cut short at its end.
  bool lineWhole(WidgetTester tester, Finder text) {
    final paragraph = tester.renderObject<RenderParagraph>(text);
    return !paragraph.didExceedMaxLines &&
        paragraph.getMaxIntrinsicWidth(double.infinity) <=
            paragraph.size.width + 0.5;
  }

  /// Whether every line of [text] is laid out, none cut at its foot.
  bool allLines(WidgetTester tester, Finder text) {
    final paragraph = tester.renderObject<RenderParagraph>(text);
    return paragraph.getMinIntrinsicHeight(paragraph.size.width) <=
        paragraph.size.height + 0.5;
  }

  final newButton = find.byType(SpeedDialButton);
  Finder inPages(Finder f) =>
      find.descendant(of: find.byType(AgentsSearchPage), matching: f);
  final searchField = inPages(find.byType(TextField));

  /// Settings › Agents (0) or Settings › Skills (1), once the two tabs of
  /// one Agents page (owner, 2026-11-14).
  Widget libraryPage(int tab) =>
      tab == 0 ? const AgentsScreen() : const SkillsScreen();

  group('AGT-37 an avatar letter stays centred and whole in its circle', () {
    for (final scale in const [1.0, 2.0]) {
      testWidgets('Agents list and editor, 320×640 at OS text ×$scale', (
        tester,
      ) async {
        window(tester, const Size(320, 640), scale: scale);
        await seedLibrary(tester);
        await ready(tester);
        await host(tester, const AgentsScreen());
        void check(Finder avatar, String letter) {
          final circle = tester.getRect(avatar);
          final text = find.descendant(of: avatar, matching: find.text(letter));
          // The letter's line as drawn (through any scaling), laid out
          // whole rather than clipped by its box, inside the circle and
          // centred on it within 1 px.
          final line = tester.getRect(text);
          expect(allLines(tester, text), isTrue, reason: '$letter clipped');
          expect(
            line.top >= circle.top - 0.01 &&
                line.bottom <= circle.bottom + 0.01 &&
                line.left >= circle.left - 0.01 &&
                line.right <= circle.right + 0.01,
            isTrue,
            reason: '$letter $line in $circle',
          );
          expect((line.center.dy - circle.center.dy).abs(), lessThan(1));
          expect((line.center.dx - circle.center.dx).abs(), lessThan(1));
        }

        final avatars = find.byType(AgentAvatar);
        for (final (name, letter) in const [
          ('Researcher', 'R'),
          ('翻译助手', '翻'),
        ]) {
          check(
            find.byWidgetPredicate((w) => w is AgentAvatar && w.name == name),
            letter,
          );
        }
        final agent = c.read(agentLibraryProvider).agent('a3')!;
        await host(tester, AgentEditorScreen(agent: agent));
        check(avatars.first, '翻');
        expect(tester.getSize(avatars.first).width, 52);
      });
    }
  });

  group('AGT-38.3 the Agents and Skills search shows above a landscape '
      'keyboard', () {
    for (final (size, keyboard) in const [
      (Size(640, 360), 250.0),
      (Size(914, 411), 261.0),
    ]) {
      for (final tab in const [0, 1]) {
        testWidgets('${size.width.toInt()}×${size.height.toInt()}, '
            '${tab == 0 ? 'Agents' : 'Skills'}', (tester) async {
          window(tester, size);
          await seedLibrary(tester);
          await ready(tester);
          await host(tester, libraryPage(tab));
          await tester.tap(searchField.first);
          await tester.pumpAndSettle();
          await openKeyboard(tester, keyboard);
          final top = size.height - keyboard;
          final field = tester.getRect(searchField.first);
          // The field whole between the status bar and the keyboard, with
          // the title bar and New folded away.
          expect(field.top, greaterThanOrEqualTo(statusBar));
          expect(field.bottom, lessThanOrEqualTo(top + 0.01));
          expect(find.byType(TopBarBackButton), findsNothing);
          expect(newButton, findsNothing);
          expect(
            FocusManager.instance.primaryFocus?.context
                ?.findAncestorWidgetOfExactType<AgentsSearchRow>(),
            isNotNull,
            reason: 'the search keeps the focus',
          );
          await closeKeyboard(tester);
          expect(newButton, findsOneWidget);
          expect(find.byType(TopBarBackButton), findsOneWidget);
        });
      }
    }

    testWidgets('a phone held upright keeps everything (411×914, 300 dp '
        'keyboard), as does a hardware keyboard', (tester) async {
      window(tester, const Size(411, 914));
      await seedLibrary(tester);
      await ready(tester);
      await host(tester, const AgentsScreen());
      await tester.tap(searchField.first);
      await tester.pumpAndSettle();
      await openKeyboard(tester, 300);
      expect(find.byType(TopBarBackButton), findsOneWidget);
      expect(newButton, findsOneWidget);
      await closeKeyboard(tester);
      tester.view.physicalSize = const Size(640, 360);
      await tester.pumpAndSettle();
      // A hardware keyboard's IME bar (48 dp over the gesture bar).
      tester.view.viewInsets = const FakeViewPadding(bottom: 72);
      await tester.pumpAndSettle();
      expect(find.byType(TopBarBackButton), findsOneWidget);
      expect(newButton, findsOneWidget);
    });
  });

  group('AGT-38.5 an empty page opens with its message above New', () {
    // The third case's sentence, since it names Draw (owner, 2026-11-16,
    // REG-267 line 16 A), is one line taller than the room between the
    // page's top and New (513 px in 463), so the page opens short of its
    // end, the message's top at the page's, as the rule says.
    for (final (label, size, tab, locale, textSize, fits) in const [
      ('640×360 ×2, Agents', Size(640, 360), 0, Locale('en'), 14.0, true),
      ('568×320 ×2, Skills, zh', Size(568, 320), 1, Locale('zh'), 14.0, true),
      (
        '320×640 ×2, Text size 20, Skills',
        Size(320, 640),
        1,
        Locale('en'),
        20.0,
        false,
      ),
    ]) {
      testWidgets(label, (tester) async {
        window(tester, size, scale: 2);
        await ready(tester);
        await host(
          tester,
          libraryPage(tab),
          locale: locale,
          textSize: textSize,
        );
        final l10n = lookupAppLocalizations(locale);
        final text = find.text(tab == 0 ? l10n.agentsEmpty : l10n.skillsEmpty);
        final message = tester.getRect(text);
        final button = tester.getRect(newButton);
        final page = tester.getRect(find.byType(AgentsSearchPage));
        if (fits) {
          // At rest: the whole message between the title bar and the button.
          expect(message.bottom, lessThanOrEqualTo(button.top + 0.01));
          expect(message.top, greaterThanOrEqualTo(page.top - 0.01));
        } else {
          expect(message.height, greaterThan(button.top - page.top));
          expect(message.top, moreOrLessEquals(page.top, epsilon: 0.01));
        }
        // The search row comes back with a swipe down.
        await tester.drag(text, const Offset(0, 400));
        await tester.pumpAndSettle();
        expect(
          tester.getRect(searchField).top,
          greaterThanOrEqualTo(page.top - 0.01),
        );
      });
    }

    testWidgets('a page with room keeps the search row at its top', (
      tester,
    ) async {
      window(tester, const Size(390, 844));
      await ready(tester);
      await host(tester, const AgentsScreen());
      final page = tester.getRect(find.byType(AgentsSearchPage));
      expect(tester.getRect(searchField).top, page.top + AppSpacing.sm);
    });
  });

  group('AGT-38.12 the search field is in line with the rows', () {
    for (final tab in const [0, 1]) {
      testWidgets('390, ${tab == 0 ? 'Agents' : 'Skills'}', (tester) async {
        window(tester, const Size(390, 844));
        await seedLibrary(tester);
        await ready(tester);
        await host(tester, libraryPage(tab));
        final outline = tester.getRect(
          inPages(find.byType(InputDecorator)).first,
        );
        final row = tester.getRect(inPages(find.byType(ListTile)).first);
        expect(outline.left, 16);
        expect(outline.right, 390 - 16);
        // The rows' content starts 16 px in.
        expect(row.left + 16, outline.left);
      });
    }
  });

  group(
    'AGT-38.13 a row\'s actions light up a 32 px circle, as Delete does',
    () {
      // Settings › Agents (its ⋮ since the owner's MENU-1 A, 2026-11-19;
      // Duplicate, Share and Delete buttons from request 33 until then), and
      // the Workshop's History (its ⋮).
      for (final tab in const [0, 2]) {
        testWidgets('390, ${tab == 0 ? 'Agents' : 'Workshop History'}', (
          tester,
        ) async {
          window(tester, const Size(390, 844));
          await seedLibrary(tester);
          await ready(tester);
          await host(
            tester,
            tab == 0
                ? const AgentsScreen()
                : Scaffold(
                    body: WorkshopSessionsDrawer(
                      currentId: null,
                      onOpen: (_) {},
                      onNew: () {},
                    ),
                  ),
          );
          final en = lookupAppLocalizations(const Locale('en'));
          final buttons = tab == 0
              ? [
                  find
                      .ancestor(
                        of: findTooltip(
                          en.moreActionsNamed('Researcher'),
                        ).first,
                        matching: find.byType(IconButton),
                      )
                      .first,
                ]
              : [find.byType(MoreActionsMenu).first];
          for (final button in buttons) {
            final circle = tester.getSize(
              find.descendant(of: button, matching: find.byType(InkWell)).first,
            );
            expect(circle, const Size(32, 32));
            // The tap target stays 48 px.
            expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
          }
        });
      }
    },
  );

  group('AGT-38.14 a search that finds nothing says "No matches"', () {
    for (final (tab, locale) in const [
      (0, Locale('en')),
      (1, Locale('en')),
      (0, Locale('zh')),
      (1, Locale('zh')),
    ]) {
      testWidgets('${tab == 0 ? 'Agents' : 'Skills'}, ${locale.languageCode}', (
        tester,
      ) async {
        window(tester, const Size(390, 844));
        await seedLibrary(tester);
        await ready(tester);
        await host(tester, libraryPage(tab), locale: locale);
        final l10n = lookupAppLocalizations(locale);
        await tester.enterText(searchField, 'zzzz');
        await tester.pumpAndSettle();
        final none = find.text(l10n.historyNoMatches);
        expect(none, findsOneWidget);
        expect(
          tester.getRect(none).bottom,
          lessThanOrEqualTo(tester.getRect(newButton).top),
        );
        // The field keeps the text and the focus.
        expect(find.text('zzzz'), findsOneWidget);
        expect(
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<AgentsSearchRow>(),
          isNotNull,
        );
        // It goes as soon as the search finds something.
        await tester.enterText(searchField, tab == 0 ? 'Res' : 'Cite');
        await tester.pumpAndSettle();
        expect(none, findsNothing);
        expect(
          find.text(tab == 0 ? 'Researcher' : 'Cite sources'),
          findsOneWidget,
        );
      });
    }
  });

  /// The Workshop session `w1` on the agent Researcher: a request and a
  /// reply with stored reasoning, and an open proposal if [proposal].
  Future<void> seedWorkshop(WidgetTester tester, {bool proposal = false}) =>
      tester.runAsync(() async {
        await c.read(agentRegistryProvider.future);
        final base = await c
            .read(agentLoaderProvider)
            .saveAgent(
              const Agent(
                id: 'a',
                name: 'Researcher',
                surface: AgentSurface.chat,
                systemPrompt: 'Old rules',
              ),
            );
        await c.read(agentRegistryProvider.notifier).refresh();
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
        await sessions.insertMessage(
          const StoredMessage(
            id: 'w1_1',
            sessionId: 'w1',
            createdAt: 1,
            message: Message(
              role: Role.user,
              parts: [TextPart('Make the questions shorter.')],
            ),
          ),
        );
        await sessions.insertMessage(
          StoredMessage(
            id: 'w1_2',
            sessionId: 'w1',
            createdAt: 2,
            reasoning: 'Weighing how short is short.',
            message: Message(
              role: Role.assistant,
              parts: [
                const TextPart('Done: each question stays short.'),
                if (proposal)
                  ProposalPart(
                    id: 'p',
                    summary: 'Shorter questions',
                    baseSnapshot: AgentSchema.emitAgent(
                      base,
                      includeModel: false,
                    ),
                    document: const {
                      'format': AgentSchema.agentFormat,
                      'agent': {'id': 'a', 'instructions': 'New rules'},
                    },
                  ),
              ],
            ),
          ),
        );
        await c.read(providersControllerProvider.future);
      });

  group('AGT-34 Show reasoning shows and hides the replies\' reasoning at '
      'once', () {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('390×844, ${locale.languageCode}', (tester) async {
        window(tester, const Size(390, 844));
        await seedWorkshop(tester);
        await host(
          tester,
          const WorkshopScreen(sessionId: 'w1'),
          locale: locale,
        );
        final l10n = lookupAppLocalizations(locale);
        final thinking = find.byType(ReasoningBlock);
        final toggle = find.descendant(
          of: find.byWidgetPredicate(
            (w) => w is PanelSwitchRow && w.label == l10n.chatShowReasoning,
          ),
          matching: find.byType(AppSwitch),
        );
        Future<void> flip() async {
          // On a phone the options fold into one button, as Chat's (owner,
          // 2026-11-16).
          await tester.tap(find.byType(FoldedCapabilityButton));
          await tester.pumpAndSettle();
          await tester.tap(toggle);
          await tester.pumpAndSettle();
        }

        expect(find.text('Done: each question stays short.'), findsOneWidget);
        expect(thinking, findsNothing);
        await flip();
        expect(thinking, findsOneWidget, reason: 'with the popup open');
        // Closed by a tap outside it.
        await tester.tapAt(const Offset(195, 700));
        await tester.pumpAndSettle();
        expect(toggle, findsNothing);
        expect(thinking, findsOneWidget);
        expect(find.text(l10n.chatThinking), findsOneWidget);
        await flip();
        expect(thinking, findsNothing);
      });
    }
  });

  group('AGT-38.10 the new-proposal dot sits after the word Changes', () {
    for (final (locale, scale) in const [
      (Locale('en'), 1.0),
      (Locale('zh'), 1.0),
      (Locale('en'), 2.0),
    ]) {
      testWidgets('390×844, ${locale.languageCode} ×$scale', (tester) async {
        window(tester, const Size(390, 844), scale: scale);
        await seedWorkshop(tester, proposal: true);
        await host(
          tester,
          const WorkshopScreen(sessionId: 'w1'),
          locale: locale,
        );
        final l10n = lookupAppLocalizations(locale);
        final label = find.text(l10n.workshopChanges);
        final dot = find.byType(Badge);
        expect(dot, findsOneWidget);
        final word = tester.getRect(label);
        final mark = tester.getRect(dot);
        expect(mark.size, const Size(8, 8));
        expect(mark.overlaps(word), isFalse, reason: '$mark over $word');
        expect(mark.left, greaterThanOrEqualTo(word.right + 4 - 0.01));
        expect((mark.center.dy - word.center.dy).abs(), lessThan(1));
        expect(lineWhole(tester, label), isTrue);
        // Inside its segment.
        final segment = tester.getRect(
          find.ancestor(of: label, matching: find.byType(InkWell)).first,
        );
        expect(mark.right, lessThanOrEqualTo(segment.right));
        // Shown Changes, it goes, and the tabs keep their size and place.
        final tabsOf = find
            .ancestor(of: label, matching: find.byType(SegmentedButton<bool>))
            .first;
        final tabs = tester.getRect(tabsOf);
        await tester.tap(label);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<Visibility>(
                find.ancestor(of: dot, matching: find.byType(Visibility)).first,
              )
              .visible,
          isFalse,
        );
        expect(tester.getRect(tabsOf), tabs);
        expect(tester.getRect(label), word);
      });
    }
  });

  group('REG-249.1 Changes is centred in its tab, the dot\'s room balanced '
      'before the word', () {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      for (final proposal in const [false, true]) {
        testWidgets('390×844, ${locale.languageCode}, '
            '${proposal ? 'a new proposal' : 'no proposal'}', (tester) async {
          window(tester, const Size(390, 844));
          await seedWorkshop(tester, proposal: proposal);
          await host(
            tester,
            const WorkshopScreen(sessionId: 'w1'),
            locale: locale,
          );
          final l10n = lookupAppLocalizations(locale);
          double offCentre(String text) {
            final label = find.text(text);
            final tab = tester.getRect(
              find.ancestor(of: label, matching: find.byType(InkWell)).first,
            );
            return tester.getRect(label).center.dx - tab.center.dx;
          }

          expect(offCentre(l10n.workshopConversation), closeTo(0, 0.5));
          expect(offCentre(l10n.workshopChanges), closeTo(0, 0.5));
          final dot = find.byType(Badge);
          expect(
            tester
                .widget<Visibility>(
                  find
                      .ancestor(of: dot, matching: find.byType(Visibility))
                      .first,
                )
                .visible,
            proposal,
          );
          // The word stays put as the dot goes.
          final word = tester.getRect(find.text(l10n.workshopChanges));
          await tester.tap(find.text(l10n.workshopChanges));
          await tester.pumpAndSettle();
          expect(offCentre(l10n.workshopChanges), closeTo(0, 0.5));
          expect(tester.getRect(find.text(l10n.workshopChanges)), word);
        });
      }
    }
  });

  group('AGT-38.16 the wide Workshop\'s empty Changes note scrolls', () {
    for (final (size, locale) in const [
      (Size(1000, 420), Locale('en')),
      (Size(1280, 360), Locale('en')),
      (Size(1000, 420), Locale('zh')),
    ]) {
      testWidgets('${size.width.toInt()}×${size.height.toInt()} at OS text '
          '×2, ${locale.languageCode}', (tester) async {
        window(tester, size, scale: 2, bars: false);
        await ready(tester);
        await host(tester, const WorkshopScreen(), locale: locale);
        final l10n = lookupAppLocalizations(locale);
        final note = find.text(l10n.workshopNoProposal);
        final pane = tester.getRect(find.byType(ChangesPane));
        expect(allLines(tester, note), isTrue, reason: 'a line is cut off');
        // From the top, or centred where there is room; the last line can
        // be scrolled into the pane.
        expect(tester.getRect(note).top, greaterThanOrEqualTo(pane.top));
        await tester.drag(note, const Offset(0, -300));
        await tester.pumpAndSettle();
        expect(
          tester.getRect(note).bottom,
          lessThanOrEqualTo(pane.bottom + 0.01),
        );
      });
    }
  });

  group('AGT-38.7 a warning\'s sign sits on its text\'s first line', () {
    for (final scale in const [1.0, 2.0]) {
      testWidgets('the Changes pane, 412 px, OS text ×$scale', (tester) async {
        window(tester, const Size(412, 915), scale: scale);
        late ProposalPart fresh;
        await tester.runAsync(() async {
          await c.read(agentRegistryProvider.future);
          final loader = c.read(agentLoaderProvider);
          final base = await loader.saveAgent(
            const Agent(
              id: 'a',
              name: 'A',
              surface: AgentSurface.chat,
              systemPrompt: 'Old rules',
            ),
          );
          await loader.saveAgent(base.copyWith(systemPrompt: 'My rules'));
          await c.read(agentRegistryProvider.notifier).refresh();
          fresh = ProposalPart(
            id: 'fresh',
            summary: 'Rules',
            baseSnapshot: AgentSchema.emitAgent(base, includeModel: false),
            document: const {
              'format': AgentSchema.agentFormat,
              'agent': {'id': 'a', 'instructions': 'New rules'},
            },
          );
          final sessions = c.read(sessionRepoProvider);
          await sessions.upsertSession(
            const SessionRow(
              id: 'workshop',
              title: 'Review',
              createdAt: 1,
              updatedAt: 1,
            ),
          );
          await sessions.insertMessage(
            StoredMessage(
              id: 'fresh',
              sessionId: 'workshop',
              createdAt: 1,
              message: Message(role: Role.assistant, parts: [fresh]),
            ),
          );
          c.listen(workshopControllerProvider, (_, _) {});
          await c.read(workshopControllerProvider.notifier).open('workshop');
        });
        await host(
          tester,
          ChangesPane(
            proposal: fresh,
            onApply: (_) async {},
            onOpenInEditor: (_) {},
            onDiscard: () {},
          ),
          scaffold: true,
        );
        final l10n = lookupAppLocalizations(const Locale('en'));
        final text = find.text(l10n.agtProposalChanged);
        expect(text, findsOneWidget);
        final sign = find.byIcon(AppIcons.statusWarning);
        expect(
          (tester.getCenter(sign).dy - firstLineCentre(tester, text)).abs(),
          lessThan(0.5),
        );
        expect(tester.getSize(sign), const Size(20, 20));
      });

      testWidgets('Chat\'s needs-tools warning, OS text ×$scale', (
        tester,
      ) async {
        window(tester, const Size(1200, 900), scale: scale);
        // The options panel's width, under Chat's agent (CHAT-57.4 A: the
        // dropdown passes its own agent).
        await host(
          tester,
          const Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 300,
              child: AgentChatExtras(
                agent: Agent(
                  id: 'a',
                  name: 'Web researcher',
                  surface: AgentSurface.chat,
                  settings: AgentSettings(tools: {AgentToolIds.web: true}),
                ),
                caps: ent.ModelCapabilities(),
              ),
            ),
          ),
          scaffold: true,
        );
        final l10n = lookupAppLocalizations(const Locale('en'));
        final text = find.text(l10n.agentNeedsToolsWarning('Web researcher'));
        expect(text, findsOneWidget);
        expect(tester.getSize(text).height, greaterThan(30), reason: 'wraps');
        final sign = find.byIcon(AppIcons.statusWarning);
        expect(
          (tester.getCenter(sign).dy - firstLineCentre(tester, text)).abs(),
          lessThan(0.5),
        );
      });
    }
  });

  group('AGT-38.8 the attach buttons start at the box\'s edge', () {
    testWidgets('a composer box keeps its row 4 px in from its edge', (
      tester,
    ) async {
      // As Chat and Draw place it, inside their rounded box.
      window(tester, const Size(390, 844));
      await host(
        tester,
        Align(
          alignment: Alignment.topLeft,
          child: ComposerAttachmentPanel(
            options: [
              ComposerAttachmentOption(
                icon: AppIcons.attachFile,
                label: 'File',
                onTap: () {},
              ),
            ],
          ),
        ),
        scaffold: true,
      );
      final tile = tester.getRect(
        find
            .descendant(
              of: find.byType(ComposerAttachmentPanel),
              matching: find.byType(Material),
            )
            .first,
      );
      // The row's 4 px and the tile's 4 px touch margin.
      expect(tile.left, AppSpacing.xs + 4);
    });
  });

  group('AGT-35 the editors\' title is drawn smaller or on its own row, '
      'never cut', () {
    for (final (label, size, scale, locale, skill) in const [
      ('320 px, New agent', Size(320, 640), 1.0, Locale('en'), false),
      (
        '360 px at OS ×1.3, New agent',
        Size(360, 780),
        1.3,
        Locale('en'),
        false,
      ),
      (
        '320 px at OS ×2, Edit skill, zh',
        Size(320, 640),
        2.0,
        Locale('zh'),
        true,
      ),
      ('412 px at OS ×2, New agent', Size(412, 915), 2.0, Locale('en'), false),
      ('390 px, New agent', Size(390, 844), 1.0, Locale('en'), false),
    ]) {
      testWidgets(label, (tester) async {
        window(tester, size, scale: scale);
        await ready(tester);
        final l10n = lookupAppLocalizations(locale);
        const cite = Skill(id: 's1', name: 'Cite sources', instructions: 'C');
        await host(
          tester,
          skill
              ? const SkillEditorScreen(skill: cite)
              : const AgentEditorScreen(),
          locale: locale,
        );
        final title = find.text(skill ? l10n.skillEdit : l10n.agentNew);
        expect(title, findsOneWidget);
        expect(lineWhole(tester, title), isTrue, reason: 'cut short');
        final drawn = tester.getRect(title);
        final save = tester.getRect(find.text(l10n.actionSave));
        final ai = tester.getRect(find.text(l10n.agentEditWithAi));
        final back = tester.getRect(find.byType(TopBarBackButton));
        // Big enough to read, inside the window, clear of the buttons.
        expect(drawn.height, greaterThan(8));
        expect(drawn.left, greaterThanOrEqualTo(0));
        expect(drawn.right, lessThanOrEqualTo(size.width));
        final inBar = drawn.top < save.bottom;
        if (inBar) {
          expect(drawn.left, greaterThanOrEqualTo(back.right));
          expect(drawn.right, lessThanOrEqualTo(ai.left));
        } else {
          expect(drawn.top, greaterThanOrEqualTo(back.bottom));
          final bar = tester.getRect(find.byType(AppBar));
          expect(drawn.bottom, lessThanOrEqualTo(bar.bottom));
        }
        // Edit with AI and Save keep their labels.
        expect(lineWhole(tester, find.text(l10n.agentEditWithAi)), isTrue);
        expect(lineWhole(tester, find.text(l10n.actionSave)), isTrue);
      });
    }
  });

  group(
    'AGT-38.11 the agent picker\'s empty note starts at the rows\' edge',
    () {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        testWidgets('Draw, 390 px, ${locale.languageCode}', (tester) async {
          window(tester, const Size(390, 844));
          await ready(tester);
          await host(
            tester,
            Builder(
              builder: (context) => TextButton(
                onPressed: () => showAgentPicker(
                  context,
                  surface: AgentSurface.draw,
                  selectedId: null,
                  onSelected: (_) {},
                ),
                child: const Text('open'),
              ),
            ),
            locale: locale,
            scaffold: true,
          );
          await tester.tap(find.text('open'));
          await tester.pumpAndSettle();
          final l10n = lookupAppLocalizations(locale);
          final note = tester.getRect(find.text(l10n.agentsEmpty));
          final title = tester.getRect(find.text(l10n.agentChoose));
          expect(note.left, title.left);
          expect(note.left, 16);
        });
      }
    },
  );
}
