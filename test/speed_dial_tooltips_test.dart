import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/speed_dial_button.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

/// Settings › Agents' round + (owner, 2026-11-24): its tooltip, New agent
/// and Close once open, covered the circle's edge, and "Import from a file"
/// met the window's right edge. In Buddy's own theme and fonts, in English
/// and Chinese, on a computer and a phone: no tooltip covers a round button,
/// Close sits between the × and the way straight up, and every one keeps the
/// +'s 16 px from the window's edges. And one size throughout, on a phone
/// too: every tooltip of the dial, New, Close and the ways, is 24 px tall
/// with 8 px sides (owner, 2026-11-24, XC-69 line 3 A).
void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadRealFonts();
  });

  for (final (platform, size) in const [
    (TargetPlatform.linux, Size(1280, 800)),
    (TargetPlatform.linux, Size(640, 560)),
    (TargetPlatform.android, Size(360, 640)),
    (TargetPlatform.android, Size(412, 915)),
  ]) {
    for (final lang in ['en', 'zh']) {
      testWidgets('${platform.name} ${size.width.toInt()}×'
          '${size.height.toInt()}, $lang', (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const AgentsScreen(),
            locale: Locale(lang),
            theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
          ),
        );
        for (var i = 0; i < 6; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        final l10n = lookupAppLocalizations(Locale(lang));
        final window = (Offset.zero & size).deflate(16);
        void inside(Rect tip, String label) => expect(
          window.inflate(0.01).intersect(tip),
          tip,
          reason: '$label tooltip $tip inside $window',
        );

        final plus = tester.getRect(
          find.descendant(
            of: find.byType(SpeedDialButton),
            matching: find.byType(FloatingActionButton),
          ),
        );
        // Every tooltip's height: one for the whole dial, 24 px for a line
        // of Latin text (Chinese takes its line's height).
        final heights = <String, double>{};
        void oneSize((Rect, Rect) tip, String label) {
          final (box, text) = tip;
          heights[label] = box.height;
          expect(
            box.height,
            greaterThanOrEqualTo(SpeedDialButton.tooltipHeight),
            reason: '$label tooltip $box',
          );
          expect(
            text.left - box.left,
            closeTo(SpeedDialButton.tooltipPadding.left, 0.01),
            reason: '$label tooltip $box, its text $text',
          );
        }

        final named = await _hoverTip(tester, plus.center, l10n.agentNew);
        expect(named.$1.overlaps(plus), isFalse, reason: '$named over $plus');
        inside(named.$1, l10n.agentNew);
        oneSize(named, l10n.agentNew);

        await tester.tap(findTooltip(l10n.agentNew));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        final close = tester.getRect(find.byType(FloatingActionButton).last);
        final buttons = {
          for (final label in [
            l10n.agentImport,
            l10n.agentNewInWorkshop,
            l10n.agentNewFromScratch,
          ])
            label: tester.getRect(
              find
                  .descendant(
                    of: findTooltip(label),
                    matching: find.byType(Material),
                  )
                  .first,
            ),
          'close': close,
        };
        final closeLabel = MaterialLocalizations.of(
          tester.element(find.byType(AgentsScreen)),
        ).closeButtonTooltip;
        for (final MapEntry(key: label, value: button) in buttons.entries) {
          final name = label == 'close' ? closeLabel : label;
          final tip = await _hoverTip(tester, button.center, name);
          for (final MapEntry(key: other, value: rect) in buttons.entries) {
            expect(
              tip.$1.overlaps(rect),
              isFalse,
              reason: '$name tooltip $tip over $other $rect',
            );
          }
          inside(tip.$1, name);
          oneSize(tip, name);
        }
        expect(heights.values.toSet(), hasLength(1), reason: '$heights');
        if (lang == 'en') {
          expect(heights.values.first, SpeedDialButton.tooltipHeight);
        }
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() async {
          await pumpEventQueue();
          c.dispose();
          await db.close();
        });
        debugDefaultTargetPlatformOverride = null;
      });
    }
  }
}

/// The box of the tooltip [label] shows while a mouse is over [at], and its
/// text's.
Future<(Rect, Rect)> _hoverTip(
  WidgetTester tester,
  Offset at,
  String label,
) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: at);
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  final text = find
      .descendant(of: find.byType(Overlay).first, matching: find.text(label))
      .last;
  final box = tester.getRect(
    find.ancestor(of: text, matching: find.byType(DecoratedBox)).first,
  );
  final drawn = tester.getRect(text);
  await mouse.removePointer();
  await tester.pump(const Duration(seconds: 1));
  return (box, drawn);
}
