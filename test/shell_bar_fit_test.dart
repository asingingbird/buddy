import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/app/nav_registry.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/nav/nav_config_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// The bottom bar as the owner chose it on 2026-11-10: the first-launch bar
/// (APP-19.1), the bar at iOS's largest text (APP-19.2) and Tools kept, lit,
/// while its pages show (REG-237.1).
///
/// Its own file: what fits on a phone's bar depends on how wide each label is,
/// which the test font doesn't show (every letter is a square), so this file
/// draws the app's text in the fonts a phone does, Roboto and Noto Sans CJK SC
/// (support/real_fonts.dart), and they stay loaded for every test here.
void main() {
  setUpAll(loadRealFonts);

  late AppDatabase db;
  late ProviderContainer container;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    db = await returningUserDatabase();
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  /// Pumps the real shell (router + branches) at [size] with OS text
  /// [textScale], on a database with nothing saved: the first launch.
  Future<void> pumpShell(
    WidgetTester tester, {
    required Size size,
    double textScale = 1,
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: l10nRouterHost(
          container.read(routerProvider),
          locale: locale,
          theme: AppTheme.light(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder buttonOf(String id) =>
      find.byWidgetPredicate((w) => w is NavRailButton && w.item.id == id);

  /// The bar's buttons in render order.
  List<String> barIds(WidgetTester tester) => [
    for (final b in tester.widgetList<NavRailButton>(
      find.byType(NavRailButton),
    ))
      b.item.id,
  ];

  NavItem itemOf(WidgetTester tester, String id) =>
      tester.widget<NavRailButton>(buttonOf(id)).item;

  /// The highlight box of the button for [id].
  Rect boxOf(WidgetTester tester, String id) => tester.getRect(
    find.descendant(of: buttonOf(id), matching: find.byType(InkWell)),
  );

  Finder labelOf(String id) =>
      find.descendant(of: buttonOf(id), matching: find.byType(Text));

  /// How much smaller than its laid-out size the label of [id] is drawn.
  double labelScaleOf(WidgetTester tester, String id) =>
      tester.getRect(labelOf(id)).width /
      tester.renderObject<RenderParagraph>(labelOf(id)).size.width;

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('APP-19.1: at first launch every phone from 320 to 412 px '
        'shows Chat, Draw, Call, Tools and Settings '
        '(${locale.languageCode})', (tester) async {
      await pumpShell(tester, size: const Size(320, 568), locale: locale);
      for (final size in const [
        Size(320, 568),
        Size(360, 640),
        Size(390, 844),
        Size(412, 915),
      ]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(barIds(tester), [
          'chat',
          'draw',
          'call',
          'tools',
          'settings',
        ], reason: '$size');
        expect(tester.takeException(), isNull, reason: '$size');
      }
      // Translate and the Workshop wait in Tools as ordinary tools (owner,
      // 2026-11-14: the Workshop is added in Settings › Navigation bar).
      expect(
        container.read(navConfigProvider).hidden,
        containsAll(['translate', 'workshop']),
      );
    });
  }

  for (final (size, textScale) in const [
    (Size(390, 844), 3.12),
    (Size(320, 568), 2.35),
  ]) {
    testWidgets('APP-19.2: at OS text ×$textScale a ${size.width.toInt()} px '
        'phone keeps Chat, Tools and Settings, a third of the bar each, and '
        'draws only a label wider than its button smaller', (tester) async {
      await pumpShell(tester, size: size, textScale: textScale);

      expect(barIds(tester), ['chat', 'tools', 'settings']);
      for (final id in barIds(tester)) {
        final box = boxOf(tester, id);
        expect(box.width, closeTo(size.width / 3 - 8, 0.01), reason: id);
        expect(
          tester.getRect(labelOf(id)).width,
          lessThanOrEqualTo(box.width + 0.01),
          reason: '$id is drawn inside its button',
        );
      }
      // “Chat” and “Tools” keep the full OS size; “Settings” is drawn at the
      // size that fills its button.
      expect(labelScaleOf(tester, 'chat'), closeTo(1, 1e-9));
      expect(labelScaleOf(tester, 'tools'), closeTo(1, 1e-9));
      expect(labelScaleOf(tester, 'settings'), lessThan(0.99));
      expect(
        tester.getRect(labelOf('settings')).width,
        closeTo(boxOf(tester, 'settings').width, 0.01),
      );
      // The bar keeps the height its full-size labels need.
      final fullLabel = tester.renderObject<RenderParagraph>(labelOf('chat'));
      expect(
        boxOf(tester, 'settings').height,
        24 + 2 + fullLabel.size.height + 4,
      );
      expect(tester.takeException(), isNull);
    });
  }

  for (final (size, textScale) in const [
    (Size(320, 568), 2.0),
    (Size(390, 844), 1.0),
  ]) {
    testWidgets('APP-19.2: at OS text ×$textScale a ${size.width.toInt()} px '
        'phone draws every bar label at full size', (tester) async {
      await pumpShell(tester, size: size, textScale: textScale);
      for (final id in barIds(tester)) {
        expect(labelScaleOf(tester, id), closeTo(1, 1e-9), reason: id);
      }
    });
  }

  testWidgets('REG-237.1: a page opened from Tools keeps Tools on the bar, '
      'lit, once the window grows until every tool fits', (tester) async {
    final nav = container.read(navConfigProvider.notifier);
    await nav.load();
    for (final d in navRegistry) {
      if (d.id != 'tools') await nav.show(d.id);
    }
    final tools = [
      for (final id in container.read(navConfigProvider).visible)
        if (id != 'settings') id,
    ];
    expect(tools, hasLength(navRegistry.length - 2));

    await pumpShell(tester, size: const Size(390, 844));
    final router = container.read(routerProvider);
    router.go('/tools/ocr');
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/tools/ocr');
    expect(itemOf(tester, 'tools').selected, isTrue);

    tester.view.physicalSize = const Size(1400, 1100);
    await tester.pumpAndSettle();
    // Still a page, with its back arrow; its tool shows on the bar, unlit,
    // and Tools stays, lit: one more button than the tools need.
    final l10n = AppLocalizations.of(
      tester.element(find.byType(Scaffold).first),
    );
    expect(router.state.uri.path, '/tools/ocr');
    expect(findTooltip(l10n.toolsBackToHub), findsOneWidget);
    expect(barIds(tester), [...tools, 'tools', 'settings']);
    expect(itemOf(tester, 'tools').selected, isTrue);
    expect(itemOf(tester, 'ocr').selected, isFalse);

    // Back on the Tools page, Tools is still there and lit.
    await tester.tap(findTooltip(l10n.toolsBackToHub));
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/tools');
    expect(itemOf(tester, 'tools').selected, isTrue);

    // Another tab: every tool fits, so Tools leaves the bar again.
    await tester.tap(buttonOf('chat'));
    await tester.pumpAndSettle();
    expect(barIds(tester), [...tools, 'settings']);
    expect(tester.takeException(), isNull);
  });
}
