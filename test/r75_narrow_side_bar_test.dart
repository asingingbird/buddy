import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart' show ReasoningEffort;
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/side_app.dart';

/// CHAT-38.2 A (owner, 2026-11-16): CHAT-37.1 A's fix beside the bottom bar
/// too. In a window narrower than 600 px (split screen on a phone on its
/// side) with Android's button bar at either side, the options dropdown of
/// Chat, Draw and the Workshop no longer pulls its agent card's rows and its
/// scrollbar in from the bar, and opens centred on the page you can see; the
/// page still reaches under the bar and gets the touches there.
///
/// The real app and shell (support/side_app.dart): a 430×390 window, a
/// 24 px status bar and a 48 px button bar on the right or on the left.
void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  setUpAll(() => loadRealFonts(materialIcons: true));

  const size = Size(430, 390);

  Future<ProviderContainer> pump(WidgetTester tester, FakeViewPadding bars) =>
      pumpApp(
        tester,
        size: size,
        padding: bars,
        seed: (c) async {
          final repo = c.read(providerRepoProvider);
          await repo.upsertModel(
            const ent.Model(
              id: 'm1',
              providerId: 'p1',
              apiName: 'gpt-test',
              displayName: 'GPT Test',
              caps: ent.ModelCapabilities(
                vision: true,
                tools: true,
                acceptsTemperature: true,
                acceptsReasoningEffort: true,
                reasoningOutput: true,
              ),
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
          await c
              .read(agentRepoProvider)
              .upsertSkill(
                const Skill(
                  id: 'cite',
                  name: 'Cite sources',
                  description: 'Link every claim',
                  instructions: 'Cite.',
                ),
              );
          await c
              .read(mcpServerRepoProvider)
              .upsert(
                McpServerConfig(
                  id: 'ctx',
                  title: 'Context7',
                  url: 'https://mcp.context7.com/mcp',
                  createdAt: DateTime(2026),
                ),
              );
          await c
              .read(agentsProvider.notifier)
              .save(
                const Agent(
                  id: 'a1',
                  name: 'Tutor',
                  surface: AgentSurface.chat,
                  skillIds: ['cite'],
                ),
              );
          await c.read(agentRegistryProvider.notifier).refresh();
        },
      );

  /// Opens the open page's options, through the folded button a narrow
  /// window shows (or the bar where a page keeps it).
  Future<void> open(WidgetTester tester) async {
    final folded = find.byType(FoldedCapabilityButton);
    if (folded.evaluate().isNotEmpty) {
      tester.widget<FoldedCapabilityButton>(folded.first).onPressed!();
    } else {
      tester.widget<CapabilityBar>(find.byType(CapabilityBar)).onTap!();
    }
    await settle(tester);
  }

  double rightOf(Element e) {
    final box = e.renderObject! as RenderBox;
    return box.localToGlobal(Offset(box.size.width, 0)).dx;
  }

  /// The right edges of the dropdown's chevrons (and the Workshop's lock).
  List<double> rowEnds() => [
    for (final icon in [AppIcons.chevron, Icons.lock_outline])
      for (final e in find.byIcon(icon).evaluate()) rightOf(e),
  ];

  /// What the dropdown's Scrollbar is told of the window's side padding.
  EdgeInsets scrollbarPadding(WidgetTester tester) {
    final scrollbar = find.ancestor(
      of: find.byIcon(AppIcons.chevron).first,
      matching: find.byType(Scrollbar),
    );
    return MediaQuery.paddingOf(tester.element(scrollbar.first));
  }

  for (final (side, bars) in const [
    ('right', FakeViewPadding(top: 24, right: threeButtonBar)),
    ('left', FakeViewPadding(top: 24, left: threeButtonBar)),
  ]) {
    // The page you can see, beside the bar.
    final visibleLeft = bars.left;
    final visibleRight = size.width - bars.right;

    for (final (name, route, below, inset) in [
      ('Chat', '/chat', find.byType(AppSwitch), 0.0),
      ('the Workshop', '/workshop', find.byType(AppSwitch), 0.0),
      (
        'Draw',
        '/draw',
        find.ancestor(
          of: find.byType(SegmentedButton<int>),
          matching: find.byType(SettingsCard),
        ),
        8.0,
      ),
    ]) {
      testWidgets('$name, bar on the $side: the agent card\'s rows end level '
          'with the rows below, the scrollbar sees no side padding, and the '
          'card centres on the visible page', (tester) async {
        final c = await pump(tester, bars);
        await go(tester, c, route);
        await open(tester);
        final ends = rowEnds();
        expect(ends, isNotEmpty);
        expect(below, findsWidgets);
        final belowEnd = rightOf(below.evaluate().first);
        for (final end in ends) {
          expect(end, closeTo(belowEnd - inset, 0.01));
        }
        final padding = scrollbarPadding(tester);
        expect(padding.left, 0);
        expect(padding.right, 0);
        final card = find.ancestor(
          of: find.byIcon(AppIcons.chevron).first,
          matching: find.byType(SettingsCard),
        );
        expect(
          tester.getRect(card.first).center.dx,
          closeTo((visibleLeft + visibleRight) / 2, 0.5),
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('bar on the $side: the options\' dropdown list stays clear of '
        'the bar', (tester) async {
      final c = await pump(tester, bars);
      await go(tester, c, '/chat');
      await open(tester);
      final dropdown = find.byType(PanelDropdown<ReasoningEffort?>);
      await tester.ensureVisible(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(dropdown);
      await settle(tester);
      final list = find.byKey(const ValueKey('panel-dropdown-list'));
      expect(list, findsOneWidget);
      final rect = tester.getRect(list);
      expect(rect.left, greaterThanOrEqualTo(visibleLeft));
      expect(rect.right, lessThanOrEqualTo(visibleRight));
    });

    testWidgets('bar on the $side: a tooltip at the page\'s edge beside the '
        'bar stays clear of it', (tester) async {
      final c = await pump(tester, bars);
      await go(tester, c, '/chat');
      final buttons = find
          .byType(IconButton)
          .hitTestable()
          .evaluate()
          .where((e) => (e.widget as IconButton).tooltip != null);
      double centreOf(Element e) {
        final box = e.renderObject! as RenderBox;
        return box.localToGlobal(box.size.center(Offset.zero)).dx;
      }

      // The button nearest the bar.
      final nearest = buttons.reduce(
        (a, b) =>
            (side == 'right'
                ? centreOf(a) > centreOf(b)
                : centreOf(a) < centreOf(b))
            ? a
            : b,
      );
      final message = (nearest.widget as IconButton).tooltip!;
      final box = nearest.renderObject! as RenderBox;
      final gesture = await tester.startGesture(
        box.localToGlobal(box.size.center(Offset.zero)),
      );
      await tester.pump(const Duration(seconds: 1));
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 300));
      final tip = tester.getRect(find.text(message).last);
      expect(tip.left, greaterThanOrEqualTo(visibleLeft));
      expect(tip.right, lessThanOrEqualTo(visibleRight));
      await settle(tester);
    });

    testWidgets('bar on the $side: a drag starting under the bar scrolls the '
        'page', (tester) async {
      final c = await pump(tester, bars);
      await go(tester, c, '/settings');
      final scrollable = find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .first;
      final list = tester.state<ScrollableState>(scrollable);
      expect(list.position.pixels, 0);
      final under = side == 'right'
          ? size.width - threeButtonBar / 2
          : threeButtonBar / 2;
      await tester.dragFrom(Offset(under, 300), const Offset(0, -150));
      await settle(tester);
      expect(list.position.pixels, greaterThan(0));
    });

    // REG-267 line 14's rule in the strip on either side: an open picker's
    // tap-outside layer takes the strip's touches first.
    testWidgets('bar on the $side: a tap under the bar closes Translate\'s '
        'language picker', (tester) async {
      final c = await pump(tester, bars);
      await go(tester, c, '/translate');
      final pill = find.byType(MenuPickerField<TranslateLang?>).first;
      final page = tester.renderObject(
        find.ancestor(of: pill, matching: find.byType(Scaffold)).first,
      );
      final strip = Offset(
        side == 'right' ? size.width - threeButtonBar / 2 : threeButtonBar / 2,
        size.height / 2,
      );
      bool pageHit() =>
          tester.hitTestOnBinding(strip).path.any((e) => e.target == page);
      Finder menu() =>
          find.byWidgetPredicate((w) => w is Material && w.elevation == 8);
      expect(pageHit(), isTrue);
      await tester.tap(pill);
      await tester.pumpAndSettle();
      expect(menu(), findsOneWidget);
      expect(pageHit(), isFalse);
      await tester.tapAt(strip);
      await tester.pumpAndSettle();
      expect(menu(), findsNothing);
      expect(pageHit(), isTrue);
      expect(tester.takeException(), isNull);
    });
  }

  // History opens at the left, over the strip of a bar there; a tap under a
  // bar on the right, beside it, closes it.
  testWidgets('bar on the right: with History open, a tap under the bar '
      'closes it', (tester) async {
    final c = await pump(
      tester,
      const FakeViewPadding(top: 24, right: threeButtonBar),
    );
    await go(tester, c, '/chat');
    final scaffold = tester.state<ScaffoldState>(
      find
          .byWidgetPredicate((w) => w is Scaffold && w.drawer != null)
          .hitTestable()
          .first,
    );
    scaffold.openDrawer();
    await settle(tester);
    expect(scaffold.isDrawerOpen, isTrue);
    await tester.tapAt(Offset(size.width - threeButtonBar / 2, 300));
    await settle(tester);
    expect(scaffold.isDrawerOpen, isFalse);
  });
}
