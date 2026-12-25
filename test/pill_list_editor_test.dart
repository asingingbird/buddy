import 'dart:ui' as ui;

import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:buddy/ui/widgets/pill_list_editor.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

/// The shared pill list editor (owner, 2026-11-20): every list of pills the
/// user owns is edited in one sheet, as tall as the model picker, each pill a
/// row with a drag handle, the name, Pin and Remove; pinned rows first,
/// tinted, a line under them, and no drag across that line. Outside it a
/// pinned pill carries a small pin inside its top end corner (PILL-1 B).
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  /// A list the editor edits, applying what it reports.
  Widget host(
    List<PillListItem> Function() items, {
    List<List<Object>>? orders,
    List<(Object, bool)>? pins,
    List<Object>? removals,
    bool closeWhenEmpty = false,
    bool deletes = false,
    Widget? footer,
  }) => StatefulBuilder(
    builder: (context, setState) => PillListEditor(
      items: items(),
      closeWhenEmpty: closeWhenEmpty,
      deletes: deletes,
      footer: footer,
      onReorder: (order) => orders?.add(order),
      onPinnedChanged: (id, pinned) => pins?.add((id, pinned)),
      onRemove: (id) => removals?.add(id),
    ),
  );

  List<PillListItem> list(List<String> names, {int pinned = 0}) => [
    for (final (i, n) in names.indexed)
      PillListItem(id: n, label: n, pinned: i < pinned),
  ];

  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    Size size = const Size(390, 700),
    String lang = 'en',
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nHost(
        child,
        locale: Locale(lang),
        theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
  }

  Rect row(WidgetTester tester, String name) => tester.getRect(
    find.ancestor(of: find.text(name), matching: find.byType(Material)).first,
  );

  Finder handleOf(String name) => find.descendant(
    of: find
        .ancestor(of: find.text(name), matching: find.byType(Material))
        .first,
    matching: find.byIcon(AppIcons.dragHandle),
  );

  /// Drags [name] by its handle by [by], in steps, and drops it.
  Future<void> drag(WidgetTester tester, String name, Offset by) async {
    final gesture = await tester.startGesture(tester.getCenter(handleOf(name)));
    await tester.pump(const Duration(milliseconds: 50));
    for (var i = 1; i <= 10; i++) {
      await gesture.moveBy(by / 10);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pumpAndSettle();
  }

  testWidgets('pinned rows come first, a line under them, only when both '
      'groups have rows', (tester) async {
    var items = list(['a', 'b', 'c', 'd'], pinned: 2);
    await pump(tester, host(() => items));
    expect(row(tester, 'b').bottom, lessThan(row(tester, 'c').top));
    final line = tester.getRect(find.byType(Divider));
    expect(line.top, greaterThan(row(tester, 'b').bottom));
    expect(line.bottom, lessThan(row(tester, 'c').top));

    items = list(['a', 'b', 'c', 'd']);
    await pump(tester, host(() => items));
    expect(find.byType(Divider), findsNothing);
  });

  testWidgets('a pinned row is tinted and its pin filled; the others grey', (
    tester,
  ) async {
    await pump(tester, host(() => list(['a', 'b'], pinned: 1)));
    final context = tester.element(find.text('a'));
    Material material(String name) => tester.widget<Material>(
      find.ancestor(of: find.text(name), matching: find.byType(Material)).first,
    );
    expect(material('a').color, context.appAccent.withValues(alpha: 0.12));
    expect(
      material('b').color,
      Theme.of(context).colorScheme.surfaceContainerHighest,
    );
    expect(findTooltip('Unpin a'), findsOneWidget);
    expect(findTooltip('Pin b'), findsOneWidget);
    final pinned = tester.widget<IconButton>(
      find.ancestor(
        of: findTooltip('Unpin a'),
        matching: find.byType(IconButton),
      ),
    );
    expect(pinned.isSelected, isTrue);
    expect((pinned.selectedIcon! as Icon).icon, AppIcons.pinned);
    expect((pinned.selectedIcon! as Icon).color, context.appAccent);
  });

  testWidgets('a drag reorders within its group and reports the whole order', (
    tester,
  ) async {
    final orders = <List<Object>>[];
    await pump(
      tester,
      host(() => list(['a', 'b', 'c', 'd', 'e'], pinned: 2), orders: orders),
    );
    final step = row(tester, 'd').top - row(tester, 'c').top;
    await drag(tester, 'e', Offset(0, -step * 2));
    expect(orders, [
      ['a', 'b', 'e', 'c', 'd'],
    ]);
    orders.clear();
    await drag(tester, 'a', Offset(0, step));
    expect(orders, [
      ['b', 'a', 'c', 'd', 'e'],
    ]);
  });

  testWidgets('a drag never crosses the line: an unpinned row dragged into '
      'the pinned ones stops first among its own', (tester) async {
    final orders = <List<Object>>[];
    await pump(
      tester,
      host(() => list(['a', 'b', 'c', 'd', 'e'], pinned: 2), orders: orders),
    );
    await drag(
      tester,
      'e',
      Offset(0, -(row(tester, 'e').top - row(tester, 'a').top) - 40),
    );
    expect(orders.single.take(2), ['a', 'b']);
    expect(orders.single, ['a', 'b', 'e', 'c', 'd']);
    orders.clear();
    // And a pinned one dragged down stays among the pinned.
    await drag(
      tester,
      'a',
      Offset(0, row(tester, 'e').bottom - row(tester, 'a').top),
    );
    expect(orders.single, ['b', 'a', 'c', 'd', 'e']);
  });

  testWidgets('while a drag lasts, the other group fades', (tester) async {
    await pump(tester, host(() => list(['a', 'b', 'c', 'd'], pinned: 2)));
    List<double> opacities() => [
      for (final o in tester.widgetList<SliverAnimatedOpacity>(
        find.byType(SliverAnimatedOpacity),
      ))
        o.opacity,
    ];
    expect(opacities(), [1, 1]);
    final gesture = await tester.startGesture(tester.getCenter(handleOf('d')));
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.moveBy(const Offset(0, -20));
    await tester.pump(const Duration(milliseconds: 200));
    expect(opacities(), [0.4, 1], reason: 'the pinned fade');
    await gesture.up();
    await tester.pumpAndSettle();
    expect(opacities(), [1, 1]);

    final again = await tester.startGesture(tester.getCenter(handleOf('a')));
    await tester.pump(const Duration(milliseconds: 50));
    await again.moveBy(const Offset(0, 20));
    await tester.pump(const Duration(milliseconds: 200));
    expect(opacities(), [1, 0.4], reason: 'the others fade');
    await again.up();
    await tester.pumpAndSettle();
    expect(opacities(), [1, 1]);
  });

  testWidgets('Pin and Unpin report the change; × removes; the app\'s own '
      'item has no ×', (tester) async {
    final pins = <(Object, bool)>[];
    final removals = <Object>[];
    await pump(
      tester,
      host(
        () => [
          const PillListItem(id: 'a', label: 'a', pinned: true),
          const PillListItem(id: 'b', label: 'b'),
          const PillListItem(id: 'c', label: 'c', removable: false),
        ],
        pins: pins,
        removals: removals,
      ),
    );
    await tester.tap(findTooltip('Unpin a'));
    await tester.tap(findTooltip('Pin b'));
    expect(pins, [('a', false), ('b', true)]);
    await tester.tap(findTooltip('Remove b'));
    expect(removals, ['b']);
    expect(findTooltip('Remove c'), findsNothing);
    // Its slot stays, so every row's pin lines up.
    expect(
      tester.getCenter(findTooltip('Pin c')).dx,
      tester.getCenter(findTooltip('Pin b')).dx,
    );
  });

  testWidgets('a list whose × deletes everywhere names it Delete', (
    tester,
  ) async {
    await pump(tester, host(() => list(['Work']), deletes: true));
    expect(findTooltip('Delete Work'), findsOneWidget);
    expect(findTooltip('Remove Work'), findsNothing);
  });

  testWidgets('zh: the hint, Pin, Unpin and Remove in Chinese', (tester) async {
    await pump(tester, host(() => list(['甲', '乙'], pinned: 1)), lang: 'zh');
    expect(findTooltip('取消置顶 甲'), findsOneWidget);
    expect(findTooltip('置顶 乙'), findsOneWidget);
    expect(findTooltip('移除 乙'), findsOneWidget);
    final l10n = lookupAppLocalizations(const Locale('zh'));
    expect(l10n.pillListEditHint, '拖动排序，置顶的项目排在最前。');
    expect(
      lookupAppLocalizations(const Locale('en')).pillListEditHint,
      'Drag to reorder. Pinned items stay first.',
    );
  });

  testWidgets('rows are 48 px tall; one column on a phone, two in the 520 px '
      'sheet', (tester) async {
    await pump(tester, host(() => list(['a', 'b', 'c'])));
    expect(row(tester, 'a').height, 48);
    expect(row(tester, 'a').width, 390 - 32);
    expect(row(tester, 'b').left, row(tester, 'a').left);

    await pump(
      tester,
      host(() => list(['a', 'b', 'c'])),
      size: const Size(520, 700),
    );
    expect(row(tester, 'b').top, row(tester, 'a').top);
    expect(row(tester, 'a').width, (520 - 32 - 8) / 2);
    expect(row(tester, 'a').width, greaterThanOrEqualTo(240));
  });

  testWidgets('a long name wraps between words and every row grows to it', (
    tester,
  ) async {
    const long = 'Santa Cruz de la Sierra Metropolitan Area';
    await pump(
      tester,
      host(() => list([long, 'b'])),
      size: const Size(320, 700),
    );
    expect(row(tester, long).height, greaterThan(48));
    expect(row(tester, 'b').height, row(tester, long).height);
    final text = tester.getRect(find.text(long));
    expect(text.bottom, lessThanOrEqualTo(row(tester, long).bottom));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a screen reader hears Pinned, and moves a row only within its '
      'group', (tester) async {
    final handle = tester.ensureSemantics();
    final orders = <List<Object>>[];
    await pump(
      tester,
      host(() => list(['a', 'b', 'c', 'd'], pinned: 2), orders: orders),
    );
    final b = tester.getSemantics(
      find.ancestor(of: find.text('b'), matching: find.byType(Semantics)).first,
    );
    expect(b.value, 'Pinned');
    final c = tester.getSemantics(
      find.ancestor(of: find.text('c'), matching: find.byType(Semantics)).first,
    );
    expect(c.value, isEmpty);
    final labels = [
      for (final id in c.getSemanticsData().customSemanticsActionIds ?? <int>[])
        CustomSemanticsAction.getAction(id)!.label,
    ];
    final widgets = WidgetsLocalizations.of(tester.element(find.text('c')));
    // First among the others: it can't move up into the pinned.
    expect(labels, isNot(contains(widgets.reorderItemUp)));
    expect(labels, isNot(contains(widgets.reorderItemToStart)));
    expect(labels, contains(widgets.reorderItemDown));
    // Last among the pinned: it can't move down past the line.
    final bLabels = [
      for (final id in b.getSemanticsData().customSemanticsActionIds ?? <int>[])
        CustomSemanticsAction.getAction(id)!.label,
    ];
    expect(bLabels, contains(widgets.reorderItemUp));
    expect(bLabels, isNot(contains(widgets.reorderItemDown)));
    expect(bLabels, isNot(contains(widgets.reorderItemToEnd)));
    handle.dispose();
  });

  testWidgets('removing the last item closes a list that is filled by use', (
    tester,
  ) async {
    var items = list(['a']);
    await pump(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => showPillListEditorSheet(
            context,
            title: 'Edit recent words',
            builder: (_) => StatefulBuilder(
              builder: (context, setState) {
                return PillListEditor(
                  items: items,
                  closeWhenEmpty: true,
                  onReorder: (_) {},
                  onPinnedChanged: (_, _) {},
                  onRemove: (id) => setState(() => items = []),
                );
              },
            ),
          ),
          child: const Text('open'),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Edit recent words'), findsOneWidget);
    await tester.tap(findTooltip('Remove a'));
    await tester.pumpAndSettle();
    expect(find.text('Edit recent words'), findsNothing);
  });

  testWidgets('the sheet: its title, the hint under it, and the model '
      "picker's height", (tester) async {
    await pump(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => showPillListEditorSheet(
            context,
            title: 'Edit speakers',
            builder: (_) => PillListEditor(
              items: list(['a']),
              onReorder: (_) {},
              onPinnedChanged: (_, _) {},
              onRemove: (_) {},
            ),
          ),
          child: const Text('open'),
        ),
      ),
      size: const Size(390, 800),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Edit speakers'), findsOneWidget);
    expect(
      find.text('Drag to reorder. Pinned items stay first.'),
      findsOneWidget,
    );
    final sheet = tester.getRect(find.byType(AppPickerSheet));
    expect(
      sheet.height,
      closeTo(800 * AppPickerSheet.standardHeightFraction, 1),
    );
  });

  group('the pinned mark', () {
    /// The pixels of [finder]'s top end corner that are the accent.
    Future<int> accentInCorner(
      WidgetTester tester,
      Finder finder, {
      bool end = true,
    }) async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('shot')),
      );
      final origin = boundary.localToGlobal(Offset.zero);
      final rect = tester.getRect(finder).shift(-origin);
      final accent = tester.element(finder).appAccent;
      var count = 0;
      await tester.runAsync(() async {
        final image = await boundary.toImage();
        final data = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        final x0 = end ? rect.right - 18 : rect.left;
        for (var y = rect.top; y < rect.top + 18; y++) {
          for (var x = x0; x < x0 + 18; x++) {
            final i = (y.round() * image.width + x.round()) * 4;
            final r = data.getUint8(i),
                g = data.getUint8(i + 1),
                b = data.getUint8(i + 2);
            if ((r - (accent.r * 255)).abs() < 40 &&
                (g - (accent.g * 255)).abs() < 40 &&
                (b - (accent.b * 255)).abs() < 40) {
              count++;
            }
          }
        }
      });
      return count;
    }

    Widget chips(TextDirection direction) => Directionality(
      textDirection: direction,
      child: Builder(
        builder: (context) => RepaintBoundary(
          key: const ValueKey('shot'),
          child: Container(
            color: Colors.white,
            padding: const EdgeInsets.all(16),
            child: Wrap(
              spacing: 8,
              children: [
                for (final (name, pinned) in [
                  ('pinned', true),
                  ('plain', false),
                ])
                  ActionChip(
                    key: ValueKey(name),
                    label: Text(name),
                    shape: PinMarkBorder.chip(context, pinned: pinned),
                    onPressed: () {},
                  ),
                ChoiceChip(
                  key: const ValueKey('selected'),
                  label: const Text('selected'),
                  selected: true,
                  shape: PinMarkBorder.chip(context, pinned: true),
                  onSelected: (_) {},
                ),
              ],
            ),
          ),
        ),
      ),
    );

    Finder visual(String key) => find
        .descendant(
          of: find.byKey(ValueKey(key)),
          matching: find.byType(Material),
        )
        .first;

    testWidgets('a pinned chip carries it in its top end corner; a plain one '
        'none', (tester) async {
      await pump(tester, chips(TextDirection.ltr));
      expect(await accentInCorner(tester, visual('pinned')), greaterThan(10));
      expect(await accentInCorner(tester, visual('plain')), 0);
      expect(await accentInCorner(tester, visual('selected')), greaterThan(10));
      // In the corner, not over the name.
      expect(await accentInCorner(tester, visual('pinned'), end: false), 0);
    });

    testWidgets('right to left, the mark moves to the left corner', (
      tester,
    ) async {
      await pump(tester, chips(TextDirection.rtl));
      expect(
        await accentInCorner(tester, visual('pinned'), end: false),
        greaterThan(10),
      );
      expect(await accentInCorner(tester, visual('pinned')), 0);
    });

    test('the border keeps its mark through copyWith, scale and lerp', () {
      const border = PinMarkBorder(
        borderRadius: BorderRadius.all(Radius.circular(8)),
        pinned: true,
        markColor: Color(0xFF0071E3),
      );
      final sided = border.copyWith(side: const BorderSide(color: Colors.grey));
      expect(sided.pinned, isTrue);
      expect(sided.side.color, Colors.grey);
      expect(border.scale(2).pinned, isTrue);
      expect(
        (border.lerpFrom(const RoundedRectangleBorder(), 0.5)! as PinMarkBorder)
            .pinned,
        isTrue,
      );
      expect(border.copyWith(), border);
      expect(
        border.copyWith(),
        isNot(
          const PinMarkBorder(
            borderRadius: BorderRadius.all(Radius.circular(8)),
            pinned: false,
            markColor: Color(0xFF0071E3),
          ),
        ),
      );
    });
  });
}
