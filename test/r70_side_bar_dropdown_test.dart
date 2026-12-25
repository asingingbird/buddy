import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:buddy/app/router.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart' show ReasoningEffort;
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/side_app.dart';

/// CHAT-37.1 A (owner, 2026-11-15): on a phone on its side with Android's
/// navigation bar on the right, the options dropdown of Chat, the Workshop
/// and Draw no longer pulls its agent card's rows and its scrollbar in from a
/// bar it isn't beside, and opens centred on the visible page; the page
/// still reaches under the bar, so the strip there is the page's own
/// background, dimmed with it under a drawer (Call's dark one too).
///
/// The real app and shell (support/side_app.dart), Android's bars as view
/// padding: a 24 px status bar and a 48 px navigation bar on the right.
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  const size = Size(844, 390);
  const barRight = FakeViewPadding(top: 24, right: threeButtonBar);

  Future<ProviderContainer> pump(WidgetTester tester) => pumpApp(
    tester,
    size: size,
    padding: barRight,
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

  Future<void> open(WidgetTester tester) async {
    // The open page's bar (the other branches' are offstage), through its
    // own tap handler: in the Workshop at 844 × 390 a test tap at the bar's
    // centre lands on a layer over it.
    tester.widget<CapabilityBar>(find.byType(CapabilityBar)).onTap!();
    await settle(tester);
  }

  /// The right edge of [e]'s box.
  double rightOf(Element e) {
    final box = e.renderObject! as RenderBox;
    return box.localToGlobal(Offset(box.size.width, 0)).dx;
  }

  /// The right edges of the dropdown's chevrons (and the Workshop's lock).
  List<double> rowEnds(WidgetTester tester) => [
    for (final icon in [AppIcons.chevron, Icons.lock_outline])
      for (final e in find.byIcon(icon).evaluate()) rightOf(e),
  ];

  /// What the dropdown's Scrollbar is told of the window's side padding.
  double scrollbarPaddingRight(WidgetTester tester) {
    final scrollbar = find.ancestor(
      of: find.byIcon(AppIcons.chevron).first,
      matching: find.byType(Scrollbar),
    );
    return MediaQuery.paddingOf(tester.element(scrollbar.first)).right;
  }

  // The rows under the agent card: the switches (Chat, the Workshop), or
  // Draw's option cards (a dropdown and a card are as wide; the rows in them
  // keep 8 px inside their edge).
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
    testWidgets('$name: with the bar on the right the agent card\'s rows end '
        'level with the rows below, and the scrollbar sees no side padding', (
      tester,
    ) async {
      final c = await pump(tester);
      await go(tester, c, route);
      await open(tester);
      final ends = rowEnds(tester);
      expect(ends, isNotEmpty);
      expect(below, findsWidgets);
      final belowEnd = rightOf(below.evaluate().first);
      for (final end in ends) {
        expect(end, closeTo(belowEnd - inset, 0.01));
      }
      expect(scrollbarPaddingRight(tester), 0);
      if (name != 'the Workshop') {
        // Centred on the page beside the bar, as the Workshop's already is.
        final page = find.byWidgetPredicate(
          (w) => w is Scaffold && w.appBar != null,
        );
        final pageRect = tester.getRect(page.first);
        final card = find.ancestor(
          of: find.byIcon(AppIcons.chevron).first,
          matching: find.byType(SettingsCard),
        );
        expect(
          tester.getRect(card.first).center.dx,
          closeTo((pageRect.left + pageRect.right - threeButtonBar) / 2, 0.5),
        );
      }
    });
  }

  /// The window's pixels, as RGBA.
  Future<(ByteData, int)> pixels(WidgetTester tester) async {
    final view = tester.binding.renderViews.first;
    final layer = view.debugLayer! as OffsetLayer;
    final bytes = await tester.runAsync(() async {
      final image = await layer.toImage(Offset.zero & view.size);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return data!;
    });
    return (bytes!, view.size.width.toInt());
  }

  int at((ByteData, int) image, double x, double y) =>
      image.$1.getUint32((y.toInt() * image.$2 + x.toInt()) * 4);

  /// A point under the bar, and one on the page beside it.
  const underBar = 844.0 - threeButtonBar / 2;
  const besideBar = 844.0 - threeButtonBar - 6;

  testWidgets('Call (always dark): the strip under the bar is Call\'s own '
      'background', (tester) async {
    final c = await pump(tester);
    // Call's indicator never settles: frames, not pumpAndSettle.
    c.read(routerProvider).go('/call');
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    final image = await pixels(tester);
    expect(at(image, underBar, 200), at(image, besideBar, 200));
    // Let Call's timers end with the tree.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 30));
  });

  testWidgets('Chat with History open: the strip is dimmed with the page', (
    tester,
  ) async {
    final c = await pump(tester);
    await go(tester, c, '/chat');
    tester
        .state<ScaffoldState>(
          find
              .byWidgetPredicate((w) => w is Scaffold && w.drawer != null)
              .hitTestable()
              .first,
        )
        .openDrawer();
    await settle(tester);
    final image = await pixels(tester);
    expect(at(image, underBar, 300), at(image, besideBar, 300));
  });

  // Told there is no bar, what floats over the page is still kept clear of
  // it: the page's overlay ends where the bar starts.
  const barStart = 844.0 - threeButtonBar;

  testWidgets('a tooltip at the page\'s right edge stays clear of the bar', (
    tester,
  ) async {
    final c = await pump(tester);
    await go(tester, c, '/chat');
    final buttons = find
        .byType(IconButton)
        .hitTestable()
        .evaluate()
        .where((e) => (e.widget as IconButton).tooltip != null);
    final rightmost = buttons.reduce((a, b) => rightOf(a) > rightOf(b) ? a : b);
    final message = (rightmost.widget as IconButton).tooltip!;
    final box = rightmost.renderObject! as RenderBox;
    final gesture = await tester.startGesture(
      box.localToGlobal(box.size.center(Offset.zero)),
    );
    await tester.pump(const Duration(seconds: 1));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 300));
    final tip = find.text(message).last;
    expect(tester.getRect(tip).right, lessThanOrEqualTo(barStart));
    expect(rightOf(rightmost), greaterThan(barStart - 60));
    await settle(tester);
  });

  testWidgets('the options\' dropdown list stays clear of the bar', (
    tester,
  ) async {
    final c = await pump(tester);
    await go(tester, c, '/chat');
    await open(tester);
    await tester.tap(find.byType(PanelDropdown<ReasoningEffort?>));
    await settle(tester);
    final list = find.byKey(const ValueKey('panel-dropdown-list'));
    expect(list, findsOneWidget);
    expect(tester.getRect(list).right, lessThanOrEqualTo(barStart));
  });

  // The page under the bar still gets touches there.
  testWidgets('with History open, a tap under the bar closes it', (
    tester,
  ) async {
    final c = await pump(tester);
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
    await tester.tapAt(const Offset(820, 300));
    await settle(tester);
    expect(scaffold.isDrawerOpen, isFalse);
  });

  testWidgets('a drag starting under the bar scrolls the page', (tester) async {
    final c = await pump(tester);
    await go(tester, c, '/settings');
    // The Settings list, which reaches under the bar (the rail's doesn't).
    final scrollable = find
        .byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        )
        .evaluate()
        .where((e) => rightOf(e) > 820)
        .single;
    final list = (scrollable as StatefulElement).state as ScrollableState;
    expect(list.position.pixels, 0);
    await tester.dragFrom(const Offset(820, 300), const Offset(0, -150));
    await settle(tester);
    expect(list.position.pixels, greaterThan(0));
  });
}
