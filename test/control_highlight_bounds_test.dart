import 'dart:async';

import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:buddy/ui/widgets/fade_toast.dart';
import 'package:buddy/ui/widgets/primary_action_button.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

// Material exposes its ink features through a testing-only getter on its
// private render object. Keep this SDK-specific access confined to the test.
List<InkFeature> inkFeatures(BuildContext context) =>
    ((Material.of(context) as dynamic).debugInkFeatures as List<InkFeature>?) ??
    const [];

Rect featureBounds(InkFeature feature) => Rect.fromPoints(
  feature.referenceBox.localToGlobal(Offset.zero),
  feature.referenceBox.localToGlobal(
    feature.referenceBox.size.bottomRight(Offset.zero),
  ),
);

void main() {
  for (final dark in [false, true]) {
    for (final name in ['switch', 'temperature Auto', 'Stop', 'Go', 'toast']) {
      testWidgets('$name ink follows paint, not its 48px target (dark=$dark)', (
        tester,
      ) async {
        var presses = 0;
        final semantics = tester.ensureSemantics();
        try {
          final theme = (dark ? AppTheme.dark() : AppTheme.light()).copyWith(
            platform: TargetPlatform.android,
          );
          Widget control;
          Finder target;
          switch (name) {
            case 'switch':
              control = AppSwitch(
                label: 'Setting',
                value: true,
                onChanged: (_) => presses++,
              );
              target = find.byType(AppSwitch);
            case 'temperature Auto':
              control = SizedBox(
                width: 304,
                child: PanelTemperatureRow(
                  temperature: 1,
                  enabled: true,
                  onChanged: (_) => presses++,
                ),
              );
              target = find.widgetWithText(TextButton, 'Auto');
            case 'Stop':
              // Determinate, so pumpAndSettle can settle the ring.
              control = CircleStopButton(
                diameter: 36,
                progress: 0.5,
                onStop: () => presses++,
              );
              target = find.byType(CircleStopButton);
            case 'Go':
              control = PrimaryActionButton(
                tooltip: 'Go',
                icon: AppIcons.send,
                onPressed: () => presses++,
              );
              target = find.byType(PrimaryActionButton);
            default:
              control = const Text('Home');
              target = find.widgetWithText(FilledButton, 'Undo');
          }
          await tester.pumpWidget(
            l10nHost(
              Scaffold(body: Center(child: control)),
              theme: theme,
            ),
          );
          if (name == 'toast') {
            final overlay = tester.state<OverlayState>(find.byType(Overlay));
            unawaited(
              showFadeToast(
                overlay,
                message: 'Saved',
                level: NotificationLevel.info,
                duration: const Duration(minutes: 1),
                action: ToastAction(label: 'Undo', onPressed: () => presses++),
              ),
            );
          }
          await tester.pumpAndSettle();
          final ink = find
              .descendant(of: target, matching: find.byType(InkWell))
              .first;
          final material = find
              .descendant(of: target, matching: find.byType(Material))
              .first;
          final painted = tester.getRect(material);
          final hit = tester.getRect(target);
          expect(hit.width, greaterThanOrEqualTo(48));
          expect(hit.height, greaterThanOrEqualTo(48));
          expect(painted.height, lessThan(48), reason: 'paint stays compact');
          if (name == 'temperature Auto') {
            expect(painted.height, 28);
            expect(hit.height, 48);
          }
          final outsidePaint = Offset(painted.center.dx, painted.top - 2);
          expect(hit.contains(outsidePaint), isTrue);
          expect(painted.contains(outsidePaint), isFalse);
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: painted.center);
          await mouse.moveTo(painted.center);
          await tester.pump(const Duration(milliseconds: 250));
          void expectInkOnPaint({required bool highlight}) {
            final features = inkFeatures(tester.element(ink));
            expect(features, isNotEmpty);
            if (highlight) {
              expect(features.whereType<InkHighlight>(), isNotEmpty);
            }
            for (final feature in features) {
              expect(
                featureBounds(feature),
                painted,
                reason: '$name ink reference bounds equal its painted Material',
              );
              if (feature is InteractiveInkFeature) {
                expect(
                  feature.customBorder,
                  isNotNull,
                  reason: 'ink follows the control outline, not a square',
                );
              }
            }
          }

          expectInkOnPaint(highlight: true);
          // Hovering the invisible padding must not enlarge the highlight.
          await mouse.moveTo(outsidePaint);
          await tester.pump(const Duration(milliseconds: 250));
          expectInkOnPaint(highlight: true);
          FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.alwaysTraditional;
          final focus = tester.widget<Focus>(
            find.descendant(of: target, matching: find.byType(Focus)).first,
          );
          Focus.of(tester.element(find.byWidget(focus.child))).requestFocus();
          await tester.pump(const Duration(milliseconds: 250));
          expectInkOnPaint(highlight: true);
          final touch = await tester.createGesture();
          await touch.down(outsidePaint);
          await tester.pump(const Duration(milliseconds: 50));
          expectInkOnPaint(highlight: false);
          await touch.up();
          await tester.pump();
          expect(presses, 1, reason: 'outside-paint tap forwards exactly once');
          await mouse.removePointer();
          FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.automatic;
          if (name == 'toast') {
            await tester.pump(const Duration(milliseconds: 500));
          }
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await tester.pumpWidget(const SizedBox.shrink());
        } finally {
          semantics.dispose();
          FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.automatic;
        }
      });
    }
  }
}
