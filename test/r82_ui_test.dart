import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart' show ReasoningEffort;
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/side_app.dart';

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  // APP-27 line 1: with an options list open, Page Up and Page Down reached
  // the panel's own scroll under it, and the list, which follows its
  // trigger, left the window (Chat on a phone on its side: 341-597 in a
  // 390 px window). While the list is open it keeps them, Home and End too:
  // they move its highlight (owner, 2026-11-18, APP-27.1 A).
  for (final (size, padding, platform) in [
    (const Size(1024, 520), const FakeViewPadding(), TargetPlatform.linux),
    (
      const Size(844, 390),
      const FakeViewPadding(top: 24, right: threeButtonBar),
      TargetPlatform.android,
    ),
  ]) {
    for (final locale in ['en', 'zh']) {
      testWidgets('APP-27.1: page keys leave the panel and its open list in '
          'place, ${platform.name} $size $locale', (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        try {
          final c = await pumpApp(
            tester,
            size: size,
            padding: padding,
            locale: Locale(locale),
            seed: (c) => c
                .read(providerRepoProvider)
                .upsertModel(
                  const ent.Model(
                    id: 'm1',
                    providerId: 'p1',
                    apiName: 'gpt-test',
                    displayName: 'GPT Test',
                    caps: ent.ModelCapabilities(acceptsReasoningEffort: true),
                    tagIds: [],
                  ),
                ),
          );
          await go(tester, c, '/chat');
          tester.widget<CapabilityBar>(find.byType(CapabilityBar)).onTap!();
          await settle(tester);
          final picker = find.byType(PanelDropdown<ReasoningEffort?>);
          await tester.ensureVisible(picker);
          await tester.pumpAndSettle();
          final panel = tester
              .state<ScrollableState>(
                find
                    .ancestor(of: picker, matching: find.byType(Scrollable))
                    .first,
              )
              .position;
          // The panel scrolls in these windows, so Page Up had somewhere
          // to take it.
          expect(panel.pixels, greaterThan(0));
          await tester.tap(picker);
          await settle(tester);
          final list = find.byKey(const ValueKey('panel-dropdown-list'));
          final offset = panel.pixels;
          final bounds = tester.getRect(list);
          final dropdown = tester.widget<PanelDropdown<ReasoningEffort?>>(
            picker,
          );
          for (final key in [
            LogicalKeyboardKey.pageDown,
            LogicalKeyboardKey.pageUp,
            LogicalKeyboardKey.home,
            LogicalKeyboardKey.end,
            LogicalKeyboardKey.pageUp,
          ]) {
            await tester.sendKeyEvent(key);
            await tester.pumpAndSettle();
            expect(list, findsOneWidget, reason: '${key.keyLabel} closed it');
            expect(
              panel.pixels,
              offset,
              reason: '${key.keyLabel} scrolled the panel under the list',
            );
            final now = tester.getRect(list);
            expect(now, bounds, reason: '${key.keyLabel} moved the list');
            expect(now.top, greaterThanOrEqualTo(padding.top + 8));
            expect(
              now.bottom,
              lessThanOrEqualTo(size.height - padding.bottom - 8),
            );
          }
          // The keys moved only the highlight (owner, 2026-11-18, APP-27.1
          // A): the last Page Up left it a page above the last option, the
          // arrows go on from there, and Space still chooses.
          final page =
              (tester
                          .getRect(
                            find.descendant(
                              of: list,
                              matching: find.byType(Scrollable),
                            ),
                          )
                          .height /
                      48)
                  .floor();
          final from = dropdown.options.length - 1 - page;
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pumpAndSettle();
          await tester.sendKeyEvent(LogicalKeyboardKey.space);
          await tester.pumpAndSettle();
          expect(list, findsNothing);
          expect(
            tester.widget<PanelDropdown<ReasoningEffort?>>(picker).value,
            dropdown.options[from + 1],
          );
          expect(tester.takeException(), isNull);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }
  }
}
