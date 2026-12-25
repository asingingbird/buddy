import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/services/nav/nav_config_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';

/// APP-17.3 (owner, 2026-11-08): a bottom-bar button is only as tall as its
/// icon and label need, and as wide as the widest label among the buttons the
/// bar then shows, so the bar fits as many as it can. The side rail keeps its
/// squares.
void main() {
  late AppDatabase db;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    db = await returningUserDatabase();
  });

  tearDown(() => db.close());

  /// Pumps the real shell (router + branches) at [size] with OS text
  /// [textScale].
  Future<void> pumpShell(
    WidgetTester tester, {
    required Size size,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: l10nRouterHost(container.read(routerProvider)),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The bar's buttons in render order.
  List<String> barIds(WidgetTester tester) => [
    for (final b in tester.widgetList<NavRailButton>(
      find.byType(NavRailButton),
    ))
      b.item.id,
  ];

  /// The highlight box of the button for [id].
  Size boxOf(WidgetTester tester, String id) => tester.getSize(
    find.descendant(
      of: find.byWidgetPredicate((w) => w is NavRailButton && w.item.id == id),
      matching: find.byType(InkWell),
    ),
  );

  double barHeight(WidgetTester tester) => tester
      .getSize(
        find
            .ancestor(
              of: find.byType(NavRailButton).first,
              matching: find.byType(Row),
            )
            .first,
      )
      .height;

  testWidgets('at the largest text a bar button is a wide, short box as tall '
      'as its icon and label', (tester) async {
    await pumpShell(tester, size: const Size(360, 640), textScale: 2);

    // 56 px of icon and label plus the bar's 10 px above and below. Square
    // buttons as wide as the longest label made this bar far taller.
    expect(barHeight(tester), 76);
    for (final id in barIds(tester)) {
      final box = boxOf(tester, id);
      expect(box.height, 56, reason: id);
      expect(box.width, greaterThan(box.height), reason: id);
    }
  });

  testWidgets('the bar sizes its buttons by the labels it shows, so a narrow '
      'phone keeps Chat', (tester) async {
    await pumpShell(tester, size: const Size(360, 640));
    // A saved bar with Translate (the first-launch bar before APP-19.1).
    await ProviderScope.containerOf(
      tester.element(find.byType(NavRailButton).first),
    ).read(navConfigProvider.notifier).show('translate');
    await tester.pumpAndSettle();

    // Translate overflows into Tools here; sizing every button for its longer
    // label fitted only Tools and Settings.
    expect(barIds(tester), ['chat', 'tools', 'settings']);
    final width = boxOf(tester, 'settings').width;
    for (final id in barIds(tester)) {
      expect(boxOf(tester, id).width, width, reason: id);
    }
  });

  testWidgets('the side rail keeps one square for every button', (
    tester,
  ) async {
    await pumpShell(tester, size: const Size(1000, 800), textScale: 2);

    final boxes = {for (final id in barIds(tester)) boxOf(tester, id)};
    expect(boxes, hasLength(1));
    expect(boxes.single.width, boxes.single.height);
    expect(boxes.single.width, greaterThan(56));
  });
}
