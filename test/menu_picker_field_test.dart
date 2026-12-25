import 'dart:io';

import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:buddy/ui/widgets/settings_picker_row.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// The kind/vendor dropdown opens IMMEDIATELY and tracks its field.
///
/// It used to be a showMenu() popup positioned once from a RelativeRect. Tapping
/// the field also unfocuses the text field above it, so the keyboard leaves and
/// the panel slides down — but a fixed position cannot follow, leaving the menu
/// hanging above the panel. Waiting for the keyboard first fixed the position but
/// added a visible delay. A LayerLink follower does both: instant, and it moves
/// with the field.
void main() {
  Future<void> pump(WidgetTester tester, {double keyboardInset = 0}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            viewInsets: EdgeInsets.only(bottom: keyboardInset),
          ),
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                child: MenuPickerField<String>.field(
                  label: 'Kind',
                  value: 'a',
                  items: const ['a', 'b', 'c'],
                  itemLabel: (v) => 'Item $v',
                  onChanged: (_) {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the field anchors a follower, so the popup can track it', (
    tester,
  ) async {
    await pump(tester);
    expect(find.byType(CompositedTransformTarget), findsOneWidget);
  });

  testWidgets('tapping opens the popup on the very next frame', (tester) async {
    await pump(tester);
    expect(find.text('Item b'), findsNothing);

    await tester.tap(find.text('Item a'));
    // ONE frame — no waiting on a keyboard animation.
    await tester.pump();
    expect(
      find.text('Item b'),
      findsOneWidget,
      reason: 'the popup must not wait for anything to settle',
    );
    expect(
      find.byType(CompositedTransformFollower),
      findsOneWidget,
      reason: 'a follower is what lets it move with the field',
    );
  });

  testWidgets('it opens immediately even with the keyboard up', (tester) async {
    // The reported case: a text field above has focus, so an inset is present.
    await pump(tester, keyboardInset: 336);
    await tester.tap(find.text('Item a'));
    await tester.pump();
    expect(find.text('Item c'), findsOneWidget);
  });

  testWidgets('choosing an item reports it and closes the popup', (
    tester,
  ) async {
    String? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 300,
              child: MenuPickerField<String>.field(
                label: 'Kind',
                value: 'a',
                items: const ['a', 'b'],
                itemLabel: (v) => 'Item $v',
                onChanged: (v) => picked = v,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Item a'));
    await tester.pump();
    await tester.tap(find.text('Item b'));
    await tester.pumpAndSettle();

    expect(picked, 'b');
    expect(
      find.byType(CompositedTransformFollower),
      findsNothing,
      reason: 'the overlay must be removed, not leaked',
    );
  });

  testWidgets('tapping outside dismisses without choosing', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Item a'));
    await tester.pump();
    expect(find.byType(CompositedTransformFollower), findsOneWidget);

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.byType(CompositedTransformFollower), findsNothing);
  });

  testWidgets('dark popup shares raised theme surface, not the canvas', (
    tester,
  ) async {
    final theme = AppTheme.dark();
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: Center(
            child: MenuPickerField<String>.pill(
              width: 180,
              value: 'a',
              items: const ['a', 'b'],
              itemLabel: (v) => v,
              onChanged: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();
    final popup = tester.widget<Material>(
      find
          .descendant(
            of: find.byType(CompositedTransformFollower),
            matching: find.byType(Material),
          )
          .first,
    );
    expect(popup.color, theme.colorScheme.surfaceContainerHigh);
    expect(popup.color, isNot(theme.scaffoldBackgroundColor));
    // The app's menus (MenuAnchor, e.g. a row's ⋮) share it; there is no
    // popup menu theme any more (owner, 2026-11-15, R4 A).
    expect(theme.menuTheme.style?.backgroundColor?.resolve({}), popup.color);
    expect(
      theme.dropdownMenuTheme.menuStyle?.backgroundColor?.resolve({}),
      popup.color,
    );
  });

  for (final title in ['Download from', '下载来源']) {
    testWidgets(
      'settings row wraps long labels and help at large text: $title',
      (tester) async {
        const label = 'ModelScope (International)';
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 320,
                  child: MediaQuery(
                    data: const MediaQueryData(
                      textScaler: TextScaler.linear(2),
                    ),
                    child: SettingsPickerRow<String>(
                      icon: Icons.cloud_download_outlined,
                      title: title,
                      value: label,
                      items: const ['Automatic', label],
                      itemLabel: (v) => v,
                      help: 'Selected option explanation',
                      onChanged: (_) {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        expect(
          tester.getTopLeft(find.byType(MenuPickerField<String>)).dy,
          greaterThan(tester.getBottomLeft(find.text(title)).dy),
        );
        expect(tester.widget<Text>(find.text(label)).maxLines, isNull);
        expect(
          tester.getSize(find.byType(SettingsPickerRow<String>)).height,
          lessThan(500),
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  // A list is as wide as its widest row needs, the check's gutters and the
  // selected row's bolder label included, so an option wraps only when the
  // window is too narrow for it (Settings › MCP servers' Approval had "Ask
  // when risky" on two lines).
  group('every option fits its row', () {
    // A family whose bold runs much wider than its regular and that has no
    // medium face, as some desktop system fonts: a label measured at weight
    // 500 is drawn regular, and the selected row's bold is wider still.
    setUpAll(() async {
      final sdk =
          '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/'
          'material_fonts';
      final loader = FontLoader('TwoWeights');
      for (final face in ['RobotoCondensed-Regular', 'Roboto-Bold']) {
        loader.addFont(
          Future.value(
            ByteData.sublistView(File('$sdk/$face.ttf').readAsBytesSync()),
          ),
        );
      }
      await loader.load();
    });
    final theme = AppTheme.light(font: const AppFont(family: 'TwoWeights'));
    const approvals = ['Always ask', 'Ask when risky', 'Always allow'];

    Future<void> pumpAt(
      WidgetTester tester,
      double windowWidth,
      Widget child, {
      Alignment alignment = Alignment.center,
    }) async {
      tester.view.physicalSize = Size(windowWidth, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Align(alignment: alignment, child: child),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    /// The listed option [label]'s height: one line is the shortest any
    /// listed label is.
    double listedHeight(WidgetTester tester, String label) => tester
        .getSize(
          find.descendant(
            of: find.byType(ListView),
            matching: find.text(label),
          ),
        )
        .height;

    testWidgets('a settings row\'s selected option stays on one line', (
      tester,
    ) async {
      await pumpAt(
        tester,
        390,
        SettingsPickerRow<String>(
          icon: Icons.verified_user_outlined,
          title: 'Approval',
          value: 'Ask when risky',
          items: approvals,
          itemLabel: (v) => v,
          onChanged: (_) {},
        ),
      );
      await tester.tap(find.byType(MenuPickerField<String>));
      await tester.pumpAndSettle();
      final oneLine = listedHeight(tester, 'Always ask');
      for (final label in approvals) {
        expect(listedHeight(tester, label), oneLine, reason: label);
      }
      // The pill is as wide as its list.
      expect(
        tester.getSize(find.byType(MenuPickerField<String>)).width,
        tester.getSize(find.byType(ListView)).width,
      );
    });

    testWidgets('a list given a narrow width still fits its options', (
      tester,
    ) async {
      const long = 'English (United States)';
      await pumpAt(
        tester,
        800,
        MenuPickerField<String>.custom(
          semanticLabel: 'Language',
          value: long,
          items: const ['Deutsch', long],
          itemLabel: (v) => v,
          width: 120,
          onSelected: (_) {},
          triggerBuilder: (context, open) =>
              IconButton(onPressed: open, icon: const Icon(Icons.language)),
        ),
      );
      await tester.tap(find.byIcon(Icons.language));
      await tester.pumpAndSettle();
      expect(listedHeight(tester, long), listedHeight(tester, 'Deutsch'));
      expect(tester.getSize(find.byType(ListView)).width, greaterThan(120));
    });

    testWidgets('a list wider than the room left of the edge moves in', (
      tester,
    ) async {
      const long = 'English (United States)';
      await pumpAt(
        tester,
        400,
        MenuPickerField<String>.custom(
          semanticLabel: 'Language',
          value: long,
          items: const ['Deutsch', long],
          itemLabel: (v) => v,
          width: 120,
          onSelected: (_) {},
          triggerBuilder: (context, open) =>
              IconButton(onPressed: open, icon: const Icon(Icons.language)),
        ),
        alignment: Alignment.centerRight,
      );
      await tester.tap(find.byIcon(Icons.language));
      await tester.pumpAndSettle();
      final list = tester.getRect(find.byType(ListView));
      expect(list.right, lessThanOrEqualTo(400 - 8));
      expect(list.left, greaterThanOrEqualTo(8));
      expect(listedHeight(tester, long), listedHeight(tester, 'Deutsch'));
    });

    testWidgets('only a window too narrow for an option wraps it', (
      tester,
    ) async {
      const long = 'English (United States)';
      await pumpAt(
        tester,
        150,
        MenuPickerField<String>.custom(
          semanticLabel: 'Language',
          value: long,
          items: const ['Deutsch', long],
          itemLabel: (v) => v,
          width: 120,
          onSelected: (_) {},
          triggerBuilder: (context, open) =>
              IconButton(onPressed: open, icon: const Icon(Icons.language)),
        ),
        alignment: Alignment.centerLeft,
      );
      await tester.tap(find.byIcon(Icons.language));
      await tester.pumpAndSettle();
      final list = tester.getRect(find.byType(ListView));
      expect(list.left, greaterThanOrEqualTo(8));
      expect(list.right, lessThanOrEqualTo(150 - 8));
      expect(
        listedHeight(tester, long),
        greaterThan(listedHeight(tester, 'Deutsch')),
      );
    });
  });
}
