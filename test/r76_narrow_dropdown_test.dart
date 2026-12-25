import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/nav_rail_button.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/features/agents/workshop/workshop_options_bar.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/side_app.dart';

/// CHAT-41 line 2: in a window under 600 px wide the app's bottom navigation
/// bar shows and the page's overlay ends at it, so Chat's, the Workshop's
/// and Draw's options dropdowns are capped to 8 px above the navigation bar
/// as well as the window's bottom bar. They open 8 px under the folded
/// options button instead of sliding up over it, their rounded foot shows
/// above the bar, and their rows scroll to the last one. A tall phone, where
/// they already fit, is unchanged.
///
/// The real app and shell (support/side_app.dart), real fonts, en and zh; a
/// status bar and a gesture bar of 24 px. Chat and the Workshop with a model
/// with tools, temperature and reasoning effort; Draw with gpt-image-1 and
/// its key, so it has read its options.
void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  setUpAll(() => loadRealFonts(materialIcons: true));

  const padding = FakeViewPadding(top: 24, bottom: 24);

  Future<void> pump(
    WidgetTester tester,
    String surface,
    Size size,
    Locale locale,
  ) async {
    final ProviderContainer c;
    if (surface == 'draw') {
      c = await pumpApp(
        tester,
        size: size,
        padding: padding,
        locale: locale,
        models: SideModels.image,
        // The mocked secure storage: Draw reads the image model's key for
        // its options.
        overrides: [
          secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
        ],
        seed: (c) => c.read(secureKeyStoreProvider).write('k1', 'sk-test'),
      );
    } else {
      c = await pumpApp(
        tester,
        size: size,
        padding: padding,
        locale: locale,
        seed: (c) => c
            .read(providerRepoProvider)
            .upsertModel(
              const ent.Model(
                id: 'm1',
                providerId: 'p1',
                apiName: 'gpt-test',
                displayName: 'GPT Test',
                caps: ent.ModelCapabilities(
                  vision: true,
                  tools: true,
                  acceptsTemperature: true,
                  acceptsReasoningEffort: true,
                  reasoningOutput: true,
                ),
                tagIds: [],
              ),
            ),
      );
    }
    await go(tester, c, '/$surface');
    if (surface == 'draw') {
      expect(c.read(drawControllerProvider).capabilities, isNotNull);
    }
  }

  /// The folded options button, the dropdown's trigger under 600 px.
  Finder folded(String surface) => surface == 'workshop'
      ? find.descendant(
          of: find.byType(WorkshopOptionsBar),
          matching: find.byType(FoldedCapabilityButton),
        )
      : find.byType(FoldedCapabilityButton);

  /// The app's bottom navigation bar, from its top border down.
  Finder navBar() => find
      .ancestor(
        of: find.byType(NavRailButton).first,
        matching: find.byType(SafeArea),
      )
      .first;

  /// Each dropdown's last row: Show reasoning, Web search, Variations.
  Finder lastRow(String surface, AppLocalizations l10n) => switch (surface) {
    'chat' => find.text(l10n.chatShowReasoning),
    'workshop' => find.text(l10n.chatWebToggle),
    _ => find.byType(SegmentedButton<int>),
  };

  Finder scrollable(Finder last) =>
      find.ancestor(of: last, matching: find.byType(Scrollable)).first;

  /// The surface's one text field, found off stage too: at 430 × 390 the
  /// Workshop's one page opens with its message box below the fold, inside
  /// a part that shows by a single pixel, so an on-stage finder loses the box
  /// if the header grows by more than that (IMP-30).
  Finder field(String surface) => find.descendant(
    of: find.byType(switch (surface) {
      'chat' => ChatScreen,
      'workshop' => WorkshopScreen,
      _ => DrawScreen,
    }),
    matching: find.byType(EditableText, skipOffstage: false),
    skipOffstage: false,
  );

  /// The dropdown's panel: the menu's Material around its scrolling rows.
  Finder panel(Finder last) => find
      .ancestor(of: scrollable(last), matching: find.byType(Material))
      .first;

  /// Opens (or, open, closes) the dropdown through the folded button's own
  /// tap handler, or the full options bar's at 600 px and up, as the r75
  /// dropdown tests do.
  Future<void> open(WidgetTester tester, String surface) async {
    final button = folded(surface);
    if (button.evaluate().isNotEmpty) {
      tester.widget<FoldedCapabilityButton>(button).onPressed!();
    } else {
      final bar = surface == 'workshop'
          ? find.descendant(
              of: find.byType(WorkshopOptionsBar),
              matching: find.byType(CapabilityBar),
            )
          : find.byType(CapabilityBar);
      tester.widget<CapabilityBar>(bar).onTap!();
    }
    await settle(tester);
  }

  for (final surface in const ['chat', 'workshop', 'draw']) {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = lookupAppLocalizations(locale);

      group('CHAT-41 line 2 $surface (${locale.languageCode}) under 600 px '
          'the dropdown opens under the folded button and ends above the '
          'navigation bar', () {
        for (final size in const [Size(430, 390), Size(568, 320)]) {
          testWidgets('${size.width.toInt()}x${size.height.toInt()}', (
            tester,
          ) async {
            await pump(tester, surface, size, locale);
            final trigger = tester.getRect(folded(surface));
            final nav = tester.getRect(navBar());
            // The bar is above the window's gesture bar: it is what ends
            // the page.
            expect(nav.top, lessThan(size.height - padding.bottom));
            await open(tester, surface);
            final last = lastRow(surface, l10n);
            final foot = nav.top - 8;

            var rect = tester.getRect(panel(last));
            // Under the folded button, not over it.
            expect(rect.top, moreOrLessEquals(trigger.bottom + 8));
            // Its rounded foot 8 px above the navigation bar, as tall as
            // the room, less at most the panel's own rounding.
            expect(rect.bottom, lessThanOrEqualTo(foot + 0.01));
            expect(rect.bottom, greaterThan(foot - 1));

            // Scrolled to the end, the last row shows whole, inside the
            // panel and above the navigation bar.
            final position = tester
                .state<ScrollableState>(scrollable(last))
                .position;
            expect(position.maxScrollExtent, greaterThan(0));
            position.jumpTo(position.maxScrollExtent);
            await tester.pumpAndSettle();
            rect = tester.getRect(panel(last));
            final row = tester.getRect(last);
            expect(row.top, greaterThanOrEqualTo(rect.top));
            expect(row.bottom, lessThanOrEqualTo(rect.bottom));
            expect(rect.bottom, lessThanOrEqualTo(foot + 0.01));
          });
        }
      });

      // Measured on 5cfd9a16: the whole panel, no scrolling.
      final (top, bottom) = switch (surface) {
        'chat' => (85.0, 597.0),
        'workshop' => (85.0, 564.0),
        _ => (85.0, 466.0),
      };
      testWidgets('CHAT-41 line 2 $surface (${locale.languageCode}) a 390x844 '
          'phone is unchanged', (tester) async {
        await pump(tester, surface, const Size(390, 844), locale);
        final trigger = tester.getRect(folded(surface));
        await open(tester, surface);
        final last = lastRow(surface, l10n);
        final rect = tester.getRect(panel(last));
        expect(rect.top, moreOrLessEquals(trigger.bottom + 8));
        expect(rect.top, moreOrLessEquals(top, epsilon: 0.5));
        expect(rect.bottom, moreOrLessEquals(bottom, epsilon: 0.5));
        final position = tester
            .state<ScrollableState>(scrollable(last))
            .position;
        expect(position.maxScrollExtent, 0);
      });
    }
  }

  // ChkUi76's finding on the first build: the page's overlay shrinks with
  // the keyboard, so a cap read from it while the keyboard was up kept that
  // height once the keyboard closed. Typed first, then the options opened:
  // once the keyboard is down the dropdown is where it opens with none.
  group('CHAT-41 line 2 a dropdown opened with the keyboard up is, once it '
      'closes, as opened without it', () {
    final l10n = lookupAppLocalizations(const Locale('en'));
    for (final surface in const ['chat', 'workshop', 'draw']) {
      for (final size in [
        const Size(844, 390),
        const Size(640, 360),
        const Size(430, 390),
        // The Workshop shows no text field at 568 × 320, so no keyboard.
        if (surface != 'workshop') const Size(568, 320),
      ]) {
        testWidgets('$surface ${size.width.toInt()}x${size.height.toInt()}', (
          tester,
        ) async {
          await pump(tester, surface, size, const Locale('en'));
          final last = lastRow(surface, l10n);
          await open(tester, surface);
          final without = tester.getRect(panel(last));
          await open(tester, surface);
          expect(last, findsNothing);

          await tester.showKeyboard(field(surface));
          tester.view.viewInsets = const FakeViewPadding(bottom: 150);
          await tester.pumpAndSettle();
          await open(tester, surface);
          tester.view.viewInsets = FakeViewPadding.zero;
          await tester.pumpAndSettle();

          final rect = tester.getRect(panel(last));
          expect(rect.top, moreOrLessEquals(without.top, epsilon: 0.5));
          expect(rect.bottom, moreOrLessEquals(without.bottom, epsilon: 0.5));
        });
      }
    }
  });
}
