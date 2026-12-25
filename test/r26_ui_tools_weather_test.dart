import 'dart:convert';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:buddy/ui/widgets/control_hit_target.dart';
import 'package:buddy/ui/widgets/primary_action_button.dart';
import 'package:buddy/ui/widgets/search_box.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

final _en = AppLocalizationsEn();

const _london = WeatherReport(
  city: 'London',
  current: CurrentWeather(
    temp: 21,
    humidity: 55,
    condition: WeatherCondition.clearDay,
  ),
);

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

/// Lookup in a fixed state; a lookup is counted, nothing is looked up.
class _Lookup extends DictionaryController {
  _Lookup(this.initial);
  final DictState initial;
  final looked = <String>[];

  @override
  DictState build() {
    super.build();
    return initial;
  }

  @override
  Future<void> lookup(String word, {bool pushHistory = false}) async =>
      looked.add(word);
}

const _recent = [
  GeoCity(lat: 48.8566, lon: 2.3522, name: 'Paris', country: 'France'),
  GeoCity(lat: 35.6762, lon: 139.6503, name: 'Tokyo', country: 'Japan'),
  GeoCity(lat: 52.52, lon: 13.405, name: 'Berlin', country: 'Germany'),
  GeoCity(lat: 41.9028, lon: 12.4964, name: 'Rome', country: 'Italy'),
];

/// Android's status bar and gesture bar.
const _bars = FakeViewPadding(top: 24, bottom: 24);

/// The city page's country cards.
final _countryCards = find.byWidgetPredicate(
  (w) => w.runtimeType.toString() == '_CountryCard',
);

