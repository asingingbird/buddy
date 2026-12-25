// The owner's recommended options on Translate's UI cards of the tenth-review
// page (owner, 2026-11-11): REG-242 A, TR-29 A, REG-247 line 18 + TR-30
// line 1 A, TR-30 lines 2-5 A. The fonts a phone draws with, Roboto and Noto
// Sans CJK SC (support/real_fonts.dart), so sizes are real; the screen
// through the real router and shell, with Android's bars and keyboard as view
// insets, where the shell decides the room.

import 'package:buddy/app/app.dart';
import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/models/ocr_readiness_notice.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_image_toolbar.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/widgets/following_list_view.dart'
    show ScrollToBottomButton;
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:buddy/ui/widgets/tool_app_bar_title.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// Translate with [entries] and the pair Auto-detect → English.
class _Translate extends TranslateController {
  _Translate(this.entries);
  final List<TranslationEntry> entries;
  @override
  TranslateState build() => TranslateState(
    entries: entries,
    imageEntries: const [],
    source: TranslateLang.auto,
    target: TranslateLang.en,
  );
}

/// Three translated cards and the blank card.
const _cards = [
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
  TranslationEntry(id: 'c', source: 'Thank you', translation: '谢谢', order: 2),
  TranslationEntry(id: 'blank'),
];

final _en = lookupAppLocalizations(const Locale('en'));

Finder get _pills => find.byWidgetPredicate(
  (widget) => widget is MenuPickerField<TranslateLang?>,
);

/// The source pill, the target pill and Swap.
({Rect source, Rect target, Rect swap}) _bar(
  WidgetTester tester, [
  AppLocalizations? l10n,
]) => (
  source: tester.getRect(_pills.first),
  target: tester.getRect(_pills.last),
  swap: tester.getRect(findTooltip((l10n ?? _en).translateActionSwap)),
);

/// The text typed in [field] as drawn, in global coordinates, and the
/// height of one of its lines.
({Rect rect, double line}) _typed(WidgetTester tester, Finder field) {
  final editable = tester
      .state<EditableTextState>(
        find.descendant(of: field, matching: find.byType(EditableText)),
      )
      .renderEditable;
  final length = editable.text!.toPlainText().length;
  final boxes = editable.getBoxesForSelection(
    TextSelection(baseOffset: 0, extentOffset: length),
  );
  var rect = boxes.first.toRect();
  for (final box in boxes.skip(1)) {
    rect = rect.expandToInclude(box.toRect());
  }
  return (
    rect: MatrixUtils.transformRect(editable.getTransformTo(null), rect),
    line: editable.preferredLineHeight,
  );
}

