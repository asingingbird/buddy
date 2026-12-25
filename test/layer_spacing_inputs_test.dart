import 'dart:convert';
import 'dart:math' as math;

import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/widgets/youdao_result_card.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/control_hit_target.dart';
import 'package:buddy/ui/widgets/pill_list_editor.dart';
import 'package:buddy/ui/widgets/primary_action_button.dart';
import 'package:buddy/ui/widgets/recently_card.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/layer_spacing_app.dart';
import 'support/mock_fx_providers.dart';

/// The layer rule (DESIGN.md §4) in the tools with an input or tabs under
/// the top bar: the input (Weather's city field, Lookup's word field) or the
/// tabs (Convert's Currency/Units) 8 px under the top bar, the first item
/// (Recently used, Recent, a result, Convert's first field) 16 px under it,
/// 16 px in from the sides.
void main() {
  setUpAll(setUpLayerApp);

  Rect field(WidgetTester tester) =>
      topmost(tester, find.byType(TextField).hitTestable());

  for (final win in layerWindows) {
    testWidgets('Weather (${win.name})', (tester) async {
      final app = await pumpLayerApp(
        tester,
        win,
        '/tools/weather',
        seed: (c, db) => SettingsRepo(db).setString(
          'weather.recentCities',
          jsonEncode([
            {'name': 'Paris', 'countryCode': 'FR', 'lat': 48.85, 'lon': 2.35},
            {'name': 'Tokyo', 'countryCode': 'JP', 'lat': 35.68, 'lon': 139.7},
          ]),
        ),
      );
      final bar = topBarRect(tester);
      final input = field(tester);
      expectGap(bar, input, 8, 'city field');
      expectSides(bar, input, 16, 'city field', right: false);
      final recent = tester.getRect(
        find.byWidgetPredicate(
          (w) => w.runtimeType.toString() == '_RecentCard',
        ),
      );
      expectGap(input, recent, 16, 'Recently used');
      expectSides(bar, recent, 16, 'Recently used');
      await closeLayerApp(tester, app);
    });

    testWidgets('Lookup recents (${win.name})', (tester) async {
      final app = await pumpLayerApp(
        tester,
        win,
        '/tools/dictionary',
        seed: (c, db) => SettingsRepo(db).setString(
          'dictionary.recentLookups',
          jsonEncode(['water', 'ripple', 'compose']),
        ),
      );
      final bar = topBarRect(tester);
      final input = field(tester);
      expectGap(bar, input, 8, 'word field');
      expectSides(bar, input, 16, 'word field', right: false);
      // Recently looked up is a card, as Weather's Recently used (owner,
      // 2026-11-24): its outline 16 px under the field, on the page's edges.
      final recent = tester.getRect(find.byType(RecentlyCard));
      expectGap(input, recent, 16, 'Recently looked up');
      expectSides(bar, recent, 16, 'Recently looked up');
      // Its pencil opens the pill editor.
      await tester.tap(find.widgetWithIcon(IconButton, AppIcons.edit));
      await settleLayerApp(tester);
      expect(find.byType(PillListEditor), findsOneWidget);
      await closeLayerApp(tester, app);
    });

    testWidgets('Lookup result (${win.name})', (tester) async {
      final app = await pumpLayerApp(
        tester,
        win,
        '/tools/dictionary',
        overrides: [
          dictionaryControllerProvider.overrideWith(
            () => _Lookup(
              const DictState(
                phase: DictPhase.done,
                word: 'water',
                source: DictSource.youdao,
                entry: YoudaoEntry(
                  word: 'water',
                  direction: DictDirection.en2zh,
                  definitions: ['n. 水'],
                  ipaUs: '/ˈwɔːtər/',
                ),
              ),
            ),
          ),
        ],
      );
      final bar = topBarRect(tester);
      final input = field(tester);
      expectGap(bar, input, 8, 'word field');
      final card = tester.getRect(find.byType(YoudaoResultCard));
      expectGap(input, card, 16, 'result');
      expectSides(bar, card, 16, 'result');
      await closeLayerApp(tester, app);
    });

    // A line over a kept report, a refresh's error or the chosen unit's
    // forecast missing, is one layer under the field row: a box holding its
    // message and Retry's button as drawn, each centred in it, 8 px under
    // the city field and Get weather, and the report 16 px under the box;
    // Retry's 48 px target, centred on its button, reaches into the gaps
    // (owner, 2026-11-27, WX-RETRY note: "the error text and the retry
    // button is considered as one layer ... the whole layer keep a 8px gap
    // with city box and get weather button, not just the text"; TOOLS-50.4
    // A's 8 px under the text superseded). One line, and two or more.
    for (final lang in ['en', 'zh']) {
      for (final (line, missingUnit, long) in [
        ('refresh error', false, false),
        ('missing unit', true, false),
        ('long refresh error', false, true),
      ]) {
        testWidgets("Weather's $line over the report ($lang, ${win.name})", (
          tester,
        ) async {
          final place = !long
              ? 'London'
              : lang == 'zh'
              ? '兰韦尔普尔古因吉尔，安格尔西岛，威尔士，大不列颠及北爱尔兰联合王国，欧洲'
              : 'Llanfairpwllgwyngyll, Isle of Anglesey, Wales, United '
                    'Kingdom of Great Britain and Northern Ireland';
          final weather = _Weather(
            WeatherState(
              phase: WeatherPhase.done,
              city: place,
              report: WeatherReport(
                city: place,
                current: const CurrentWeather(temp: 20),
              ),
              error: missingUnit
                  ? null
                  : lang == 'zh'
                  ? '无法加载“$place”的天气。'
                  : "Couldn't load weather for $place.",
              missingUnit: missingUnit ? WeatherUnit.imperial : null,
            ),
          );
          final app = await pumpLayerApp(
            tester,
            win,
            '/tools/weather',
            overrides: [weatherControllerProvider.overrideWith(() => weather)],
          );
          if (lang == 'zh') {
            tester.platformDispatcher.localesTestValue = [
              const Locale('zh', 'CN'),
            ];
            await settleLayerApp(tester);
          }
          final text = find.text(switch ((missingUnit, lang)) {
            (true, 'zh') => '无法以 °F 加载天气，因此改用 °C 显示。',
            (true, _) => "Couldn't load the weather in °F, so it shows in °C.",
            (false, _) => weather.initial.error!,
          });
          final message = tester.getRect(text);
          final lines =
              message.height /
              tester
                  .renderObject<RenderParagraph>(text)
                  .getFullHeightForCaret(const TextPosition(offset: 0));
          // The short error is one line everywhere; the unit's line wraps
          // to two at 390 px in English; the long error takes two or more.
          expect(
            lines.round(),
            long
                ? greaterThanOrEqualTo(2)
                : missingUnit
                ? inInclusiveRange(1, 2)
                : 1,
            reason: '$lines lines',
          );
          final input = field(tester);
          final getWeather = tester.getRect(find.byType(PrimaryActionButton));
          final fieldRow = input.expandToInclude(getWeather);
          expect(getWeather.bottom, closeTo(input.bottom, layerTolerance));
          final hero = tester.getRect(
            find.byWidgetPredicate(
              (w) => w.runtimeType.toString() == '_HeroCard',
            ),
          );
          final retryButton = find.widgetWithText(
            TextButton,
            lang == 'zh' ? '重试' : 'Retry',
          );
          // The button as drawn (its hover and press highlight), and its
          // target round it.
          final drawn = tester.getRect(
            find.descendant(of: retryButton, matching: find.byType(Material)),
          );
          final layer = message.expandToInclude(drawn);
          expect(
            layer.height,
            closeTo(math.max(message.height, drawn.height), layerTolerance),
          );
          expectGap(fieldRow, layer, 8, 'the line\'s layer');
          expectGap(layer, hero, 16, 'report');
          expect(message.center.dy, closeTo(layer.center.dy, layerTolerance));
          expect(drawn.center.dy, closeTo(layer.center.dy, layerTolerance));
          expect(drawn.top - fieldRow.bottom, greaterThanOrEqualTo(8 - 0.01));
          final target = tester.getRect(
            find.ancestor(
              of: retryButton,
              matching: find.byType(ControlHitTarget),
            ),
          );
          expect(target.height, greaterThanOrEqualTo(48));
          expect(target.center.dy, closeTo(drawn.center.dy, layerTolerance));
          // Read as one button, its target's size.
          expect(
            tester.getSemantics(retryButton).rect.height,
            greaterThanOrEqualTo(48),
          );
          // Its target reaches past the button into the gaps above and
          // below, never onto the field row.
          expect(target.top, greaterThanOrEqualTo(fieldRow.bottom));
          final taps = [
            target.top + 1,
            drawn.top + 1,
            drawn.center.dy,
            target.bottom - 1,
          ];
          for (final y in taps) {
            await tester.tapAt(Offset(drawn.center.dx, y));
            await tester.pump(const Duration(milliseconds: 500));
          }
          expect(weather.retries, taps.length);
          await closeLayerApp(tester, app);
        });
      }
    }

    for (final units in [false, true]) {
      testWidgets('Convert ${units ? 'Units' : 'Currency'} (${win.name})', (
        tester,
      ) async {
        final app = await pumpLayerApp(
          tester,
          win,
          '/tools/convert',
          overrides: [
            currencyControllerProvider.overrideWith(MockCurrencyController.new),
            fxHistoryControllerProvider.overrideWith(
              MockFxHistoryController.new,
            ),
          ],
        );
        if (units) {
          await tester.tap(find.text('Units'));
          await settleLayerApp(tester);
        }
        // The tabs are in the top bar, under its toolbar row.
        final toolbar = topmost(tester, find.byType(NavigationToolbar));
        final tabs = tester.getRect(find.byType(TabBar));
        expectGap(toolbar, tabs, 8, 'tabs');
        final first = topmost(
          tester,
          find.byType(InputDecorator).hitTestable(),
        );
        expectGap(tabs, first, 16, 'first field');
        expectSides(topBarRect(tester), first, 16, 'first field');
        await closeLayerApp(tester, app);
      });
    }
  }
}

/// Weather in a fixed state; Retry is counted, nothing is fetched.
class _Weather extends WeatherController {
  _Weather(this.initial);
  final WeatherState initial;
  int retries = 0;

  @override
  WeatherState build() {
    super.build();
    return initial;
  }

  @override
  Future<void> retry() async => retries++;
}

class _Lookup extends DictionaryController {
  _Lookup(this.fixed);
  final DictState fixed;

  @override
  DictState build() {
    super.build();
    return fixed;
  }
}
