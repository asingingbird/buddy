import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';

/// The shell's own behaviour must not depend on what language it renders in.
///
/// Two things used to: the wide rail split Settings out of the top group by
/// comparing its rendered LABEL to the English word 'Settings', and the Tools
/// overflow entry carried a hardcoded English label. In Chinese the label is
/// '设置', so the comparison never matched — Settings joined the scrollable top
/// group instead of pinning to the bottom, and the overflow button read 'Tools'
/// in an otherwise-Chinese rail. Both are asserted here in zh, where the English
/// spelling cannot accidentally satisfy them.
void main() {
  late AppDatabase db;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    db = await returningUserDatabase();
  });

  tearDown(() => db.close());

  /// Pumps the real shell (router + branches) at [size] in [locale].
  Future<ProviderContainer> pumpShell(
    WidgetTester tester, {
    required Locale locale,
    Size size = const Size(1000, 1000),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: l10nRouterHost(container.read(routerProvider), locale: locale),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  /// The rail/bar buttons in render order, as (id, label) pairs.
  List<({String id, String label})> buttons(WidgetTester tester) => [
    for (final b in tester.widgetList<NavRailButton>(
      find.byType(NavRailButton),
    ))
      (id: b.item.id, label: b.item.label),
  ];

  AppLocalizations l10nFor(WidgetTester tester) =>
      AppLocalizations.of(tester.element(find.byType(NavRailButton).first));

  Finder buttonOf(String id) =>
      find.byWidgetPredicate((w) => w is NavRailButton && w.item.id == id);

  testWidgets('the wide rail pins Settings to the bottom in Chinese too', (
    tester,
  ) async {
    const railHeight = 1000.0;
    await pumpShell(
      tester,
      locale: const Locale('zh'),
      size: const Size(1000, railHeight),
    );

    final ids = buttons(tester).map((b) => b.id).toList();
    expect(ids, isNotEmpty, reason: 'the rail rendered no buttons');
    // The pin is a partition, not a duplicate: exactly one Settings button.
    expect(ids.where((id) => id == 'settings').length, 1);

    // Ordering alone cannot see the pin — Settings is appended last either way.
    // The pin is GEOMETRY: a Spacer sits between the top group and Settings, so
    // Settings hugs the bottom of the rail rather than stacking under the group.
    final settingsY = tester.getCenter(buttonOf('settings')).dy;
    final aboveY = tester.getCenter(buttonOf(ids[ids.length - 2])).dy;
    expect(
      settingsY,
      greaterThan(railHeight - 80),
      reason:
          'Settings must pin to the BOTTOM of the wide rail. Splitting the rail '
          'by the rendered label only works in English (zh renders 设置); '
          'partition by NavItem.id instead.',
    );
    expect(
      settingsY - aboveY,
      greaterThan(200),
      reason: 'the flexible gap between the top group and Settings collapsed',
    );
  });

  testWidgets('the Tools overflow entry reads its label from the catalog', (
    tester,
  ) async {
    await pumpShell(tester, locale: const Locale('zh'));
    final l10n = l10nFor(tester);

    final tools = buttons(tester).where((b) => b.id == 'tools').toList();
    expect(
      tools,
      hasLength(1),
      reason: 'the default config hides tools, so the overflow entry shows',
    );
    expect(
      tools.single.label,
      l10n.navTools,
      reason: 'the overflow entry must not carry a hardcoded English label',
    );
    // Guard the assertion itself: zh must actually differ from the English
    // spelling, or a hardcoded 'Tools' would satisfy the check above.
    expect(l10n.navTools, isNot('Tools'));
  });

  testWidgets('every rail label comes from the catalog in Chinese', (
    tester,
  ) async {
    await pumpShell(tester, locale: const Locale('zh'));

    for (final b in buttons(tester)) {
      expect(
        RegExp(r'[A-Za-z]').hasMatch(b.label),
        isFalse,
        reason:
            'nav button "${b.id}" renders Latin text in a Chinese UI: '
            '"${b.label}"',
      );
    }
  });

  testWidgets('the narrow bottom bar pins Settings last in Chinese too', (
    tester,
  ) async {
    await pumpShell(
      tester,
      locale: const Locale('zh'),
      size: const Size(400, 900),
    );

    final ids = buttons(tester).map((b) => b.id).toList();
    expect(ids.last, 'settings');
  });
}
