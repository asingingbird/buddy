// Convert at large text, tenth review (owner, 2026-11-11, the recommended
// options of TOOLS-36, TOOLS-38.9, TOOLS-38.10 and TOOLS-38.13), and the
// Units card laid out as the currency card, eleventh review (owner,
// 2026-11-12, TOOLS-39.2 A and TOOLS-39.3 A).
//
// The real Convert screen with an in-memory database, a seeded JPY→IDR rate
// (no network), the fonts a phone draws with (support/real_fonts.dart).

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/currency_catalog.dart';
import 'package:buddy/features/convert/currency_info.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/convert/unit_convert.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/mock_fx_providers.dart';
import 'support/real_fonts.dart';

class _OfflineCurrencies extends CurrencyCatalog {
  @override
  List<String> build() => currenciesByName;
}

/// A rate already loaded for [seed]'s pair; nothing is fetched.
class _SeededFx extends MockCurrencyController {
  _SeededFx(this.seed);
  final FxState seed;

  @override
  FxState build() => seed;

  @override
  Future<void> convert({
    required double amount,
    required String from,
    required String to,
    bool force = false,
  }) async {}
}

const _amount = 123456789.0;
const _rate = 104.2871;
const _jpyIdr = FxResult(
  from: 'JPY',
  to: 'IDR',
  amount: _amount,
  converted: _amount * _rate,
  rate: _rate,
  asOf: '2026-11-10',
);

const _phone320 = Size(320, 640);
const _phone390 = Size(390, 844);

/// Units: 123456789 km in mm, a 15-digit figure.
ConvertPrefs _kmToMm(ConvertPrefs p) => p.copyWith(
  unitCategory: 'length',
  unitFrom: 'km',
  unitTo: 'mm',
  unitAmount: '123456789',
);

