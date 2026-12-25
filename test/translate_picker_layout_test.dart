import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/list_search.dart';
import 'support/tooltip_finder.dart';

class _Ocr implements OcrService {
  @override
  Future<void> prewarm() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Translate extends TranslateController {
  int runs = 0;
  @override
  Future<void> translate(String id) async {
    runs++;
  }
}

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  Locale locale = const Locale('en'),
  Size size = const Size(1200, 800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final db = AppDatabase(NativeDatabase.memory());
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      translateControllerProvider.overrideWith(_Translate.new),
      ocrServiceProvider.overrideWithValue(_Ocr()),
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
    entries: [const TranslationEntry(id: 'card')],
    imageEntries: [const ImageEntry(id: 'image')],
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
  return container;
}

Finder get _pills => find.byType(MenuPickerField<TranslateLang?>);

void main() {
  for (final width in [280.0, 300.0]) {
    testWidgets('stacked text card actions fit at $width dp', (tester) async {
      final container = await _pump(tester, size: Size(width, 1200));
      final ctl = container.read(translateControllerProvider.notifier);
      ctl.state = ctl.state.copyWith(
        entries: [
          const TranslationEntry(
            id: 'card',
            source: 'Hello',
            translation: '你好',
          ),
        ],
        imageEntries: [],
      );
      await tester.pumpAndSettle();
      final card = find.byKey(const ValueKey('card'));
      for (final tooltip in ['Read', 'More actions']) {
        final actions = find.descendant(
          of: card,
          matching: find.byWidgetPredicate(
            (widget) => widget is IconButton && widget.tooltip == tooltip,
          ),
        );
        expect(actions, findsOneWidget);
        for (final element in actions.evaluate()) {
          final size = tester.getSize(
            find.byElementPredicate((e) => e == element),
          );
          expect(size.width, greaterThanOrEqualTo(48));
          expect(size.height, greaterThanOrEqualTo(48));
        }
      }
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets(
    'empty destination error is the pill border, not a second outline',
    (tester) async {
      final c = await _pump(tester);
      await tester.tap(findTooltip('Swap'));
      await tester.pumpAndSettle();
      expect(c.read(translateControllerProvider).target, TranslateLang.empty);
      final target = _pills.last;
      final pill = tester.widget<MenuPickerField<TranslateLang?>>(target);
      final error = Theme.of(tester.element(target)).colorScheme.error;
      expect(pill.borderSide, BorderSide(color: error, width: 2));
      final decorated = find.descendant(
        of: target,
        matching: find.byType(DecoratedBox),
      );
      final box = tester
          .widgetList<DecoratedBox>(decorated)
          .singleWhere(
            (w) =>
                w.decoration is BoxDecoration &&
                (w.decoration as BoxDecoration).border != null,
          );
      final decoration = box.decoration as BoxDecoration;
      expect(decoration.borderRadius, BorderRadius.circular(AppRadius.sm));
      expect(decoration.border, Border.all(color: error, width: 2));
      final outlines = find.ancestor(
        of: target,
        matching: find.byWidgetPredicate(
          (w) =>
              w is DecoratedBox &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).border != null,
        ),
      );
      expect(outlines, findsNothing);
    },
  );

  testWidgets(
    'other language is disabled in both menus and cannot be selected',
    (tester) async {
      final c = await _pump(tester);
      final ctl = c.read(translateControllerProvider.notifier);
      await tester.tap(_pills.first);
      await tester.pumpAndSettle();
      final english = find.text('English').last;
      final row = find
          .ancestor(of: english, matching: find.byType(InkWell))
          .first;
      expect(tester.widget<InkWell>(row).onTap, isNull);
      expect(tester.widget<InkWell>(row).canRequestFocus, isFalse);
      expect(
        tester.widget<Text>(english).style!.color,
        Theme.of(tester.element(english)).disabledColor,
      );
      await tester.tap(english);
      await tester.pumpAndSettle();
      expect(c.read(translateControllerProvider).source, TranslateLang.auto);
      await tester.tapAt(const Offset(10, 700));
      ctl.setSource(TranslateLang.zh);
      await tester.pumpAndSettle();
      await tester.tap(_pills.last);
      await tester.pumpAndSettle();
      final chinese = find.text('Chinese').last;
      expect(
        tester
            .widget<InkWell>(
              find.ancestor(of: chinese, matching: find.byType(InkWell)).first,
            )
            .onTap,
        isNull,
      );
      await tester.tap(chinese);
      await tester.pumpAndSettle();
      expect(c.read(translateControllerProvider).target, isNull);
      expect(find.text('Auto-detect'), findsNothing);
      await tester.tapAt(const Offset(10, 700));
      ctl.setTarget(TranslateLang.zh);
      ctl.setSource(TranslateLang.en);
      expect(c.read(translateControllerProvider).source, TranslateLang.zh);
      expect(c.read(translateControllerProvider).target, isNull);
      ctl.swapLanguages();
      expect(c.read(translateControllerProvider).source, TranslateLang.en);
      expect(c.read(translateControllerProvider).target, TranslateLang.zh);
      ctl.state = ctl.state.copyWith(
        source: TranslateLang.zh,
        target: TranslateLang.zh,
      );
      ctl.swapLanguages();
      expect(c.read(translateControllerProvider).target, TranslateLang.empty);
    },
  );

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    for (final size in [const Size(1200, 800), const Size(390, 844)]) {
      testWidgets(
        'single-line language labels and the layer rule\'s gap under Search '
        '$locale $size',
        (tester) async {
          await _pump(tester, locale: locale, size: size);
          await openListSearch(tester);
          await tester.pumpAndSettle();
          void checkGap(String card) {
            final search = find.byType(HistorySearchField).first;
            final above =
                tester.getBottomLeft(find.byType(AppBar)).dy -
                tester.getTopLeft(search).dy;
            final below =
                tester.getTopLeft(find.byKey(ValueKey(card))).dy -
                tester.getBottomLeft(search).dy;
            // The first card 16 px under Search (the layer rule,
            // DESIGN.md §4).
            expect(below, AppSpacing.md);
            expect(above, lessThan(0));
          }

          checkGap('card');
          final l10n = AppLocalizations.of(tester.element(_pills.first));
          await tester.tap(_pills.first);
          await tester.pumpAndSettle();
          for (final element in find.text(l10n.translateLangAuto).evaluate()) {
            final paragraph = element.renderObject! as RenderParagraph;
            expect(paragraph.didExceedMaxLines, isFalse);
            final painter = TextPainter(
              text: paragraph.text,
              textDirection: TextDirection.ltr,
              textScaler: paragraph.textScaler,
            )..layout(maxWidth: paragraph.size.width);
            expect(painter.computeLineMetrics(), hasLength(1));
            painter.dispose();
          }
          await tester.tapAt(const Offset(10, 700));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('Translate has no run shortcut or footer', (tester) async {
    final c = await _pump(tester);
    final input = find.byWidgetPredicate(
      (w) => w is TextField && w.maxLines == null,
    );
    await tester.enterText(input, 'Hello');
    await tester.pump();
    expect(find.textContaining('Ctrl+Enter'), findsNothing);
    expect(
      tester.widget<TextField>(input).decoration!.hintText,
      'Type or tap mic…',
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(
      (c.read(translateControllerProvider.notifier) as _Translate).runs,
      0,
    );
  });

  test('restoring a legacy equal pair leaves destination empty', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await c.read(settingsRepoProvider).setString('translate.source', 'zh');
    await c.read(settingsRepoProvider).setString('translate.target', 'zh');
    c.read(translateControllerProvider);
    await pumpEventQueue(times: 30);
    expect(c.read(translateControllerProvider).source, TranslateLang.zh);
    expect(c.read(translateControllerProvider).target, TranslateLang.empty);
  });
}