/// The lines of [paragraph] as drawn, without the spaces that end them: its
/// words' boxes grouped by line.
List<Rect> _lines(RenderParagraph paragraph) {
  final text = paragraph.text.toPlainText();
  final lines = <double, Rect>{};
  for (final word in RegExp(r'\S+').allMatches(text)) {
    for (final box in paragraph.getBoxesForSelection(
      TextSelection(baseOffset: word.start, extentOffset: word.end),
    )) {
      final rect = box.toRect();
      lines.update(
        rect.top.roundToDouble(),
        (line) => line.expandToInclude(rect),
        ifAbsent: () => rect,
      );
    }
  }
  return lines.values.toList();
}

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

  /// Translate through the real router and shell, pushed over Tools, in a
  /// [size] window under a [statusBar] and above a 24 px gesture bar, at OS
  /// text [os] and Buddy's Text size [textSize], in [locale].
  Future<ProviderContainer> pumpTranslate(
    WidgetTester tester, {
    required Size size,
    double statusBar = 24,
    double os = 1,
    double textSize = 14,
    Locale locale = const Locale('en'),
    List<TranslationEntry> entries = _cards,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = FakeViewPadding(top: statusBar, bottom: 24);
    tester.view.viewPadding = FakeViewPadding(top: statusBar, bottom: 24);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = os;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues({});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        translateControllerProvider.overrideWith(() => _Translate(entries)),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
        ocrServiceProvider.overrideWithValue(
          OcrService(resolveModel: () async => null),
        ),
      ],
    );
    addTearDown(container.dispose);
    // Leave the screen first, as closing it does, so its controller isn't
    // disposed under it.
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    if (textSize != 14) {
      await tester.runAsync(
        () => container.read(uiTextSizeProvider.notifier).set(textSize),
      );
      await tester.pumpAndSettle();
    }
    container.read(routerProvider).go('/tools/translate');
    await tester.pumpAndSettle();
    return container;
  }

  /// Whether the language bar heads the list, scrolling with the cards.
  bool barInList() =>
      find.descendant(of: _list, matching: _pills).evaluate().isNotEmpty;

  /// The blank card's field: the empty one with the cards' hint.
  Finder blankField(AppLocalizations l10n) => find.byWidgetPredicate(
    (widget) =>
        widget is TextField &&
        widget.decoration?.hintText == l10n.translateInputHint &&
        (widget.controller?.text.isEmpty ?? false),
  );

  /// Scrolls the list to its end, where the blank card is, and its field
  /// into view. (A drag from the list's middle would grab a card's handle.)
  Future<Finder> revealBlank(WidgetTester tester, AppLocalizations l10n) async {
    final position = tester.state<ScrollableState>(_list).position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    final field = blankField(l10n);
    await tester.ensureVisible(field);
    await tester.pumpAndSettle();
    return field;
  }

  group('REG-242: where the bar would leave the list less than 96 px, it '
      'heads the list and scrolls away with the cards', () {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('568×320 at OS text ×2 and Text size 20 '
          '(${locale.languageCode}): the list takes the whole body, nothing '
          'overflows, Scroll to bottom keeps clear of the pills, and the '
          'blank card\'s field scrolls into view and takes typing', (
        tester,
      ) async {
        await pumpTranslate(
          tester,
          size: const Size(568, 320),
          os: 2,
          textSize: UiTextSizeNotifier.maxSize,
          locale: locale,
        );
        expect(tester.takeException(), isNull);
        final l10n = lookupAppLocalizations(locale);
        expect(barInList(), isTrue, reason: 'the bar stands above the list');
        final list = tester.getRect(_list);
        final appBar = tester.getRect(
          find.descendant(
            of: find.byType(TranslateScreen),
            matching: find.byType(AppBar),
          ),
        );
        // The list starts right under the toolbar: the whole body is its.
        expect(list.top, moreOrLessEquals(appBar.bottom, epsilon: 0.5));
        expect(list.height, greaterThan(130));
        // The names keep their full size: two rows in English (Chinese fits
        // one since XC-45 line 19's tightening), the 48 px floor kept.
        final bar = _bar(tester, l10n);
        if (locale.languageCode == 'en') {
          expect(bar.target.top, greaterThan(bar.source.bottom));
        }
        // Opened at the top: the bar shows, with Scroll to bottom beside it,
        // clear of the pills and Swap.
        final arrow = find.byType(ScrollToBottomButton);
        expect(arrow, findsOneWidget);
        final arrowRect = tester.getRect(arrow);
        for (final control in [bar.source, bar.target, bar.swap]) {
          expect(
            arrowRect.overlaps(control),
            isFalse,
            reason: 'Scroll to bottom $arrowRect covers $control',
          );
        }
        // Down the list, the blank card's field shows and takes typing; the
        // bar has gone up with the cards.
        final field = await revealBlank(tester, l10n);
        await tester.tap(field);
        await tester.pumpAndSettle();
        await tester.enterText(field, 'Hello');
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final typed = _typed(
          tester,
          find.ancestor(
            of: find.byWidgetPredicate(
              (w) => w is EditableText && w.controller.text == 'Hello',
            ),
            matching: find.byType(TextField),
          ),
        );
        final shown = typed.rect.intersect(tester.getRect(_list));
        expect(
          shown.height,
          moreOrLessEquals(typed.rect.height, epsilon: 0.5),
          reason: 'the typed line is cut',
        );
        // Scrolled out, or above the list's top.
        expect(
          _pills.evaluate().isEmpty ||
              tester.getRect(_pills.last).bottom <=
                  tester.getRect(_list).top + 0.5,
          isTrue,
        );
      });
    }

    testWidgets('640×360 at the same text: the bar stays above the list '
        '(guard)', (tester) async {
      await pumpTranslate(
        tester,
        size: const Size(640, 360),
        os: 2,
        textSize: UiTextSizeNotifier.maxSize,
      );
      expect(tester.takeException(), isNull);
      expect(barInList(), isFalse);
      expect(
        tester.getRect(_pills.last).bottom,
        lessThanOrEqualTo(tester.getRect(_list).top + 0.5),
      );
      expect(tester.getRect(_list).height, greaterThanOrEqualTo(96));
    });
  });

  group('TR-29: while the keyboard is up on a phone on its side, the bar '
      'folds, then the toolbar, so the field typed in shows', () {
    /// Focuses the blank card's field, opens an on-screen keyboard [height]
    /// tall (the gesture bar under it leaves `padding` but not
    /// `viewPadding`, as on Android) and types in it.
    Future<Finder> type(
      WidgetTester tester, {
      required AppLocalizations l10n,
      required double statusBar,
      required double height,
    }) async {
      final field = await revealBlank(tester, l10n);
      await tester.tap(field);
      await tester.pumpAndSettle();
      tester.view.padding = FakeViewPadding(top: statusBar);
      tester.view.viewInsets = FakeViewPadding(bottom: height);
      await tester.pumpAndSettle();
      await tester.enterText(field, 'Where is the station?');
      await tester.pumpAndSettle();
      return find.ancestor(
        of: find.byWidgetPredicate(
          (w) =>
              w is EditableText &&
              w.controller.text == 'Where is the station?' &&
              w.focusNode.hasFocus,
        ),
        matching: find.byType(TextField),
      );
    }

    for (final (size, keyboard, os, textSize, locale, toolbarFolds, whole)
        in const [
          (Size(640, 360), 235.0, 1.0, 14.0, Locale('en'), true, true),
          (Size(640, 360), 235.0, 1.0, 14.0, Locale('zh'), true, true),
          (Size(914, 411), 261.0, 1.0, 14.0, Locale('en'), false, true),
          (Size(640, 360), 235.0, 2.0, 20.0, Locale('en'), true, false),
        ]) {
      final window = '${size.width.toInt()}×${size.height.toInt()}';
      testWidgets('$window, OS text ×$os, Text size ${textSize.toInt()}, a '
          '${keyboard.toInt()} px keyboard (${locale.languageCode}): the bar '
          'folds${toolbarFolds ? ' and the toolbar too' : ', the toolbar '
                    'stays'}; the field shows above the keyboard; both '
          'return as it closes', (tester) async {
        const statusBar = 28.0;
        await pumpTranslate(
          tester,
          size: size,
          statusBar: statusBar,
          os: os,
          textSize: textSize,
          locale: locale,
        );
        final l10n = lookupAppLocalizations(locale);
        expect(_pills, findsNWidgets(2));
        final field = await type(
          tester,
          l10n: l10n,
          statusBar: statusBar,
          height: keyboard,
        );
        expect(tester.takeException(), isNull);
        expect(_pills, findsNothing, reason: 'the bar is still up');
        expect(
          find.byType(ToolModelTitle),
          toolbarFolds ? findsNothing : findsOneWidget,
        );
        // What shows of the typed text between the status bar and the
        // keyboard.
        final above = Rect.fromLTRB(
          0,
          statusBar,
          size.width,
          size.height - keyboard,
        );
        final typed = _typed(tester, field);
        final shown = typed.rect
            .intersect(above)
            .intersect(tester.getRect(_list));
        expect(
          shown.height,
          whole
              ? moreOrLessEquals(typed.rect.height, epsilon: 0.5)
              : greaterThanOrEqualTo(typed.line - 0.5),
        );
        // The keyboard closes: the toolbar and the bar return.
        FocusManager.instance.primaryFocus?.unfocus();
        tester.view.resetViewInsets();
        tester.view.padding = const FakeViewPadding(top: statusBar, bottom: 24);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(_pills, findsNWidgets(2));
        expect(find.byType(ToolModelTitle), findsOneWidget);
      });
    }

    testWidgets('a phone in portrait folds nothing (guard)', (tester) async {
      await pumpTranslate(tester, size: const Size(390, 844));
      await type(tester, l10n: _en, statusBar: 24, height: 300);
      expect(_pills, findsNWidgets(2));
      expect(find.byType(ToolModelTitle), findsOneWidget);
    });
  });

  group('REG-247 line 18 + TR-30 line 1: the pills share one width; two rows '
      'stack them on one line, one row centres Swap', () {
    for (final (size, os, textSize, locale) in const [
      (Size(320, 640), 1.0, 14.0, Locale('en')),
      (Size(360, 800), 1.3, 14.0, Locale('en')),
      (Size(320, 640), 2.0, 14.0, Locale('zh')),
    ]) {
      testWidgets('${size.width.toInt()} dp at OS text ×$os '
          '(${locale.languageCode}): two rows, the pills one width and one '
          'over the other, Swap beside the source', (tester) async {
        await pumpTranslate(
          tester,
          size: size,
          os: os,
          textSize: textSize,
          locale: locale,
        );
        final bar = _bar(tester, lookupAppLocalizations(locale));
        expect(bar.target.top, greaterThan(bar.source.bottom));
        expect(
          bar.target.left,
          moreOrLessEquals(bar.source.left, epsilon: .01),
        );
        expect(
          bar.target.width,
          moreOrLessEquals(bar.source.width, epsilon: .01),
        );
        // Swap's 34 px circle centred in its 48 px target, right against
        // the source pill (XC-45 line 19).
        expect(
          bar.swap.center.dx,
          moreOrLessEquals(bar.source.right + 24, epsilon: .5),
        );
        expect(tester.takeException(), isNull);
      });
    }

    for (final (size, os, textSize, locale) in const [
      (Size(360, 800), 1.0, 14.0, Locale('en')),
      (Size(360, 800), 1.0, 14.0, Locale('zh')),
      (Size(390, 844), 1.0, 14.0, Locale('en')),
      (Size(844, 390), 2.0, 20.0, Locale('en')),
    ]) {
      testWidgets('${size.width.toInt()}×${size.height.toInt()} at OS text '
          '×$os, Text size ${textSize.toInt()} (${locale.languageCode}): one '
          'row, the pills one width, Swap on the page\'s centre', (
        tester,
      ) async {
        await pumpTranslate(
          tester,
          size: size,
          os: os,
          textSize: textSize,
          locale: locale,
        );
        final bar = _bar(tester, lookupAppLocalizations(locale));
        expect(
          bar.target.center.dy,
          moreOrLessEquals(bar.source.center.dy, epsilon: .01),
        );
        expect(
          bar.target.width,
          moreOrLessEquals(bar.source.width, epsilon: .01),
        );
        // The page beside the rail, where there is one.
        final page = tester.getRect(find.byType(TranslateScreen));
        expect(
          bar.swap.center.dx,
          moreOrLessEquals(page.center.dx, epsilon: .5),
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('where equal pills don\'t fit one row but their own widths '
        'do, they keep those and the row (guard)', (tester) async {
      // 318 px of room: the pair's own 138 + 48 + 124 fits, two 138s don't.
      await pumpTranslate(tester, size: const Size(350, 760));
      final bar = _bar(tester);
      expect(
        bar.target.center.dy,
        moreOrLessEquals(bar.source.center.dy, epsilon: .01),
      );
      expect(bar.source.width, greaterThan(bar.target.width));
      expect(tester.takeException(), isNull);
    });
  });

  group('TR-30 line 5: the blank card\'s empty translation keeps one line of '
      'the translation\'s own style', () {
    for (final (os, textSize) in const [(1.0, 14.0), (2.0, 20.0)]) {
      testWidgets('390 px at OS text ×$os, Text size ${textSize.toInt()}: the '
          'empty room is a translation\'s line, the halves match', (
        tester,
      ) async {
        await pumpTranslate(
          tester,
          size: const Size(390, 844),
          os: os,
          textSize: textSize,
          entries: const [
            TranslationEntry(id: 'x', source: 'x', translation: 'x', order: 0),
            TranslationEntry(id: 'blank'),
          ],
        );
        // The translation's room: the ConstrainedBox holding a stacked
        // card's translation pane, the blank card's last.
        final rooms = find.byWidgetPredicate(
          (w) =>
              w is ConstrainedBox &&
              w.constraints.minHeight > 0 &&
              w.child.runtimeType == Align,
        );
        expect(rooms, findsNWidgets(2));
        final empty = tester.getRect(rooms.last).height;
        final line = tester.getRect(find.byType(SelectableText)).height;
        expect(empty, moreOrLessEquals(line, epsilon: .01));
        // The source field above: its own line spacing aside, the same.
        final field = tester.getRect(blankField(_en)).height;
        expect(empty, lessThanOrEqualTo(field + .01));
        expect(field - empty, lessThanOrEqualTo(os == 1 ? 1.5 : 3.5));
      });
    }
  });

  group('TR-30 line 2: the OCR download notice centres its progress row and '
      'Open settings', () {
    setUp(() => OrtSupport.debugOverride(true));
    tearDown(() => OrtSupport.debugOverride(null));

    /// OCR's page while PP-OCR downloads, 42 %, 55 of 132 MB.
    Future<void> pumpOcr(
      WidgetTester tester, {
      required Size size,
      double os = 1,
      double textSize = 14,
      Locale locale = const Locale('en'),
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = os;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          ocrInstallReadinessProvider.overrideWith(
            (ref) => Future.value(const ModelReadinessState.missing()),
          ),
          ocrStatusProvider.overrideWith(
            (ref) => Future.value(OcrStatus.needsModel),
          ),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        container.dispose();
        await tester.runAsync(db.close);
      });
      container.read(modelDownloadCoordinatorProvider.notifier).state = {
        OcrModelCatalog.ppOcrV6.id: ModelDownloadState(
          displayName: OcrModelCatalog.ppOcrV6.displayName,
          progress: const DownloadProgress(
            phase: DownloadPhase.downloading,
            fraction: 0.42,
            receivedBytes: 55 * 1024 * 1024,
            totalBytes: 132 * 1024 * 1024,
          ),
        ),
      };
      await tester.runAsync(
        () => container.read(uiTextSizeProvider.notifier).set(textSize),
      );
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const OcrScreen(),
          locale: locale,
          theme: l10nTheme(themeSize: textSize),
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Finder openSettings(AppLocalizations l10n) => find.descendant(
      of: find.byType(OcrReadinessNotice),
      matching: find.widgetWithText(TextButton, l10n.actionOpenSettings),
    );

    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('390 px (${locale.languageCode}): Open settings on the '
          'notice\'s centre', (tester) async {
        await pumpOcr(tester, size: const Size(390, 844), locale: locale);
        final notice = tester.getRect(find.byType(OcrReadinessNotice));
        final button = tester.getRect(
          openSettings(lookupAppLocalizations(locale)),
        );
        expect(
          button.center.dx,
          moreOrLessEquals(notice.center.dx, epsilon: .5),
        );
      });
    }

    testWidgets('320 px at OS text ×2, Text size 20: the bar and its '
        'percentage centred together, each line of Open settings centred', (
      tester,
    ) async {
      await pumpOcr(
        tester,
        size: const Size(320, 640),
        os: 2,
        textSize: UiTextSizeNotifier.maxSize,
      );
      final notice = tester.getRect(find.byType(OcrReadinessNotice));
      final bar = tester.getRect(
        find.descendant(
          of: find.byType(OcrReadinessNotice),
          matching: find.byType(LinearProgressIndicator),
        ),
      );
      final percent = tester.getRect(find.text('42%'));
      if (percent.top < bar.bottom) {
        // One run: the bar and its percentage centred together.
        expect(
          (bar.left + percent.right) / 2,
          moreOrLessEquals(notice.center.dx, epsilon: .5),
        );
      } else {
        expect(bar.center.dx, moreOrLessEquals(notice.center.dx, epsilon: .5));
        expect(
          percent.center.dx,
          moreOrLessEquals(notice.center.dx, epsilon: .5),
        );
      }
      final label = tester.renderObject<RenderParagraph>(
        find.descendant(of: openSettings(_en), matching: find.byType(RichText)),
      );
      final lines = _lines(label);
      expect(lines.length, greaterThanOrEqualTo(2), reason: 'it wraps here');
      for (final line in lines) {
        expect(
          line.center.dx,
          moreOrLessEquals(label.size.width / 2, epsilon: .5),
        );
      }
      final button = tester.getRect(openSettings(_en));
      expect(button.center.dx, moreOrLessEquals(notice.center.dx, epsilon: .5));
    });
  });

  group('TR-30 lines 3 and 4: an image card\'s toolbar', () {
    /// The toolbar on a stacked card's width in a [width] window, at OS
    /// text [os] and Buddy's Text size [textSize].
    Future<void> pumpToolbar(
      WidgetTester tester, {
      required double width,
      required ImageEntry entry,
      bool exporting = false,
      double os = 1,
      double textSize = 14,
    }) async {
      tester.view.physicalSize = Size(width, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = os;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        ProviderScope(
          child: l10nHost(
            theme: l10nTheme(themeSize: textSize),
            Scaffold(
              body: Center(
                child: Padding(
                  // The list's and the card's own padding.
                  padding: const EdgeInsets.symmetric(horizontal: 32),
                  child: TranslateImageToolbar(
                    entry: entry,
                    actions: TranslateImageActions(
                      save: () {},
                      view: () {},
                      exporting: exporting,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }

    testWidgets('TR-30 line 3: at 320 px, OS text ×2, Text size 20, the '
        'wrapped batch count ends each line beside the Stop', (tester) async {
      await pumpToolbar(
        tester,
        width: 320,
        os: 2,
        textSize: UiTextSizeNotifier.maxSize,
        entry: const ImageEntry(
          id: 'i',
          attachmentId: 'a',
          phase: TranslatePhase.working,
          batchesDone: 2,
          batchesTotal: 5,
        ),
      );
      final count = find.text(_en.translateImageBatchProgress(2, 5));
      final paragraph = tester.renderObject<RenderParagraph>(count);
      final lines = _lines(paragraph);
      expect(lines.length, greaterThanOrEqualTo(2), reason: 'it wraps here');
      final stop = tester.getRect(find.byType(CircleStopButton));
      final left = tester.getTopLeft(count).dx;
      for (final line in lines) {
        // 16 px before the Stop, as the one-line count.
        expect(
          left + line.right,
          moreOrLessEquals(stop.left - 16, epsilon: .5),
        );
      }
    });

    testWidgets('TR-30 line 4: at 390 px, saving shows the spinner in Save\'s '
        'place and no button moves', (tester) async {
      const entry = ImageEntry(
        id: 'i',
        attachmentId: 'a',
        phase: TranslatePhase.done,
        boxes: [
          OcrBox(box: [0, 0, 1, 1], src: 'Hello', tgt: '你好'),
        ],
      );
      List<Rect> buttons() => [
        for (final element in find.byType(IconButton).evaluate())
          tester.getRect(find.byWidget(element.widget)),
      ];
      await pumpToolbar(tester, width: 390, entry: entry);
      final before = buttons();
      expect(before, hasLength(4));
      await pumpToolbar(tester, width: 390, entry: entry, exporting: true);
      final saving = buttons();
      expect(saving, hasLength(4));
      for (var i = 0; i < 4; i++) {
        expect(saving[i], before[i], reason: 'button $i moved');
      }
      final spinner = tester.getRect(find.byType(CircularProgressIndicator));
      final save = tester.getRect(findTooltip(_en.drawSaveToDevice));
      expect(spinner.center, save.center);
      expect(
        tester
            .widget<IconButton>(
              find.ancestor(
                of: find.byType(CircularProgressIndicator),
                matching: find.byType(IconButton),
              ),
            )
            .onPressed,
        isNull,
      );
    });
  });
}
