import 'dart:async';
import 'dart:convert';

import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/app/nav_registry.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/app/shell.dart' show ShellBranchBackScope;
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_history_drawer.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/features/tools/tool_tile.dart';
import 'package:buddy/features/tools/tools_hub_screen.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/features/weather/weather_location.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:buddy/features/weather/weather_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/nav/nav_config_provider.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/list_search.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';
import 'support/weather_reports.dart';

/// A tool opened from Tools while it is not on the nav bar is a page pushed in
/// the Tools branch (`/tools/<id>`), shown like Settings → General: it slides
/// in, its back arrow / Android Back / the iOS edge swipe slide it out with the
/// route's own animation, and an edge swipe can be held and cancelled. The
/// bar saved in setUp (Chat, Draw, Call, Translate, Settings) leaves Weather
/// off it.
void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late GoRouter router;
  late _GatedForecast forecast;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    forecast = _GatedForecast();
    db = await returningUserDatabase();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        openMeteoClientProvider.overrideWithValue(forecast),
      ],
    );
    await container.read(weatherUnitProvider.notifier).ready;
    await container.read(waqiTokenProvider.notifier).ready;
    await container.read(airQualitySourceProvider.notifier).ready;
    await container.read(recentCitiesProvider.notifier).ready;
    // The first-launch bar before APP-19.1, with Translate on it, as the
    // REG-212 tests below need a tool on the bar of a tablet's rail only.
    await container.read(navConfigProvider.notifier).load();
    await container.read(navConfigProvider.notifier).show('translate');
    router = container.read(routerProvider);
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> pumpShell(
    WidgetTester tester,
    Size size, {
    TargetPlatform platform = TargetPlatform.iOS,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: l10nRouterHost(
          router,
          theme: AppTheme.light().copyWith(platform: platform),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> swipe(
    WidgetTester tester,
    Offset start,
    Offset delta, {
    PointerDeviceKind kind = PointerDeviceKind.touch,
  }) async {
    final gesture = await tester.startGesture(start, kind: kind);
    for (var step = 0; step < 10; step++) {
      await gesture.moveBy(delta / 10);
      await tester.pump(const Duration(milliseconds: 40));
    }
    await gesture.up();
    await tester.pumpAndSettle();
  }

  AppLocalizations l10n(WidgetTester tester) =>
      AppLocalizations.of(tester.element(find.byType(Scaffold).first));

  /// Taps [id]'s tile in the Tools hub, then lets the navigation settle.
  Future<void> openFromHub(WidgetTester tester, String id) async {
    router.go('/tools');
    await tester.pumpAndSettle();
    final tile = find.byWidgetPredicate(
      (w) => w is ToolTile && w.dest.id == id,
    );
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    await tester.tap(tile);
    await tester.pumpAndSettle();
  }

  double leftOf(WidgetTester tester, Finder page) => tester.getTopLeft(page).dx;

  /// Both pages are on screen and the tool page sits part-way across.
  void expectMidTransition(
    WidgetTester tester,
    Finder tool,
    double width, {
    double contentLeft = 0,
  }) {
    expect(find.byType(ToolsHubScreen), findsOneWidget);
    expect(tool, findsOneWidget);
    final left = leftOf(tester, tool);
    expect(left, greaterThan(contentLeft));
    expect(left, lessThan(width));
  }

  final weather = find.byType(WeatherScreen);

  // The test font's wide labels leave only Chat on a phone-width bar; the
  // tablet rail fits the saved Chat, Draw, Call and Translate.
  const tablet = Size(1024, 844);

  for (final width in [390.0, 1024.0]) {
    testWidgets('an off-bar tool slides in over the hub and its back arrow '
        'slides it out at width $width', (tester) async {
      await pumpShell(tester, Size(width, 844));
      router.go('/tools');
      await tester.pumpAndSettle();
      final contentLeft = leftOf(tester, find.byType(ToolsHubScreen));
      final tile = find.byWidgetPredicate(
        (w) => w is ToolTile && w.dest.id == 'weather',
      );
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      await tester.tap(tile);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expectMidTransition(tester, weather, width, contentLeft: contentLeft);
      await tester.pumpAndSettle();

      expect(router.state.uri.path, '/tools/weather');
      expect(leftOf(tester, weather), contentLeft);
      final route = ModalRoute.of(tester.element(weather))!;
      expect(route.isFirst, isFalse, reason: 'a page above the hub');
      expect((route as PageRoute).popGestureEnabled, isTrue);
      expect(find.byType(ToolsHubScreen), findsNothing);
      expect(find.byType(ToolsHubScreen, skipOffstage: false), findsOneWidget);

      await tester.tap(findTooltip(l10n(tester).toolsBackToHub));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expectMidTransition(tester, weather, width, contentLeft: contentLeft);
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/tools');
      expect(weather, findsNothing);
    });
  }

  testWidgets('iOS edge swipe drags the tool page, and a cancelled partial '
      'swipe keeps it', (tester) async {
    const width = 390.0;
    await pumpShell(tester, const Size(width, 844));
    await openFromHub(tester, 'weather');
    expect(router.state.uri.path, '/tools/weather');

    // Held part-way: the page follows the finger above the visible hub.
    var gesture = await tester.startGesture(const Offset(5, 400));
    await gesture.moveBy(const Offset(20, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(80, 0));
    await tester.pump();
    expectMidTransition(tester, weather, width);
    final held = leftOf(tester, weather);
    expect(held, closeTo(80, 25));
    await tester.pump(const Duration(milliseconds: 300));
    expect(leftOf(tester, weather), held, reason: 'it stays where it is held');

    // Dropped short of the threshold: it slides back and stays open.
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(leftOf(tester, weather), inExclusiveRange(0, held));
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/tools/weather');
    expect(leftOf(tester, weather), 0);

    // Dragged past half-way: released, it slides off to the hub.
    gesture = await tester.startGesture(const Offset(5, 400));
    await gesture.moveBy(const Offset(20, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(width * .6, 0));
    await tester.pump();
    expectMidTransition(tester, weather, width);
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expectMidTransition(tester, weather, width);
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/tools');
    expect(weather, findsNothing);
  });

  testWidgets('Android Back pops the tool page with its route animation', (
    tester,
  ) async {
    await pumpShell(
      tester,
      const Size(390, 844),
      platform: TargetPlatform.android,
    );
    await openFromHub(tester, 'weather');
    final route = ModalRoute.of(tester.element(weather))!;
    expect(route.settings, isA<MaterialPage<void>>());
    unawaited(router.push<void>('/settings/general'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(GeneralSettingsScreen), findsNothing);
    expect(router.state.uri.path, '/tools/weather');

    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(ToolsHubScreen), findsOneWidget);
    expect(weather, findsOneWidget);
    expect(route.animation!.value, inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/tools');
    expect(weather, findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      router.state.uri.path,
      '/',
      reason: 'the Tools root returns to Chat',
    );
  });

  testWidgets('a tool on the bar still switches to its tab from the hub', (
    tester,
  ) async {
    await pumpShell(tester, tablet);
    await openFromHub(tester, 'draw');
    expect(router.state.uri.path, '/draw');
    final draw = find.byType(DrawScreen);
    expect(ModalRoute.of(tester.element(draw))!.isFirst, isTrue);
    expect(findTooltip(l10n(tester).toolsBackToHub), findsNothing);
    expect(find.byType(ToolsHubScreen), findsNothing);
  });

  for (final width in [390.0, 1024.0]) {
    testWidgets('leaving a pushed Weather page keeps its fetch at $width', (
      tester,
    ) async {
      await pumpShell(tester, Size(width, 844));
      await openFromHub(tester, 'weather');
      final controller = container.read(weatherControllerProvider.notifier);
      late Future<void> pending;
      await tester.runAsync(() async {
        pending = controller.fetchAt(
          const GeoCity(name: 'London', lat: 51.5, lon: -.1),
        );
        await pumpEventQueue();
      });
      await tester.pump();
      expect(
        container.read(weatherControllerProvider).phase,
        WeatherPhase.working,
      );

      await tester.tap(findTooltip(l10n(tester).toolsBackToHub));
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/tools');
      expect(find.byType(WeatherScreen, skipOffstage: false), findsNothing);
      await tester.runAsync(pumpEventQueue);
      expect(forecast.token!.isCancelled, isFalse);
      expect(
        container.read(weatherControllerProvider).phase,
        WeatherPhase.working,
      );

      await tester.runAsync(() async {
        forecast.result.complete(
          bothUnits(
            (unit) => WeatherReport(
              city: 'London',
              unit: unit,
              current: const CurrentWeather(temp: 20),
            ),
          ),
        );
        await pending;
      });
      expect(
        container.read(weatherControllerProvider).phase,
        WeatherPhase.done,
      );
      await openFromHub(tester, 'weather');
      expect(find.textContaining('London'), findsWidgets);
    });
  }

  testWidgets('Back closes a pushed Translate dropdown, not the page', (
    tester,
  ) async {
    await container.read(navConfigProvider.notifier).hide('translate');
    await pumpShell(tester, const Size(390, 844));
    await openFromHub(tester, 'translate');
    expect(router.state.uri.path, '/tools/translate');
    final state = tester.state(find.byType(TranslateScreen));
    await tester.tap(find.byType(MenuPickerField<TranslateLang?>).first);
    await tester.pumpAndSettle();
    final route = ModalRoute.of(tester.element(find.byType(TranslateScreen)))!;
    expect(route.willHandlePopInternally, isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/tools/translate');
    expect(tester.state(find.byType(TranslateScreen)), same(state));
    expect(route.willHandlePopInternally, isFalse);
  });

  testWidgets('Back closes the Chat drawer and keeps the tab State', (
    tester,
  ) async {
    await pumpShell(tester, const Size(390, 844));
    final state = tester.state(find.byType(ChatScreen));
    final scaffold = tester.state<ScaffoldState>(
      find
          .descendant(
            of: find.byType(ChatScreen),
            matching: find.byType(Scaffold),
          )
          .first,
    );
    scaffold.openDrawer();
    await tester.pumpAndSettle();
    expect(scaffold.isDrawerOpen, isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(scaffold.isDrawerOpen, isFalse);
    expect(router.state.uri.path, '/');
    expect(tester.state(find.byType(ChatScreen)), same(state));
  });

  testWidgets('Cupertino edge Back pops pushed settings before the branch', (
    tester,
  ) async {
    await pumpShell(tester, const Size(390, 844));
    router.go('/settings');
    await tester.pumpAndSettle();
    unawaited(router.push<void>('/settings/general'));
    await tester.pumpAndSettle();
    expect(find.byType(GeneralSettingsScreen), findsOneWidget);
    final pageContext = tester.element(find.byType(GeneralSettingsScreen));
    expect(Theme.of(pageContext).platform, TargetPlatform.iOS);
    final pageRoute = ModalRoute.of(pageContext)! as PageRoute;
    expect(pageRoute.popGestureEnabled, isTrue);
    await swipe(tester, const Offset(5, 300), const Offset(300, 0));
    expect(find.byType(GeneralSettingsScreen), findsNothing);
    expect(router.state.uri.path, '/settings');
  });

  testWidgets('content, short and reverse drags keep the tool page', (
    tester,
  ) async {
    await pumpShell(tester, const Size(390, 844));
    await openFromHub(tester, 'weather');
    for (final drag in [
      (const Offset(100, 300), const Offset(240, 0)),
      (const Offset(5, 300), const Offset(50, 0)),
      (const Offset(5, 300), const Offset(-100, 0)),
    ]) {
      await swipe(tester, drag.$1, drag.$2);
      expect(router.state.uri.path, '/tools/weather');
      expect(leftOf(tester, weather), 0);
    }
  });

  testWidgets('desktop tool pages have no swipe and no transition', (
    tester,
  ) async {
    await pumpShell(
      tester,
      const Size(1280, 800),
      platform: TargetPlatform.linux,
    );
    await openFromHub(tester, 'weather');
    expect(router.state.uri.path, '/tools/weather');
    expect(
      ModalRoute.of(tester.element(weather))!.settings,
      isA<NoTransitionPage<void>>(),
    );
    final left = leftOf(tester, weather);
    await swipe(tester, Offset(left + 5, 300), const Offset(800, 0));
    expect(router.state.uri.path, '/tools/weather');
    await tester.tap(findTooltip(l10n(tester).toolsBackToHub));
    await tester.pump();
    await tester.pump();
    expect(router.state.uri.path, '/tools');
    expect(weather, findsNothing);
    expect(find.byType(ToolsHubScreen), findsOneWidget);
  });

  // go_router on material_ui sees Buddy's MaterialApp and would build a
  // Material page for a route that names none; a tab's root page given one
  // plays the outgoing half of a pushed page's transition and joins
  // predictive Back. On iOS the pushed Cupertino page moves the page under
  // it whatever that page is, so Android shows the difference.
  testWidgets("the tabs' root pages are transitionless: on Android the hub "
      'stays still while a tool page is pushed over it', (tester) async {
    await pumpShell(
      tester,
      const Size(390, 844),
      platform: TargetPlatform.android,
    );
    for (final dest in navRegistry) {
      router.go(dest.route);
      await tester.pumpAndSettle();
      final root = find.byWidgetPredicate(
        (w) => w is ShellBranchBackScope && w.id == dest.id,
        skipOffstage: false,
      );
      expect(
        ModalRoute.of(tester.element(root))!.settings,
        isA<NoTransitionPage<void>>(),
        reason: dest.route,
      );
    }

    router.go('/tools');
    await tester.pumpAndSettle();
    final hub = find.byType(ToolsHubScreen);
    final before = tester.getRect(hub);
    final tile = find.byWidgetPredicate(
      (w) => w is ToolTile && w.dest.id == 'weather',
    );
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    await tester.tap(tile);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    // The tool page is on its way in over the hub.
    expectMidTransition(tester, weather, 390);
    expect(tester.getRect(hub), before);
    expect(
      find.ancestor(
        of: hub,
        matching: find.byWidgetPredicate(
          (w) =>
              (w is FadeTransition && w.opacity.value < 1) ||
              (w is SlideTransition && w.position.value != Offset.zero),
        ),
      ),
      findsNothing,
    );
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/tools/weather');
  });

  testWidgets('on a pushed Draw page the edge swipe goes back and History '
      'opens from its button', (tester) async {
    await container.read(navConfigProvider.notifier).hide('draw');
    await pumpShell(tester, const Size(390, 844));
    await openFromHub(tester, 'draw');
    expect(router.state.uri.path, '/tools/draw');
    await swipe(tester, const Offset(5, 400), const Offset(300, 0));
    expect(find.byType(DrawHistoryDrawer), findsNothing);
    expect(router.state.uri.path, '/tools');

    await openFromHub(tester, 'draw');
    await tester.tap(findTooltip(l10n(tester).chatHistory));
    await tester.pumpAndSettle();
    expect(find.byType(DrawHistoryDrawer), findsOneWidget);
    expect(router.state.uri.path, '/tools/draw');
  });

  testWidgets('the Draw tab keeps its History edge drag', (tester) async {
    await pumpShell(tester, const Size(390, 844));
    router.go('/draw');
    await tester.pumpAndSettle();
    await swipe(tester, const Offset(5, 400), const Offset(300, 0));
    expect(find.byType(DrawHistoryDrawer), findsOneWidget);
    expect(router.state.uri.path, '/draw');
  });

  testWidgets('a tool pinned while its page is open is a tab, and Tools '
      'reopens on the hub', (tester) async {
    await pumpShell(tester, tablet);
    await openFromHub(tester, 'weather');
    await tester.tap(find.text(l10n(tester).navSettings).last);
    await tester.pumpAndSettle();
    await container.read(navConfigProvider.notifier).setVisibleOrder([
      'chat',
      'draw',
      'weather',
      'settings',
    ]);
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/settings');

    await tester.tap(find.text(l10n(tester).navTools).last);
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/tools');
    expect(find.byType(WeatherScreen, skipOffstage: false), findsNothing);
    await openFromHub(tester, 'weather');
    expect(router.state.uri.path, '/weather');
    expect(findTooltip(l10n(tester).toolsBackToHub), findsNothing);
  });

  testWidgets('an open tool page that joins the bar continues as its tab', (
    tester,
  ) async {
    await pumpShell(tester, tablet);
    await openFromHub(tester, 'weather');
    await container.read(navConfigProvider.notifier).setVisibleOrder([
      'chat',
      'weather',
      'settings',
    ]);
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/weather');
    expect(ModalRoute.of(tester.element(weather))!.isFirst, isTrue);
    expect(findTooltip(l10n(tester).toolsBackToHub), findsNothing);

    await tester.tap(find.text(l10n(tester).navTools).last);
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/tools');
    expect(find.byType(ToolsHubScreen), findsOneWidget);
  });

  testWidgets('a link to /tools/<id> opens the page over the hub, or the tab '
      'of a tool on the bar', (tester) async {
    await pumpShell(tester, tablet);
    router.go('/tools/weather');
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/tools/weather');
    expect(findTooltip(l10n(tester).toolsBackToHub), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/tools');

    router.go('/tools/draw');
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/draw');
    expect(findTooltip(l10n(tester).toolsBackToHub), findsNothing);
  });

  // REG-212: a bar that gains room (a turned phone, a taller window) leaves an
  // open tool page a page. The test font fits Translate on the tablet rail
  // but not on one 700 high.
  const shortTablet = Size(1024, 700);
  final translate = find.byType(TranslateScreen, skipOffstage: false);
  final search = find.descendant(
    of: find.byKey(const ValueKey('translate.search')),
    matching: find.byType(TextField),
  );
  NavItem barItem(WidgetTester tester, String id) => tester
      .widget<NavRailButton>(
        find.byWidgetPredicate((w) => w is NavRailButton && w.item.id == id),
      )
      .item;
  Future<void> resize(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    await tester.pumpAndSettle();
  }

  testWidgets('a bar that gains room leaves a tool page a page, with its '
      'back arrow and Search, and Back returns to Tools', (tester) async {
    await pumpShell(tester, shortTablet);
    await openFromHub(tester, 'translate');
    expect(router.state.uri.path, '/tools/translate');
    final page = tester.state(translate);
    await openListSearch(tester);
    await tester.enterText(search, 'train');
    await tester.pump();

    for (final size in [tablet, shortTablet, tablet]) {
      await resize(tester, size);
      expect(router.state.uri.path, '/tools/translate');
      expect(translate, findsOneWidget);
      expect(tester.state(translate), same(page));
      expect(findTooltip(l10n(tester).toolsBackToHub), findsOneWidget);
      expect(tester.widget<TextField>(search).controller!.text, 'train');
    }
    // Translate is on the bar now, unlit; Tools stays lit.
    expect(barItem(tester, 'translate').selected, isFalse);
    expect(barItem(tester, 'tools').selected, isTrue);

    await tester.tap(findTooltip(l10n(tester).toolsBackToHub));
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/tools');
    expect(find.byType(ToolsHubScreen), findsOneWidget);
    expect(translate, findsNothing);
  });

  testWidgets('the bar button of a tool whose page is open continues that '
      'page as its tab, and Tools then opens on the hub', (tester) async {
    await pumpShell(tester, shortTablet);
    await openFromHub(tester, 'translate');
    await openListSearch(tester);
    await tester.enterText(search, 'train');
    await tester.pump();
    await resize(tester, tablet);

    await tester.tap(find.text(l10n(tester).navTranslate).last);
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/translate');
    expect(translate, findsOneWidget, reason: 'the page is not kept as well');
    expect(ModalRoute.of(tester.element(translate))!.isFirst, isTrue);
    expect(findTooltip(l10n(tester).toolsBackToHub), findsNothing);
    expect(barItem(tester, 'translate').selected, isTrue);
    expect(tester.widget<TextField>(search).controller!.text, 'train');

    // Off the bar again, Tools opens on the hub, not on an old copy.
    await resize(tester, shortTablet);
    expect(router.state.uri.path, '/translate');
    await tester.tap(find.text(l10n(tester).navTools).last);
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/tools');
    expect(find.byType(ToolsHubScreen), findsOneWidget);
    expect(translate, findsOneWidget, reason: 'only the hidden tab');
  });

  for (final unpin in [true, false]) {
    testWidgets('a tool ${unpin ? 'taken off the bar' : 'that left the bar'} '
        'opens from Tools as one fresh copy', (tester) async {
      await pumpShell(tester, tablet);
      router.go('/translate');
      await tester.pumpAndSettle();
      final tab = tester.state(translate);
      if (unpin) {
        await tester.tap(find.text(l10n(tester).navSettings).last);
        await tester.pumpAndSettle();
        await container.read(navConfigProvider.notifier).hide('translate');
        await tester.pumpAndSettle();
        expect(translate, findsNothing, reason: 'its tab closed');
      } else {
        await resize(tester, shortTablet);
      }

      await openFromHub(tester, 'translate');
      expect(router.state.uri.path, '/tools/translate');
      expect(translate, findsOneWidget);
      expect(tester.state(translate), isNot(same(tab)));
      if (unpin) {
        // Pinned again, the page is its tab, with no old copy to come back.
        await container.read(navConfigProvider.notifier).show('translate');
        await tester.pumpAndSettle();
        expect(router.state.uri.path, '/translate');
        expect(translate, findsOneWidget);
        expect(tester.state(translate), isNot(same(tab)));
      }
    });
  }

  testWidgets('Translate reopened from Tools is as it was left: its place in '
      'the list and its Search', (tester) async {
    await db
        .into(db.appMeta)
        .insertOnConflictUpdate(
          AppMetaCompanion.insert(
            key: 'translate.history',
            value: jsonEncode([
              for (var i = 0; i < 14; i++)
                TranslationEntry(
                  id: '${1730000000000 + i * 1000}',
                  source: 'Train number $i',
                  translation: 'Zug Nummer $i',
                ).toJson(),
            ]),
          ),
        );
    await container.read(navConfigProvider.notifier).hide('translate');
    await pumpShell(tester, const Size(390, 844));
    await openFromHub(tester, 'translate');
    ScrollPosition list() => tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(ReorderableListView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
    await openListSearch(tester);
    await tester.enterText(search, 'train');
    await tester.pump();
    await tester.drag(find.byType(ReorderableListView), const Offset(0, -400));
    await tester.pumpAndSettle();
    final left = list().pixels;
    expect(left, greaterThan(0));
    final page = tester.state(translate);

    await tester.tap(findTooltip(l10n(tester).toolsBackToHub));
    await tester.pumpAndSettle();
    expect(translate, findsNothing);
    await openFromHub(tester, 'translate');
    expect(tester.state(translate), isNot(same(page)));
    expect(list().pixels, left);
    // Search heads the list, scrolled out of view above.
    final kept = find.descendant(
      of: find.byKey(const ValueKey('translate.search'), skipOffstage: false),
      matching: find.byType(TextField, skipOffstage: false),
    );
    expect(tester.widget<TextField>(kept).controller!.text, 'train');
  });
}

class _GatedForecast extends OpenMeteoClient {
  _GatedForecast() : super(Dio());
  final result = Completer<WeatherReports?>();
  LlmCancelToken? token;

  @override
  Future<WeatherReports?> fetchReports(
    GeoCity place, {
    LlmCancelToken? cancel,
  }) {
    token = cancel;
    return result.future;
  }
}
