// REG-242's recommended option A (owner, 2026-11-11, tenth-review page),
// decided in layout: where the language bar would leave the list less than
// 96 px it heads the list, and that is decided as the body is laid out, so
// no frame shows the bar cut over an empty list, on opening or on turning
// the phone. The fonts a phone draws with (support/real_fonts.dart), the real
// router and shell, Android's bars as view padding, as
// test/r26_ui_translate_test.dart.

import 'package:buddy/app/app.dart';
import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/widgets/following_list_view.dart'
    show ScrollToBottomButton;
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

class _Translate extends TranslateController {
  @override
  TranslateState build() => const TranslateState(
    entries: [
      TranslationEntry(
        id: 'a',
        source: 'Good morning',
        translation: '早上好',
        order: 0,
      ),
      TranslationEntry(
        id: 'b',
        source: 'Where is the station?',
        translation: '车站在哪里？',
        order: 1,
      ),
      TranslationEntry(id: 'blank'),
    ],
    imageEntries: [],
    source: TranslateLang.auto,
    target: TranslateLang.en,
  );
}

final _en = lookupAppLocalizations(const Locale('en'));

Finder get _pills => find.byWidgetPredicate(
  (widget) => widget is MenuPickerField<TranslateLang?>,
);

/// The list's viewport.
Finder get _list => find
    .descendant(
      of: find.byType(ReorderableListView),
      matching: find.byType(Scrollable),
    )
    .first;

void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  setUpAll(loadRealFonts);

  /// Sets a [size] window under a 24 px status bar and above a 24 px gesture
  /// bar.
  void window(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
  }

  /// The app through the real router and shell at OS text ×2 and Text size
  /// 20, in a [size] window, on Tools.
  Future<ProviderContainer> pumpApp(WidgetTester tester, Size size) async {
    window(tester, size);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.localesTestValue = [const Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues({});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        translateControllerProvider.overrideWith(_Translate.new),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
        ocrServiceProvider.overrideWithValue(
          OcrService(resolveModel: () async => null),
        ),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => container
          .read(uiTextSizeProvider.notifier)
          .set(UiTextSizeNotifier.maxSize),
    );
    await tester.pumpAndSettle();
    return container;
  }

  Rect toolbar(WidgetTester tester) => tester.getRect(
    find.descendant(
      of: find.byType(TranslateScreen),
      matching: find.byType(AppBar),
    ),
  );

  /// How many semantics nodes read Swap's tooltip.
  int swapNodes(WidgetTester tester) {
    var count = 0;
    bool visit(SemanticsNode node) {
      if (node.tooltip == _en.translateActionSwap) count++;
      node.visitChildren(visit);
      return true;
    }

    visit(tester.getSemantics(find.byType(TranslateScreen)));
    return count;
  }

  /// What this frame shows: the bar heading the list, the list from the
  /// toolbar's foot and taller than the bar's 96 px floor, one bar on screen
  /// and in the semantics tree.
  void expectBarInList(WidgetTester tester, String when) {
    expect(tester.takeException(), isNull, reason: when);
    expect(
      find.descendant(of: _list, matching: _pills),
      findsNWidgets(2),
      reason: '$when: the bar heads the list',
    );
    expect(_pills, findsNWidgets(2), reason: '$when: no bar above the list');
    final list = tester.getRect(_list);
    expect(
      list.top,
      moreOrLessEquals(toolbar(tester).bottom, epsilon: 0.5),
      reason: '$when: the list starts at the toolbar',
    );
    expect(list.height, greaterThan(130), reason: when);
    expect(swapNodes(tester), 1, reason: '$when: Swap read once');
  }

  group('REG-242 in layout: no frame shows the bar cut over an empty list', () {
    testWidgets('opening Translate at 568×320, OS text ×2, Text size 20: '
        'the first frame has the bar at the head of the list', (tester) async {
      final semantics = tester.ensureSemantics();
      final container = await pumpApp(tester, const Size(568, 320));
      container.read(routerProvider).go('/tools/translate');
      await tester.pump();
      expectBarInList(tester, 'the first frame');
      await tester.pumpAndSettle();
      expectBarInList(tester, 'settled');
      semantics.dispose();
    });

    testWidgets('turning 640×360 into 568×320 and back: the bar moves in the '
        'frame the window changes', (tester) async {
      final semantics = tester.ensureSemantics();
      final container = await pumpApp(tester, const Size(640, 360));
      container.read(routerProvider).go('/tools/translate');
      await tester.pumpAndSettle();
      // Above the list where it leaves it 96 px.
      expect(find.descendant(of: _list, matching: _pills), findsNothing);
      expect(
        tester.getRect(_pills.last).bottom,
        lessThanOrEqualTo(tester.getRect(_list).top + 0.5),
      );
      expect(tester.getRect(_list).height, greaterThanOrEqualTo(96));

      window(tester, const Size(568, 320));
      await tester.pump();
      expectBarInList(tester, 'the frame after turning to 568×320');
      await tester.pumpAndSettle();
      expectBarInList(tester, 'settled at 568×320');

      window(tester, const Size(640, 360));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        find.descendant(of: _list, matching: _pills),
        findsNothing,
        reason: 'the bar back above the list in the same frame',
      );
      expect(_pills, findsNWidgets(2));
      // 8 px under the toolbar (the layer rule, DESIGN.md §4).
      expect(
        tester.getRect(_pills.first).top,
        moreOrLessEquals(toolbar(tester).bottom + 8, epsilon: 0.5),
      );
      expect(swapNodes(tester), 1);
      semantics.dispose();
    });
  });

  group('TR-28.2 follow-up: Scroll to bottom is never drawn over the bar', () {
    /// Pumps [frames] frames of 16 ms and, in each where Scroll to bottom is
    /// drawn, checks it covers neither pill nor Swap; returns how many frames
    /// drew it.
    Future<int> watchFrames(
      WidgetTester tester,
      String when, {
      int frames = 30,
    }) async {
      var drawn = 0;
      for (var frame = 1; frame <= frames; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.takeException(), isNull);
        final arrow = find.byType(ScrollToBottomButton);
        if (arrow.evaluate().isEmpty) continue;
        drawn++;
        final at = tester.getRect(arrow);
        for (final control in [
          ..._pills.evaluate().map(
            (e) => tester.getRect(find.byElementPredicate((x) => x == e)),
          ),
          tester.getRect(findTooltip(_en.translateActionSwap)),
        ]) {
          expect(
            at.overlaps(control),
            isFalse,
            reason: '$when, frame $frame: Scroll to bottom $at covers $control',
          );
        }
      }
      return drawn;
    }

    testWidgets('turning 640×360 into 568×320, the bar going into the list, '
        'and back: in no frame does it cover a pill or Swap', (tester) async {
      final container = await pumpApp(tester, const Size(640, 360));
      container.read(routerProvider).go('/tools/translate');
      await tester.pumpAndSettle();
      expect(find.byType(ScrollToBottomButton), findsOneWidget);

      window(tester, const Size(568, 320));
      expect(
        await watchFrames(tester, 'turned to 568×320'),
        greaterThan(0),
        reason: 'Scroll to bottom shows after turning',
      );
      window(tester, const Size(640, 360));
      expect(
        await watchFrames(tester, 'turned back to 640×360'),
        greaterThan(0),
      );
    });
  });
}
