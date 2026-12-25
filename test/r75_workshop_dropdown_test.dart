import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/features/agents/workshop/workshop_options_bar.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/side_app.dart';

/// AGT-44.1 A (owner, 2026-11-16): on a phone on its side the Workshop's
/// options dropdown opens 8 px under its options bar (or the folded options
/// button), only as tall as the room down to 8 px above the window's bottom
/// bar or its foot, and scrolls inside, so the bar's values stay readable and
/// its last row and bottom edge show in full. Desktop windows, where it
/// already fits under the bar (request 27), don't change.
///
/// The real app and shell (support/side_app.dart), Android's bars as view
/// padding; a model with tools, temperature and reasoning effort, no skills
/// and no MCP servers, a new session.
void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  setUpAll(() => loadRealFonts(materialIcons: true));

  Future<ProviderContainer> pump(
    WidgetTester tester,
    Size size,
    FakeViewPadding padding,
  ) async {
    final c = await pumpApp(
      tester,
      size: size,
      padding: padding,
      seed: (c) => c
          .read(providerRepoProvider)
          .upsertModel(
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
          ),
    );
    await go(tester, c, '/workshop');
    return c;
  }

  final bar = find.byType(WorkshopOptionsBar);

  /// Opens the dropdown through the bar's (or the folded button's) own tap
  /// handler: at 844 × 390 a test tap at the bar's centre lands on a layer
  /// over it.
  Future<void> open(WidgetTester tester) async {
    final full = find.descendant(of: bar, matching: find.byType(CapabilityBar));
    if (full.evaluate().isNotEmpty) {
      tester.widget<CapabilityBar>(full).onTap!();
    } else {
      tester
          .widget<FoldedCapabilityButton>(
            find.descendant(
              of: bar,
              matching: find.byType(FoldedCapabilityButton),
            ),
          )
          .onPressed!();
    }
    await settle(tester);
  }

  final webSearch = find.text('Web access');

  /// The dropdown's panel: the menu's Material around its scrolling rows.
  Finder panel() => find
      .ancestor(
        of: find
            .ancestor(of: webSearch, matching: find.byType(Scrollable))
            .first,
        matching: find.byType(Material),
      )
      .first;

  /// Scrolls the dropdown's rows to their end.
  Future<void> scrollToEnd(WidgetTester tester) async {
    final position = tester
        .state<ScrollableState>(
          find.ancestor(of: webSearch, matching: find.byType(Scrollable)).first,
        )
        .position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
  }

  group('AGT-44.1 A on a phone on its side the dropdown opens under the bar '
      'and scrolls', () {
    for (final (name, size, padding) in [
      (
        '844x390 with status and gesture bars',
        const Size(844, 390),
        const FakeViewPadding(top: 24, bottom: 24),
      ),
      (
        '844x390 with the buttons at the side',
        const Size(844, 390),
        const FakeViewPadding(top: 24, right: threeButtonBar),
      ),
      (
        '640x360 with the options folded',
        const Size(640, 360),
        const FakeViewPadding(top: 24, bottom: 24),
      ),
    ]) {
      testWidgets(name, (tester) async {
        await pump(tester, size, padding);
        if (size.width == 640) {
          expect(
            find.descendant(
              of: bar,
              matching: find.byType(FoldedCapabilityButton),
            ),
            findsOneWidget,
          );
        }
        final trigger = tester.getRect(bar);
        await open(tester);
        final foot = size.height - padding.bottom - 8;

        var rect = tester.getRect(panel());
        // Under the bar, so its values stay readable, and on screen.
        expect(rect.top, moreOrLessEquals(trigger.bottom + 8));
        expect(rect.bottom, lessThanOrEqualTo(foot + 0.01));
        // Only as tall as the room: it runs down to 8 px above the bar or
        // the foot, less at most the panel's own rounding.
        expect(rect.bottom, greaterThan(foot - 1));

        // Scrolled to the end, Web search and the panel's bottom edge show.
        await scrollToEnd(tester);
        rect = tester.getRect(panel());
        final last = tester.getRect(webSearch);
        expect(last.top, greaterThanOrEqualTo(rect.top));
        expect(last.bottom, lessThanOrEqualTo(rect.bottom));
        expect(rect.bottom, lessThanOrEqualTo(foot + 0.01));
      });
    }
  });

  testWidgets('AGT-44.1 A with less room than that the dropdown keeps its '
      '120 px least height, on screen', (tester) async {
    // 844 × 220 with status and gesture bars: 103 px under the bar.
    const padding = FakeViewPadding(top: 24, bottom: 24);
    await pump(tester, const Size(844, 220), padding);
    await open(tester);
    final rect = tester.getRect(panel());
    expect(rect.height, moreOrLessEquals(120));
    expect(rect.top, greaterThanOrEqualTo(padding.top));
    expect(rect.bottom, lessThanOrEqualTo(220 - padding.bottom + 0.01));
  });

  group('AGT-44.1 A a desktop window is unchanged', () {
    for (final size in const [Size(900, 600), Size(1280, 800)]) {
      testWidgets('${size.width.toInt()}x${size.height.toInt()}', (
        tester,
      ) async {
        await pump(tester, size, FakeViewPadding.zero);
        final trigger = tester.getRect(bar);
        await open(tester);
        final rect = tester.getRect(panel());
        expect(rect.top, moreOrLessEquals(trigger.bottom + 8));
        // 61–540 as since request 27: its whole height, no scrolling.
        expect(rect.top, moreOrLessEquals(61, epsilon: 1));
        expect(rect.bottom, moreOrLessEquals(540, epsilon: 1));
        final position = tester
            .state<ScrollableState>(
              find
                  .ancestor(of: webSearch, matching: find.byType(Scrollable))
                  .first,
            )
            .position;
        expect(position.maxScrollExtent, 0);
      });
    }
  });
}
