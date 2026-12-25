import 'dart:async';
import 'dart:io';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/settings/ui_font_provider.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../r2_d_call_support.dart' show TestSpeech;
import 'backup_ui_fixture.dart' show BackupTestPaths;
import 'real_fonts.dart';
import 'returning_user_db.dart';

/// The layer rule's tests (DESIGN.md §4): the whole app at a window's size,
/// drawn with real fonts, a screen opened by its route, so the gaps between
/// the top bar, the rows under it and the first item are the ones a user
/// sees.

/// The half pixel the rule's measures may be off by.
const layerTolerance = 0.5;

/// A window the rule is checked at.
class LayerWindow {
  const LayerWindow(this.name, this.size, this.platform, this.top, this.bottom);
  final String name;
  final Size size;
  final TargetPlatform platform;

  /// The system bars' heights, as view padding.
  final double top;
  final double bottom;

  bool get phone => platform == TargetPlatform.android;
}

/// A desktop's full-screen window, a laptop's, and a phone's with its status
/// and gesture bars.
const layerWindows = [
  LayerWindow('1920x1080', Size(1920, 1080), TargetPlatform.linux, 0, 0),
  LayerWindow('1280x800', Size(1280, 800), TargetPlatform.linux, 0, 0),
  LayerWindow('390x844', Size(390, 844), TargetPlatform.android, 24, 16),
];

/// Loads Roboto, the Chinese font and the icons, and points the app's files
/// at a folder of the test's own; call it from `setUpAll`.
Future<void> setUpLayerApp() async {
  final dir = Directory.systemTemp.createTempSync('layer_spacing');
  addTearDown(() => dir.deleteSync(recursive: true));
  PathProviderPlatform.instance = BackupTestPaths(dir.path);
  await loadRealFonts(materialIcons: true);
}

/// The app running in a test.
class LayerApp {
  LayerApp(this.container, this.db);
  final ProviderContainer container;
  final AppDatabase db;

  /// Opens [route] and lets it settle.
  Future<void> go(WidgetTester tester, String route) async {
    container.read(routerProvider).go(route);
    await settleLayerApp(tester);
  }

  /// [closeLayerApp].
  Future<void> dispose(WidgetTester tester) => closeLayerApp(tester, this);
}

/// Pumps the whole app in [win] with a provider whose two models can see,
/// use tools and draw (none when [withProvider] is false), [seed] run on its
/// database first, and goes to [route] (null: stays at Chat, where it
/// opens). The window's own size is below the app's minimum, so a test of
/// one passes [minimumSizeGate] false. End with [closeLayerApp].
Future<LayerApp> pumpLayerApp(
  WidgetTester tester,
  LayerWindow win,
  String? route, {
  List<Override> overrides = const [],
  Future<void> Function(ProviderContainer c, AppDatabase db)? seed,
  bool withProvider = true,
  bool minimumSizeGate = true,
}) async {
  debugDefaultTargetPlatformOverride = win.platform;
  if (!minimumSizeGate) {
    debugMinimumSizeGateEnabled = false;
    addTearDown(() => debugMinimumSizeGateEnabled = true);
  }
  tester.view.physicalSize = win.size;
  tester.view.devicePixelRatio = 1;
  final pad = FakeViewPadding(top: win.top, bottom: win.bottom);
  tester.view.padding = pad;
  tester.view.viewPadding = pad;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.localesTestValue = [const Locale('en')];
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  FlutterSecureStorage.setMockInitialValues({'k1': 'sk-test'});
  final db = (await tester.runAsync(returningUserDatabase))!;
  final repo = ProviderRepo(db);
  if (withProvider) {
    await tester.runAsync(() async {
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p1',
          name: 'Test',
          kind: ProviderKind.openai,
          baseUrl: 'https://example.test',
          extraHeaders: {},
          keyRef: 'k1',
          enabled: true,
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'gpt-test',
          displayName: 'GPT Test',
          caps: ent.ModelCapabilities(vision: true, tools: true),
          tagIds: [],
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'm2',
          providerId: 'p1',
          apiName: 'gpt-image-1',
          displayName: 'GPT Image',
          caps: ent.ModelCapabilities(imageGen: true, imageEdit: true),
          tagIds: [],
        ),
      );
    });
  }
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      providerRepoProvider.overrideWithValue(repo),
      speechServiceProvider.overrideWithValue(TestSpeech(db)),
      appFontProvider.overrideWithValue(const AppFont(family: 'Roboto')),
      ...overrides,
    ],
  );
  if (seed != null) await tester.runAsync(() => seed(container, db));
  await tester.pumpWidget(
    UncontrolledProviderScope(container: container, child: const BuddyApp()),
  );
  await settleLayerApp(tester);
  final app = LayerApp(container, db);
  if (route != null) await app.go(tester, route);
  return app;
}

