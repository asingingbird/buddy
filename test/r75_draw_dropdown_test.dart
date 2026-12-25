import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/side_app.dart';

/// Draw's options dropdown under the rule the Workshop's and Chat's share
/// (owner, 2026-11-16, "DRAW-31 yes, same fix"; AGT-44.1 A, CHAT-39): it opens
/// 8 px under its options bar (or the folded options button), only as tall as
/// the room down to 8 px above the window's bottom bar or its foot, at least
/// 120 px, and scrolls inside, so the bar's values stay readable and its last
/// row (Variations) and bottom edge show in full. Desktop windows, where it
/// already fits, don't change.
///
/// The real app and shell (support/side_app.dart), Android's bars as view
/// padding; one image model (gpt-image-1) with its key saved, so Draw has
/// read its options and the dropdown shows them all (Agent, Skills, Size,
/// Quality, Variations).
void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  setUpAll(() => loadRealFonts(materialIcons: true));

  Future<ProviderContainer> pump(
    WidgetTester tester,
    Size size,
    FakeViewPadding padding,
  ) async {
    final c = await pumpApp(
      tester,
      size: size,
      padding: padding,
      models: SideModels.image,
      // The mocked secure storage, not Linux's key file: Draw reads the
      // image model's key for its options.
      overrides: [
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
      seed: (c) => c.read(secureKeyStoreProvider).write('k1', 'sk-test'),
    );
    await go(tester, c, '/draw');
    expect(c.read(drawControllerProvider).capabilities, isNotNull);
    return c;
  }

  final fullBar = find.byType(CapabilityBar);
  final folded = find.byType(FoldedCapabilityButton);

  /// The dropdown's trigger: the options bar, or the folded button.
  Finder trigger() => fullBar.evaluate().isNotEmpty ? fullBar : folded;

  /// Opens the dropdown through the bar's (or the folded button's) own tap
  /// handler, as the Workshop's and Chat's tests do.
  Future<void> open(WidgetTester tester) async {
    if (fullBar.evaluate().isNotEmpty) {
      tester.widget<CapabilityBar>(fullBar).onTap!();
    } else {
      tester.widget<FoldedCapabilityButton>(folded).onPressed!();
    }
    await settle(tester);
  }

  /// Draw's last row: Variations, 1 to 4.
  final variations = find.byType(SegmentedButton<int>);

  Finder scrollable() =>
      find.ancestor(of: variations, matching: find.byType(Scrollable)).first;

  /// The dropdown's panel: the menu's Material around its scrolling rows.
  Finder panel() =>
      find.ancestor(of: scrollable(), matching: find.byType(Material)).first;

  /// Scrolls the dropdown's rows to their end.
  Future<void> scrollToEnd(WidgetTester tester) async {
    final position = tester.state<ScrollableState>(scrollable()).position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
  }

  /// Scrolled to the end, Variations and the panel's bottom edge show, above
  /// [foot].
  Future<void> expectLastRowShows(WidgetTester tester, double foot) async {
    await scrollToEnd(tester);
    final rect = tester.getRect(panel());
    final last = tester.getRect(variations);
    expect(last.top, greaterThanOrEqualTo(rect.top));
    expect(last.bottom, lessThanOrEqualTo(rect.bottom));
    expect(rect.bottom, lessThanOrEqualTo(foot + 0.01));
  }

  group('Draw (DRAW-31) on a phone on its side the dropdown opens under the '
      'bar and scrolls', () {
    for (final (name, size, padding) in [
      (
        '844x390 with status and gesture bars',
        const Size(844, 390),
        const FakeViewPadding(top: 24, bottom: 24),
      ),
      (
        '844x390 with the buttons at the side',
        const Size(844, 390),
        const FakeViewPadding(top: 24, right: threeButtonBar),
      ),
      (
        '640x360 with the options folded',
        const Size(640, 360),
        const FakeViewPadding(top: 24, bottom: 24),
      ),
    ]) {
      testWidgets(name, (tester) async {
        await pump(tester, size, padding);
        if (size.width == 640) {
          expect(folded, findsOneWidget);
          expect(fullBar, findsNothing);
        } else {
          expect(fullBar, findsOneWidget);
        }
        final bar = tester.getRect(trigger());
        await open(tester);
        final foot = size.height - padding.bottom - 8;

        final rect = tester.getRect(panel());
        // Under the bar, so its values stay readable, and on screen.
        expect(rect.top, moreOrLessEquals(bar.bottom + 8));
        expect(rect.bottom, lessThanOrEqualTo(foot + 0.01));
        // Only as tall as the room: it runs down to 8 px above the bar or
        // the foot, less at most the panel's own rounding.
        expect(rect.bottom, greaterThan(foot - 1));

        await expectLastRowShows(tester, foot);
      });
    }
  });

  group('Draw (DRAW-31) with less room than that the dropdown keeps its '
      '120 px least height, inside the window\'s bars', () {
    // Status and gesture bars. At 844 × 220 there are 103 px under the bar,
    // so the panel keeps 120 px and ends on the gesture bar's edge, at most
    // 1 px over the bar's foot (its values end above it). At 844 × 170 there
    // are 53 px: no 120 px panel fits under the bar, so it stays on screen
    // over it, as the Workshop's and Chat's do.
    const padding = FakeViewPadding(top: 24, bottom: 24);
    for (final height in const [220.0, 170.0]) {
      testWidgets('844x${height.toInt()}', (tester) async {
        // At 844 × 170 the shell's rail overflows its buttons
        // (nav_rail_button.dart; the same on 7c225ed0, not Draw's). Only that
        // is let through; any other error still fails the test.
        final railOverflows = <String>[];
        final onError = FlutterError.onError;
        FlutterError.onError = (details) {
          final text = details.toString();
          if (text.contains('RenderFlex overflowed') &&
              text.contains('nav_rail_button.dart')) {
            railOverflows.add(text);
          } else {
            onError?.call(details);
          }
        };
        try {
          await pump(tester, Size(844, height), padding);
          final bar = tester.getRect(trigger());
          final foot = height - padding.bottom;
          expect(foot - 8 - (bar.bottom + 8), lessThan(120));
          await open(tester);
          final rect = tester.getRect(panel());
          expect(rect.height, moreOrLessEquals(120));
          expect(rect.top, greaterThanOrEqualTo(padding.top));
          expect(rect.bottom, lessThanOrEqualTo(foot + 0.01));
          if (height == 220) {
            expect(rect.top, greaterThanOrEqualTo(bar.bottom - 1));
          }
          await expectLastRowShows(tester, foot);
        } finally {
          FlutterError.onError = onError;
        }
        if (height == 220) expect(railOverflows, isEmpty);
      });
    }
  });

  group('Draw (DRAW-31) a desktop window is unchanged', () {
    // Measured on 7c225ed0: the whole panel, 61–442, centred on the page.
    for (final (size, left) in const [
      (Size(900, 600), 329.0),
      (Size(1280, 800), 519.0),
    ]) {
      testWidgets('${size.width.toInt()}x${size.height.toInt()}', (
        tester,
      ) async {
        await pump(tester, size, FakeViewPadding.zero);
        final bar = tester.getRect(trigger());
        await open(tester);
        final rect = tester.getRect(panel());
        expect(rect.top, moreOrLessEquals(bar.bottom + 8));
        expect(rect.top, moreOrLessEquals(61, epsilon: 1));
        expect(rect.bottom, moreOrLessEquals(442, epsilon: 1));
        expect(rect.left, moreOrLessEquals(left, epsilon: 0.5));
        // Its whole height, no scrolling.
        final position = tester.state<ScrollableState>(scrollable()).position;
        expect(position.maxScrollExtent, 0);
      });
    }
  });
}
