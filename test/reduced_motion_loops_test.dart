import 'dart:async';
import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/voice/mic_button.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:buddy/services/convert/fx_client.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/weather/photon_geocoder.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart' show GeoCity;
import 'package:buddy/ui/widgets/book_flip_loader.dart';
import 'package:buddy/ui/widgets/thinking_indicator.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// The owner's XC-70.16 A (2026-11-25): with Remove animations (Android) or
/// Reduce Motion (iOS) on, the looping waiting signs stand still: Chat's
/// thinking dots rest in a row at full opacity, Draw's two orbiting dots
/// stand apart, Lookup's book stays open, Convert's flags stop, and the mic
/// button's bars stop bouncing but still rise and fall with the voice. They
/// move again when the setting is turned off. Weather's loading view joined
/// them (owner, 2026-11-27, TOOLS-49 A): its sun stands still.

/// A rate that never comes, so Convert shows its flags.
class _Fx extends FxClient {
  @override
  Future<({double rate, String? asOf, FxSource source})?> rate(
    String from,
    String to, {
    LlmCancelToken? cancel,
  }) => Completer<({double rate, String? asOf, FxSource source})?>().future;
}

/// A city search that never answers, so Weather stays on its loading view.
class _Geocoder extends PhotonGeocoder {
  _Geocoder() : super(Dio());
  @override
  Future<List<GeoCity>> searchCities(
    String city, {
    int count = 8,
    LlmCancelToken? cancel,
  }) => Completer<List<GeoCity>>().future;
}