/// Lets the database's reads, the route's transition and the tabs' slides
/// end.
Future<void> settleLayerApp(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  for (var i = 0; i < 30; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 30));
  }
  await tester.pump(const Duration(seconds: 2));
  await tester.pump();
}

/// Pumps until [action], which reads the database and files, has finished,
/// or until [shown] holds.
Future<void> completeInLayerApp(
  WidgetTester tester,
  Future<void> action, {
  bool Function()? shown,
}) async {
  var done = false;
  unawaited(action.then((_) => done = true));
  bool ready() => done || (shown?.call() ?? false);
  for (var i = 0; i < 200 && !ready(); i++) {
    // Real time too, for the files it reads.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue, reason: 'the action never finished');
}

/// Unmounts the app and closes its database.
Future<void> closeLayerApp(WidgetTester tester, LayerApp app) async {
  await tester.pumpWidget(const SizedBox());
  await tester.runAsync(() async {
    app.container.dispose();
    await app.db.close();
  });
  debugDefaultTargetPlatformOverride = null;
}

/// The page's top bar: the widest one in view (the side rail's page is
/// narrower than the window).
Rect topBarRect(WidgetTester tester) {
  final bars = find.byType(AppBar).evaluate().toList();
  expect(bars, isNotEmpty, reason: 'no top bar');
  return bars
      .map((e) => tester.getRect(find.byElementPredicate((x) => x == e)))
      .reduce((a, b) => a.width >= b.width ? a : b);
}

/// The outline of a segmented button's row, as it paints it: its 48 px
/// target reaches past it above and below by half the button's
/// `tapTargetVerticalPadding` each.
Rect segmentedOutline(WidgetTester tester, Finder button) {
  final row = find.descendant(
    of: button,
    matching: find.byWidgetPredicate(
      (w) =>
          w.runtimeType.toString().startsWith('_SegmentedButtonRenderWidget'),
    ),
  );
  expect(row, findsOneWidget);
  final pad =
      ((tester.widget(row) as dynamic).tapTargetVerticalPadding as double) / 2;
  final box = tester.getRect(row);
  return Rect.fromLTRB(box.left, box.top + pad, box.right, box.bottom - pad);
}

/// Expects the gap from [above]'s bottom to [below]'s top to be [gap].
void expectGap(Rect above, Rect below, double gap, String what) {
  expect(
    below.top - above.bottom,
    closeTo(gap, layerTolerance),
    reason: '$what: ${above.bottom} → ${below.top}',
  );
}

/// Expects [rect] to be [side] in from [page]'s left, and from its right
/// unless [right] is false.
void expectSides(
  Rect page,
  Rect rect,
  double side,
  String what, {
  bool right = true,
}) {
  expect(
    rect.left - page.left,
    closeTo(side, layerTolerance),
    reason: '$what: left ${rect.left} in ${page.left}-${page.right}',
  );
  if (right) {
    expect(
      page.right - rect.right,
      closeTo(side, layerTolerance),
      reason: '$what: right ${rect.right} in ${page.left}-${page.right}',
    );
  }
}

/// The first of [finder]'s matches from the top of the window.
Rect topmost(WidgetTester tester, Finder finder) {
  final rects = finder
      .evaluate()
      .map((e) => tester.getRect(find.byElementPredicate((x) => x == e)))
      .toList();
  expect(rects, isNotEmpty, reason: 'nothing found for $finder');
  rects.sort((a, b) => a.top.compareTo(b.top));
  return rects.first;
}

/// The vertical scroll view whose viewport holds [item].
ScrollableState scrollableOf(WidgetTester tester, Finder item) =>
    tester.state<ScrollableState>(
      find.ancestor(of: item, matching: find.byType(Scrollable)).first,
    );
