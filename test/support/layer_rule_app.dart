import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/painting.dart' show Rect;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'layer_spacing_app.dart' as spacing;

export 'layer_spacing_app.dart'
    show LayerApp, LayerWindow, layerTolerance, layerWindows, settleLayerApp;

/// The layer rule's tests (DESIGN.md §4) that check their gaps by name:
/// layer_spacing_app.dart's app and windows, opened at Chat, with the gaps
/// measured on the first box of a finder and checked as a named table.

/// Prints each screen's measured gaps when run with
/// `--dart-define=LAYER_REPORT=true`, for a before/after table.
const _report = bool.fromEnvironment('LAYER_REPORT');

/// [spacing.setUpLayerApp]: the fonts a phone draws with (Roboto, Noto Sans
/// CJK SC and the Material icons), and a folder for the app's files that is
/// never the user's, removed after the file's tests.
Future<void> setUpLayerFonts() => spacing.setUpLayerApp();

/// The whole app shell in [win], as a returning user sees it, with one
/// provider and two models, after [seed] fills the database; it stays at
/// Chat, where it opens. End with [spacing.LayerApp.dispose].
Future<spacing.LayerApp> pumpLayerApp(
  WidgetTester tester,
  spacing.LayerWindow win, {
  List<Override> overrides = const [],
  Future<void> Function(ProviderContainer container)? seed,
}) => spacing.pumpLayerApp(
  tester,
  win,
  null,
  overrides: overrides,
  seed: seed == null ? null : (container, _) => seed(container),
);

/// The one widget of a private type named [name].
Finder byTypeName(String name) =>
    find.byWidgetPredicate((w) => w.runtimeType.toString() == name);

/// The laid-out rect of the first widget [finder] finds.
Rect rectOf(WidgetTester tester, Finder finder) => tester.getRect(finder.first);

/// Checks each gap in [gaps] against [want] (the same keys), within
/// [spacing.layerTolerance]; names [screen] and every measured gap on
/// failure.
void expectLayerGaps(
  String screen,
  Map<String, double> gaps,
  Map<String, double> want,
) {
  final table = [
    for (final MapEntry(:key, :value) in gaps.entries)
      '$key ${value.toStringAsFixed(1)}',
  ].join(', ');
  if (_report) debugPrint('LAYER $screen: $table');
  printOnFailure('$screen: $table');
  for (final MapEntry(:key, :value) in want.entries) {
    expect(
      gaps[key],
      closeTo(value, spacing.layerTolerance),
      reason: '$screen: $key should be $value px (measured: $table)',
    );
  }
}
