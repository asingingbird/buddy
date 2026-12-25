import 'dart:convert';

import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/settings/navigation_settings_screen.dart';
import 'package:buddy/features/tools/tool_tile.dart';
import 'package:buddy/services/nav/nav_config_provider.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fault_injection.dart';
import 'support/l10n_host.dart';

class _FailingNavSave extends SettingsRepo {
  _FailingNavSave(super.db);
  var fail = false;

  @override
  Future<void> setString(String key, String value) async {
    if (fail && key == 'nav.bar.config') {
      throw const InjectedFault('disk full');
    }
    return super.setString(key, value);
  }
}

void main() {
  late AppDatabase db;
  late _FailingNavSave repo;
  late ProviderContainer container;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = _FailingNavSave(db);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        settingsRepoProvider.overrideWithValue(repo),
      ],
    );
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(container, const NavigationSettingsScreen()),
    );
    await tester.pumpAndSettle();
  }

  /// Lets a move finish: its save and the stored bar's read resolve between
  /// frames, then its flight settles.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();
    }
  }

  List<String> bar(WidgetTester tester) => [
    for (final b in tester.widgetList<NavRailButton>(
      find.byType(NavRailButton),
    ))
      b.item.id,
  ];

  Future<List<String>> stored(WidgetTester tester) async {
    final raw = await tester.runAsync(
      () => SettingsRepo(db).getString('nav.bar.config'),
    );
    return NavConfig.fromJson(jsonDecode(raw!) as Map<String, dynamic>).visible;
  }

  List<String> notices() => [
    for (final n in container.read(notificationServiceProvider)) n.message,
  ];

  Finder minus(String id) => find.descendant(
    of: find.byKey(ValueKey('bar_$id')),
    matching: find.byIcon(AppIcons.navTakeOffBar),
  );

  // SET-33 line 13: when saving the bar failed, the error went uncaught, the
  // editor ignored every later + and − until the page was left, the moved tile
  // stayed blank and an empty slot stayed on the bar, nothing was said, and
  // the change was gone at the next start. Now the stored bar comes back with
  // "Could not save the setting.", as on General, and the editor keeps working.
  testWidgets('a failed save puts the stored bar back and the editor works', (
    tester,
  ) async {
    await pump(tester);
    final start = bar(tester);
    expect(start, containsAllInOrder(['chat', 'draw', 'call']));

    repo.fail = true;
    await tester.tap(minus('draw'));
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(container.read(navConfigProvider).visible, contains('draw'));
    expect(bar(tester), start);
    expect(find.byKey(const ValueKey('bar_placeholder')), findsNothing);
    expect(
      find.ancestor(
        of: find.byKey(const ValueKey('bar_draw')),
        matching: find.byWidgetPredicate((w) => w is Opacity && w.opacity == 0),
      ),
      findsNothing,
    );
    expect(notices(), ['Could not save the setting.']);

    // Let the error's pop-up go; it sits over the tools.
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();

    // The disk recovers: + and − work again, and are stored.
    repo.fail = false;
    await tester.tap(
      find.descendant(
        of: find.byWidgetPredicate((w) => w is ToolTile && w.dest.id == 'ocr'),
        matching: find.byIcon(Icons.add),
      ),
    );
    await settle(tester);
    expect(container.read(navConfigProvider).visible, contains('ocr'));
    expect(await stored(tester), contains('ocr'));
    await tester.tap(minus('call'));
    await settle(tester);
    expect(container.read(navConfigProvider).visible, isNot(contains('call')));
    expect(await stored(tester), isNot(contains('call')));
    expect(tester.takeException(), isNull);
  });

  // A drag's new order is saved through the same path.
  testWidgets('a failed reorder puts the stored order back', (tester) async {
    await pump(tester);
    final start = container.read(navConfigProvider).visible;
    repo.fail = true;
    await tester.runAsync(
      () => container.read(navConfigProvider.notifier).setVisibleOrder([
        'chat',
        'call',
        'draw',
        'settings',
      ]),
    );
    await tester.pumpAndSettle();
    expect(container.read(navConfigProvider).visible, start);
    expect(notices(), ['Could not save the setting.']);
  });
}
