// The 48 px touch targets of the buttons drawn smaller beside or in a search
// box now that every box is 36 px (owner, 2026-12-01, BD-SEARCH-HEIGHT C:
// "36 px for every box", Lookup's Look up and Weather's Get weather shrinking
// to 36 px circles): those two, the find bar's steps (32 px, as the theme
// draws an icon button) and Browse's Show all in the box (a pill the box's
// height).
// Each target, centred on what is drawn, reaches past the box into the
// layer gaps around it (DESIGN.md §2: "A minimum 48 px hit/semantic target
// is not a 48 px painted control"), so the box and its row stand by their
// outlines; it is read as one node that size, takes a tap anywhere in it,
// and covers no other target: over Weather's line above a kept report Get
// weather's reaches 4 px down and Retry's the rest of the 8 px gap, and a
// find bar under the Workshop's tabs or a code panel's header reaches up no
// further than the room their own targets leave.
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/features/weather/weather_location.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:buddy/ui/widgets/control_hit_target.dart';
import 'package:buddy/ui/widgets/primary_action_button.dart';
import 'package:buddy/ui/widgets/reaching_target.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/layer_rule_app.dart';
import 'support/search_boxes.dart';
import 'support/semantics_stops.dart';
import 'support/tooltip_finder.dart';

const _phone = LayerWindow(
  '390x844',
  Size(390, 844),
  TargetPlatform.android,
  24,
  16,
);
const _laptop = LayerWindow(
  '1280x800',
  Size(1280, 800),
  TargetPlatform.linux,
  0,
  0,
);

class _Lookup extends DictionaryController {
  int lookups = 0;

  @override
  Future<void> lookupTyped(String word) async => lookups++;
}

class _Weather extends WeatherController {
  _Weather([this.initial]);
  final WeatherState? initial;
  int fetches = 0;

  @override
  WeatherState build() {
    final state = super.build();
    return initial ?? state;
  }

  @override
  Future<void> fetch(String city, {CityChip? chip}) async => fetches++;
}

/// [node]'s rect in the window.
Rect _inWindow(SemanticsNode node) {
  var rect = node.rect;
  for (SemanticsNode? n = node; n != null; n = n.parent) {
    final transform = n.transform;
    if (transform != null) rect = MatrixUtils.transformRect(transform, rect);
  }
  return rect;
}

/// The [ReachingTarget] round [drawn].
Finder _reaching(Finder drawn) =>
    find.ancestor(of: drawn, matching: find.byType(ReachingTarget)).first;

/// The target round [drawn] in the window, its box, and [drawn] itself.
({Rect target, Rect box, Rect drawn}) _target(
  WidgetTester tester,
  Finder drawn,
) {
  final finder = _reaching(drawn);
  final render = tester.renderObject<RenderReachingTarget>(finder);
  final box = tester.getRect(finder);
  return (
    target: render.reach.inflateRect(box),
    box: box,
    drawn: tester.getRect(drawn),
  );
}

