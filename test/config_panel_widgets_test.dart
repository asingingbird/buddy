import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

double _contrast(Color foreground, Color background) {
  final first = Color.alphaBlend(foreground, background).computeLuminance();
  final second = background.computeLuminance();
  return first > second
      ? (first + .05) / (second + .05)
      : (second + .05) / (first + .05);
}

void main() {
  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final model in [
      'gateway/openai/gpt-6.1-sol',
      'claude-sonnet-5-5',
      'all-six',
    ]) {
      testWidgets(
        'dropdown lists only Auto and supported efforts $locale/$model',
        (tester) async {
          final semanticsHandle = tester.ensureSemantics();
          try {
            final caps = model == 'all-six'
                ? ent.ModelCapabilities(
                    acceptsReasoningEffort: true,
                    supportedReasoningLevels: ReasoningEffort.values
                        .map((v) => v.name)
                        .toList(),
                  )
                : ent.ModelCapabilities.infer(model);
            final levels = caps.availableReasoningEffortsForModel(model);
            final l10n = lookupAppLocalizations(locale);
            ReasoningEffort? selected;
            final menu = MenuController();
            await tester.pumpWidget(
              l10nHost(
                Center(
                  child: MenuAnchor(
                    controller: menu,
                    menuChildren: [
                      SizedBox(
                        width: 304,
                        child: StatefulBuilder(
                          builder: (context, setState) => Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              PanelDropdown<ReasoningEffort?>(
                                value: selected,
                                options: [null, ...levels],
                                label: (v) => reasoningEffortLabel(l10n, v),
                                onSelected: (v) => setState(() => selected = v),
                                semanticLabel: l10n.chatReasoningEffort,
                                width: 304,
                                groupId: menu,
                              ),
                              const SizedBox(
                                key: ValueKey('sibling'),
                                height: 360,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                    builder: (context, controller, _) => TextButton(
                      onPressed: controller.open,
                      child: const Text('Open'),
                    ),
                  ),
                ),
                locale: locale,
                scaffold: true,
              ),
            );
            await tester.tap(find.text('Open'));
            await tester.pumpAndSettle();
            final sibling = tester.getRect(
              find.byKey(const ValueKey('sibling')),
            );
            final dropdown = find.byType(PanelDropdown<ReasoningEffort?>);
            final triggerSemantics = find.byWidgetPredicate(
              (w) =>
                  w is Semantics &&
                  w.properties.label == l10n.chatReasoningEffort,
            );
            expect(
              tester.getSemantics(triggerSemantics).getSemanticsData().value,
              l10n.levelAuto,
            );
            expect(
              tester.widget<Semantics>(triggerSemantics).properties.button,
              isTrue,
            );
            expect(
              tester.widget<PanelDropdown<ReasoningEffort?>>(dropdown).options,
              [null, ...levels],
            );
            if (model == 'gateway/openai/gpt-6.1-sol') {
              expect(levels, ReasoningEffort.values.skip(1).toList());
            }
            if (model == 'claude-sonnet-5-5') {
              expect(levels, [
                ReasoningEffort.low,
                ReasoningEffort.medium,
                ReasoningEffort.high,
                ReasoningEffort.max,
              ]);
            }
            if (model == 'all-six') expect(levels, ReasoningEffort.values);
            await tester.tap(dropdown);
            await tester.pumpAndSettle();
            expect(
              tester.getRect(find.byKey(const ValueKey('sibling'))),
              sibling,
            );
            for (final level in ReasoningEffort.values) {
              expect(
                find.text(reasoningEffortLabel(l10n, level)),
                levels.contains(level) ? findsOneWidget : findsNothing,
              );
            }
            final autoOption = find.byKey(
              const ValueKey('panel-dropdown-option-0'),
            );
            expect(
              tester.widget<Semantics>(autoOption).properties.selected,
              isTrue,
            );
            expect(tester.getSize(autoOption).height, 48);
            expect(
              tester
                  .widget<Semantics>(
                    find.byKey(const ValueKey('panel-dropdown-option-1')),
                  )
                  .properties
                  .selected,
              isFalse,
            );
            await tester.tap(
              find.text(reasoningEffortLabel(l10n, levels.first)),
            );
            await tester.pumpAndSettle();
            expect(selected, levels.first);
            expect(menu.isOpen, isTrue);
            await tester.tap(dropdown);
            await tester.pumpAndSettle();
            await tester.tap(find.text(l10n.levelAuto));
            await tester.pumpAndSettle();
            expect(selected, isNull);
            expect(menu.isOpen, isTrue);
            await tester.tap(dropdown);
            await tester.pumpAndSettle();
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
            await tester.sendKeyEvent(LogicalKeyboardKey.enter);
            await tester.pumpAndSettle();
            expect(selected, levels.first);
            await tester.sendKeyEvent(LogicalKeyboardKey.space);
            await tester.pumpAndSettle();
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
            await tester.pumpAndSettle();
            expect(find.text(l10n.levelAuto), findsNothing);
            expect(menu.isOpen, isTrue);
            expect(tester.takeException(), isNull);
          } finally {
            semanticsHandle.dispose();
          }
        },
      );
    }
  }
  testWidgets('unsupported effort dropdown is disabled', (tester) async {
    final changes = <ReasoningEffort?>[];
    await tester.pumpWidget(
      l10nHost(
        SizedBox(
          width: 304,
          child: PanelDropdown<ReasoningEffort?>(
            value: null,
            options: const [null],
            label: (_) => 'Auto',
            enabled: false,
            disabledLabel: 'Not available',
            onSelected: changes.add,
            width: 304,
            groupId: Object(),
          ),
        ),
        scaffold: true,
      ),
    );
    await tester.tap(find.text('Not available'));
    await tester.pumpAndSettle();
    expect(find.text('Auto'), findsNothing);
    expect(changes, isEmpty);
  });

  for (final size in [const Size(1200, 800), const Size(390, 480)]) {
    testWidgets('seven rows use window space at $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      int? selected;
      await tester.pumpWidget(
        l10nHost(
          Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              key: const ValueKey('panel'),
              width: 304,
              height: 200,
              child: Column(
                children: [
                  const SizedBox(height: 144),
                  PanelDropdown<int>(
                    value: 0,
                    options: const [0, 1, 2, 3, 4, 5, 6],
                    label: (v) => '$v',
                    onSelected: (v) => selected = v,
                    width: 304,
                    groupId: Object(),
                  ),
                ],
              ),
            ),
          ),
          scaffold: true,
        ),
      );
      final picker = find.byType(PanelDropdown<int>);
      final trigger = tester.getRect(picker);
      final panel = tester.getRect(find.byKey(const ValueKey('panel')));
      await tester.tap(picker);
      await tester.pumpAndSettle();
      final list = find.byKey(const ValueKey('panel-dropdown-list'));
      final rect = tester.getRect(list);
      expect(rect.top, closeTo(trigger.bottom + 4, .01));
      expect(rect.left, greaterThanOrEqualTo(8));
      expect(rect.right, lessThanOrEqualTo(size.width - 8));
      expect(rect.top, greaterThanOrEqualTo(8));
      expect(rect.bottom, lessThanOrEqualTo(size.height - 8));
      expect(rect.bottom, greaterThan(panel.bottom));
      final scroll = find.descendant(
        of: list,
        matching: find.byType(Scrollable),
      );
      if (size.height == 800) {
        for (var i = 0; i < 7; i++) {
          final row = tester.getRect(
            find.byKey(ValueKey('panel-dropdown-option-$i')),
          );
          expect(row.height, 48);
          expect(row.top, greaterThanOrEqualTo(rect.top));
          expect(row.bottom, lessThanOrEqualTo(rect.bottom));
        }
        if (scroll.evaluate().isNotEmpty) {
          expect(
            tester.state<ScrollableState>(scroll).position.maxScrollExtent,
            0,
          );
        }
      } else {
        expect(
          tester.state<ScrollableState>(scroll).position.maxScrollExtent,
          greaterThan(0),
        );
        await tester.drag(list, const Offset(0, -336));
        await tester.pumpAndSettle();
      }
      final last = find.byKey(const ValueKey('panel-dropdown-option-6'));
      expect(last.hitTestable(), findsOneWidget);
      await tester.tap(last);
      await tester.pumpAndSettle();
      expect(selected, 6);
      expect(tester.takeException(), isNull);
    });
  }

  for (final scale in [1.0, 2.0]) {
    testWidgets('temperature Auto reads Auto and keeps the slider usable '
        'at text x$scale', (tester) async {
      await tester.pumpWidget(
        l10nHost(
          MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Center(
              child: SizedBox(
                width: 272,
                child: PanelTemperatureRow(
                  temperature: null,
                  enabled: true,
                  onChanged: (_) {},
                ),
              ),
            ),
          ),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // Auto is the model's default, not the slider's resting 1.0.
      expect(find.text('1.0'), findsNothing);
      expect(find.text('Auto'), findsNWidgets(2));
      expect(
        tester.getSize(find.byType(Slider)).width,
        greaterThanOrEqualTo(120),
      );
    });
  }

  for (final brightness in Brightness.values) {
    for (final auto in [false, true]) {
      testWidgets(
        'panel text and controls meet contrast $brightness/Auto=$auto',
        (tester) async {
          final theme = brightness == Brightness.dark
              ? AppTheme.dark()
              : AppTheme.light();
          await tester.pumpWidget(
            l10nHost(
              Center(
                child: SizedBox(
                  width: 320,
                  child: SettingsCard(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        PanelDropdown<ReasoningEffort?>(
                          value: auto ? null : ReasoningEffort.medium,
                          options: [null, ...ReasoningEffort.values],
                          label: (v) => reasoningEffortLabel(
                            lookupAppLocalizations(const Locale('en')),
                            v,
                          ),
                          onSelected: (_) {},
                          width: 320,
                          groupId: Object(),
                        ),
                        PanelTemperatureRow(
                          temperature: auto ? null : 0.8,
                          enabled: true,
                          onChanged: (_) {},
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              theme: theme,
              scaffold: true,
            ),
          );
          await tester.pumpAndSettle();
          final decoration = tester.widget<DecoratedBox>(
            find
                .descendant(
                  of: find.byType(SettingsCard),
                  matching: find.byType(DecoratedBox),
                )
                .first,
          );
          final cardColor = (decoration.decoration as BoxDecoration).color!;
          for (final element
              in find
                  .descendant(
                    of: find.byType(SettingsCard),
                    matching: find.byType(Text),
                  )
                  .evaluate()) {
            final text = element.widget as Text;
            final inherited = DefaultTextStyle.of(element).style;
            final foreground =
                (text.style?.inherit == false
                        ? text.style!
                        : inherited.merge(text.style))
                    .color!;
            final button = find.ancestor(
              of: find.byWidget(text),
              matching: find.byType(TextButton),
            );
            var background = cardColor;
            if (button.evaluate().isNotEmpty) {
              final material = tester.widget<Material>(
                find
                    .descendant(of: button, matching: find.byType(Material))
                    .first,
              );
              background = Color.alphaBlend(
                material.color ?? Colors.transparent,
                cardColor,
              );
              final style = tester.widget<TextButton>(button).style!;
              final side = style.side!.resolve({})!;
              expect(
                _contrast(side.color, cardColor),
                greaterThanOrEqualTo(3),
                reason: 'Auto boundary against card',
              );
            }
            expect(
              _contrast(foreground, background),
              greaterThanOrEqualTo(4.5),
              reason: '${text.data} against its composited background',
            );
          }
          for (final element in find.byType(Slider).evaluate()) {
            final slider = element.widget as Slider;
            final sliderTheme = SliderTheme.of(element);
            final active = slider.activeColor ?? sliderTheme.activeTrackColor!;
            final inactive =
                slider.inactiveColor ?? sliderTheme.inactiveTrackColor!;
            final thumb = sliderTheme.thumbColor ?? active;
            for (final color in [active, inactive, thumb]) {
              expect(
                _contrast(color, cardColor),
                greaterThanOrEqualTo(3),
                reason: 'Slider track/thumb against card',
              );
            }
          }
        },
      );
    }
  }
}