void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadRealFonts(materialIcons: true);
  });

  /// Pumps Convert in a [size] window at OS text [os] and Buddy's Text size
  /// [textSize], its saved state set by [prefs]; [units] opens Units.
  Future<void> pumpConvert(
    WidgetTester tester, {
    required Size size,
    double os = 1,
    double textSize = 14,
    Locale locale = const Locale('en'),
    ConvertPrefs Function(ConvertPrefs)? prefs,
    bool units = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = os;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        currencyCatalogProvider.overrideWith(_OfflineCurrencies.new),
        currencyControllerProvider.overrideWith(
          () => _SeededFx(const FxState(phase: FxPhase.done, result: _jpyIdr)),
        ),
        fxHistoryControllerProvider.overrideWith(MockFxHistoryController.new),
      ],
    );
    addTearDown(container.dispose);
    await tester.runAsync(() async {
      container.read(convertPrefsProvider);
      await pumpEventQueue();
      await container
          .read(convertPrefsProvider.notifier)
          .update(
            prefs ??
                (p) => p.copyWith(
                  curFrom: 'JPY',
                  curTo: 'IDR',
                  curAmount: '123456789',
                ),
          );
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: l10nHost(
          const ConvertScreen(),
          locale: locale,
          theme: AppTheme.light(themeSize: textSize),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (units) {
      await tester.tap(find.byType(Tab).last);
      await tester.pumpAndSettle();
    }
  }

  /// The paragraph that draws exactly [text] (laid out, if scrolled away).
  RenderParagraph paragraphOf(WidgetTester tester, String text) =>
      tester.renderObject<RenderParagraph>(find.text(text));

  /// The lines [paragraph] lays the characters [start]..[end] out on.
  Set<double> linesOf(RenderParagraph paragraph, int start, int end) => {
    for (final box in paragraph.getBoxesForSelection(
      TextSelection(baseOffset: start, extentOffset: end),
    ))
      box.top.roundToDouble(),
  };

  /// [text] is drawn whole: it has a line, none cut at the side or the foot.
  void expectWhole(WidgetTester tester, String text) {
    final paragraph = paragraphOf(tester, text);
    expect(paragraph.didExceedMaxLines, isFalse, reason: '$text: cut');
    final boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: text.length),
    );
    expect(boxes, isNotEmpty, reason: '$text: not drawn');
    // A glyph's box may run a fraction of a pixel past the shrink-wrapped
    // paragraph; a cut letter is a whole glyph.
    for (final box in boxes) {
      expect(
        box.right,
        lessThanOrEqualTo(paragraph.size.width + 0.5),
        reason: '$text: cut at the side',
      );
    }
    expect(
      paragraph.textSize.height,
      lessThanOrEqualTo(paragraph.size.height + 0.01),
      reason: '$text: cut at the foot',
    );
  }

  group('TOOLS-36 A: Units stacks From, Swap and To when the units '
      "don't fit", () {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('320×640 at OS text ×2 (${locale.languageCode}): both '
          'symbols whole, Swap centred between them', (tester) async {
        await pumpConvert(
          tester,
          size: _phone320,
          os: 2,
          locale: locale,
          units: true,
        );
        // The Units tab's defaults: nm → mm.
        expectWhole(tester, 'nm');
        expectWhole(tester, 'mm');
        final from = tester.getRect(find.text('nm').hitTestable());
        final to = tester.getRect(find.text('mm').hitTestable());
        final swap = tester.getRect(
          find.byIcon(Icons.swap_calls).hitTestable(),
        );
        expect(swap.top, greaterThan(from.bottom), reason: 'Swap under From');
        expect(to.top, greaterThan(swap.bottom), reason: 'To under Swap');
        expect(swap.center.dx, moreOrLessEquals(_phone320.width / 2));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('390×844 at the default text keeps From, Swap and To on one '
        'row', (tester) async {
      await pumpConvert(tester, size: _phone390, units: true);
      final from = tester.getRect(find.text('nm').hitTestable());
      final to = tester.getRect(find.text('mm').hitTestable());
      final swap = tester.getRect(find.byIcon(Icons.swap_calls).hitTestable());
      expect(to.center.dy, moreOrLessEquals(from.center.dy));
      expect(swap.center.dy, moreOrLessEquals(from.center.dy, epsilon: 1));
      expect(from.right, lessThan(swap.left));
      expect(swap.right, lessThan(to.left));
    });
  });

  /// [first] is drawn whole and ends before Copy's icon.
  void expectClearOfCopy(WidgetTester tester, String first) {
    expectWhole(tester, first);
    final line = tester.getRect(find.text(first).hitTestable());
    final copy = tester.getRect(
      find.descendant(of: find.byType(CopyButton), matching: find.byType(Icon)),
    );
    expect(line.right, lessThanOrEqualTo(copy.left), reason: 'under Copy');
    expect(tester.takeException(), isNull);
  }

  group("TOOLS-38.9 A: the result's first line stays clear of Copy", () {
    for (final (size, os, textSize) in const [
      (_phone320, 2.0, 14.0),
      (_phone390, 1.0, 20.0),
    ]) {
      testWidgets('${size.width.toInt()}×${size.height.toInt()} at OS text '
          '×$os, Text size ${textSize.toInt()}: "123456789 JPY =" ends '
          "before Copy's icon, every character drawn", (tester) async {
        await pumpConvert(tester, size: size, os: os, textSize: textSize);
        expectClearOfCopy(tester, '123456789 JPY =');
      });
    }

    testWidgets('320×640 at OS text ×2: the Units card\'s "123456789 km =" '
        "ends before its Copy's icon too", (tester) async {
      await pumpConvert(
        tester,
        size: _phone320,
        os: 2,
        units: true,
        prefs: _kmToMm,
      );
      expectClearOfCopy(tester, '123456789 km =');
    });
  });

  group('TOOLS-38.13 A: the converted figure keeps its number whole', () {
    final idr = UnitConverter.format(_jpyIdr.converted);
    for (final (size, os, textSize) in const [
      (_phone320, 2.0, 14.0),
      (_phone390, 1.0, 20.0),
    ]) {
      testWidgets('${size.width.toInt()}×${size.height.toInt()} at OS text '
          '×$os, Text size ${textSize.toInt()}: "$idr IDR" keeps its number '
          'on one line inside the card', (tester) async {
        await pumpConvert(tester, size: size, os: os, textSize: textSize);
        final figure = '$idr IDR';
        final paragraph = paragraphOf(tester, figure);
        expect(
          linesOf(paragraph, 0, idr.length),
          hasLength(1),
          reason: 'the number is split across lines',
        );
        // Drawn (smaller where needed) within the card's 24 px padding.
        final drawn = MatrixUtils.transformRect(
          paragraph.getTransformTo(null),
          Offset.zero & paragraph.size,
        );
        expect(drawn.left, greaterThanOrEqualTo(16 + 24 - 0.01));
        expect(drawn.right, lessThanOrEqualTo(size.width - 16 - 24 + 0.01));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets("320×640 at OS text ×2: the Units card's figure keeps its "
        'number on one line too', (tester) async {
      await pumpConvert(
        tester,
        size: _phone320,
        os: 2,
        units: true,
        prefs: _kmToMm,
      );
      final mm = UnitConverter.format(_amount * 1000 * 1000);
      final paragraph = paragraphOf(tester, '$mm mm');
      expect(
        linesOf(paragraph, 0, mm.length),
        hasLength(1),
        reason: 'the number is split across lines',
      );
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets("TOOLS-38.10 A: Units' empty result has the result card's "
      'outline', (tester) async {
    await pumpConvert(
      tester,
      size: _phone390,
      units: true,
      prefs: (p) => p.copyWith(unitAmount: ''),
    );
    BoxBorder? outlineOf(Finder text) {
      final box = tester.widget<Container>(
        find.ancestor(of: text, matching: find.byType(Container)).first,
      );
      return (box.decoration! as BoxDecoration).border;
    }

    final context = tester.element(find.text('—').hitTestable());
    final empty = outlineOf(find.text('—').hitTestable());
    expect(empty, Border.all(color: context.appHairline));
    // The filled result's outline, the same.
    await tester.enterText(find.byType(TextField).hitTestable(), '1');
    await tester.pumpAndSettle();
    expect(outlineOf(find.text('1 nm =').hitTestable()), empty);
  });

  /// The result card holding [inside]: its outlined box.
  Rect cardOf(WidgetTester tester, Finder inside) => tester.getRect(
    find.ancestor(of: inside, matching: find.byType(Container)).first,
  );

  /// Copy's icon's distance from its card's top and right edges.
  (double, double) copyInset(WidgetTester tester) {
    final copy = find.byType(CopyButton).hitTestable();
    final card = cardOf(tester, copy);
    final icon = tester.getRect(
      find.descendant(of: copy, matching: find.byType(Icon)),
    );
    return (icon.top - card.top, card.right - icon.right);
  }

  group("TOOLS-39.2 A (owner, 2026-11-12): Units' Copy sits where "
      "Currency's does", () {
    for (final (size, locale, prefs) in [
      (_phone390, const Locale('en'), null),
      (_phone320, const Locale('zh'), _kmToMm),
    ]) {
      testWidgets('${size.width.toInt()}×${size.height.toInt()} '
          '(${locale.languageCode}): the icon 32.5 px from the card\'s top '
          'and right in both tabs', (tester) async {
        await pumpConvert(
          tester,
          size: size,
          locale: locale,
          prefs: prefs == null
              ? null
              : (p) => prefs(
                  p.copyWith(
                    curFrom: 'JPY',
                    curTo: 'IDR',
                    curAmount: '123456789',
                  ),
                ),
        );
        final currency = copyInset(tester);
        expect(currency.$1, moreOrLessEquals(32.5));
        expect(currency.$2, moreOrLessEquals(32.5));
        await tester.tap(find.byType(Tab).last);
        await tester.pumpAndSettle();
        final units = copyInset(tester);
        expect(units.$1, moreOrLessEquals(currency.$1));
        expect(units.$2, moreOrLessEquals(currency.$2));
        // The first line still ends before Copy's icon (TOOLS-38.9).
        expectClearOfCopy(tester, prefs == null ? '1 nm =' : '123456789 km =');
      });
    }
  });

  group("TOOLS-39.3 A (owner, 2026-11-12): Units' empty result keeps the "
      "filled card's height", () {
    for (final (size, locale) in const [
      (_phone390, Locale('en')),
      (_phone320, Locale('zh')),
    ]) {
      testWidgets('${size.width.toInt()}×${size.height.toInt()} '
          '(${locale.languageCode}): "nm =" and a dash at the figure\'s size, '
          '120 px as when filled', (tester) async {
        await pumpConvert(
          tester,
          size: size,
          locale: locale,
          units: true,
          prefs: (p) => p.copyWith(unitAmount: ''),
        );
        final dash = find.text('—').hitTestable();
        final empty = cardOf(tester, dash);
        expect(find.text('nm =').hitTestable(), findsOneWidget);
        expect(find.byType(CopyButton).hitTestable(), findsNothing);
        final dashSize = tester.widget<Text>(find.text('—')).style!.fontSize;
        await tester.enterText(find.byType(TextField).hitTestable(), '1');
        await tester.pumpAndSettle();
        final figure = find.byWidgetPredicate(
          (w) => w is Text && (w.data ?? '').endsWith(' mm'),
        );
        final filled = cardOf(tester, figure.hitTestable());
        expect(empty.height, moreOrLessEquals(120));
        expect(filled.height, moreOrLessEquals(empty.height));
        expect(filled.top, moreOrLessEquals(empty.top));
        expect(
          dashSize,
          tester.widget<Text>(figure).style!.fontSize,
          reason: "the dash is drawn at the figure's size",
        );
        expect(tester.takeException(), isNull);
      });
    }
  });
}
