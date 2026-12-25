import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/app/shell.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// A picker sheet is 61.8% of the screen, less the bottom nav bar ONLY when one
/// is actually on screen.
///
/// Settings sub-screens are pushed OVER the shell, so they have no bar — assuming
/// one was always there made every sheet on those screens 52.8% instead of 61.8%
/// (445pt rather than 521pt on a 844pt phone). A sheet also builds under the
/// Navigator, above the scope that marks the bar, so it cannot detect one itself:
/// the caller measures with [bottomNavBarHeightOf] and passes the result.
void main() {
  testWidgets('bottom-nav scope notifies when its dynamic height changes', (
    tester,
  ) async {
    var builds = 0;
    Widget app(double height) => MaterialApp(
      home: BottomNavBarScope(
        height: height,
        child: Builder(
          builder: (context) {
            builds++;
            return Text('${bottomNavBarHeightOf(context)}');
          },
        ),
      ),
    );

    await tester.pumpWidget(app(76));
    final first = builds;
    await tester.pumpWidget(app(92));

    expect(builds, greaterThan(first));
    expect(find.text('92.0'), findsOneWidget);
  });

  const screen = Size(390, 844);
  const expected = 844 * AppPickerSheet.standardHeightFraction;

  Future<double> sheetHeight(
    WidgetTester tester, {
    required bool withNavBar,
  }) async {
    tester.view.physicalSize = screen;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    Widget opener(BuildContext ctx) => TextButton(
      onPressed: () => showModalBottomSheet<void>(
        context: ctx,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (_) => AppPickerSheet(
          // What every real call site does.
          navBarHeight: bottomNavBarHeightOf(ctx),
          child: const SizedBox.expand(),
        ),
      ),
      child: const Text('open'),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: withNavBar
            ? Scaffold(
                bottomNavigationBar: const SizedBox(
                  height: kShellBottomNavHeight,
                ),
                body: BottomNavBarScope(
                  height: kShellBottomNavHeight,
                  child: Builder(builder: opener),
                ),
              )
            : Scaffold(body: Builder(builder: opener)),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return tester.getRect(find.byType(AppPickerSheet)).height;
  }

  testWidgets('without a nav bar it is the full 61.8%', (tester) async {
    // The settings sub-screen case: pushed over the shell, no bar on screen.
    expect(
      await sheetHeight(tester, withNavBar: false),
      closeTo(expected, 0.5),
    );
  });

  testWidgets('with a nav bar it clears the bar', (tester) async {
    // A branch screen: the bar is on screen, so the sheet sits above it.
    expect(
      await sheetHeight(tester, withNavBar: true),
      closeTo(expected - kShellBottomNavHeight, 0.5),
    );
  });

  testWidgets('the Chat and Draw Outline opens at the same 61.8%', (
    tester,
  ) async {
    // It used to open without isScrollControlled, which lets the framework
    // cap a sheet near half the screen: shorter than every other picker.
    tester.view.physicalSize = screen;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final controller = FollowingListController();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: FollowingListView<String>(
            items: const ['first prompt', 'second prompt'],
            idOf: (s) => s,
            controller: controller,
            outlineOf: (s) => s,
            itemBuilder: (_, s, _) => Text(s),
          ),
        ),
      ),
    );
    controller.showOutline();
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.byType(AppPickerSheet)).height,
      closeTo(expected, 0.5),
    );
  });

  testWidgets('bottomNavBarHeightOf reports 0 with no bar in scope', (
    tester,
  ) async {
    late double measured;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) {
            measured = bottomNavBarHeightOf(ctx);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(measured, 0);
  });

  testWidgets('bottomNavBarHeightOf reports the bar height inside the scope', (
    tester,
  ) async {
    late double measured;
    await tester.pumpWidget(
      MaterialApp(
        home: BottomNavBarScope(
          height: kShellBottomNavHeight,
          child: Builder(
            builder: (ctx) {
              measured = bottomNavBarHeightOf(ctx);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    // Plus whatever bottom safe-area inset the bar sits above (0 in tests).
    expect(measured, kShellBottomNavHeight);
  });
}
