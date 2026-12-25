import 'package:buddy/app/nav_registry.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/settings/navigation_settings_screen.dart';
import 'package:buddy/services/nav/nav_config_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));
  for (final size in [const Size(390, 844), const Size(1000, 800)]) {
    for (final language in ['en', 'zh']) {
      testWidgets('R79 SET-42.1 32px invisible minus target $size $language', (
        tester,
      ) async {
        final db = AppDatabase(NativeDatabase.memory());
        final container = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        addTearDown(() async {
          container.dispose();
          await db.close();
        });
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            const NavigationSettingsScreen(),
            locale: Locale(language),
            theme: l10nTheme(),
          ),
        );
        await tester.pumpAndSettle();
        for (final id in [...container.read(navConfigProvider).visible]) {
          if (id != 'draw' && navDestinationOf(id)?.removable == true) {
            await tester.runAsync(
              () => container.read(navConfigProvider.notifier).hide(id),
            );
          }
        }
        await tester.pumpAndSettle();
        final targets = find.byWidgetPredicate(
          (w) =>
              w is GestureDetector &&
              w.behavior == HitTestBehavior.opaque &&
              w.excludeFromSemantics &&
              w.child is SizedBox &&
              (w.child! as SizedBox).width == 32,
        );
        expect(targets, findsWidgets);
        final target = targets.first;
        final before = container.read(navConfigProvider).visible.length;
        expect(tester.getSize(target), const Size(32, 32));
        final rect = tester.getRect(target);
        await tester.tapAt(Offset(rect.left + 1, rect.center.dy));
        await tester.pumpAndSettle();
        expect(container.read(navConfigProvider).visible.length, before - 1);
      });
    }
  }
}