/// TOOLS-35, TOOLS-38.3, TOOLS-38.7, TOOLS-38.11, TOOLS-38.14 and REG-247.17
/// (owner, 2026-11-11, recommended options): Weather's and Lookup's page
/// bodies scroll when they don't fit; the saved-city cards line up with their
/// heading; Edit cities' × mirrors the handle; city pills, country titles and
/// Edit cities' names wrap between words instead of being cut; the refresh
/// error starts on the page's 16 px edge.
///
/// In the real app and shell, with the fonts a phone draws with
/// (support/real_fonts.dart).
void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  setUpAll(() => loadRealFonts(materialIcons: true));

  Future<ProviderContainer> pumpApp(
    WidgetTester tester, {
    required Size size,
    FakeViewPadding insets = _bars,
    double scale = 1,
    List<Override> overrides = const [],
    List<GeoCity> recent = const [],
    List<String> pinned = const [],
    String location = '/tools/weather',
    bool settle = true,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = insets;
    tester.view.viewPadding = insets;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.localesTestValue = [const Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues({});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db), ...overrides],
    );
    addTearDown(container.dispose);
    if (recent.isNotEmpty) {
      await container
          .read(settingsRepoProvider)
          .setString(
            'weather.recentCities',
            jsonEncode([for (final c in recent) c.toJson()]),
          );
    }
    if (pinned.isNotEmpty) {
      await container
          .read(settingsRepoProvider)
          .setString('weather.recentCities.pinned', jsonEncode(pinned));
    }
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    container.read(routerProvider).go(location);
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      // A loading view animates for as long as it shows.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
    return container;
  }

  /// Every layout error so far (an overflow among them), as text.
  List<String> errors(WidgetTester tester) {
    final out = <String>[];
    for (Object? e = tester.takeException(); e != null;) {
      out.add('$e');
      e = tester.takeException();
    }
    return out;
  }

  /// [finder] scrolled into view, on screen and taking taps.
  Future<void> expectReachable(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    final rect = tester.getRect(finder);
    final screen = Offset.zero & tester.view.physicalSize;
    expect(
      screen.contains(rect.center),
      isTrue,
      reason: '$finder at $rect is off the screen',
    );
    expect(finder.hitTestable(), findsOneWidget);
  }

  group('TOOLS-35: a page body too short for its content scrolls', () {
    final weatherError = WeatherState(
      phase: WeatherPhase.error,
      city: 'London',
      error: _en.toolServiceUnreachable,
    );
    final lookupError = DictState(
      phase: DictPhase.error,
      word: 'water',
      error: _en.toolServiceUnreachable,
    );

    testWidgets('Weather error at 568×320: message and Retry reachable', (
      tester,
    ) async {
      final weather = _Weather(weatherError);
      await pumpApp(
        tester,
        size: const Size(568, 320),
        overrides: [weatherControllerProvider.overrideWith(() => weather)],
      );
      expect(errors(tester), isEmpty, reason: 'the body overflowed');
      await expectReachable(tester, find.text(_en.toolServiceUnreachable));
      await expectReachable(tester, find.text(_en.actionRetry));
      await tester.tap(find.text(_en.actionRetry));
      expect(weather.retries, 1);
    });

    testWidgets('Lookup error at 568×320: message and Retry reachable', (
      tester,
    ) async {
      final lookup = _Lookup(lookupError);
      await pumpApp(
        tester,
        size: const Size(568, 320),
        location: '/tools/dictionary',
        overrides: [dictionaryControllerProvider.overrideWith(() => lookup)],
      );
      expect(errors(tester), isEmpty, reason: 'the body overflowed');
      await expectReachable(tester, find.text(_en.actionRetry));
      await tester.tap(find.text(_en.actionRetry));
      expect(lookup.looked, ['water']);
    });

    testWidgets('Lookup and Weather loading at 568×320: no overflow', (
      tester,
    ) async {
      final container = await pumpApp(
        tester,
        size: const Size(568, 320),
        location: '/tools/dictionary',
        settle: false,
        overrides: [
          dictionaryControllerProvider.overrideWith(
            () => _Lookup(
              const DictState(phase: DictPhase.working, word: 'water'),
            ),
          ),
          weatherControllerProvider.overrideWith(
            () => _Weather(
              const WeatherState(phase: WeatherPhase.working, city: 'London'),
            ),
          ),
        ],
      );
      expect(errors(tester), isEmpty, reason: "Lookup's body overflowed");
      final looking = find.text(_en.dictionaryStatusLookingUp('water'));
      await tester.ensureVisible(looking);
      await tester.pump(const Duration(milliseconds: 100));
      expect(looking.hitTestable(), findsOneWidget);

      container.read(routerProvider).go('/tools/weather');
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(errors(tester), isEmpty, reason: "Weather's body overflowed");
      final getting = find.text(_en.weatherLoadingCity('London'));
      await tester.ensureVisible(getting);
      await tester.pump(const Duration(milliseconds: 100));
      expect(getting.hitTestable(), findsOneWidget);
    });

    for (final (name, size, insets, scale) in const [
      (
        '640×360 beside the rail',
        Size(640, 360),
        FakeViewPadding(top: 24),
        1.0,
      ),
      ('320×640 at OS text ×2', Size(320, 640), _bars, 2.0),
    ]) {
      testWidgets('city page with Recently used at $name: cities reachable', (
        tester,
      ) async {
        await pumpApp(
          tester,
          size: size,
          insets: insets,
          scale: scale,
          recent: _recent,
        );
        expect(find.text('Paris'), findsOneWidget);
        expect(errors(tester), isEmpty, reason: 'the city page overflowed');
        await expectReachable(tester, find.text(_en.weatherAddCity));
        await expectReachable(tester, find.text('New York'));
      });
    }

    testWidgets('where it fits, the error stays centred in the body', (
      tester,
    ) async {
      await pumpApp(
        tester,
        size: const Size(390, 844),
        overrides: [
          weatherControllerProvider.overrideWith(() => _Weather(weatherError)),
        ],
      );
      final field = tester.getRect(find.byType(TextField).first);
      final message = tester.getRect(find.text(_en.toolServiceUnreachable));
      final page = tester.getRect(
        find
            .descendant(
              of: find.byType(WeatherScreen),
              matching: find.byType(Scaffold),
            )
            .first,
      );
      final panel = tester.getRect(
        find
            .ancestor(
              of: find.text(_en.toolServiceUnreachable),
              matching: find.byType(Column),
            )
            .first,
      );
      // The panel's centre is the body's: under the field's bar, above the
      // page's foot. The bar ends with the field (the layer rule: what comes
      // under it keeps its own 16 px).
      final bodyTop = field.bottom;
      expect(panel.center.dy, closeTo((bodyTop + page.bottom) / 2, 1.0));
      expect(message.center.dx, closeTo(page.center.dx, 1.0));
    });
  });

  group('TOOLS-38.3: the city cards line up with their heading', () {
    Finder firstCard() =>
        find.ancestor(of: find.text('United States'), matching: _countryCards);

    testWidgets('on a phone both edges match the heading row', (tester) async {
      await pumpApp(tester, size: const Size(390, 844));
      final heading = tester.getRect(find.text(_en.weatherCities));
      final add = tester.getRect(
        find.ancestor(
          of: find.text(_en.weatherAddCity),
          matching: find.byType(TextButton),
        ),
      );
      final card = tester.getRect(firstCard());
      expect(card.left, closeTo(heading.left, 0.01));
      expect(card.right, closeTo(add.right, 0.01));
      expect(card.left, 16);
    });

    // UNC-223 B (owner, 2026-11-12): the desktop's 24 px gutter is gone; the
    // page is one scroll view, so its scrollbar is drawn at the window's
    // edge, in the page's margin.
    testWidgets('on a desktop both edges match the heading row too', (
      tester,
    ) async {
      await pumpApp(tester, size: const Size(1024, 768));
      final heading = tester.getRect(find.text(_en.weatherCities));
      final add = tester.getRect(
        find.ancestor(
          of: find.text(_en.weatherAddCity),
          matching: find.byType(TextButton),
        ),
      );
      final card = tester.getRect(firstCard());
      final rowEnd = [
        for (final c in _countryCards.evaluate())
          if ((tester.getRect(find.byWidget(c.widget)).top - card.top).abs() <
              1)
            tester.getRect(find.byWidget(c.widget)).right,
      ].reduce((a, b) => a > b ? a : b);
      expect(card.left, closeTo(heading.left, 0.01));
      expect(rowEnd, closeTo(add.right, 0.01));
      expect(rowEnd, closeTo(1024 - 16, 0.01));
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  });

  /// The paragraph [finder] draws, its text not cut: no ellipsis, no word
  /// split across lines, and every line inside [box].
  void expectWhole(WidgetTester tester, Finder finder, Rect box) {
    final paragraph = tester.renderObject<RenderParagraph>(finder);
    final text = paragraph.text.toPlainText();
    expect(paragraph.didExceedMaxLines, isFalse, reason: '"$text" is cut');
    for (final word in RegExp(r'\S+').allMatches(text)) {
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: word.start, extentOffset: word.end),
      );
      final tops = {for (final b in boxes) b.top.round()};
      expect(tops, hasLength(1), reason: '"${word[0]}" is split in "$text"');
    }
    final rect = tester.getRect(finder);
    expect(
      rect.top >= box.top - 0.5 && rect.bottom <= box.bottom + 0.5,
      isTrue,
      reason: '"$text" at $rect runs out of $box',
    );
  }

  group('TOOLS-38.11: city pills and country titles wrap, never cut', () {
    for (final (name, size, scale) in const [
      ('390×844 at OS text ×2', Size(390, 844), 2.0),
      ('320×640 at OS text ×1.3', Size(320, 640), 1.3),
    ]) {
      testWidgets('at $name', (tester) async {
        await pumpApp(tester, size: size, scale: scale);
        final cards = _countryCards;
        expect(cards, findsWidgets);
        var checked = 0;
        for (final card in cards.evaluate().toList()) {
          final cardFinder = find.byWidget(card.widget);
          final cardRect = tester.getRect(cardFinder);
          final texts = find.descendant(
            of: cardFinder,
            matching: find.byType(RichText),
          );
          for (final t in texts.evaluate()) {
            final finder = find.byWidget(t.widget);
            final paragraph = tester.renderObject<RenderParagraph>(finder);
            if (paragraph.text.toPlainText().trim().isEmpty) continue;
            // Icons are drawn as text too.
            if (paragraph.text.style?.fontFamily == 'MaterialIcons') continue;
            final pill = find.ancestor(
              of: finder,
              matching: find.descendant(
                of: cardFinder,
                matching: find.byType(InkWell),
              ),
            );
            expectWhole(
              tester,
              finder,
              pill.evaluate().isEmpty ? cardRect : tester.getRect(pill.first),
            );
            checked++;
          }
        }
        expect(checked, greaterThan(5));
        expect(errors(tester), isEmpty);
      });
    }
  });

  /// Opens Edit cities for United States.
  Future<void> openEdit(WidgetTester tester) async {
    final us = find.ancestor(
      of: find.text('United States'),
      matching: _countryCards,
    );
    await tester.tap(
      find.descendant(
        of: us,
        matching: findTooltip(_en.weatherEditCitiesIn('United States')),
      ),
    );
    await tester.pumpAndSettle();
  }

  // A city's row in the shared pill editor (owner, 2026-11-20).
  final editPills = find.byWidgetPredicate(
    (w) => w.runtimeType.toString() == '_PillRow',
  );

  testWidgets("Edit cities' rows are the shared editor's: the handle at the "
      'start, then the name, Pin and ×, clear of the name (TOOLS-38.7 '
      'superseded, owner, 2026-11-20)', (tester) async {
    await pumpApp(tester, size: const Size(390, 844));
    await openEdit(tester);
    final pill = find.ancestor(
      of: find.text('San Francisco').last,
      matching: editPills,
    );
    final pillRect = tester.getRect(pill);
    final handle = tester.getRect(
      find.descendant(of: pill, matching: find.byIcon(Icons.drag_indicator)),
    );
    final name = tester.getRect(
      find.descendant(of: pill, matching: find.text('San Francisco')),
    );
    final pin = tester.getRect(
      find.descendant(of: pill, matching: findTooltip('Pin San Francisco')),
    );
    final close = tester.getRect(
      find.descendant(of: pill, matching: findTooltip('Remove San Francisco')),
    );
    expect(handle.center.dx - pillRect.left, closeTo(20, 0.5));
    expect(name.left, greaterThanOrEqualTo(handle.right));
    expect(pin.left, greaterThanOrEqualTo(name.right));
    expect(close.left, greaterThanOrEqualTo(pin.right - 0.01));
    // The × centred in the row's last 48 px, as the sheet's other rows.
    expect(pillRect.right - close.center.dx, closeTo(24, 0.5));
  });

  group('TOOLS-38.14: Edit cities never cuts a name', () {
    for (final (name, size, scale) in const [
      ('320×640', Size(320, 640), 1.0),
      ('390×844 at OS text ×2', Size(390, 844), 2.0),
      ('a 1280×800 window', Size(1280, 800), 1.0),
    ]) {
      testWidgets('at $name', (tester) async {
        await pumpApp(tester, size: size, scale: scale);
        await openEdit(tester);
        expect(editPills, findsNWidgets(3));
        for (final pill in editPills.evaluate().toList()) {
          final pillFinder = find.byWidget(pill.widget);
          final text = find.descendant(
            of: pillFinder,
            matching: find.byWidgetPredicate(
              (w) =>
                  w is RichText && w.text.style?.fontFamily != 'MaterialIcons',
            ),
          );
          expectWhole(tester, text.first, tester.getRect(pillFinder));
        }
        final heights = {
          for (final pill in editPills.evaluate())
            tester.getSize(find.byWidget(pill.widget)).height,
        };
        expect(heights, hasLength(1), reason: 'pills share the row height');
        expect(errors(tester), isEmpty);
      });
    }
  });

  testWidgets('REG-247.17: the refresh error starts on the 16 px edge', (
    tester,
  ) async {
    const message = 'Couldn\'t load weather for "London, United Kingdom".';
    await pumpApp(
      tester,
      size: const Size(390, 844),
      overrides: [
        weatherControllerProvider.overrideWith(
          () => _Weather(
            const WeatherState(
              phase: WeatherPhase.done,
              city: 'London',
              report: _london,
              error: message,
            ),
          ),
        ),
      ],
    );
    final field = tester.getRect(find.byType(TextField).first);
    final text = tester.getRect(find.text(message));
    final retry = tester.getRect(find.text(_en.actionRetry));
    expect(field.left, 16);
    expect(text.left, 16);
    expect(retry.right, lessThanOrEqualTo(390 - 8));
    expect(retry.left, greaterThan(text.right));
  });

  group('A Recently used chip is a plain pill as wide as its name, wrapping '
      'only past the card (UNC-224 D, XC-45.12); its pin and × moved into '
      'Edit recently used (owner, 2026-11-20)', () {
    const places = [
      GeoCity(lat: 52.52, lon: 13.405, name: 'Berlin', country: 'Germany'),
      GeoCity(
        lat: 19.4326,
        lon: -99.1332,
        name: 'Ciudad de México',
        country: 'Mexico',
      ),
      GeoCity(lat: 35.6762, lon: 139.6503, name: 'Tokyo', country: 'Japan'),
      GeoCity(
        lat: 19.3008,
        lon: -70.2528,
        name: 'San Francisco de Macorís',
        country: 'Dominican Republic',
      ),
    ];
    final chips = find.byWidgetPredicate(
      (w) => w.runtimeType.toString() == '_RecentChip',
    );

    Finder inChip(Finder chip, Finder matching) =>
        find.descendant(of: chip, matching: matching);

    /// The chip's painted outline.
    Rect outlineOf(WidgetTester tester, Finder chip) => tester.getRect(
      inChip(
        chip,
        find.byWidgetPredicate(
          (w) => w is Material && w.shape is RoundedRectangleBorder,
        ),
      ),
    );

    /// The lines the paragraph [text] draws on.
    int linesOf(WidgetTester tester, Finder text) {
      final paragraph = tester.renderObject<RenderParagraph>(text);
      return {
        for (final box in paragraph.getBoxesForSelection(
          TextSelection(
            baseOffset: 0,
            extentOffset: paragraph.text.toPlainText().length,
          ),
        ))
          box.top.round(),
      }.length;
    }

    for (final (name, size, oneLine, platform) in const [
      ('320×640', Size(320, 640), false, TargetPlatform.android),
      ('390×844', Size(390, 844), true, TargetPlatform.android),
      ('a 1280×800 window', Size(1280, 800), true, TargetPlatform.linux),
    ]) {
      testWidgets('at $name: every name whole, 16 px inside its outline; no '
          'buttons in a chip; 48 px targets that overlap only between rows', (
        tester,
      ) async {
        await pumpApp(
          tester,
          size: size,
          insets: platform == TargetPlatform.linux
              ? FakeViewPadding.zero
              : _bars,
          recent: places,
        );
        expect(chips, findsNWidgets(places.length));
        final card = tester.getRect(
          find
              .ancestor(
                of: find.text(_en.weatherRecentlyUsed),
                matching: find.byType(Container),
              )
              .first,
        );
        final heading = tester.getRect(find.byIcon(Icons.history));
        final targets = <Rect>[];
        final outlines = <Rect>[];
        for (final place in places) {
          final chip = find.ancestor(
            of: find.text(place.name),
            matching: chips,
          );
          final outline = outlineOf(tester, chip);
          outlines.add(outline);
          final text = inChip(chip, find.text(place.name));
          expectWhole(tester, text, outline);
          if (oneLine) {
            expect(linesOf(tester, text), 1, reason: '"${place.name}" wraps');
          }
          // Within the card's 16 px padding.
          expect(outline.left, greaterThanOrEqualTo(card.left + 16 - 0.01));
          expect(outline.right, lessThanOrEqualTo(card.right - 16 + 0.01));
          // As wide as its name and 16 px either side, nothing more.
          final label = tester.getRect(text);
          expect(label.left - outline.left, moreOrLessEquals(16, epsilon: 0.5));
          expect(
            outline.right - label.right,
            moreOrLessEquals(16, epsilon: 0.5),
          );
          expect(inChip(chip, find.byType(IconButton)), findsNothing);
          final target = tester.getRect(
            inChip(chip, find.byType(ControlHitTarget)),
          );
          // 48 px, to the rounding of a card placed on a fractional pixel.
          expect(target.height, greaterThanOrEqualTo(48 - 1e-9));
          targets.add(target);
        }
        // The first chip's outline starts where the heading does.
        expect(outlines.first.left, moreOrLessEquals(heading.left));
        // Wrapped rows stand 8 px apart on their outlines, so their 48 px
        // targets overlap, in the gap between the pills only, and each pill
        // keeps at least 42 px of its own (owner, 2026-11-24, ROWS-1 B).
        bool disjoint(Rect a, Rect b) {
          final both = a.intersect(b);
          return both.width <= 0.01 || both.height <= 0.01;
        }

        for (var i = 0; i < outlines.length; i++) {
          for (var j = i + 1; j < outlines.length; j++) {
            expect(
              disjoint(outlines[i], outlines[j]),
              isTrue,
              reason: '${outlines[i]} overlaps ${outlines[j]}',
            );
            final overlap = targets[i].intersect(targets[j]);
            if (overlap.width <= 0.01 || overlap.height <= 0.01) continue;
            expect(overlap.height, lessThanOrEqualTo(6 + 0.01));
            for (final outline in outlines) {
              expect(
                disjoint(overlap, outline),
                isTrue,
                reason: 'targets overlap on the pill at $outline',
              );
            }
          }
        }
        if (platform == TargetPlatform.linux) {
          expect(
            {for (final o in outlines) o.center.dy.round()},
            hasLength(1),
            reason: 'one row on a computer',
          );
        }
        expect(errors(tester), isEmpty);
      }, variant: TargetPlatformVariant.only(platform));
    }

    testWidgets('a name wider than the card wraps between words', (
      tester,
    ) async {
      const long = GeoCity(
        lat: 0,
        lon: 0,
        name: 'Santa Cruz de la Sierra del Valle Grande',
        country: 'Bolivia',
      );
      await pumpApp(tester, size: const Size(320, 640), recent: [long]);
      final chip = find.ancestor(of: find.text(long.name), matching: chips);
      final outline = outlineOf(tester, chip);
      expectWhole(tester, find.text(long.name), outline);
      expect(linesOf(tester, find.text(long.name)), greaterThan(1));
      // As wide as the card allows: 320 less the page's and card's margins.
      expect(outline.width, lessThanOrEqualTo(320 - 16 * 2 - 16 * 2 + 0.01));
      expect(errors(tester), isEmpty);
    });
  });

  testWidgets("TOOLS-39.1 A (owner, 2026-11-12): Lookup's search row is "
      "Weather's: outlined, the app's 36 px search box (owner, 2026-12-01, "
      'BD-SEARCH-HEIGHT C; it was 53), a 20 px glyph', (tester) async {
    (Rect, Rect, InputDecoration, Icon) searchRow() {
      final field = find.byType(TextField).first;
      // As drawn: the field's decoration with the theme's defaults applied.
      final decoration = tester
          .widget<InputDecorator>(
            find.descendant(of: field, matching: find.byType(InputDecorator)),
          )
          .decoration;
      final button = find.byType(PrimaryActionButton).first;
      return (
        tester.getRect(field),
        tester.getRect(button),
        decoration,
        decoration.prefixIcon! as Icon,
      );
    }

    final container = await pumpApp(tester, size: const Size(390, 844));
    final (weatherField, weatherButton, _, weatherGlyph) = searchRow();
    container.read(routerProvider).go('/tools/dictionary');
    await tester.pumpAndSettle();
    expect(find.byType(WeatherScreen), findsNothing);
    final (field, button, decoration, glyph) = searchRow();
    expect(
      weatherField.height,
      moreOrLessEquals(SearchBox.height, epsilon: 0.5),
    );
    expect(field.height, moreOrLessEquals(weatherField.height));
    expect(button.height, moreOrLessEquals(weatherButton.height));
    expect(decoration.filled, isNot(isTrue));
    expect(decoration.border, isA<OutlineInputBorder>());
    expect(decoration.border!.borderSide, isNot(BorderSide.none));
    expect(
      tester.widget<TextField>(find.byType(TextField).first).decoration!.border,
      isNull,
      reason: 'the theme owns the outline (DESIGN.md)',
    );
    expect(glyph.size, weatherGlyph.size);
    expect(glyph.size, 20);
  });

  test('debug overrides are clear', () {
    expect(debugDefaultTargetPlatformOverride, isNull);
  });
}
