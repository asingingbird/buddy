import 'dart:ui' show Tristate;

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/ui/tag_content_palette.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:buddy/ui/widgets/labeled_speed_slider.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:buddy/ui/widgets/model_tag_chip.dart';
import 'package:buddy/ui/widgets/model_tags_dialog.dart';
import 'package:buddy/ui/widgets/settings_picker_row.dart';
import 'package:buddy/ui/widgets/tag_pill.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

Widget host(Widget child, {ThemeData? theme, String locale = 'en'}) =>
    MaterialApp(
      theme: theme ?? AppTheme.light(),
      locale: Locale(locale),
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: Center(child: child)),
    );

void main() {
  testWidgets('tag labels retain neutral ink and contrast on every tint', (
    tester,
  ) async {
    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      for (final color in {
        ...TagContentPalette.modelChoices,
        ...TagContentPalette.providerChoices,
        TagContentPalette.orange,
      }) {
        await tester.pumpWidget(
          host(
            ModelTagChip(
              tag: ent.Tag(id: 'test', label: 'Tag', colorValue: color),
            ),
            theme: theme,
          ),
        );
        await tester.pumpAndSettle();
        // Buddy's own pill since SET-47 line 5: the label's drawn ink.
        final chip = tester.widget<TagPill>(find.byType(TagPill));
        final ink = tester
            .renderObject<RenderParagraph>(find.text('Tag'))
            .text
            .style!
            .color!;
        expect(ink, theme.colorScheme.onSurface);
        expect(
          chip.fill,
          TagContentPalette.swatch(color).withValues(alpha: 0.18),
        );
        for (final surface in [
          theme.colorScheme.surface,
          theme.colorScheme.surfaceContainer,
          theme.colorScheme.surfaceContainerHigh,
        ]) {
          final bg = Color.alphaBlend(chip.fill, surface);
          final a = ink.computeLuminance();
          final b = bg.computeLuminance();
          expect(
            a > b ? (a + .05) / (b + .05) : (b + .05) / (a + .05),
            greaterThanOrEqualTo(4.5),
          );
        }
      }
    }
  });

  testWidgets('the tag dialogs draw chip labels in neutral ink on every tint', (
    tester,
  ) async {
    double contrast(Color a, Color b) {
      final x = a.computeLuminance();
      final y = b.computeLuminance();
      return x > y ? (x + .05) / (y + .05) : (y + .05) / (x + .05);
    }

    // The rendered label colour, over the chip's tint on the dialog surface.
    void expectReadable(
      ThemeData theme,
      Finder chip,
      String label,
      Color tint,
    ) {
      final ink = tester
          .renderObject<RenderParagraph>(
            find.descendant(of: chip, matching: find.text(label)),
          )
          .text
          .style!
          .color!;
      expect(ink, theme.colorScheme.onSurface, reason: label);
      final surface = tester
          .widget<Material>(
            find
                .descendant(
                  of: find.byType(Dialog),
                  matching: find.byType(Material),
                )
                .first,
          )
          .color!;
      expect(
        contrast(ink, Color.alphaBlend(tint, surface)),
        greaterThanOrEqualTo(theme.brightness == Brightness.light ? 7.0 : 4.5),
        reason: '$label (${theme.brightness.name})',
      );
    }

    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      // Manage tags, on Providers & models, lists the seeded tags.
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          speechCatalogProvider.overrideWith((ref) => Future.value(const [])),
          ocrCatalogProvider.overrideWith((ref) => Future.value(const [])),
        ],
      );
      final tags = (await tester.runAsync(
        () => container.read(providersControllerProvider.future),
      ))!.tags;
      expect({
        for (final t in tags) t.colorValue,
      }, containsAll(TagContentPalette.providerChoices));
      await tester.binding.setSurfaceSize(const Size(1200, 1600));
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      await tester.pumpWidget(
        l10nProviderHost(container, const ProvidersScreen(), theme: theme),
      );
      await tester.pumpAndSettle();
      await tester.tap(findTooltip(l10n.providerManageTags));
      await tester.pumpAndSettle();
      for (final t in tags) {
        final chip = find.widgetWithText(TagPill, ent.tagLabel(l10n, t));
        expectReadable(
          theme,
          chip,
          ent.tagLabel(l10n, t),
          tester.widget<TagPill>(chip).fill,
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await db.close();

      // The per-model Tags dialog, unselected (12%) and selected (30%).
      final modelTags = [
        for (final (i, c) in {
          ...TagContentPalette.modelChoices,
          TagContentPalette.orange,
        }.indexed)
          ent.Tag(id: 't$i', label: 'Tag $i', colorValue: c),
      ];
      await tester.pumpWidget(
        ProviderScope(
          child: host(
            Builder(
              builder: (context) => TextButton(
                onPressed: () => showModelTagsDialog(
                  context: context,
                  title: 'Tags',
                  initialSelected: const {},
                  tagsOf: (_) => modelTags,
                  onCreateTag: (_, _, _) async {},
                ),
                child: const Text('Open tags'),
              ),
            ),
            theme: theme,
          ),
        ),
      );
      await tester.tap(find.text('Open tags'));
      await tester.pumpAndSettle();
      for (final selected in [false, true]) {
        for (final t in modelTags) {
          final chip = find.widgetWithText(TagPill, t.label);
          if (selected) {
            await tester.tap(chip);
            await tester.pumpAndSettle();
          }
          final widget = tester.widget<TagPill>(chip);
          expect(widget.selected, selected);
          expectReadable(theme, chip, t.label, widget.fill);
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
    }
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('switch has one keyboard stop and one toggled semantic node', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    var changed = false;
    await tester.pumpWidget(
      host(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppSwitch(
              label: 'Keep context',
              value: false,
              onChanged: (_) => changed = true,
            ),
            TextButton(onPressed: () {}, child: const Text('Next')),
          ],
        ),
      ),
    );
    expect(
      tester.getSemantics(find.byType(AppSwitch)),
      matchesSemantics(
        label: 'Keep context',
        hasToggledState: true,
        isToggled: false,
        hasEnabledState: true,
        isEnabled: true,
        hasTapAction: true,
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(changed, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(
      FocusManager.instance.primaryFocus!.context!
          .findAncestorWidgetOfExactType<TextButton>(),
      isNotNull,
    );
    semantics.dispose();
  });

  testWidgets('settings selection returns focus and announces one name/value', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      host(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SettingsPickerRow<String>(
              icon: Icons.settings,
              title: 'Theme',
              value: 'System',
              items: const ['System', 'Dark'],
              itemLabel: (v) => v,
              onChanged: (_) {},
            ),
            TextButton(onPressed: () {}, child: const Text('Next')),
          ],
        ),
      ),
    );
    final picker = find.byType(MenuPickerField<String>);
    expect(
      tester.getSemantics(picker),
      matchesSemantics(
        label: 'Theme',
        value: 'System',
        isButton: true,
        hasExpandedState: true,
        isExpanded: false,
        hasTapAction: true,
        isFocusable: true,
        hasFocusAction: true,
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final triggerFocus = FocusManager.instance.primaryFocus;
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus!.hasFocus, isTrue);
    expect(FocusManager.instance.primaryFocus, triggerFocus);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, triggerFocus);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(
      FocusManager.instance.primaryFocus!.context!
          .findAncestorWidgetOfExactType<TextButton>(),
      isNotNull,
    );
    semantics.dispose();
  });

  testWidgets('generation dropdown paints focus without changing bounds', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        PanelDropdown<int>(
          value: 1,
          options: const [1, 2],
          label: (v) => '$v',
          onSelected: (_) {},
          width: 240,
          groupId: 'test',
        ),
      ),
    );
    final picker = find.byType(PanelDropdown<int>);
    final bounds = tester.getRect(picker);
    BoxDecoration decoration() =>
        tester
                .widgetList<DecoratedBox>(
                  find.descendant(
                    of: picker,
                    matching: find.byType(DecoratedBox),
                  ),
                )
                .firstWhere((w) => w.position == DecorationPosition.foreground)
                .decoration
            as BoxDecoration;
    expect(decoration().border, isNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(
      decoration().border,
      Border.all(color: AppTheme.light().colorScheme.primary, width: 2),
    );
    expect(tester.getRect(picker), bounds);
    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pumpAndSettle();
    expect(decoration().border, isNull);
  });

  for (final locale in ['en', 'zh']) {
    testWidgets('sliders announce name and displayed values in $locale', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      double? adjustedTemperature;
      double? adjustedSpeed;
      await tester.pumpWidget(
        host(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              PanelTemperatureRow(
                temperature: null,
                enabled: true,
                onChanged: (v) => adjustedTemperature = v,
              ),
              LabeledSpeedSlider(value: 1, onChanged: (v) => adjustedSpeed = v),
            ],
          ),
          locale: locale,
        ),
      );
      final temp = tester
          .getSemantics(find.byType(Slider).first)
          .getSemanticsData();
      // The accessible name is the visible label (随机度 in Chinese).
      expect(temp.label, locale == 'en' ? 'Temperature' : '随机度');
      expect(temp.value, locale == 'en' ? 'Auto' : '自动');
      final speed = tester
          .getSemantics(find.byType(Slider).last)
          .getSemanticsData();
      expect(speed.label, locale == 'en' ? 'Speed' : '语速');
      expect(speed.value, locale == 'en' ? '1.00 times' : '1.00 倍');
      expect(temp.hasAction(SemanticsAction.increase), isTrue);
      expect(speed.hasAction(SemanticsAction.decrease), isTrue);
      expect(temp.increasedValue, '1.1');
      expect(speed.decreasedValue, locale == 'en' ? '0.90 times' : '0.90 倍');
      tester.binding.rootPipelineOwner.visitChildren((owner) {
        owner.semanticsOwner!.performAction(
          tester.getSemantics(find.byType(Slider).first).id,
          SemanticsAction.increase,
        );
        owner.semanticsOwner!.performAction(
          tester.getSemantics(find.byType(Slider).last).id,
          SemanticsAction.decrease,
        );
      });
      expect(adjustedTemperature, closeTo(1.1, 0.0001));
      expect(adjustedSpeed, closeTo(0.9, 0.0001));
      tester.binding.rootPipelineOwner.visitChildren((owner) {
        owner.semanticsOwner!.performAction(
          tester.getSemantics(find.byType(Slider).last).id,
          SemanticsAction.focus,
        );
      });
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(find.byType(Slider).last).flagsCollection.isFocused,
        Tristate.isTrue,
      );
      semantics.dispose();
    });
  }
}
