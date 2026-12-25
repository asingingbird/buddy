// The layer rule around every search box (DESIGN.md §4), now that every box
// is 36 px (owner, 2026-12-01, BD-SEARCH-HEIGHT C: "36 px for every box",
// with the owner's note: "make sure our layers pading rule still works"):
// each box opened in its screen in the whole app with real fonts, on a
// 390×844 phone and a 1280×800 window, at Text size 14 and 20, in English
// and Chinese, stands 8 px under the layer above it (the top bar, a control
// row, a sheet's title, a drawer's title row; 4 px under a sheet header's
// 48 px touch row of buttons, LAYOUT-3 A) and 16 px over the first content
// under it (8 over a control row, and over a code panel's code), measured
// on what is drawn; and it is the one height, `SearchBox.heightOf`, in
// each, or as tall as a button drawn in it (Browse's Show all, whose pill
// keeps its Material padding: owner, 2026-11-15).
import 'dart:async';
import 'dart:math' as math;

import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/services/settings/ui_language_provider.dart';
import 'package:buddy/ui/widgets/reaching_target.dart';
import 'package:buddy/ui/widgets/search_box.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/layer_rule_app.dart';
import 'support/search_boxes.dart';

const _windows = [
  LayerWindow('390x844', Size(390, 844), TargetPlatform.android, 24, 16),
  LayerWindow('1280x800', Size(1280, 800), TargetPlatform.linux, 0, 0),
];

/// The text sizes and languages each box is measured at, one after the
/// other in the same app: both sizes and both languages in each window.
/// (All four pairs at both widths were measured for the owner's answer,
/// 2026-12-01.)
const _looks = [(14.0, UiLanguage.en), (20.0, UiLanguage.zh)];

void main() {
  setUpAll(setUpLayerFonts);

  for (final win in _windows) {
    for (final box in searchBoxes) {
      testWidgets('${box.name} (${win.name}): ${box.aboveGap.toInt()} px '
          'under the layer above, ${box.belowGap.toInt()} over what is under '
          'it, at Text size 14 and 20, in English and Chinese', (tester) async {
        final app = await pumpLayerApp(
          tester,
          win,
          overrides: searchBoxOverrides(),
          seed: searchBoxSeed(),
        );
        await app.go(tester, box.route);
        final field = await box.open(tester, app);
        expect(field, findsOneWidget, reason: box.name);
        for (final (size, language) in _looks) {
          // Set as the Settings page sets them; the saves end as it settles.
          unawaited(app.container.read(uiTextSizeProvider.notifier).set(size));
          unawaited(
            app.container.read(uiLanguageProvider.notifier).set(language),
          );
          await settleLayerApp(tester);
          final drawn = searchBoxRect(tester, field);
          // A button drawn in the box (its Material, its target reaching
          // past the box): Browse's Show all.
          final inBox = find.descendant(
            of: find.descendant(
              of: find.ancestor(of: field, matching: find.byType(SearchBox)),
              matching: find.byType(ReachingTarget),
            ),
            matching: find.byType(Material),
          );
          final held = inBox.evaluate().isEmpty
              ? 0.0
              : tester.getSize(inBox.first).height;
          final above = box.above(tester, win);
          final below = box.below(tester, drawn);
          expectLayerGaps(
            '${box.name} ${win.name} $size ${language.id}',
            {
              'above->box': drawn.top - above.bottom,
              'box->below': below.top - drawn.bottom,
              'box height': drawn.height,
            },
            {
              'above->box': box.aboveGap,
              'box->below': box.belowGap,
              'box height': math.max(
                SearchBox.heightOf(tester.element(field)),
                held,
              ),
            },
          );
        }
        await app.dispose(tester);
      });
    }
  }
}
