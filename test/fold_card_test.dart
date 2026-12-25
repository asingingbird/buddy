import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/fold_card.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// The refresh button of a [FoldCard] always has a localized tooltip — enforced
/// by the API's SHAPE, not by a debug-only `assert`.
///
/// The card used to take `onRefresh` and `refreshTooltip` as independent
/// parameters with an `assert(onRefresh == null || refreshTooltip != null)`.
/// Asserts are stripped in release, so a caller that passed only the action
/// shipped a tooltip-less button — and before the assert existed, the parameter
/// defaulted to a hardcoded `'Refresh'`, which rendered English on a Chinese
/// screen. Pairing the two in [FoldCardRefresh] makes the broken call
/// unwritable, which the analyzer proves at every call site; these tests pin the
/// BEHAVIOUR that pairing buys.
void main() {
  /// Pumps a card and returns its tester.
  Future<void> pumpCard(
    WidgetTester tester, {
    FoldCardRefresh? refresh,
    bool pending = false,
    Locale locale = const Locale('en'),
  }) async {
    await tester.pumpWidget(
      l10nHost(
        Scaffold(
          body: FoldCard(
            title: 'Forms',
            pending: pending,
            refresh: refresh,
            child: const Text('body'),
          ),
        ),
        locale: locale,
      ),
    );
    await tester.pump();
  }

  testWidgets('a refresh button always carries its tooltip', (tester) async {
    var refreshed = 0;
    await pumpCard(
      tester,
      refresh: FoldCardRefresh(
        onRefresh: () => refreshed++,
        tooltip: 'Ask the model again',
      ),
    );

    final button = find.byIcon(Icons.refresh);
    expect(button, findsOneWidget);
    // The tooltip is on the button itself — reachable, not merely stored.
    expect(
      tester
          .widget<IconButton>(
            find.ancestor(of: button, matching: find.byType(IconButton)),
          )
          .tooltip,
      'Ask the model again',
    );
    await tester.tap(button);
    expect(refreshed, 1, reason: 'the paired action is the one that runs');
  });

  testWidgets('the tooltip a caller passes is the catalog string, in any locale', (
    tester,
  ) async {
    // The card cannot localize for the caller (the copy differs per card), so
    // what it must guarantee is that the string it is GIVEN is the string shown.
    final zh = await AppLocalizations.delegate.load(const Locale('zh'));
    await pumpCard(
      tester,
      locale: const Locale('zh'),
      refresh: FoldCardRefresh(
        onRefresh: () {},
        tooltip: zh.dictionaryActionAskModelAgain,
      ),
    );
    final shown = tester
        .widget<IconButton>(
          find.ancestor(
            of: find.byIcon(Icons.refresh),
            matching: find.byType(IconButton),
          ),
        )
        .tooltip;
    expect(shown, zh.dictionaryActionAskModelAgain);
    // The regression the old default caused: an English word on a Chinese card.
    expect(shown, isNot('Refresh'));
    expect(RegExp(r'[\u4e00-\u9fff]').hasMatch(shown!), isTrue);
  });

  testWidgets('no refresh means no button, but the slot is still reserved', (
    tester,
  ) async {
    // Headers line up across cards because the 28px slot exists either way; a
    // card that collapsed it would shift its title relative to its neighbours.
    await pumpCard(tester);
    expect(find.byIcon(Icons.refresh), findsNothing);
    final withoutButton = tester.getSize(find.byType(FoldCard)).height;

    await pumpCard(
      tester,
      refresh: FoldCardRefresh(onRefresh: () {}, tooltip: 'Refresh it'),
    );
    expect(find.byIcon(Icons.refresh), findsOneWidget);
    expect(tester.getSize(find.byType(FoldCard)).height, withoutButton);
  });

  testWidgets(
    'a refresh in flight hides the button without resizing the header',
    (tester) async {
      final refresh = FoldCardRefresh(onRefresh: () {}, tooltip: 'Refresh it');
      await pumpCard(tester, refresh: refresh);
      final idle = tester.getSize(find.byType(FoldCard)).height;

      await pumpCard(tester, refresh: refresh, pending: true);
      expect(
        find.byIcon(Icons.refresh),
        findsNothing,
        reason: 'the body already shows progress',
      );
      expect(tester.getSize(find.byType(FoldCard)).height, idle);
    },
  );
  testWidgets(
    'cancellable refresh swaps and restores equal-sized header paint',
    (tester) async {
      var stopped = false;
      final refresh = FoldCardRefresh(
        onRefresh: () {},
        tooltip: 'Ask again',
        onStop: () => stopped = true,
      );
      await pumpCard(tester, refresh: refresh);
      final icon = find.byIcon(Icons.refresh);
      final idleRect = tester.getRect(icon);
      // The refresh button's highlight box, which the Stop must match.
      final idleHighlight = tester.getRect(
        find.ancestor(of: icon, matching: find.byType(Material)).first,
      );
      final headerHeight = tester.getSize(find.byType(FoldCard)).height;
      expect(idleRect.size, const Size(20, 20));
      expect(idleHighlight.size, const Size(28, 28));
      expect(tester.getSize(find.byIcon(Icons.expand_more)), idleRect.size);
      await pumpCard(tester, refresh: refresh, pending: true);
      final stop = find.byType(CircleStopButton);
      expect(stop, findsOneWidget);
      expect(icon, findsNothing);
      final paint = find.descendant(of: stop, matching: find.byType(Material));
      expect(tester.getRect(paint).size, idleHighlight.size);
      expect(tester.getRect(paint).center, idleHighlight.center);
      expect(tester.getSize(stop), const Size(48, 48));
      expect(tester.getSize(find.byType(FoldCard)).height, headerHeight);
      await tester.tap(stop);
      expect(stopped, isTrue);
      await pumpCard(tester, refresh: refresh);
      expect(stop, findsNothing);
      expect(tester.getRect(icon), idleRect);
    },
  );
}
