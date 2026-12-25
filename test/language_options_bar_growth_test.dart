import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:buddy/ui/widgets/tool_app_bar_title.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// Drawn in the fonts a phone draws with (support/real_fonts.dart).
void main() {
  setUpAll(loadRealFonts);

  void window(WidgetTester tester, Size size, double scale) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  void fullSize(WidgetTester tester, Finder label) {
    final paragraph = tester.renderObject<RenderParagraph>(label);
    final transform = paragraph.getTransformTo(null);
    expect(transform.storage[0], closeTo(1, 0.001));
    expect(transform.storage[5], closeTo(1, 0.001));
    expect(paragraph.didExceedMaxLines, isFalse);
  }

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    for (final size in [const Size(1200, 800), const Size(390, 844)]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets(
          'XC-45.19 Translate keeps full-size language names and wraps only '
          'when needed: $locale $size x$scale',
          (tester) async {
            window(tester, size, scale);
            final db = AppDatabase(NativeDatabase.memory());
            final container = ProviderContainer(
              overrides: [
                appDatabaseProvider.overrideWithValue(db),
                ocrReadinessProvider.overrideWith(
                  (ref) => const AsyncData(ModelReadinessState.ready()),
                ),
              ],
            );
            addTearDown(() async {
              container.dispose();
              await db.close();
            });
            final ctl = container.read(translateControllerProvider.notifier);
            await tester.runAsync(() => pumpEventQueue(times: 30));
            ctl.state = ctl.state.copyWith(
              source: TranslateLang.auto,
              target: TranslateLang.en,
              entries: [const TranslationEntry(id: 'blank')],
              imageEntries: [],
            );
            await tester.pumpWidget(
              l10nProviderHost(
                container,
                const TranslateScreen(),
                locale: locale,
                theme: l10nTheme(),
              ),
            );
            await tester.pumpAndSettle();
            final pills = find.byType(MenuPickerField<TranslateLang?>);
            expect(pills, findsNWidgets(2));
            for (final pill in [pills.first, pills.last]) {
              fullSize(
                tester,
                find.descendant(of: pill, matching: find.byType(Text)).first,
              );
              final rect = tester.getRect(pill);
              expect(rect.left, greaterThanOrEqualTo(0));
              expect(rect.right, lessThanOrEqualTo(size.width));
            }
            final source = tester.getRect(pills.first);
            final target = tester.getRect(pills.last);
            // At 390 px and OS text ×2 neither pair fits one row: drawn a
            // full em wide, as Noto Sans CJK SC draws it, the Chinese pair
            // wraps too (it fitted while Chinese was Roboto's 0.44 em box,
            // IMP-12). Elsewhere each pair keeps one row.
            if (size.width == 390 && scale == 2) {
              expect(target.top, greaterThanOrEqualTo(source.bottom));
            } else {
              expect(target.center.dy, closeTo(source.center.dy, 0.001));
            }
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }

  for (final actions in [false, true]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets(
        'XC-45.19 options keep scale 1 and scroll inside a narrow header '
        '(actions $actions, OS x$scale)',
        (tester) async {
          window(tester, const Size(390, 844), scale);
          final container = ProviderContainer();
          addTearDown(container.dispose);
          await tester.pumpWidget(
            l10nProviderHost(
              container,
              Scaffold(
                body: ToolHeaderBars(
                  themeFontSize: 14,
                  textScaler: TextScaler.linear(scale),
                  inToolbar: true,
                  leadingActions: actions
                      ? [const SizedBox(width: 48, height: 48)]
                      : const [],
                  trailingActions: actions
                      ? [const SizedBox(width: 48, height: 48)]
                      : const [],
                  configBar: CapabilityBar(
                    onTap: () {},
                    cells: List.generate(
                      12,
                      (i) => CapCell(
                        icon: AppIcons.agent,
                        tooltip: 'Option $i',
                        status: const CapText('Auto'),
                      ),
                    ),
                  ),
                  modelBar: const Text('Model'),
                ),
              ),
              theme: l10nTheme(),
            ),
          );
          await tester.pumpAndSettle();
          final bar = find.byType(CapabilityBar);
          fullSize(
            tester,
            find.descendant(of: bar, matching: find.text('Auto')).first,
          );
          final scroll = find.descendant(
            of: bar,
            matching: find.byType(Scrollable),
          );
          final position = tester.state<ScrollableState>(scroll).position;
          expect(position.maxScrollExtent, greaterThan(0));
          await tester.drag(bar, const Offset(-160, 0));
          await tester.pumpAndSettle();
          expect(position.pixels, greaterThan(0));
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
