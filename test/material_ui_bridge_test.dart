import 'package:buddy/ui/app_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/layer_spacing_app.dart';

/// Flutter 3.50 moved Material into material_ui, and BuddyApp bridges the
/// packages still on the framework's copy (MaterialUiCompatibilityBridge in
/// its builder). The bridge's own Theme sets the legacy default IconTheme
/// over the whole app, so BuddyApp sets the app theme's again under it:
/// without that, every icon that takes the theme's colour turned from the
/// muted onSurfaceVariant to onSurface (2026-11-25).
void main() {
  setUpAll(setUpLayerApp);

  for (final dark in [false, true]) {
    testWidgets('icons keep the theme\'s icon colour under the bridge '
        '(${dark ? 'dark' : 'light'})', (tester) async {
      if (dark) {
        tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      }
      final app = await pumpLayerApp(tester, layerWindows.last, '/');
      final menu = tester.element(find.byIcon(AppIcons.history).first);
      final theme = Theme.of(menu);
      expect(theme.brightness, dark ? Brightness.dark : Brightness.light);
      expect(theme.iconTheme.color, theme.colorScheme.onSurfaceVariant);
      // The colour the top bar's menu icon is drawn in.
      expect(IconTheme.of(menu).color, theme.colorScheme.onSurfaceVariant);
      await closeLayerApp(tester, app);
    });
  }
}
