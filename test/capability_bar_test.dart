import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/tool_app_bar_title.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('compact bars paint small but retain padded semantic targets', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    var modelTaps = 0;
    var configTaps = 0;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.light(),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 160,
                    child: ScrollableModelBar(
                      label: 'Model',
                      onTap: () => modelTaps++,
                    ),
                  ),
                  CapabilityBar(
                    onTap: () => configTaps++,
                    cells: const [
                      CapCell(
                        icon: Icons.star,
                        tooltip: 'Star',
                        status: CapText('High'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // The config bar paints 6 px taller than the model bar: more air around
    // its icons and status lights. Both keep 48 px targets.
    for (final (type, paintHeight) in [
      (ScrollableModelBar, 35.6),
      (CapabilityBar, 41.6),
    ]) {
      final bar = find.byType(type);
      expect(tester.getSize(bar).height, 48);
      final paint = find.descendant(of: bar, matching: find.byType(InkWell));
      expect(tester.getSize(paint).height, closeTo(paintHeight, .01));
      final target = tester.getRect(bar);
      await tester.tapAt(Offset(target.center.dx, target.top + 1));
      await tester.pump();
    }
    expect(modelTaps, 1);
    expect(configTaps, 1);
    expect(tester.widget<Icon>(find.byIcon(Icons.star)).size, 18);
    expect(
      tester.getSemantics(find.byType(ScrollableModelBar)).rect.height,
      greaterThanOrEqualTo(48),
    );
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    semantics.dispose();
  });

  testWidgets('folded capability button keeps compact icon and padded target', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Center(
            child: FoldedCapabilityButton(
              icon: Icons.tune,
              tooltip: 'Options',
              onPressed: () {},
            ),
          ),
        ),
      ),
    );
    expect(tester.widget<IconButton>(find.byType(IconButton)).iconSize, 20);
    expect(tester.getSize(find.byType(IconButton)), const Size(48, 48));
  });
  testWidgets('CapabilityBar horizontal scrolls rather than overflow', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(100, 200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final cells = List.generate(
      10,
      (i) => CapCell(
        icon: Icons.star,
        tooltip: 'Star $i',
        status: CapText('Very Long Text $i'),
      ),
    );

    final widget = ProviderScope(
      child: MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 100, // Very narrow to force scroll
              child: CapabilityBar(cells: cells),
            ),
          ),
        ),
      ),
    );

    await tester.pumpWidget(widget);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);

    // Check that there is a SingleChildScrollView that is scrollable
    final scrollView = tester.widget<SingleChildScrollView>(
      find.byType(SingleChildScrollView),
    );
    expect(scrollView.scrollDirection, Axis.horizontal);
  });
}