/// Checks the target round [drawn]: [size] (48 px unless capped), centred
/// on it where it isn't capped, read as one node that size, and clear of
/// every other target on screen; then taps it at its four edges, 1 px in,
/// each outside what is drawn, and in its middle, and expects each tap to
/// add one to [presses]; a tap just past its top adds none. Without
/// [presses] (a control that can't be pressed there), each of those taps is
/// expected to reach [drawn], by its hit test, and the one past it not.
Future<void> _check(
  WidgetTester tester,
  String what,
  Finder drawn, {
  int Function()? presses,
  Size size = const Size(48, 48),
  bool centred = true,
}) async {
  final (:target, :box, drawn: shape) = _target(tester, drawn);
  expect(shape.height, lessThan(48), reason: '$what: drawn under 48 px');
  expect(box.height, lessThan(48), reason: '$what: laid out as drawn');
  expect(target.width, greaterThanOrEqualTo(size.width - 0.5), reason: what);
  expect(target.height, closeTo(size.height, 0.5), reason: '$what: $target');
  if (centred) {
    expect(target.center.dy, closeTo(shape.center.dy, 0.5), reason: what);
  }
  final node = tester.getSemantics(_reaching(drawn));
  final read = _inWindow(node);
  expect(read.height, closeTo(size.height, 0.5), reason: '$what: read');
  expect(read.width, greaterThanOrEqualTo(size.width - 0.5), reason: what);
  // No other target under it: every other node a tap reaches, but for one
  // round the control (the box Show all sits in) and a layer over the page.
  final window = tester.view.physicalSize / tester.view.devicePixelRatio;
  final others =
      [
        for (final other in semanticsStops(tester))
          if (other != node &&
              other.getSemanticsData().hasAction(SemanticsAction.tap))
            _inWindow(other),
      ].where(
        (r) =>
            !r.contains(shape.center) &&
            r.width * r.height < 0.5 * window.width * window.height,
      );
  for (final other in others) {
    final overlap = other.intersect(target);
    expect(
      overlap.width <= 0.01 || overlap.height <= 0.01,
      isTrue,
      reason: '$what: its target $target covers another, $other',
    );
  }
  for (final at in [
    Offset(shape.center.dx, target.top + 1),
    Offset(shape.center.dx, target.bottom - 1),
    // At its sides, where it reaches past a control narrower than 48 px.
    if (target.left < shape.left - 1) ...[
      Offset(target.left + 1, shape.center.dy),
      Offset(target.right - 1, shape.center.dy),
    ],
    shape.center,
  ]) {
    if (at != shape.center) {
      expect(shape.contains(at), isFalse, reason: '$what: $at is drawn');
    }
    if (presses == null) {
      expect(_reaches(tester, at, drawn), isTrue, reason: '$what: $at');
      continue;
    }
    final before = presses();
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 500));
    expect(presses() - before, 1, reason: '$what: a tap at $at in $target');
  }
  final above = Offset(shape.center.dx, target.top - 1);
  if (presses == null) {
    expect(_reaches(tester, above, drawn), isFalse, reason: '$what: above');
    return;
  }
  final before = presses();
  await tester.tapAt(above);
  await tester.pump(const Duration(milliseconds: 500));
  expect(presses() - before, 0, reason: '$what: a tap above it');
}

/// Whether a tap at [at] reaches [drawn].
bool _reaches(WidgetTester tester, Offset at, Finder drawn) {
  final target = tester.renderObject(drawn);
  return tester.hitTestOnBinding(at).path.any((e) => e.target == target);
}

/// Counts the changes of the text [text] reads, each time it is asked.
int Function() _changesOf(WidgetTester tester, String Function() text) {
  var last = text();
  var changes = 0;
  return () {
    final now = text();
    if (now != last) {
      changes++;
      last = now;
    }
    return changes;
  };
}

/// Weather's city field.
final _cityField = find.descendant(
  of: find.byType(WeatherScreen),
  matching: find.byType(TextField),
);

/// The drawn circle of the go button: its Material.
final _circle = find.descendant(
  of: find.byType(PrimaryActionButton),
  matching: find.byType(Material),
);