void main() {
  const settings = {
    'Remove animations': FakeAccessibilityFeatures(disableAnimations: true),
    'Reduce Motion': FakeAccessibilityFeatures(reduceMotion: true),
  };

  void setMotion(WidgetTester tester, FakeAccessibilityFeatures? features) {
    if (features == null) {
      tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
    } else {
      tester.platformDispatcher.accessibilityFeaturesTestValue = features;
    }
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  }

  /// Whether anything on screen is still ticking.
  bool ticking() => SchedulerBinding.instance.transientCallbackCount > 0;

  /// What [read] sees now and 250 ms later.
  Future<(Object, Object)> twice(
    WidgetTester tester,
    Object Function() read,
  ) async {
    await tester.pump();
    final first = read();
    await tester.pump(const Duration(milliseconds: 250));
    return (first, read());
  }

  /// The thinking dots' lifts and opacities.
  List<double> dots(WidgetTester tester) => [
    for (final transform in tester.widgetList<Transform>(
      find.descendant(
        of: find.byType(ThinkingIndicator),
        matching: find.byType(Transform),
      ),
    ))
      transform.transform.getTranslation().y,
    for (final box in tester.widgetList<Container>(
      find.descendant(
        of: find.byType(ThinkingIndicator),
        matching: find.byType(Container),
      ),
    ))
      (box.decoration! as BoxDecoration).color!.a,
  ];

  /// The painter of the [CustomPaint] under [of].
  CustomPainter painter(WidgetTester tester, Type of) => tester
      .widget<CustomPaint>(
        find.descendant(
          of: find.byType(of),
          matching: find.byType(CustomPaint),
        ),
      )
      .painter!;

  /// Weather searching a city that never answers: its loading view, until
  /// [tester]'s tree is unmounted.
  Future<void> weatherSearching(WidgetTester tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        photonGeocoderProvider.overrideWithValue(_Geocoder()),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      await tester.runAsync(db.close);
    });
    await tester.pumpWidget(l10nProviderHost(container, const WeatherScreen()));
    await tester.runAsync(pumpEventQueue);
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'Paris');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    // The field's own one-off animations end.
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Getting weather for Paris…'), findsOneWidget);
  }

  /// The loading view's icon, its opacity and its scale.
  (IconData?, double, double) weatherLoader(WidgetTester tester) {
    final icon = find.descendant(
      of: find.byWidgetPredicate(
        (widget) => widget.runtimeType.toString() == '_WorkingView',
      ),
      matching: find.byType(Icon),
    );
    return (
      tester.widget<Icon>(icon).icon,
      tester
          .widget<Opacity>(
            find.ancestor(of: icon, matching: find.byType(Opacity)).first,
          )
          .opacity,
      tester
          .widget<Transform>(
            find.ancestor(of: icon, matching: find.byType(Transform)).first,
          )
          .transform
          .getMaxScaleOnAxis(),
    );
  }

  /// The loading view's icons and opacities over 2 s, a frame every 16 ms.
  Future<(Set<IconData?>, Set<double>)> weatherFrames(
    WidgetTester tester,
  ) async {
    final icons = <IconData?>{};
    final opacities = <double>{};
    for (var i = 0; i < 125; i++) {
      final (icon, opacity, _) = weatherLoader(tester);
      icons.add(icon);
      opacities.add(opacity);
      await tester.pump(const Duration(milliseconds: 16));
    }
    return (icons, opacities);
  }

  for (final MapEntry(key: name, value: features) in settings.entries) {
    group('with $name', () {
      testWidgets("Weather's loading view shows the sun standing still, at "
          'full strength and size', (tester) async {
        setMotion(tester, features);
        await weatherSearching(tester);
        final (before, after) = await twice(
          tester,
          () => weatherLoader(tester),
        );
        expect(after, before);
        expect(before, (Icons.wb_sunny, 1.0, 1.0));
        // No flicker through the icons (Remove animations ran each fade at
        // 5 %: about 20 changes a second).
        final (icons, opacities) = await weatherFrames(tester);
        expect(icons, {Icons.wb_sunny});
        expect(opacities, {1.0});
        expect(ticking(), isFalse);
      });

      testWidgets('the thinking dots rest in a row at full opacity', (
        tester,
      ) async {
        setMotion(tester, features);
        await tester.pumpWidget(
          l10nHost(const Center(child: ThinkingIndicator())),
        );
        final (before, after) = await twice(tester, () => dots(tester));
        expect(after, before);
        expect(before, [0, 0, 0, 1, 1, 1]);
        expect(ticking(), isFalse);
      });

      testWidgets("Draw's two dots stand apart, still", (tester) async {
        setMotion(tester, features);
        await tester.pumpWidget(
          l10nHost(
            const Center(
              child: SizedBox.square(
                dimension: 200,
                child: GeneratingIndicator(),
              ),
            ),
          ),
        );
        final (before, after) = await twice(
          tester,
          () => painter(tester, GeneratingIndicator),
        );
        expect(
          (after as CustomPainter).shouldRepaint(before as CustomPainter),
          isFalse,
        );
        // Side by side, level with the centre.
        expect(
          find.byType(GeneratingIndicator),
          paints
            ..circle(x: 100 + 200 * 0.075, y: 100)
            ..circle(x: 100 - 200 * 0.075, y: 100),
        );
        expect(ticking(), isFalse);
      });

      testWidgets("Lookup's book stays open, no page turning", (tester) async {
        setMotion(tester, features);
        await tester.pumpWidget(
          l10nHost(const Center(child: BookFlipLoader(caption: 'Looking up'))),
        );
        final (before, after) = await twice(
          tester,
          () => painter(tester, BookFlipLoader),
        );
        expect(
          (after as CustomPainter).shouldRepaint(before as CustomPainter),
          isFalse,
        );
        // The two halves and the spine; a turning page is a path.
        expect(find.byType(BookFlipLoader), isNot(paints..path()));
        expect(ticking(), isFalse);
      });

      testWidgets("the mic button's bars stop bouncing and still follow the "
          'voice', (tester) async {
        setMotion(tester, features);
        final level = ValueNotifier(0.0);
        addTearDown(level.dispose);
        await tester.pumpWidget(
          l10nHost(
            Center(
              child: ValueListenableBuilder<double>(
                valueListenable: level,
                builder: (_, value, _) =>
                    EqualizerIcon(level: value, color: Colors.blue),
              ),
            ),
          ),
        );
        List<double> bars() => [
          for (final bar in tester.widgetList<Container>(
            find.descendant(
              of: find.byType(EqualizerIcon),
              matching: find.byType(Container),
            ),
          ))
            bar.constraints!.maxHeight,
        ];
        final (quiet, stillQuiet) = await twice(tester, bars);
        expect(stillQuiet, quiet);
        expect(ticking(), isFalse);
        level.value = 1;
        await tester.pump();
        final loud = bars();
        for (var i = 0; i < loud.length; i++) {
          expect(loud[i], greaterThan((quiet as List<double>)[i]));
        }
      });

      testWidgets("Convert's flags stand still while a rate loads", (
        tester,
      ) async {
        setMotion(tester, features);
        final db = AppDatabase(NativeDatabase.memory());
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            fxClientProvider.overrideWithValue(_Fx()),
            fxHistoryClientProvider.overrideWithValue(_Fx()),
          ],
        );
        await tester.pumpWidget(
          l10nProviderHost(container, const ConvertScreen()),
        );
        await tester.runAsync(pumpEventQueue);
        await tester.pump();
        final marquee = find.byWidgetPredicate(
          (widget) => widget.runtimeType.toString() == '_FlagsMarquee',
        );
        expect(marquee, findsOneWidget);
        List<double?> flags() => [
          for (final flag in tester.widgetList<Positioned>(
            find.descendant(of: marquee, matching: find.byType(Positioned)),
          ))
            flag.left,
        ];
        final (before, after) = await twice(tester, flags);
        expect(after, before);
        await tester.pumpWidget(const SizedBox());
        container.dispose();
        await tester.runAsync(db.close);
      });
    });
  }

  testWidgets('without either they move, and they stop and start again as '
      'the setting is turned on and off', (tester) async {
    setMotion(tester, null);
    await tester.pumpWidget(
      l10nHost(
        const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ThinkingIndicator(),
              SizedBox.square(dimension: 120, child: GeneratingIndicator()),
              BookFlipLoader(caption: 'Looking up'),
              EqualizerIcon(level: 0.5, color: Colors.blue),
            ],
          ),
        ),
      ),
    );

    /// What each loop draws: the thinking dots, the orbit's two dots, the
    /// book's turning pages and the mic's bars. One loop frozen while
    /// another moves is caught by its own entry.
    Future<void> eachMoves() async {
      List<Object> drawn(
        Type of,
        Symbol call,
        Object Function(List<dynamic>) read,
      ) {
        final calls = <Object>[];
        expect(
          find.byType(of),
          paints..everything((method, arguments) {
            if (method == call) calls.add(read(arguments));
            return true;
          }),
        );
        return calls;
      }

      Map<String, Object> loops() => {
        'thinking dots': dots(tester),
        'orbit': drawn(
          GeneratingIndicator,
          #drawCircle,
          (arguments) => arguments[0] as Offset,
        ),
        'book': drawn(
          BookFlipLoader,
          #drawPath,
          (arguments) => (arguments[0] as Path).getBounds(),
        ),
        'bars': [
          for (final bar in tester.widgetList<Container>(
            find.descendant(
              of: find.byType(EqualizerIcon),
              matching: find.byType(Container),
            ),
          ))
            bar.constraints!.maxHeight,
        ],
      };
      final (before, after) = await twice(tester, loops);
      for (final loop in (before as Map<String, Object>).keys) {
        expect((before[loop]! as List), isNotEmpty, reason: loop);
        expect(
          (after as Map<String, Object>)[loop],
          isNot(before[loop]),
          reason: loop,
        );
      }
      expect(ticking(), isTrue);
    }

    await eachMoves();

    setMotion(tester, settings['Reduce Motion']);
    var (before, after) = await twice(tester, () => dots(tester));
    expect(after, before);
    expect(ticking(), isFalse);

    setMotion(tester, null);
    await eachMoves();

    setMotion(tester, settings['Remove animations']);
    (before, after) = await twice(tester, () => dots(tester));
    expect(after, before);
    expect(ticking(), isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets("without either, Weather's loading view fades through its "
      'icons, and it stands still and moves again as the setting is turned '
      'on and off', (tester) async {
    setMotion(tester, null);
    await weatherSearching(tester);
    Future<void> moves() async {
      final (icons, opacities) = await weatherFrames(tester);
      // 2 s of 0.9 s fades: two or three icons, each fading gently.
      expect(icons.length, inInclusiveRange(2, 3));
      expect(opacities.length, greaterThan(20));
      expect(ticking(), isTrue);
    }

    await moves();
    for (final name in ['Reduce Motion', 'Remove animations']) {
      setMotion(tester, settings[name]);
      final (before, after) = await twice(tester, () => weatherLoader(tester));
      expect(after, before, reason: name);
      expect(before, (Icons.wb_sunny, 1.0, 1.0), reason: name);
      expect(ticking(), isFalse, reason: name);
      setMotion(tester, null);
      await tester.pump();
      await moves();
    }
  });

  testWidgets('a paused mic keeps its bars still, and they bounce again when '
      'capture goes on', (tester) async {
    setMotion(tester, null);
    final paused = ValueNotifier(true);
    addTearDown(paused.dispose);
    await tester.pumpWidget(
      l10nHost(
        Center(
          child: ValueListenableBuilder<bool>(
            valueListenable: paused,
            builder: (_, value, _) =>
                EqualizerIcon(level: 0.5, color: Colors.blue, paused: value),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(ticking(), isFalse);
    paused.value = false;
    await tester.pump();
    expect(ticking(), isTrue);
    paused.value = true;
    await tester.pump();
    expect(ticking(), isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  // XC-71 line 6: MediaQuery carries only Android's Remove animations, so a
  // read of it alone missed iOS's Reduce Motion (the round +'s ways, the
  // OCR and Translate scans, the MCP card's reveal). Everything else asks
  // reducedMotion, which reads both.
  test('only reducedMotion reads MediaQuery\'s disableAnimations', () {
    final readers = [
      for (final file in Directory('lib').listSync(recursive: true))
        if (file is File &&
            file.path.endsWith('.dart') &&
            !file.path.endsWith('reduced_motion.dart') &&
            file.readAsStringSync().contains('disableAnimationsOf'))
          file.path,
    ];
    expect(readers, isEmpty);
  });
}
