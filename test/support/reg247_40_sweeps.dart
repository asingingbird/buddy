import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/models/model_setup_button.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/composer_shell.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'side_app.dart';

/// The twelfth review's REG-247.40 A (owner, 2026-11-13, recommended
/// option), for an empty [screen] (Chat or Draw) in [locale]: where its
/// setup doesn't fit its own box (nothing folds: taller windows, beside the
/// side rail), the box shows its foot first, so Providers & models is whole
/// above the message box; where it fits it stays centred; with a model
/// nothing changes.
///
/// The real app and shell, with Android's bars as view padding; the fonts a
/// phone draws with (real_fonts.dart, loaded by the calling file). The 256
/// cases took about 10 minutes in one file, so each of
/// r37_side_reg247_40_{chat,draw}_{en,zh}_test.dart runs a quarter of them
/// and the four run side by side (IMP-19).
void emptySetupSweeps(Type screen, Locale locale) {
  group('REG-247.40: an empty Chat or Draw without a model shows Providers & '
      'models whole on a phone on its side', () {
    // Some of these windows are below Buddy's least window, which the app now
    // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
    // with the view off they keep testing the screens' own layout there.
    setUp(() => debugMinimumSizeGateEnabled = false);
    tearDown(() => debugMinimumSizeGateEnabled = true);
    const gesture = FakeViewPadding(top: 24, bottom: 24);
    const buttonsRight = FakeViewPadding(top: 24, right: threeButtonBar);
    const buttonsLeft = FakeViewPadding(top: 24, left: threeButtonBar);
    // Layout's rounding aside.
    const slack = 0.01;

    // The sweeps lay the app out at 23,936 sizes, so each size's checks look
    // through one walk of the screen's tree: through finders each lookup
    // walked the whole app's tree for what it matches and for what it
    // descends from, and getRect evaluates its finder twice, about 35 walks
    // a size and a third of the sweeps' time (IMP-19).

    /// [screen]'s elements on screen, in the order finders walk them.
    List<Element> shownIn(WidgetTester tester, Type screen) =>
        collectAllElementsFrom(
          tester.element(find.byType(screen)),
          skipOffstage: true,
        ).toList();

    /// [element]'s box on screen, as [WidgetTester.getRect] measures it.
    Rect rectOf(Element element) {
      final box = element.renderObject! as RenderBox;
      return Rect.fromPoints(
        box.localToGlobal(Offset.zero),
        box.localToGlobal(box.size.bottomRight(Offset.zero)),
      );
    }

    /// The [type] widgets among [shown], as `find.byType(type)` finds them.
    Iterable<Element> ofType(List<Element> shown, Type type) =>
        shown.where((e) => e.widget.runtimeType == type);

    /// [element]'s nearest ancestor that is a [type], as
    /// `find.ancestor(of: element, matching: find.byType(type)).first`.
    Element? nearest(Element element, Type type) {
      Element? found;
      element.visitAncestorElements((a) {
        if (a.widget.runtimeType == type) found = a;
        return found == null;
      });
      return found;
    }

    Rect header(List<Element> shown) => rectOf(ofType(shown, AppBar).first);

    Rect box(List<Element> shown) =>
        rectOf(ofType(shown, ComposerShell).single);

    // ChkDecSide's sweep (568 and 600 px wide, 320-480 px tall, where the
    // model row folds for the setup at the shortest) and the twelfth
    // review's beside the side rail (640-915 px wide, 300-440 px tall, the
    // bar on either side).
    final sweeps = [
      for (final width in [568.0, 600.0])
        for (final (padding, nav) in [
          (gesture, 'gesture'),
          (buttonsRight, '3-button, bar on the right'),
        ])
          (width, 320.0, 480.0, 1.0, padding, nav),
      for (final width in [640.0, 780.0, 844.0, 915.0])
        for (final (padding, nav) in [
          (gesture, 'gesture'),
          (buttonsRight, '3-button, bar on the right'),
          (buttonsLeft, '3-button, bar on the left'),
        ])
          (width, 300.0, 440.0, 2.0, padding, nav),
    ];

    // Before, where nothing folds and the setup is taller than its own box,
    // the box showed its top: at 568 and 600 px wide the button was hidden
    // from 388 to 434 px tall with three-button navigation and from 412 to
    // 458 with gesture navigation, then partly shown to 480 (at OS text ×2
    // from 464 on); beside the rail hidden from 312 to 358 (three-button)
    // and 336 to 382 (gesture), then partly shown to 404 / 428 (32 of its
    // 48 px at 844×390 with three-button navigation). Now it shows whole in
    // every window, its foot first; where the setup fits its box it stays
    // centred there; with a model nothing changes: the model row stays at
    // its full height. At OS text ×2 with gesture navigation, in the
    // shortest windows, the folded one page's toolbar still covers the
    // button's top (REG-247.22), as before.
    for (final scale in [1.0, 2.0]) {
      for (final (width, from, to, step, padding, nav) in sweeps) {
        for (final model in [false, true]) {
          testWidgets(
            '${model ? 'with' : 'without'} a model from ${from.toInt()} '
            'to ${to.toInt()} px tall: $screen, ${locale.languageCode}, '
            'OS text ×$scale, $nav navigation, ${width.toInt()} px wide',
            (tester) async {
              tester.platformDispatcher.textScaleFactorTestValue = scale;
              addTearDown(
                tester.platformDispatcher.clearTextScaleFactorTestValue,
              );
              final c = await pumpApp(
                tester,
                // Nothing folds this tall: the header at its full height.
                size: Size(width, 800),
                padding: padding,
                locale: locale,
                models: !model
                    ? SideModels.none
                    : screen == ChatScreen
                    ? SideModels.chat
                    : SideModels.image,
              );
              if (screen == DrawScreen) await go(tester, c, '/draw');
              final fullHeader = header(shownIn(tester, screen)).bottom;
              final wrong = <String>[];
              for (var height = from; height <= to; height += step) {
                tester.view.physicalSize = Size(width, height);
                await tester.pumpAndSettle();
                final shown = shownIn(tester, screen);
                final bar = header(shown);
                final foot = box(shown).top;
                final at = '${width.toInt()}×${height.toInt()}';
                if (model) {
                  // As find.text(…, findRichText: true).first.
                  final modelName = screen == ChatScreen
                      ? 'GPT Test'
                      : 'GPT Image';
                  final name = rectOf(
                    shown.firstWhere(
                      (e) => switch (e.widget) {
                        RichText(:final text) =>
                          text.toPlainText() == modelName,
                        _ => false,
                      },
                    ),
                  );
                  if (bar.bottom != fullHeader ||
                      name.top < bar.top ||
                      name.bottom > bar.bottom) {
                    wrong.add('$at: model $name, header $bar');
                  }
                  continue;
                }
                final setup = ofType(shown, ModelSetupButton).single;
                final button = rectOf(setup);
                // The viewport that clips it: the one page's, or the setup's
                // own box.
                final view = rectOf(nearest(setup, Scrollable)!);
                final whole =
                    button.top >= bar.bottom - slack &&
                    button.top >= view.top - slack &&
                    button.bottom <= foot + slack &&
                    button.bottom <= view.bottom + slack;
                // Folded, in the one page (its viewport reaches the box), the
                // button at its foot and only the toolbar over it.
                final underToolbar =
                    scale > 1 &&
                    bar.bottom < fullHeader &&
                    view.bottom >= foot - slack &&
                    button.bottom <= foot + slack &&
                    button.bottom > bar.bottom &&
                    foot - button.bottom <= AppSpacing.sm + slack;
                if (!whole && !underToolbar) {
                  wrong.add(
                    '$at: button $button, header to ${bar.bottom} '
                    '(full $fullHeader), view $view, box from $foot',
                  );
                }
                // In its own box and shorter than it: centred there.
                final ownBox = nearest(setup, SingleChildScrollView);
                if (ownBox != null) {
                  final own = rectOf(ownBox);
                  final setupRect = rectOf(nearest(setup, Column)!);
                  final fits =
                      setupRect.height + 2 * AppSpacing.xl <=
                      own.height + slack;
                  if (fits &&
                      (setupRect.center.dy - own.center.dy).abs() > 0.5) {
                    wrong.add('$at: setup $setupRect off centre in $own');
                  }
                }
              }
              expect(wrong, isEmpty);
              expect(tester.takeException(), isNull);
            },
            // Nothing here is read aloud: without the semantics tree, updated
            // on every resize, each step is one frame.
            semanticsEnabled: false,
          );
        }
      }
    }
  });
}
