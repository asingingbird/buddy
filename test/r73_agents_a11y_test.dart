import 'dart:ui' show CheckedState;

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/skill_choice.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/agents_search_row.dart';
import 'package:buddy/features/agents/skills_screen.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_skills.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/features/providers/capability_check_row.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/mcp/mcp_servers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:buddy/ui/widgets/tail_kept_text.dart';
import 'package:buddy/ui/widgets/version_pager.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/semantics_stops.dart';
import 'support/tooltip_finder.dart';

final _en = lookupAppLocalizations(const Locale('en'));

/// The fifteenth review's keyboard and screen-reader findings on the agent
/// pages and the shared pieces they use (fix round, 2026-11-16).
void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadRealFonts(materialIcons: true);
  });

  late AppDatabase db;
  late ProviderContainer c;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });
  tearDown(() async {
    c.dispose();
    await db.close();
  });

  void window(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Future<void> seed(WidgetTester tester) => tester.runAsync(() async {
    await c.read(providersControllerProvider.future);
    await c.read(agentRegistryProvider.future);
    final loader = c.read(agentLoaderProvider);
    for (final (id, name) in const [('a1', 'Researcher'), ('a2', 'Painter')]) {
      await loader.saveAgent(
        Agent(id: id, name: name, surface: AgentSurface.chat),
      );
    }
    for (final (id, name) in const [('s1', 'Cite sources'), ('s2', 'Plain')]) {
      await c
          .read(agentRepoProvider)
          .upsertSkill(Skill(id: id, name: name, description: 'About $name'));
    }
    await c.read(agentRegistryProvider.notifier).refresh();
    for (final (i, title) in const ['Coach', 'Poet'].indexed) {
      await c
          .read(sessionRepoProvider)
          .upsertSession(
            SessionRow(
              id: 'w$i',
              kind: SessionKind.workshop,
              title: title,
              createdAt: 1,
              updatedAt: 10 - i,
            ),
          );
    }
  });

  Future<void> host(WidgetTester tester, Widget home) async {
    await tester.pumpWidget(l10nProviderHost(c, home));
    await tester.pumpAndSettle();
  }

  Future<void> key(WidgetTester tester, LogicalKeyboardKey k) async {
    await tester.sendKeyEvent(k);
    await tester.pumpAndSettle();
  }

  group('REG-267 line 4: a click-opened ⋮ menu takes the keyboard', () {
    // A Workshop session's ⋮ (an agent row has none since the owner's
    // request 33, 2026-11-16).
    const site = 'Workshop';
    final tooltip = _en.moreActionsNamed('Coach');
    final items = [_en.workshopPin, _en.actionRename, _en.actionDelete];
    Widget drawer() => Scaffold(
      body: WorkshopSessionsDrawer(
        currentId: null,
        onOpen: (_) {},
        onNew: () {},
      ),
    );

    bool focused(WidgetTester tester, Finder f) =>
        Focus.of(tester.element(f)).hasPrimaryFocus;

    bool buttonFocused(WidgetTester tester) => Focus.of(
      tester.element(
        find.descendant(of: findTooltip(tooltip), matching: find.byType(Icon)),
      ),
    ).hasFocus;

    /// Clicks the ⋮ with a mouse, the pointer then moved off the menu;
    /// [before] runs first, on the page.
    Future<void> clickOpen(
      WidgetTester tester, {
      Future<void> Function()? before,
    }) async {
      window(tester, const Size(1280, 800));
      await seed(tester);
      await host(tester, drawer());
      await before?.call();
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      final at = tester.getCenter(findTooltip(tooltip));
      await mouse.addPointer(location: at);
      await tester.pump();
      await mouse.down(at);
      await mouse.up();
      await mouse.moveTo(const Offset(1, 799));
      await tester.pumpAndSettle();
      expect(find.text(items[0]), findsOneWidget);
      expect(buttonFocused(tester), isFalse, reason: 'no mark on the ⋮');
      for (final item in items) {
        expect(focused(tester, find.text(item)), isFalse, reason: item);
      }
    }

    testWidgets('$site: Esc closes it, with no focus mark on the ⋮', (
      tester,
    ) async {
      await clickOpen(tester);
      await key(tester, LogicalKeyboardKey.escape);
      expect(find.text(items[0]), findsNothing);
      expect(buttonFocused(tester), isFalse);
    });

    testWidgets('$site: ↓ goes to its first item and on through them', (
      tester,
    ) async {
      await clickOpen(tester);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focused(tester, find.text(items[0])), isTrue);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focused(tester, find.text(items[1])), isTrue);
    });

    testWidgets('$site: ↑ goes to its last item', (tester) async {
      await clickOpen(tester);
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(focused(tester, find.text(items.last)), isTrue);
    });

    testWidgets('$site: Tab goes to its first item', (tester) async {
      await clickOpen(tester);
      await key(tester, LogicalKeyboardKey.tab);
      expect(focused(tester, find.text(items[0])), isTrue);
    });

    testWidgets('$site: Esc gives focus back to where it was (another '
        'row), not to the ⋮', (tester) async {
      const other = 'Poet';
      late FocusNode row;
      await clickOpen(
        tester,
        before: () async {
          row = Focus.of(tester.element(find.text(other)))..requestFocus();
          await tester.pumpAndSettle();
          expect(row.hasPrimaryFocus, isTrue);
        },
      );
      await key(tester, LogicalKeyboardKey.escape);
      expect(find.text(items[0]), findsNothing);
      expect(row.hasPrimaryFocus, isTrue);
      expect(buttonFocused(tester), isFalse);
    });

    /// The page at 390×844, [before] run on it, then the ⋮ tapped (a
    /// touch); returns the focus from just before the tap.
    Future<FocusNode?> touchOpen(
      WidgetTester tester, {
      Future<void> Function()? before,
    }) async {
      window(tester, const Size(390, 844));
      await seed(tester);
      await host(tester, drawer());
      await before?.call();
      final focus = FocusManager.instance.primaryFocus;
      await tester.tap(findTooltip(tooltip));
      await tester.pumpAndSettle();
      expect(find.text(items[0]), findsOneWidget);
      expect(buttonFocused(tester), isFalse, reason: 'no mark on the ⋮');
      return focus;
    }

    testWidgets('$site: a touch open leaves focus where it was', (
      tester,
    ) async {
      final before = await touchOpen(tester);
      expect(FocusManager.instance.primaryFocus, before);
    });

    testWidgets('$site: a touch open keeps a typing search field focused '
        'and its keyboard up', (tester) async {
      await touchOpen(
        tester,
        before: () async {
          await tester.tap(find.byType(EditableText));
          await tester.pumpAndSettle();
          await tester.enterText(find.byType(EditableText), 'Co');
          await tester.pumpAndSettle();
          expect(tester.testTextInput.isVisible, isTrue);
        },
      );
      expect(
        tester
            .state<EditableTextState>(find.byType(EditableText))
            .widget
            .focusNode
            .hasPrimaryFocus,
        isTrue,
      );
      expect(tester.testTextInput.isVisible, isTrue);
    });
  });

  /// What a screen reader says for [n]: its label and hint.
  String said(SemanticsNode n) {
    final d = n.getSemanticsData();
    return '${d.label} ${d.hint}';
  }

  /// Settings › Agents, Skills and MCP servers (one server, Context7).
  final pages = <String, Widget>{
    'Agents': const AgentsScreen(),
    'Skills': const SkillsScreen(),
    'MCP servers': const McpServersScreen(),
  };
  final server = McpServerConfig(
    id: 'ctx',
    title: 'Context7',
    url: 'https://mcp.example.com/mcp',
    galleryId: null,
    toolPolicy: const {},
    createdAt: DateTime(2026),
  );

  Future<void> library(WidgetTester tester, String page) async {
    window(tester, const Size(390, 844));
    c.dispose();
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        mcpServersProvider.overrideWith((ref) => Stream.value([server])),
      ],
    );
    await seed(tester);
    await host(tester, pages[page]!);
  }

  group('REG-267 line 10: the library pages\' Search node is the field '
      'alone', () {
    for (final page in pages.keys) {
      testWidgets(page, (tester) async {
        final handle = tester.ensureSemantics();
        await library(tester, page);
        // The search row: the field with its 8 px above and below.
        final row = tester.getRect(find.byType(AgentsSearchRow));
        final node = tester.getSemantics(find.byType(TextField));
        expect(said(node), contains(_en.commonSearch));
        expect(
          node.rect.height,
          lessThanOrEqualTo(row.height),
          reason: 'the node: ${node.rect}, the row: $row',
        );
        // A touch on the list's empty foot isn't the search field.
        final root = semanticsOwner(tester).rootSemanticsNode!;
        SemanticsNode? hit;
        void visit(SemanticsNode n, Matrix4 toView) {
          final m = n.transform == null
              ? toView
              : (toView.clone()..multiply(n.transform!));
          final r = MatrixUtils.transformRect(m, n.rect);
          if (r.contains(const Offset(195, 830)) &&
              said(n).contains(_en.commonSearch)) {
            hit = n;
          }
          n.visitChildren((child) {
            visit(child, m);
            return true;
          });
        }

        visit(root, Matrix4.identity());
        expect(hit, isNull);
        handle.dispose();
      });
    }
  });

  group('XC-58 line 4: each library page\'s "No matches" is a live '
      'region', () {
    for (final page in pages.keys) {
      testWidgets(page, (tester) async {
        final handle = tester.ensureSemantics();
        await library(tester, page);
        await tester.enterText(find.byType(TextField), 'zzzz');
        await tester.pumpAndSettle();
        final data = tester
            .getSemantics(find.text(_en.historyNoMatches))
            .getSemanticsData();
        expect(data.label, _en.historyNoMatches);
        expect(data.flagsCollection.isLiveRegion, isTrue);
        handle.dispose();
      });
    }
  });

  /// The rows named [names] in tab order: Tab pressed [presses] times from
  /// where focus is, each press's focus counted to the row it is in.
  Future<Map<String, Set<FocusNode>>> stopsPerRow(
    WidgetTester tester,
    List<String> names, {
    int presses = 12,
  }) async {
    final stops = {for (final n in names) n: <FocusNode>{}};
    for (var i = 0; i < presses; i++) {
      await key(tester, LogicalKeyboardKey.tab);
      final focus = FocusManager.instance.primaryFocus!;
      for (final n in names) {
        final row = find
            .ancestor(of: find.text(n), matching: find.byType(ListTile))
            .first
            .evaluate()
            .single;
        var inside = false;
        focus.context?.visitAncestorElements((e) {
          inside = e == row;
          return !inside;
        });
        if (inside) stops[n]!.add(focus);
      }
    }
    return stops;
  }

  group('XC-56: a Skills or MCP servers sheet row is one Tab stop', () {
    testWidgets('Skills sheet: one stop a row; Space on it toggles; the '
        'switch still takes a tap', (tester) async {
      window(tester, const Size(1280, 800));
      await seed(tester);
      final changes = <(String, bool)>[];
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          SkillsSheet(
            config: SkillsSheetConfig(
              choice: SkillChoice.none,
              hint: 'hint',
              onChanged: (id, on) => changes.add((id, on)),
              onReset: () {},
            ),
          ),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      final stops = await stopsPerRow(tester, ['Cite sources', 'Plain']);
      expect(stops.values.map((s) => s.length), [1, 1], reason: '$stops');
      stops['Plain']!.single.requestFocus();
      await tester.pumpAndSettle();
      await key(tester, LogicalKeyboardKey.space);
      expect(changes.last, ('s2', true));
      await tester.tap(
        find.descendant(
          of: find.ancestor(
            of: find.text('Cite sources'),
            matching: find.byType(ListTile),
          ),
          matching: find.byType(Switch),
        ),
      );
      await tester.pumpAndSettle();
      expect(changes.last, ('s1', true));
    });

    testWidgets('MCP servers sheet: one stop a row; Space on it toggles', (
      tester,
    ) async {
      window(tester, const Size(1280, 800));
      final second = McpServerConfig(
        id: 'gh',
        title: 'GitHub',
        url: 'https://api.example.com/mcp',
        galleryId: null,
        toolPolicy: const {},
        createdAt: DateTime(2026),
      );
      final scope = ProviderContainer(
        overrides: [
          mcpChatServersProvider.overrideWith((ref) async => [server, second]),
        ],
      );
      addTearDown(scope.dispose);
      final changes = <(String, bool)>[];
      await tester.pumpWidget(
        l10nProviderHost(
          scope,
          McpToolsSheet(
            selected: const <String>{},
            incognito: false,
            onChanged: (id, on) => changes.add((id, on)),
          ),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      final stops = await stopsPerRow(tester, ['Context7', 'GitHub']);
      expect(stops.values.map((s) => s.length), [1, 1], reason: '$stops');
      stops['GitHub']!.single.requestFocus();
      await tester.pumpAndSettle();
      await key(tester, LogicalKeyboardKey.space);
      expect(changes.last, ('gh', true));
    });
  });

  testWidgets('UNC-347: a model\'s capability checkbox row is one Tab stop, '
      'read with its name and state', (tester) async {
    final handle = tester.ensureSemantics();
    final values = {'Vision': false, 'Tools': true};
    await tester.pumpWidget(
      l10nHost(
        StatefulBuilder(
          builder: (context, setState) => Column(
            children: [
              for (final MapEntry(:key, :value) in values.entries)
                CapabilityCheckRow(
                  label: key,
                  value: value,
                  onChanged: (v) => setState(() => values[key] = v),
                ),
            ],
          ),
        ),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    final stops = await stopsPerRow(tester, ['Vision', 'Tools'], presses: 6);
    expect(stops.values.map((s) => s.length), [1, 1], reason: '$stops');
    stops['Vision']!.single.requestFocus();
    await tester.pumpAndSettle();
    await key(tester, LogicalKeyboardKey.space);
    expect(values['Vision'], isTrue);
    // Tapped on the box itself, it still toggles.
    await tester.tap(find.byType(Checkbox).last);
    await tester.pumpAndSettle();
    expect(values['Tools'], isFalse);
    // One screen-reader stop, its name with the box's state; no nameless
    // checkbox after it.
    final row = tester.getSemantics(find.text('Vision')).getSemanticsData();
    expect(row.label, 'Vision');
    expect(row.flagsCollection.isChecked, CheckedState.isTrue);
    expect(
      semanticsStops(tester).where(
        (n) =>
            n.getSemanticsData().flagsCollection.isChecked !=
                CheckedState.none &&
            spokenName(n).isEmpty,
      ),
      isEmpty,
    );
    handle.dispose();
  });

  group('XC-57: the version switcher says what it switches', () {
    for (final (locale, label, locked) in const [
      ('en', 'Version 1 of 2', 'Locked: you sent a request after this reply'),
      ('zh', '第 1 个版本，共 2 个', '已锁定：此回复之后你又发送了请求'),
    ]) {
      testWidgets('$locale: the counter reads "$label", drawn "1/2"; a '
          'locked one says why', (tester) async {
        final handle = tester.ensureSemantics();
        Future<void> pump({required bool lock}) async {
          await tester.pumpWidget(
            l10nHost(
              Center(
                child: VersionPager(
                  index: 0,
                  count: 2,
                  locked: lock,
                  onSelect: (_) {},
                ),
              ),
              locale: Locale(locale),
              scaffold: true,
            ),
          );
          await tester.pumpAndSettle();
        }

        await pump(lock: false);
        final width = tester.getSize(find.byType(VersionPager)).width;
        expect(find.text('1/2'), findsOneWidget);
        var data = tester.getSemantics(find.text('1/2')).getSemanticsData();
        expect(data.label, label);
        expect(data.hint, isEmpty);
        await pump(lock: true);
        data = tester.getSemantics(find.text('1/2')).getSemanticsData();
        expect(data.label, label);
        expect(data.hint, locked);
        expect(tester.getSize(find.byType(VersionPager)).width, width);
        handle.dispose();
      });
    }
  });

  group('REG-265: a cut description is read whole', () {
    const lead =
        'Rewrites text so it reads as written by a person: removes '
        'inflated symbolism, promotional language, superficial analyses, '
        'vague attributions, em dash overuse, rule of three, AI vocabulary '
        'words, negative parallelisms and excessive conjunctive phrases '
        'FINAL-WORDS-HERE';
    for (final (name, width, text) in const [
      ('cut to "…"', 300.0, lead),
      ('the tail alone', 90.0, 'Supercalifragilisticexpialidocious words'),
    ]) {
      testWidgets(name, (tester) async {
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(
          l10nHost(
            Center(
              child: SizedBox(
                width: width,
                child: TailKeptText(lead: text, tail: '~4 tok'),
              ),
            ),
            scaffold: true,
          ),
        );
        await tester.pumpAndSettle();
        final drawn = tester.widget<Text>(find.byType(Text)).data!;
        expect(drawn, isNot(contains(text)), reason: 'drawn cut: $drawn');
        final spoken = semanticsStops(
          tester,
        ).map(spokenName).where((l) => l.contains('~4 tok')).toList();
        expect(spoken, ['$text · ~4 tok']);
        handle.dispose();
      });
    }
  });
}
