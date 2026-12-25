import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/settings/ui_language_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

final _en = lookupAppLocalizations(const Locale('en'));

/// R4 A (owner, 2026-11-15): the ⋮ menu on a Workshop session (and on an
/// agent row until the owner's request 33, 2026-11-16, made those actions
/// buttons) is the app's menu, not Material's popup: a panel with 4 px
/// inside it, items highlighted as rounded rectangles, each item as tall as
/// a row of the dropdowns (Settings → General → Language, the owner's note)
/// and as far apart, and Back closes the menu first. The panel and the
/// highlights were 16 px until MENU-2 A (owner, 2026-11-19) gave them the
/// Language list's 10 px (test/r86_ui_menu_test.dart).
void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadRealFonts(materialIcons: true);
  });

  late AppDatabase db;
  late ProviderContainer c;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });
  tearDown(() async {
    c.dispose();
    await db.close();
  });

  void window(WidgetTester tester, Size size, {double scale = 1}) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    if (scale != 1) {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    }
  }

  Future<void> seed(WidgetTester tester) => tester.runAsync(() async {
    await c.read(providersControllerProvider.future);
    for (final (i, title) in const ['Coach', 'Poet'].indexed) {
      await c
          .read(sessionRepoProvider)
          .upsertSession(
            SessionRow(
              id: 'w$i',
              kind: SessionKind.workshop,
              title: title,
              createdAt: 1,
              updatedAt: 10 - i,
            ),
          );
    }
  });

  Future<void> host(
    WidgetTester tester,
    Widget home, {
    bool dark = false,
  }) async {
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        home,
        theme: dark ? AppTheme.dark() : AppTheme.light(),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The raised panel an open menu's [item] is drawn on.
  Element panelOf(Finder item) => find
      .ancestor(of: item, matching: find.byType(Material))
      .evaluate()
      .firstWhere((e) => (e.widget as Material).elevation > 0);

  Rect rectOf(Element e) {
    final box = e.renderObject! as RenderBox;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  Finder inkOf(Finder item) =>
      find.ancestor(of: item, matching: find.byType(InkWell)).first;

  /// An open menu's rows ([items], top to bottom): a row's highlight, the
  /// step from one row to the next, and the room between the panel's edges
  /// and the rows' highlights.
  ({
    double height,
    double pitch,
    double top,
    double start,
    double end,
    double bottom,
  })
  rows(WidgetTester tester, List<Finder> items) {
    final first = tester.getRect(inkOf(items.first));
    final second = tester.getRect(inkOf(items[1]));
    final last = tester.getRect(inkOf(items.last));
    final panel = rectOf(panelOf(items.first));
    return (
      height: first.height,
      pitch: second.top - first.top,
      top: first.top - panel.top,
      start: first.left - panel.left,
      end: panel.right - first.right,
      bottom: panel.bottom - last.bottom,
    );
  }

  /// Settings → General → Language's open list, as the menus are measured.
  Future<
    ({
      double height,
      double pitch,
      double top,
      double start,
      double end,
      double bottom,
    })
  >
  languageRows(WidgetTester tester) async {
    await host(tester, const GeneralSettingsScreen());
    final pill = find.byType(MenuPickerField<UiLanguage>);
    await tester.scrollUntilVisible(
      pill,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(pill);
    await tester.pumpAndSettle();
    final measured = rows(tester, [
      find.text(_en.languageSystemDefault).last,
      find.text(UiLanguage.en.label),
      find.text(UiLanguage.zh.label),
    ]);
    await tester.pumpWidget(const SizedBox());
    return measured;
  }

  void expectRounded(WidgetTester tester, Finder item) {
    final panel = panelOf(item).widget as Material;
    expect(
      (panel.shape! as RoundedRectangleBorder).borderRadius,
      BorderRadius.circular(10),
      reason: 'the panel is the Language list\'s 10 px (MENU-2 A)',
    );
    final ink = tester.widget<InkWell>(inkOf(item));
    expect(
      (ink.customBorder as RoundedRectangleBorder?)?.borderRadius,
      BorderRadius.circular(10),
      reason: 'the item lights up as a 10 px rounded rectangle (MENU-2 A)',
    );
  }

  for (final (size, scale) in const [
    (Size(390, 844), 1.0),
    (Size(1280, 800), 1.0),
    (Size(390, 844), 2.0),
  ]) {
    final run = '${size.width.toInt()}, text ×${scale.toInt()}';

    testWidgets('$run: a Workshop session\'s ⋮ items are the Language '
        'list\'s rows', (tester) async {
      window(tester, size, scale: scale);
      await seed(tester);
      final language = await languageRows(tester);
      await host(
        tester,
        Scaffold(
          body: WorkshopSessionsDrawer(
            currentId: null,
            onOpen: (_) {},
            onNew: () {},
          ),
        ),
      );
      await tester.tap(findTooltip(_en.moreActionsNamed('Coach')));
      await tester.pumpAndSettle();
      final items = [
        find.text(_en.workshopPin),
        find.text(_en.actionRename),
        find.text(_en.actionDelete),
      ];
      expect(rows(tester, items), language);
      for (final item in items) {
        expectRounded(tester, item);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('dark: the panel keeps the raised menu surface', (tester) async {
    window(tester, const Size(390, 844));
    await seed(tester);
    await host(
      tester,
      Scaffold(
        body: WorkshopSessionsDrawer(
          currentId: null,
          onOpen: (_) {},
          onNew: () {},
        ),
      ),
      dark: true,
    );
    await tester.tap(findTooltip(_en.moreActionsNamed('Coach')));
    await tester.pumpAndSettle();
    final panel = panelOf(find.text(_en.workshopPin)).widget as Material;
    final theme = AppTheme.dark();
    expect(panel.color, theme.colorScheme.surfaceContainerHigh);
  });

  // UNC-349 A (owner, 2026-11-16): the ⋮ panel floats as high as the
  // Language list's, so it casts the same shadow.
  testWidgets('the ⋮ panel is at the Language list\'s lift', (tester) async {
    window(tester, const Size(1280, 800));
    await seed(tester);
    await host(tester, const GeneralSettingsScreen());
    final pill = find.byType(MenuPickerField<UiLanguage>);
    await tester.scrollUntilVisible(
      pill,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(pill);
    await tester.pumpAndSettle();
    final language =
        (panelOf(find.text(UiLanguage.zh.label)).widget as Material).elevation;
    await tester.pumpWidget(const SizedBox());
    await host(
      tester,
      Scaffold(
        body: WorkshopSessionsDrawer(
          currentId: null,
          onOpen: (_) {},
          onNew: () {},
        ),
      ),
    );
    await tester.tap(findTooltip(_en.moreActionsNamed('Coach')));
    await tester.pumpAndSettle();
    final panel = panelOf(find.text(_en.workshopPin)).widget as Material;
    expect(language, 8);
    expect(panel.elevation, language);
  });

  testWidgets('Back closes a Workshop session\'s menu, then the drawer', (
    tester,
  ) async {
    window(tester, const Size(390, 844));
    await seed(tester);
    final scaffold = GlobalKey<ScaffoldState>();
    await host(
      tester,
      Scaffold(
        key: scaffold,
        drawer: WorkshopSessionsDrawer(
          currentId: null,
          onOpen: (_) {},
          onNew: () {},
        ),
        body: const Text('Base'),
      ),
    );
    scaffold.currentState!.openDrawer();
    await tester.pumpAndSettle();
    await tester.tap(findTooltip(_en.moreActionsNamed('Coach')));
    await tester.pumpAndSettle();
    expect(find.text(_en.actionDelete), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text(_en.actionDelete), findsNothing);
    expect(scaffold.currentState!.isDrawerOpen, isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(scaffold.currentState!.isDrawerOpen, isFalse);
  });

  for (final size in const [Size(390, 844), Size(1280, 800)]) {
    testWidgets('${size.width.toInt()}: a session\'s menu opens under its ⋮, '
        'inside the drawer', (tester) async {
      window(tester, size);
      await seed(tester);
      final scaffold = GlobalKey<ScaffoldState>();
      await host(
        tester,
        Scaffold(
          key: scaffold,
          drawer: WorkshopSessionsDrawer(
            currentId: null,
            onOpen: (_) {},
            onNew: () {},
          ),
          body: const Text('Base'),
        ),
      );
      scaffold.currentState!.openDrawer();
      await tester.pumpAndSettle();
      final button = findTooltip(_en.moreActionsNamed('Coach'));
      await tester.tap(button);
      await tester.pumpAndSettle();
      final panel = rectOf(panelOf(find.text(_en.workshopPin)));
      final target = tester.getRect(
        find.ancestor(of: button, matching: find.byType(IconButton)).first,
      );
      expect(panel.right, moreOrLessEquals(target.right));
      expect(panel.top, moreOrLessEquals(target.bottom));
      expect(
        panel.right,
        lessThanOrEqualTo(
          tester.getRect(find.byType(WorkshopSessionsDrawer)).right,
        ),
      );
    });
  }

  testWidgets('a tap outside only closes the menu', (tester) async {
    window(tester, const Size(390, 844));
    await seed(tester);
    var opened = 0;
    await host(
      tester,
      Scaffold(
        body: WorkshopSessionsDrawer(
          currentId: null,
          onOpen: (_) => opened++,
          onNew: () {},
        ),
      ),
    );
    await tester.tap(findTooltip(_en.moreActionsNamed('Coach')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Poet'));
    await tester.pumpAndSettle();
    expect(find.text(_en.workshopPin), findsNothing);
    expect(opened, 0);
  });

  testWidgets('an item runs its action: Rename opens its dialog', (
    tester,
  ) async {
    window(tester, const Size(390, 844));
    await seed(tester);
    await host(
      tester,
      Scaffold(
        body: WorkshopSessionsDrawer(
          currentId: null,
          onOpen: (_) {},
          onNew: () {},
        ),
      ),
    );
    await tester.tap(findTooltip(_en.moreActionsNamed('Coach')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_en.actionRename));
    await tester.pumpAndSettle();
    expect(find.text(_en.actionDelete), findsNothing);
    expect(find.byType(Dialog), findsOneWidget);
  });

  group('the keyboard, as on the popup the menu replaced (ChkUi70)', () {
    /// Gives the ⋮ named [tooltip] keyboard focus.
    void focusButton(WidgetTester tester, String tooltip) => Focus.of(
      tester.element(
        find.descendant(of: findTooltip(tooltip), matching: find.byType(Icon)),
      ),
    ).requestFocus();

    bool focused(WidgetTester tester, Finder f) =>
        Focus.of(tester.element(f)).hasPrimaryFocus;

    Finder button(String tooltip) =>
        find.descendant(of: findTooltip(tooltip), matching: find.byType(Icon));

    Future<void> key(WidgetTester tester, LogicalKeyboardKey k) async {
      await tester.sendKeyEvent(k);
      await tester.pumpAndSettle();
    }

    // A Workshop session's ⋮ (an agent row has none since the owner's
    // request 33, 2026-11-16).
    const site = 'Workshop';
    final tooltip = _en.moreActionsNamed('Coach');
    final items = [_en.workshopPin, _en.actionRename, _en.actionDelete];
    Widget drawer() => Scaffold(
      body: WorkshopSessionsDrawer(
        currentId: null,
        onOpen: (_) {},
        onNew: () {},
      ),
    );

    Future<void> open(WidgetTester tester) async {
      window(tester, const Size(1280, 800));
      await seed(tester);
      await host(tester, drawer());
      focusButton(tester, tooltip);
      await tester.pumpAndSettle();
      await key(tester, LogicalKeyboardKey.enter);
    }

    testWidgets('$site: Enter opens on the first item; ↓ and ↑ move '
        'through the items; Enter runs one on that row', (tester) async {
      await open(tester);
      expect(focused(tester, find.text(items[0])), isTrue);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focused(tester, find.text(items[1])), isTrue);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focused(tester, find.text(items[2])), isTrue);
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(focused(tester, find.text(items[1])), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(MenuItemButton), findsNothing);
      // Rename, of Coach (the first row), not of Poet.
      expect(find.byType(Dialog), findsOneWidget);
      expect(
        find.descendant(of: find.byType(Dialog), matching: find.text('Coach')),
        findsOneWidget,
      );
    });

    testWidgets('$site: Esc closes the menu and gives focus back to the '
        'same ⋮', (tester) async {
      await open(tester);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focused(tester, find.text(items[1])), isTrue);
      await key(tester, LogicalKeyboardKey.escape);
      expect(find.text(items[1]), findsNothing);
      expect(focused(tester, button(tooltip)), isTrue);
    });

    testWidgets('$site: a pointer open leaves no item focused', (tester) async {
      window(tester, const Size(1280, 800));
      await seed(tester);
      await host(tester, drawer());
      await tester.tap(findTooltip(tooltip));
      await tester.pumpAndSettle();
      for (final item in items) {
        expect(focused(tester, find.text(item)), isFalse, reason: item);
      }
    });

    testWidgets('$site: a mouse click opens it with no focus mark on the ⋮ '
        'or its row; clicking an item leaves none either (ChkUi70 '
        'recheck)', (tester) async {
      window(tester, const Size(1280, 800));
      await seed(tester);
      await host(tester, drawer());
      // The owner's aligned History row is now InkWell, not ListTile
      // (REG-284.10); its own focus scope must still stay unmarked.
      final row = find
          .ancestor(of: findTooltip(tooltip), matching: find.byType(InkWell))
          .first;
      // The row draws a focus mark while its ink's focus node has the
      // focus or holds what has it, in the focus tree: a menu opened by
      // a click hangs off the page's scope there, not off the row
      // (REG-267 line 4).
      bool focusInRow() {
        final ink = row;
        return Focus.of(
          tester.element(
            find.descendant(of: ink, matching: find.byType(MouseRegion)).first,
          ),
        ).hasFocus;
      }

      // One mouse for the whole test: clicks are its presses.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      Future<void> click(Offset at) async {
        await mouse.moveTo(at);
        await tester.pump();
        await mouse.down(at);
        await mouse.up();
      }

      await click(tester.getCenter(findTooltip(tooltip)));
      await tester.pumpAndSettle();
      expect(find.text(items[1]), findsOneWidget);
      expect(Focus.of(tester.element(button(tooltip))).hasFocus, isFalse);
      expect(focusInRow(), isFalse, reason: 'the row draws no focus');

      // The mouse on an item (which takes focus under it), then a click.
      await mouse.moveTo(tester.getCenter(find.text(items[1])));
      await tester.pumpAndSettle();
      await click(tester.getCenter(find.text(items[1])));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(MenuItemButton), findsNothing);
      expect(Focus.of(tester.element(button(tooltip))).hasFocus, isFalse);
      expect(focusInRow(), isFalse, reason: 'the row draws no focus');
    });
  });
}
