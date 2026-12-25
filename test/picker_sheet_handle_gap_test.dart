import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Every bottom picker should read the same at the top: the same gap between
/// the drag handle and the first thing under it.
///
/// It drifted because each sheet chose its own top padding --- the model
/// picker used 8px and the currency picker none --- so two pickers opened from
/// the same app looked different. Every picker now opens with
/// [AppPickerHeader], which applies [AppPickerSheet.handleGap].
///
/// The gap is applied by the header rather than by the sheet itself: the
/// sheet's height is the documented 61.8% exactly, so taking the gap out of it
/// would shorten every list and adding it on top would make the sheet taller
/// than it claims.
void main() {
  /// Opens a sheet the way the app does, with a drag handle, and returns once
  /// it is on screen.
  Future<void> openSheet(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => showAppPickerSheet<void>(
                  context: context,
                  fitContent: true,
                  builder: (_) => child,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  /// Closes an open sheet, so a test can measure two of them in turn.
  Future<void> closeSheet(WidgetTester tester) async {
    Navigator.of(tester.element(find.byType(ElevatedButton))).pop();
    await tester.pumpAndSettle();
  }

  /// The gap between the bottom of the handle's tap target and the top of the
  /// content --- what the eye reads as the space under the handle.
  double gapUnderHandle(WidgetTester tester, Finder content) {
    // The handle is a SizedBox of kMinInteractiveDimension inside a Semantics
    // labelled for dismissal; its tap target is the widest thing at the top.
    final handle = tester.getRect(
      find
          .descendant(
            of: find.byType(BottomSheet),
            matching: find.byType(SizedBox),
          )
          .first,
    );
    return tester.getRect(content).top - handle.bottom;
  }

  testWidgets('the gap under the handle is the standard one', (tester) async {
    await openSheet(tester, const AppPickerHeader(title: 'Currency'));

    expect(
      gapUnderHandle(tester, find.text('Currency')),
      closeTo(AppPickerSheet.handleGap, 0.01),
    );
  });

  testWidgets('every header shape puts the title in the same place', (
    tester,
  ) async {
    // Sheets used to lay out their own title rows, and each drifted: a 16px
    // top gap on one, 24px in from the edge on another, a row centred on its
    // 48px buttons that put the words 12px lower on a third.
    Future<Rect> titleIn(Widget header) async {
      await openSheet(tester, header);
      final sheet = tester.getRect(find.byType(AppPickerSheet));
      final title = tester.getRect(find.text('Title')).shift(-sheet.topLeft);
      await closeSheet(tester);
      return title;
    }

    final bare = await titleIn(const AppPickerHeader(title: 'Title'));
    final shapes = <String, Widget>{
      'icon action': Builder(
        builder: (context) => AppPickerHeader(
          title: 'Title',
          actions: [
            AppPickerSheet.headerActionButton(
              context: context,
              titleStyle: AppPickerHeader.titleStyleOf(context),
              icon: const Icon(Icons.add),
              onPressed: () {},
            ),
          ],
        ),
      ),
      'text action': AppPickerHeader(
        title: 'Title',
        actions: [TextButton(onPressed: () {}, child: const Text('All'))],
      ),
      'subtitle': const AppPickerHeader(title: 'Title', subtitle: '3 of 9'),
      'detail': const AppPickerHeader(title: 'Title', detail: '9 prompts'),
    };
    for (final MapEntry(key: shape, value: header) in shapes.entries) {
      final title = await titleIn(header);
      expect(title.top, closeTo(bare.top, 0.01), reason: '$shape: top');
      expect(title.left, closeTo(bare.left, 0.01), reason: '$shape: left');
    }
    expect(bare.left, closeTo(AppSpacing.md, 0.01));

    // A back button takes the leading slot, so only the height is shared.
    final drilled = await titleIn(
      AppPickerHeader(title: 'Title', onBack: () {}),
    );
    expect(drilled.top, closeTo(bare.top, 0.01));
  });

  testWidgets('a detail ends the title line, on the title baseline', (
    tester,
  ) async {
    // The Outline's count: at the right of its title, not on a line under it.
    await openSheet(
      tester,
      const AppPickerHeader(title: 'Outline', detail: '9 prompts'),
    );

    double baselineOf(String text) {
      final box = tester.renderObject<RenderBox>(find.text(text));
      final baseline = box.getDryBaseline(
        box.constraints,
        TextBaseline.alphabetic,
      );
      return box.localToGlobal(Offset(0, baseline!)).dy;
    }

    expect(baselineOf('9 prompts'), closeTo(baselineOf('Outline'), 0.01));
    expect(
      tester.getRect(find.text('9 prompts')).right,
      closeTo(
        tester.getRect(find.byType(AppPickerSheet)).right - AppSpacing.md,
        0.01,
      ),
    );
  });

  testWidgets('a header button glyph sits level with the title', (
    tester,
  ) async {
    await openSheet(
      tester,
      Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.sm,
          AppPickerSheet.handleGap,
          AppSpacing.sm,
          0,
        ),
        child: Row(
          crossAxisAlignment: AppPickerSheet.headerRowAlignment,
          children: [
            // The header's real style, as the app's theme has it (a 1.5 line
            // height): the bare theme's style once hid a 2.5 px offset that
            // put the glyph below the title (owner, 2026-11-11, XC-50.3).
            Expanded(
              child: Builder(
                builder: (context) => Text(
                  'Select model',
                  style: AppPickerHeader.titleStyleOf(context),
                ),
              ),
            ),
            Builder(
              builder: (context) => AppPickerSheet.headerActionButton(
                context: context,
                titleStyle: AppPickerHeader.titleStyleOf(context),
                icon: const Icon(Icons.add),
                onPressed: () {},
              ),
            ),
          ],
        ),
      ),
    );

    final title = tester.getRect(find.text('Select model'));
    final glyph = tester.getRect(find.byIcon(Icons.add));
    expect(
      (glyph.center.dy - title.center.dy).abs(),
      lessThan(1),
      reason: 'the glyph and title must share one visual centre line',
    );

    // Alignment moves the glyph inside the button; it must not buy alignment
    // by shrinking the accessible target.
    expect(
      tester.getSize(find.byType(GestureDetector).last),
      const Size(48, 48),
    );
  });

  testWidgets('the back glyph sits on the same line as an action glyph', (
    tester,
  ) async {
    // The model picker's back button was a plain IconButton, which centres its
    // glyph in the 48px box: 12px below the glyphs beside the same title.
    await openSheet(
      tester,
      Builder(
        builder: (context) => AppPickerHeader(
          title: 'Select model',
          onBack: () {},
          actions: [
            AppPickerSheet.headerActionButton(
              context: context,
              titleStyle: AppPickerHeader.titleStyleOf(context),
              icon: const Icon(Icons.add),
              onPressed: () {},
            ),
          ],
        ),
      ),
    );

    expect(
      tester.getRect(find.byIcon(AppIcons.back)).center.dy,
      closeTo(tester.getRect(find.byIcon(Icons.add)).center.dy, 0.01),
    );
  });

  testWidgets('a header glyph and its hover target have the same centre', (
    tester,
  ) async {
    // Moving only the Icon child aligned the glyph with the title, but
    // IconButton's hover/splash circle stayed at the original centre. The
    // control then looked like its highlight belonged to a button above it.
    await openSheet(
      tester,
      Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.sm,
          AppPickerSheet.handleGap,
          AppSpacing.sm,
          0,
        ),
        child: Row(
          crossAxisAlignment: AppPickerSheet.headerRowAlignment,
          children: [
            const Expanded(child: Text('Select model')),
            Builder(
              builder: (context) {
                final style = Theme.of(context).textTheme.titleMedium;
                return Transform.translate(
                  offset: Offset(
                    0,
                    AppPickerSheet.headerButtonTopFor(context, style),
                  ),
                  child: IconButton(
                    icon: const Icon(Icons.add),
                    onPressed: () {},
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );

    final button = tester.getRect(find.byType(IconButton).last);
    final glyph = tester.getRect(find.byIcon(Icons.add));
    expect(glyph.center.dx, closeTo(button.center.dx, 0.01));
    expect(glyph.center.dy, closeTo(button.center.dy, 0.01));
    expect(button.size, const Size(48, 48), reason: 'tap target stays intact');
  });

  testWidgets('the production header button is moved by layout, not paint', (
    tester,
  ) async {
    // InkResponse paints hover/splash on the ancestor Material. A Transform
    // moves the rendered button but not that ink feature, so the highlight is
    // left behind even when the X and hit test appear aligned.
    await openSheet(
      tester,
      Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.sm,
          AppPickerSheet.handleGap,
          AppSpacing.sm,
          0,
        ),
        child: Row(
          crossAxisAlignment: AppPickerSheet.headerRowAlignment,
          children: [
            Expanded(
              child: Builder(
                builder: (context) => Text(
                  'Select model',
                  style: AppPickerHeader.titleStyleOf(context),
                ),
              ),
            ),
            Builder(
              builder: (context) => AppPickerSheet.headerActionButton(
                context: context,
                titleStyle: AppPickerHeader.titleStyleOf(context),
                icon: const Icon(Icons.add),
                onPressed: () {},
              ),
            ),
          ],
        ),
      ),
    );

    final button = tester.getRect(find.byType(GestureDetector).last);
    final glyph = tester.getRect(find.byIcon(Icons.add));
    final title = tester.getRect(find.text('Select model'));
    expect(
      find.ancestor(
        of: find.byType(GestureDetector).last,
        matching: find.byType(Positioned),
      ),
      findsNothing,
      reason: 'the control must stay inside its parent hit-test bounds',
    );
    expect(button.size, const Size(48, 48));
    expect(
      glyph.center.dy,
      closeTo(title.center.dy, 1),
      reason: 'the glyph is already in the right place',
    );
    final highlight = tester.getRect(
      find.byKey(const ValueKey('picker_header_button_highlight')),
    );
    expect(
      highlight.center.dy,
      closeTo(glyph.center.dy, 1),
      reason: 'the hover highlight must be centred on the glyph',
    );
  });

  testWidgets('the visible top edge of a header button is clickable', (
    tester,
  ) async {
    var taps = 0;
    await openSheet(
      tester,
      Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.sm,
          AppPickerSheet.handleGap,
          AppSpacing.sm,
          0,
        ),
        child: Row(
          crossAxisAlignment: AppPickerSheet.headerRowAlignment,
          children: [
            Expanded(
              child: Text(
                'Select model',
                style: AppTheme.light().textTheme.titleMedium,
              ),
            ),
            Builder(
              builder: (context) => AppPickerSheet.headerActionButton(
                context: context,
                titleStyle: AppTheme.light().textTheme.titleMedium,
                icon: const Icon(Icons.add),
                onPressed: () => taps++,
              ),
            ),
          ],
        ),
      ),
    );

    final button = tester.getRect(find.byType(GestureDetector).last);
    await tester.tapAt(Offset(button.center.dx, button.top + 2));
    expect(taps, 1, reason: 'the whole visible 48px control must hit-test');
  });

  testWidgets('the hover circle may overflow upward without being clipped', (
    tester,
  ) async {
    await openSheet(
      tester,
      Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.sm,
          AppPickerSheet.handleGap,
          AppSpacing.sm,
          0,
        ),
        child: Row(
          crossAxisAlignment: AppPickerSheet.headerRowAlignment,
          children: [
            Expanded(
              child: Builder(
                builder: (context) => Text(
                  'Select model',
                  style: AppPickerHeader.titleStyleOf(context),
                ),
              ),
            ),
            Builder(
              builder: (context) => AppPickerSheet.headerActionButton(
                context: context,
                titleStyle: AppPickerHeader.titleStyleOf(context),
                icon: const Icon(Icons.add),
                onPressed: () {},
              ),
            ),
          ],
        ),
      ),
    );

    final stack = tester.widget<Stack>(
      find
          .ancestor(
            of: find.byKey(const ValueKey('picker_header_button_highlight')),
            matching: find.byType(Stack),
          )
          .first,
    );
    expect(stack.clipBehavior, Clip.none);
    final glyph = tester.getRect(find.byIcon(Icons.add));
    final title = tester.getRect(find.text('Select model'));
    expect(glyph.center.dy, closeTo(title.center.dy, 1));
  });

  testWidgets('a header button is keyboard focusable and activates', (
    tester,
  ) async {
    var pressed = false;
    await openSheet(
      tester,
      Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.sm,
          AppPickerSheet.handleGap,
          AppSpacing.sm,
          0,
        ),
        child: Row(
          crossAxisAlignment: AppPickerSheet.headerRowAlignment,
          children: [
            const Expanded(child: Text('Select model')),
            Builder(
              builder: (context) => AppPickerSheet.headerActionButton(
                context: context,
                titleStyle: AppTheme.light().textTheme.titleMedium,
                icon: const Icon(Icons.add),
                onPressed: () => pressed = true,
              ),
            ),
          ],
        ),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(pressed, isTrue);
  });

  testWidgets('a child that adds its own top padding is visibly different', (
    tester,
  ) async {
    // Guards the rule the fix depends on: children must start at zero, or the
    // shared gap stops being shared. This is what the model picker used to do.
    await openSheet(
      tester,
      const Padding(
        padding: EdgeInsets.fromLTRB(
          AppSpacing.sm,
          AppSpacing.sm,
          AppSpacing.sm,
          0,
        ),
        child: Text('Offender'),
      ),
    );

    expect(
      gapUnderHandle(tester, find.text('Offender')),
      greaterThan(AppPickerSheet.handleGap + 1),
      reason: 'a child adding top padding must be detectable',
    );
  });

  // XC-70 line 15: a header button carried its name as a label and as a
  // tooltip on one node, which iOS joins, so VoiceOver would say it twice.
  testWidgets('a header button is named once, by its label, and keeps its '
      'tooltip', (tester) async {
    final semantics = tester.ensureSemantics();
    await openSheet(
      tester,
      Builder(
        builder: (context) => AppPickerHeader(
          title: 'Choose agent',
          onBack: () {},
          actions: [
            AppPickerSheet.headerActionButton(
              context: context,
              titleStyle: AppPickerHeader.titleStyleOf(context),
              icon: const Icon(AppIcons.add),
              tooltip: 'New agent',
              onPressed: () {},
            ),
          ],
        ),
      ),
    );
    for (final name in ['New agent', 'Back']) {
      expect(
        tester.getSemantics(find.bySemanticsLabel(name)),
        isSemantics(label: name, tooltip: '', isButton: true),
        reason: name,
      );
      expect(
        find.byWidgetPredicate((w) => w is Tooltip && w.message == name),
        findsOneWidget,
        reason: name,
      );
    }
    semantics.dispose();
  });
}
