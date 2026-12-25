import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/draw/annotation_editor.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:buddy/ui/widgets/labeled_speed_slider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void expectSharedSliderGeometry(WidgetTester tester, int count) {
  final sliders = find.byType(Slider);
  expect(sliders, findsNWidgets(count));
  for (final element in sliders.evaluate()) {
    final theme = SliderTheme.of(element);
    expect(theme.thumbShape, same(AppTheme.sliderTheme.thumbShape));
    expect((theme.thumbShape! as RoundSliderThumbShape).enabledThumbRadius, 10);
    expect((theme.overlayShape! as RoundSliderOverlayShape).overlayRadius, 16);
    expect(theme.trackHeight, 4);
  }
}

void main() {
  test('slider geometry has one definition across every app callsite', () {
    final sliderFiles = <String>[];
    for (final file in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      final source = file.readAsStringSync();
      if (RegExp(r'\bSlider\(').hasMatch(source)) sliderFiles.add(file.path);
      if (file.path == 'lib/ui/theme.dart') continue;
      expect(
        source,
        isNot(matches(r'\b(?:thumbShape|overlayShape)\s*:')),
        reason: '${file.path} must inherit the app-wide slider components',
      );
    }
    expect(sliderFiles.toSet(), {
      'lib/features/agents/agent_editor_screen.dart',
      'lib/features/draw/annotation_editor.dart',
      'lib/features/settings/general_settings_screen.dart',
      'lib/ui/widgets/config_panel_widgets.dart',
      'lib/ui/widgets/labeled_speed_slider.dart',
    });
  });
  for (final dark in [false, true]) {
    for (final locale in ['en', 'zh']) {
      testWidgets(
        'all five app slider surfaces inherit temperature geometry (dark=$dark locale=$locale)',
        (tester) async {
          final semantics = tester.ensureSemantics();
          final theme = dark ? AppTheme.dark() : AppTheme.light();
          final db = AppDatabase(NativeDatabase.memory());
          final container = ProviderContainer(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
          );
          addTearDown(() async {
            container.dispose();
            await db.close();
          });
          tester.view.physicalSize = const Size(1000, 1800);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await tester.pumpWidget(
            l10nHost(
              Scaffold(
                body: Column(
                  children: [
                    PanelTemperatureRow(
                      temperature: 1,
                      enabled: true,
                      onChanged: (_) {},
                    ),
                    LabeledSpeedSlider(value: 1, onChanged: (_) {}),
                  ],
                ),
              ),
              theme: theme,
              locale: Locale(locale),
            ),
          );
          await tester.pumpAndSettle();
          expectSharedSliderGeometry(tester, 2);
          await tester.pumpWidget(
            l10nProviderHost(
              container,
              const GeneralSettingsScreen(),
              theme: theme,
              locale: Locale(locale),
            ),
          );
          await tester.pumpAndSettle();
          expectSharedSliderGeometry(tester, 1);
          await tester.ensureVisible(find.byType(Slider));
          await tester.pumpAndSettle();
          final textSize = tester
              .getSemantics(find.byType(Slider))
              .getSemanticsData();
          expect(textSize.label, locale == 'en' ? 'Text size' : '文字大小');
          expect(textSize.value, locale == 'en' ? '14 pixels' : '14 像素');
          await tester.runAsync(() async {
            await container.read(providersControllerProvider.future);
            await container.read(agentRegistryProvider.future);
          });
          await tester.pumpWidget(
            l10nProviderHost(
              container,
              const AgentEditorScreen(
                draft: Agent(
                  id: 'slider-test',
                  name: 'Slider',
                  surface: AgentSurface.chat,
                  settings: AgentSettings(temperatureSet: true, temperature: 1),
                ),
              ),
              theme: theme,
              locale: Locale(locale),
            ),
          );
          await tester.pumpAndSettle();
          expectSharedSliderGeometry(tester, 1);
          await tester.ensureVisible(find.byType(Slider));
          await tester.pumpAndSettle();
          final temperature = tester
              .getSemantics(find.byType(Slider))
              .getSemanticsData();
          // The accessible name is the visible label (随机度 in Chinese).
          expect(temperature.label, locale == 'en' ? 'Temperature' : '随机度');
          expect(temperature.value, '1.0');
          final bytes = (await tester.runAsync(
            () => File('assets/icon/buddy_icon.png').readAsBytes(),
          ))!;
          await tester.pumpWidget(
            l10nProviderHost(
              container,
              AnnotationEditor(imageBytes: bytes),
              theme: theme,
              locale: Locale(locale),
            ),
          );
          await tester.runAsync(() async {
            final deadline = DateTime.now().add(const Duration(seconds: 5));
            while (find
                    .byType(CircularProgressIndicator)
                    .evaluate()
                    .isNotEmpty &&
                DateTime.now().isBefore(deadline)) {
              await Future<void>.delayed(const Duration(milliseconds: 20));
              await tester.pump();
            }
          });
          await tester.pumpAndSettle();
          expectSharedSliderGeometry(tester, 1);
          final brush = tester
              .getSemantics(find.byType(Slider))
              .getSemanticsData();
          expect(brush.label, locale == 'en' ? 'Brush width' : '画笔宽度');
          expect(brush.value, locale == 'en' ? '8 pixels' : '8 像素');
          semantics.dispose();
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }
}