void main() {
  setUpAll(setUpLayerFonts);

  for (final win in [_phone, _laptop]) {
    testWidgets('Look up: a 36 px circle, its 48 px target reaching into '
        'the gaps (${win.name})', (tester) async {
      final lookup = _Lookup();
      final app = await pumpLayerApp(
        tester,
        win,
        overrides: [
          ...searchBoxOverrides(),
          dictionaryControllerProvider.overrideWith(() => lookup),
        ],
        seed: searchBoxSeed(),
      );
      await app.go(tester, '/tools/dictionary');
      await tester.enterText(
        find.descendant(
          of: find.byType(DictionaryScreen),
          matching: find.byType(TextField),
        ),
        'water',
      );
      await tester.pump();
      expect(tester.getSize(_circle).height, 36);
      // The clear × in the box, 24 px: its 48 px target reaches past the box
      // too, short of Look up's.
      final clear = findTooltip('Clear');
      expect(tester.getSize(clear).height, 24);
      final x = _target(tester, clear).target;
      expect(x.size, const Size(48, 48));
      expect(x.right, lessThanOrEqualTo(_target(tester, _circle).target.left));
      await _check(tester, 'Look up', _circle, presses: () => lookup.lookups);
      await app.dispose(tester);
    });
  }

  testWidgets('Get weather: a 36 px circle, its 48 px target reaching into '
      'the gaps', (tester) async {
    final weather = _Weather();
    final app = await pumpLayerApp(
      tester,
      _phone,
      overrides: [
        ...searchBoxOverrides(),
        weatherControllerProvider.overrideWith(() => weather),
      ],
      seed: searchBoxSeed(),
    );
    await app.go(tester, '/tools/weather');
    await tester.enterText(_cityField, 'Paris');
    await tester.pump();
    expect(tester.getSize(_circle).height, 36);
    await _check(
      tester,
      'Get weather',
      _circle,
      presses: () => weather.fetches,
    );
    await app.dispose(tester);
  });

  testWidgets("Get weather over a kept report's line: its target reaches 4 "
      "px down, Retry's the rest of the gap", (tester) async {
    final weather = _Weather(
      const WeatherState(
        phase: WeatherPhase.done,
        city: 'London',
        report: WeatherReport(
          city: 'London',
          current: CurrentWeather(temp: 20),
        ),
        error: "Couldn't load weather for London.",
      ),
    );
    final app = await pumpLayerApp(
      tester,
      _phone,
      overrides: [
        ...searchBoxOverrides(),
        weatherControllerProvider.overrideWith(() => weather),
      ],
      // The field shows the last city, with its clear ×.
      seed: (c) async {
        await searchBoxSeed()(c);
        await c
            .read(settingsRepoProvider)
            .setString('weather.lastCity', 'London');
      },
    );
    await app.go(tester, '/tools/weather');
    // Typing over a kept report would clear it: the city shown is the last
    // one, and the taps are checked by where they land.
    final retry = tester.getRect(
      find.ancestor(
        of: find.widgetWithText(TextButton, 'Retry'),
        matching: find.byType(ControlHitTarget),
      ),
    );
    final (:target, box: _, drawn: _) = _target(tester, _circle);
    expect(target.bottom, lessThanOrEqualTo(retry.top + 0.01));
    // The clear × in the box stops there too: 48 × 46.
    final clear = _target(tester, findTooltip('Clear')).target;
    expect(clear.bottom, closeTo(target.bottom, 0.01));
    expect(clear.size, const Size(48, 46));
    await _check(
      tester,
      'Get weather over the line',
      _circle,
      size: const Size(48, 46),
      centred: false,
    );
    // Retry's own target, from where Get weather's ends, takes its taps.
    expect(
      _reaches(
        tester,
        Offset(retry.center.dx, retry.top + 1),
        find.widgetWithText(TextButton, 'Retry'),
      ),
      isTrue,
    );
    await app.dispose(tester);
  });

  /// The find bar's steps, with [query] typed: two matches or more, so each
  /// step moves the count ("1/2", "2/2").
  Future<void> checkSteps(
    WidgetTester tester,
    String what, {
    String query = 'the',
    Size size = const Size(48, 48),
    bool centred = true,
  }) async {
    final bar = find.byType(FindBar);
    await tester.enterText(
      find.descendant(of: bar, matching: find.byType(TextField)),
      query,
    );
    await tester.pump(const Duration(milliseconds: 500));
    String count() => tester
        .widgetList<Text>(find.descendant(of: bar, matching: find.byType(Text)))
        .map((t) => t.data ?? '')
        .firstWhere((t) => t.contains('/'), orElse: () => '');
    expect(count(), matches(RegExp(r'^\d+/([2-9]|\d\d)$')), reason: what);
    final steps = _changesOf(tester, count);
    for (final i in [0, 1]) {
      final button = find
          .descendant(of: bar, matching: find.byType(IconButton))
          .at(i);
      expect(tester.getSize(button).height, 32, reason: what);
      await _check(
        tester,
        '$what step $i',
        button,
        presses: steps,
        size: size,
        centred: centred,
      );
    }
  }

  for (final win in [_phone, _laptop]) {
    testWidgets("the Chat find bar's steps: 32 px, their 48 px targets "
        'reaching into the gaps (${win.name})', (tester) async {
      final app = await pumpLayerApp(
        tester,
        win,
        overrides: searchBoxOverrides(),
        seed: searchBoxSeed(),
      );
      final box = searchBoxes.firstWhere((b) => b.name == 'Chat find bar');
      await app.go(tester, box.route);
      await box.open(tester, app);
      await checkSteps(tester, 'Chat');
      await app.dispose(tester);
    });
  }

  testWidgets("the Workshop find bar under its tabs: the steps' targets "
      "reach up only to the tabs' own", (tester) async {
    final app = await pumpLayerApp(
      tester,
      _phone,
      overrides: searchBoxOverrides(),
      seed: searchBoxSeed(),
    );
    final box = searchBoxes.firstWhere((b) => b.name == 'Workshop find bar');
    await app.go(tester, box.route);
    await box.open(tester, app);
    final tabs = tester.getRect(find.byType(SegmentedButton<bool>));
    final (:target, box: _, drawn: _) = _target(
      tester,
      find
          .descendant(
            of: find.byType(FindBar),
            matching: find.byType(IconButton),
          )
          .first,
    );
    expect(target.top, greaterThanOrEqualTo(tabs.bottom - 0.01));
    await checkSteps(
      tester,
      'Workshop',
      size: Size(48, target.height),
      centred: false,
    );
    await app.dispose(tester);
  });

  testWidgets("a code panel's find bar: the steps' targets reach up only "
      "to the header's touch row", (tester) async {
    final app = await pumpLayerApp(
      tester,
      _phone,
      overrides: searchBoxOverrides(),
      seed: searchBoxSeed(),
    );
    final box = searchBoxes.firstWhere((b) => b.name == 'Code panel find bar');
    await app.go(tester, box.route);
    final field = await box.open(tester, app);
    final drawn = searchBoxRect(tester, field);
    final header = tester.getRect(
      find
          .descendant(
            of: find.byType(AppPickerHeader),
            matching: find.byType(Row),
          )
          .first,
    );
    for (final i in [0, 1]) {
      final (:target, box: _, drawn: _) = _target(
        tester,
        find
            .descendant(
              of: find.byType(FindBar),
              matching: find.byType(IconButton),
            )
            .at(i),
      );
      // 4 px up, to the header's touch row.
      expect(target.top, closeTo(drawn.top - 4, 0.5));
      expect(target.top, greaterThanOrEqualTo(header.bottom - 0.01));
      expect(target.height, closeTo(46, 0.5));
    }
    await checkSteps(
      tester,
      'Code panel',
      query: 'line',
      size: const Size(48, 46),
      centred: false,
    );
    await app.dispose(tester);
  });

  testWidgets("Browse's Show all in the box: a 36 px pill, its 48 px target "
      'reaching into the gaps', (tester) async {
    final app = await pumpLayerApp(
      tester,
      _phone,
      overrides: searchBoxOverrides(),
      seed: searchBoxSeed(),
    );
    final box = searchBoxes.firstWhere(
      (b) => b.name == 'Browse models (Show all)',
    );
    await app.go(tester, box.route);
    final field = await box.open(tester, app);
    final showAll = find.descendant(
      of: find.byType(ReachingTarget),
      matching: find.byType(TextButton),
    );
    // As tall as its label and Material padding, the box's 36 px.
    expect(tester.getSize(showAll).height, 36);
    expect(searchBoxRect(tester, field).height, 36);
    String label() => tester
        .widget<Text>(find.descendant(of: showAll, matching: find.byType(Text)))
        .data!;
    final labels = {label()};
    final toggles = _changesOf(
      tester,
      () => labels.add(label()) ? label() : label(),
    );
    await _check(tester, 'Show all', showAll, presses: toggles);
    expect(labels, hasLength(2), reason: 'Show all and Speech only');
    await app.dispose(tester);
  });
}
