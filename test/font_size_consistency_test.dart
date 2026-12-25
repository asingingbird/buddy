import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Every piece of text follows the font size the user chose.
///
/// It did not: `AppTypography` carried its own fixed sizes and dozens of
/// widgets wrote `TextStyle(fontSize: 13)` directly. A bare `TextStyle`
/// REPLACES the theme's rather than adjusting it, so those sites ignored the
/// setting entirely --- Weather and Call stayed put while Chat and Settings
/// grew, which is exactly what a user notices.
void main() {
  Future<Map<String, double?>> rolesAt(WidgetTester tester, double size) async {
    late Map<String, double?> out;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(themeSize: size),
        home: Builder(
          builder: (context) {
            out = {
              'sectionTitle': AppTypography.sectionTitle(context).fontSize,
              'cardTitle': AppTypography.cardTitle(context).fontSize,
              'body': AppTypography.body(context).fontSize,
              'controlLabel': AppTypography.controlLabel(context).fontSize,
              'micro': AppTypography.micro(context).fontSize,
            };
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    return out;
  }

  testWidgets('every AppTypography role grows with the setting', (
    tester,
  ) async {
    final small = await rolesAt(tester, 10);
    final large = await rolesAt(tester, 20);

    for (final role in small.keys) {
      expect(
        large[role]!,
        greaterThan(small[role]!),
        reason: '$role must follow the UI font size',
      );
      // Doubling the setting doubles the role: no role is partly fixed.
      expect(large[role]!, closeTo(small[role]! * 2, 0.01), reason: role);
    }
  });

  testWidgets('the roles keep their proportions to one another', (
    tester,
  ) async {
    // A heading must still read as a heading, and an annotation must still sit
    // under the text it annotates -- the scale moves together, it does not
    // flatten.
    for (final size in [10.0, 14.0, 20.0]) {
      final r = await rolesAt(tester, size);
      expect(r['sectionTitle']!, greaterThan(r['cardTitle']!));
      expect(r['cardTitle']!, greaterThan(r['controlLabel']!));
      expect(r['controlLabel']!, greaterThan(r['micro']!));
    }
  });

  testWidgets('an annotation holds a fixed ratio to the text above it', (
    tester,
  ) async {
    // The Utility model tile: the model name at the UI size, the description
    // under it smaller, the gap between them constant at every setting.
    for (final size in [10.0, 14.0, 20.0]) {
      final theme = AppTheme.light(themeSize: size);
      final title = theme.listTileTheme.titleTextStyle!.fontSize!;
      final subtitle = theme.listTileTheme.subtitleTextStyle!.fontSize!;

      expect(title, closeTo(size, 0.01));
      expect(
        subtitle / title,
        closeTo(0.9, 0.001),
        reason: 'the annotation ratio must not drift with the setting',
      );
    }
  });

  testWidgets('one setting supplies text throughout the theme', (tester) async {
    for (final size in [10.0, 14.0, 20.0]) {
      late (double, double, double) measured;
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            uiTextSizeProvider.overrideWith(() => _FixedTextSize(size)),
          ],
          child: Consumer(
            builder: (context, ref, child) => MaterialApp(
              theme: AppTheme.light(themeSize: ref.watch(uiTextSizeProvider)),
              home: Builder(
                builder: (context) {
                  final text = Theme.of(context).textTheme;
                  measured = (
                    text.bodyLarge!.fontSize!,
                    text.bodySmall!.fontSize!,
                    text.bodyMedium!.fontSize!,
                  );
                  return const SizedBox();
                },
              ),
            ),
          ),
        ),
      );
      expect(measured.$1, closeTo(size, 0.01));
      expect(measured.$2, closeTo(size * 0.9, 0.01));
      expect(measured.$3, closeTo(size, 0.01));
    }
  });

  testWidgets('switch graphics and targets ignore UI and OS text sizing', (
    tester,
  ) async {
    Size? initialTarget;
    Size? initialVisual;
    for (final size in [10.0, 14.0, 20.0]) {
      for (final scale in [1.0, 2.0]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(themeSize: size),
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: Scaffold(
                body: Center(
                  child: AppSwitch(
                    label: 'Setting',
                    value: true,
                    onChanged: (_) {},
                  ),
                ),
              ),
            ),
          ),
        );
        final target = tester.getSize(find.byType(AppSwitch));
        initialTarget ??= target;
        expect(target, initialTarget);
        final visual = tester.getSize(
          find.descendant(
            of: find.byType(AppSwitch),
            matching: find.byType(FittedBox),
          ),
        );
        initialVisual ??= visual;
        expect(visual, initialVisual);
      }
    }
  });

  testWidgets('capability graphics stay fixed while labels and rows grow', (
    tester,
  ) async {
    double? initialIconSize;
    Size? initialDot;
    double? initialBarHeight;
    for (final size in [10.0, 14.0, 20.0]) {
      for (final scale in [1.0, 2.0]) {
        final scaler = TextScaler.linear(scale);
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(themeSize: size),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            // Each case asserts its final theme, not an intermediate animation.
            themeAnimationDuration: Duration.zero,
            home: MediaQuery(
              data: MediaQueryData(textScaler: scaler),
              child: const Scaffold(
                body: Center(
                  child: CapabilityBar(
                    cells: [
                      CapCell(
                        icon: Icons.mic,
                        tooltip: 'Available',
                        status: CapDot(true),
                      ),
                      CapCell(
                        icon: Icons.tune,
                        tooltip: 'Value',
                        status: CapText('high'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        final icons = tester.widgetList<Icon>(find.byType(Icon));
        initialIconSize ??= icons.first.size;
        expect(icons.map((icon) => icon.size), everyElement(initialIconSize));
        expect(icons.map((icon) => icon.size), everyElement(18.0));
        final dot = find.byWidgetPredicate(
          (widget) =>
              widget is Container &&
              widget.decoration is BoxDecoration &&
              (widget.decoration! as BoxDecoration).shape == BoxShape.circle,
        );
        final dotSize = tester.getSize(dot);
        initialDot ??= dotSize;
        expect(dotSize, initialDot);
        final context = tester.element(find.byType(CapabilityBar));
        expect(
          tester.widget<Text>(find.text('high')).style!.fontSize,
          Theme.of(context).textTheme.labelSmall!.fontSize,
        );
        final barHeight = tester.getSize(find.byType(CapabilityBar)).height;
        initialBarHeight ??= barHeight;
        if (size == 20 && scale == 2) {
          expect(barHeight, greaterThan(initialBarHeight));
        }
        expect(tester.takeException(), isNull);
      }
    }
  });

  test('no widget writes a raw font size', () async {
    // The rule this file exists to hold. A literal is invisible until someone
    // changes the setting and one screen does not move, so it is caught here
    // rather than by eye.
    final offenders = <String>[];
    final pattern = RegExp(r'fontSize:\s*\d');

    await for (final entity in Directory('lib').list(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      // The theme and the token scale are where the numbers are ALLOWED to
      // live: everything else derives from them.
      if (entity.path.endsWith('ui/theme.dart')) continue;
      if (entity.path.endsWith('ui/tokens.dart')) continue;

      final lines = await entity.readAsLines();
      for (var i = 0; i < lines.length; i++) {
        if (!pattern.hasMatch(lines[i])) continue;
        // A deliberate fixed size says so at the call site.
        if (lines[i].contains('fixedDisplay')) continue;
        offenders.add('${entity.path}:${i + 1}  ${lines[i].trim()}');
      }
    }

    expect(
      offenders,
      isEmpty,
      reason:
          'use AppTypography.scaled(context, factor), a textTheme role, '
          'or AppTypography.fixedDisplay(n) for a display numeral:\n'
          '${offenders.join('\n')}',
    );
  });

  test('only geometry-bound graphics use a fixed display size', () async {
    // Flag emojis are icons in a fixed-height marquee, not readable text.
    // All actual text follows the app setting, including display numerals.
    final allowed = <String>{'lib/features/convert/convert_screen.dart'};
    final offenders = <String>[];

    await for (final entity in Directory('lib').list(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final path = entity.path.replaceFirst('${Directory.current.path}/', '');
      final lines = await entity.readAsLines();
      for (var i = 0; i < lines.length; i++) {
        if (!lines[i].contains('AppTypography.fixedDisplay')) continue;
        if (allowed.contains(path) && lines[i].contains('(20)')) {
          continue;
        }
        offenders.add('$path:${i + 1}  ${lines[i].trim()}');
      }
    }

    expect(
      offenders,
      isEmpty,
      reason:
          'readable text must follow UI text sizing; reserve '
          'fixedDisplay for geometry-bound graphics:\n${offenders.join('\n')}',
    );
  });
}

class _FixedTextSize extends UiTextSizeNotifier {
  _FixedTextSize(this.value);

  final double value;

  @override
  double build() => value;
}
