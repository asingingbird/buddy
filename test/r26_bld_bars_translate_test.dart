// The owner's tenth-review decisions on the tools' model bar and Translate's
// language bar and Scroll to bottom (owner, 2026-11-11): UNC-212 B, XC-48 A,
// TR-28.2 B and XC-45.19 B. The fonts a phone draws with, Roboto and Noto Sans
// CJK SC (support/real_fonts.dart), so widths are real.

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/explore_panel_controller.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/ocr/ocr_settings.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/following_list_view.dart'
    show ScrollToBottomButton;
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:buddy/ui/widgets/tool_app_bar_title.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/ocr_tool_state.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

const _qwen = 'Qwen3 235B A22B Instruct 2507';
const _claude = 'Claude Sonnet 4.5 Thinking';
const _short = 'GPT-4.1 mini';

class _Providers extends ProvidersController {
  _Providers(this.names);
  final Map<String, String> names;
  @override
  Future<ProvidersState> build() async => ProvidersState(
    providers: const [
      // Never called: nothing in these tests sends a request.
      ent.Provider(
        id: 'p',
        name: 'Provider',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'http://127.0.0.1:9',
        keyRef: 'k',
      ),
    ],
    models: [
      for (final MapEntry(:key, :value) in names.entries)
        ent.Model(id: key, providerId: 'p', apiName: key, displayName: value),
    ],
  );
}

class _Chat extends ChatController {
  @override
  String get currentSessionId => 'new';
  @override
  ChatState build() => const ChatState(modelRef: 'p/model');
}

class _Scribe extends ScribeModelNotifier {
  @override
  String? build() => 'p/model';
}

class _Lookup extends DictionaryModelNotifier {
  @override
  String? build() => 'p/model';
}

class _NoSentence extends DailySentenceController {
  @override
  Future<DailySentence?> build() async => null;
}

class _Vision extends OcrVisionModelNotifier {
  @override
  String? build() => 'p/model';
}

class _VisionEngine extends OcrEngineNotifier {
  @override
  OcrEngineKind build() {
    ready = Future.value();
    return OcrEngineKind.vision;
  }
}

/// OCR with a picture loaded and read.
class _OcrWithPicture extends OcrToolController {
  @override
  OcrToolState build() => ocrToolStateOf(
    imageBytes: Uint8List.fromList(
      img.encodePng(
        img.Image(width: 400, height: 300)..clear(img.ColorRgb8(40, 90, 160)),
      ),
    ),
    phase: OcrPhase.done,
    blocks: const [
      ['Hello'],
    ],
  );
}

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

List<TranslationEntry> _cards(int count) => [
  for (var i = 0; i < count; i++)
    TranslationEntry(
      id: 'card-$i',
      source: 'Previous card $i',
      translation: '之前的卡片 $i',
      order: i.toDouble(),
    ),
  const TranslationEntry(id: 'blank'),
];

enum _Tool { translate, ocr, scribe, lookup }

void main() {
  late AppLocalizations en;

  setUpAll(() async {
    en = await AppLocalizations.delegate.load(const Locale('en'));
    await loadRealFonts();
  });

  void window(WidgetTester tester, Size size, double os) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = os;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  /// Pumps [tool] with its model named [name], pushed over a first page so
  /// it shows Back as when opened from Tools, unless it is a [tab] root.
  Future<ProviderContainer> pumpTool(
    WidgetTester tester,
    _Tool tool, {
    required String name,
    Size size = const Size(390, 844),
    double os = 1,
    double textSize = 14,
    bool tab = false,
    bool picture = false,
    Locale locale = const Locale('en'),
    List<TranslationEntry>? entries,
  }) async {
    window(tester, size, os);
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providersControllerProvider.overrideWith(
          () => _Providers({'model': name}),
        ),
        chatControllerProvider.overrideWith(_Chat.new),
        translateControllerProvider.overrideWith(
          () => _Translate(entries ?? _cards(0)),
        ),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
        ocrServiceProvider.overrideWithValue(
          OcrService(resolveModel: () async => null),
        ),
        scribeModelProvider.overrideWith(_Scribe.new),
        dictionaryModelProvider.overrideWith(_Lookup.new),
        dailySentenceProvider.overrideWith(_NoSentence.new),
        ocrVisionModelProvider.overrideWith(_Vision.new),
        ocrEngineProvider.overrideWith(_VisionEngine.new),
        if (picture)
          ocrToolControllerProvider.overrideWith(_OcrWithPicture.new),
      ],
    );
    addTearDown(() async {
      // Leave the screen first, as closing it does, so its controller isn't
      // disposed under it.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
      container.dispose();
      await tester.runAsync(db.close);
    });
    await tester.runAsync(
      () => container.read(providersControllerProvider.future),
    );
    await tester.runAsync(
      () => container.read(uiTextSizeProvider.notifier).set(textSize),
    );
    final Widget screen = switch (tool) {
      _Tool.translate => const TranslateScreen(),
      _Tool.ocr => const OcrScreen(),
      _Tool.scribe => const ScribeScreen(),
      _Tool.lookup => const DictionaryScreen(),
    };
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        tab ? screen : const SizedBox(),
        locale: locale,
        theme: l10nTheme(themeSize: textSize),
      ),
    );
    if (!tab) {
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .push(MaterialPageRoute<void>(builder: (_) => screen));
    }
    await tester.pumpAndSettle();
    return container;
  }

  Finder modelButton() => find.descendant(
    of: find.byType(ScrollableModelBar),
    matching: find.byType(TextButton),
  );

  /// The button as drawn: its Material, inside the padded tap target.
  Rect painted(WidgetTester tester) => tester.getRect(
    find.descendant(of: modelButton(), matching: find.byType(Material)).first,
  );

  group('UNC-212: the tools\' model button follows the full system text', () {
    for (final tool in _Tool.values) {
      testWidgets('${tool.name}: 48.2 px with text ×2 at system text ×2', (
        tester,
      ) async {
        await pumpTool(tester, tool, name: _short, os: 2);
        expect(painted(tester).height, moreOrLessEquals(48.2, epsilon: 0.01));
        final label = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: find.byType(ScrollableModelBar),
            matching: find.byType(RichText),
          ),
        );
        expect(label.textScaler.scale(10), 20);
        // It still fits the 56 px app bar.
        final bar = tester.getRect(find.byType(AppBar));
        expect(bar.height, kToolbarHeight);
        expect(painted(tester).top, greaterThanOrEqualTo(bar.top));
        expect(painted(tester).bottom, lessThanOrEqualTo(bar.bottom));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('at Text size 20 the 59 px button grows its bar to hold it', (
      tester,
    ) async {
      await pumpTool(
        tester,
        _Tool.translate,
        name: _short,
        os: 2,
        textSize: 20,
      );
      final button = painted(tester);
      expect(button.height, moreOrLessEquals(59, epsilon: 0.01));
      final bar = tester.getRect(find.byType(AppBar));
      expect(bar.height, moreOrLessEquals(59, epsilon: 0.01));
      expect(button.top, greaterThanOrEqualTo(bar.top - 0.01));
      expect(button.bottom, lessThanOrEqualTo(bar.bottom + 0.01));
      expect(tester.takeException(), isNull);
    });
  });

  // UNC-226 D (owner, 2026-11-12): where the actions are the wider side
  // (Lookup as a tab without Back) the button may also take the 16 px the
  // bar leaves before them, so it is 32 px wider there.
  group('XC-48: every tool keeps its model button centred', () {
    for (final (tool, name, size, picture, tab, width) in const [
      (_Tool.translate, _qwen, Size(320, 640), false, false, 176.0),
      (_Tool.scribe, _qwen, Size(320, 640), false, false, 176.0),
      // With pictures read, OCR's bar has Search, as Translate's (owner,
      // 2026-11-23: its history of cards); it had Run again and Clear.
      (_Tool.ocr, _claude, Size(320, 640), true, false, 176.0),
      (_Tool.lookup, _qwen, Size(320, 640), false, true, 208.0),
      (_Tool.lookup, _qwen, Size(320, 640), false, false, 176.0),
    ]) {
      final where =
          '${size.width.toInt()} px${picture ? ' with a picture' : ''}'
          '${tab ? ' as a tab' : ''}';
      testWidgets('${tool.name} at $where: centred, $width px, the name\'s '
          'end shown and the whole name in its tooltip', (tester) async {
        await pumpTool(
          tester,
          tool,
          name: name,
          size: size,
          picture: picture,
          tab: tab,
        );
        final button = painted(tester);
        expect(button.center.dx, moreOrLessEquals(size.width / 2));
        expect(button.width, moreOrLessEquals(width));
        // The end of the name is in view, its start scrolled out.
        final label = tester.getRect(
          find.descendant(
            of: find.byType(ScrollableModelBar),
            matching: find.byType(RichText),
          ),
        );
        expect(label.right, moreOrLessEquals(button.right - AppSpacing.sm));
        expect(label.left, lessThan(button.left));
        expect(
          tester
              .widget<Tooltip>(
                find.descendant(
                  of: find.byType(ScrollableModelBar),
                  matching: find.byType(Tooltip),
                ),
              )
              .message,
          name,
        );
        expect(tester.takeException(), isNull);
      });
    }
  });

  group("UNC-226 D (owner, 2026-11-12): OCR's own model name shows whole at "
      '320 px with a picture', () {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('$locale: "PP-OCRv6" whole, centred, clear of Run again\'s '
          'target', (tester) async {
        const name = 'PP-OCRv6';
        await pumpTool(
          tester,
          _Tool.ocr,
          name: name,
          size: const Size(320, 640),
          picture: true,
          locale: locale,
        );
        final button = painted(tester);
        final label = tester.getRect(
          find.descendant(
            of: find.byType(ScrollableModelBar),
            matching: find.byType(RichText),
          ),
        );
        expect(button.center.dx, moreOrLessEquals(160));
        // Whole: the label inside the button's 8 px padding on both sides.
        expect(label.left, moreOrLessEquals(button.left + AppSpacing.sm));
        expect(label.right, moreOrLessEquals(button.right - AppSpacing.sm));
        // Run again and Clear: two 48 px targets 4 px apart, 8 px from the
        // edge (108 px).
        expect(button.right, lessThanOrEqualTo(320 - 108));
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('XC-45.19: the language bar keeps one row on a 360 dp phone', () {
    Finder pills() => find.byType(MenuPickerField<TranslateLang?>);

    for (final (locale, size, os, oneRow) in const [
      (Locale('en'), Size(360, 800), 1.0, true),
      (Locale('zh'), Size(360, 800), 1.0, true),
      (Locale('zh'), Size(320, 640), 1.0, true),
      (Locale('en'), Size(320, 640), 1.0, false),
      (Locale('en'), Size(360, 800), 1.3, false),
    ]) {
      testWidgets('$locale ${size.width.toInt()} dp ×$os: '
          '${oneRow ? 'one 48 px row' : 'two rows'}, Swap against the pills', (
        tester,
      ) async {
        await pumpTool(
          tester,
          _Tool.translate,
          name: _short,
          size: size,
          os: os,
          locale: locale,
          entries: _cards(3),
        );
        final source = tester.getRect(pills().first);
        final target = tester.getRect(pills().last);
        final swap = tester.getRect(
          find.ancestor(
            of: findTooltip(lookupAppLocalizations(locale).translateActionSwap),
            matching: find.byType(IconButton),
          ),
        );
        // The 48 px target, with no gap outside it.
        expect(swap.width, 48);
        expect(swap.left, moreOrLessEquals(source.right));
        final bar = tester.getRect(find.byType(AppBar)).bottom;
        final list = tester.getRect(find.byType(ReorderableListView)).top;
        if (oneRow) {
          expect(target.center.dy, moreOrLessEquals(source.center.dy));
          expect(target.left, moreOrLessEquals(swap.right));
          // The 48 px row, 2 px under the top bar, so its pills are 8 px
          // under it (the layer rule, DESIGN.md §4).
          expect(list - bar, 50);
        } else {
          expect(target.top, greaterThanOrEqualTo(source.bottom));
          expect(list - bar, greaterThan(50));
        }
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('each pill is its longest option plus the menu\'s padding and '
        'tick gutters, and the menu keeps every name on one line', (
      tester,
    ) async {
      await pumpTool(
        tester,
        _Tool.translate,
        name: _short,
        size: const Size(360, 800),
        entries: _cards(3),
      );
      final context = tester.element(pills().first);
      final theme = Theme.of(context);
      double longest(Iterable<TranslateLang> languages) {
        final painter = TextPainter(textDirection: TextDirection.ltr);
        var widest = 0.0;
        for (final language in languages) {
          painter
            ..text = TextSpan(
              text: language.label(context),
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            )
            ..layout();
          if (painter.width > widest) widest = painter.width;
        }
        painter.dispose();
        return widest;
      }

      // 4 + 8 px each side of the row, the 18 px tick gutters, 2 px of border.
      final sourceWidth =
          (longest(
                    TranslateLang.values.where(
                      (language) => language != TranslateLang.empty,
                    ),
                  ) +
                  62)
              .ceilToDouble();
      expect(tester.getSize(pills().first).width, sourceWidth);

      await tester.tap(pills().first);
      await tester.pumpAndSettle();
      final menu = find.byWidgetPredicate(
        (widget) => widget is Material && widget.elevation == 8,
      );
      expect(tester.getSize(menu).width, sourceWidth);
      // The tick keeps its place: 4 + 8 px in from the menu's end.
      final tick = tester.getRect(
        find.descendant(of: menu, matching: find.byIcon(Icons.check)),
      );
      expect(tick.right, tester.getRect(menu).right - 12);
      for (final element
          in find
              .descendant(of: menu, matching: find.byType(RichText))
              .evaluate()) {
        final paragraph = element.renderObject! as RenderParagraph;
        final line = paragraph.getFullHeightForCaret(
          const TextPosition(offset: 0),
        );
        expect(paragraph.size.height, lessThan(line * 1.5));
      }
      expect(tester.takeException(), isNull);
    });
  });

  group('TR-28.2: Scroll to bottom is hidden while the list moves', () {
    ScrollPosition listPosition(WidgetTester tester) => tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(ReorderableListView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;

    Finder arrowRead() => find.bySemanticsLabel(en.translateScrollToBottom);

    Future<void> pumpList(WidgetTester tester) => pumpTool(
      tester,
      _Tool.translate,
      name: _short,
      size: const Size(390, 844),
      entries: _cards(20),
    );

    testWidgets('a fling hides it from its first frame to its last; as the '
        'list stops it shows at its place at once and stays there', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await pumpList(tester);
      // TR-27 line 3: it shows as Translate opens away from the bottom.
      expect(find.byType(ScrollToBottomButton), findsOneWidget);
      expect(arrowRead(), findsOneWidget);
      final position = listPosition(tester);
      final list = find.byType(ReorderableListView);
      for (final dy in const [-300.0, 300.0, -200.0]) {
        await tester.fling(list, Offset(0, dy), 1500);
        var moving = 0;
        Rect? shown;
        for (var frame = 0; frame < 120; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          if (position.isScrollingNotifier.value) {
            moving++;
            expect(find.byType(ScrollToBottomButton), findsNothing);
            expect(arrowRead(), findsNothing);
            continue;
          }
          if (position.extentAfter < 50) break;
          expect(find.byType(ScrollToBottomButton), findsOneWidget);
          expect(arrowRead(), findsOneWidget);
          final drawn = tester.getRect(find.byType(ScrollToBottomButton));
          shown ??= drawn;
          expect(drawn, shown);
        }
        expect(moving, greaterThan(10));
        expect(shown, isNotNull);
      }
      semantics.dispose();
    });

    testWidgets('a held drag hides it while the finger moves the list, and it '
        'shows once the finger lifts', (tester) async {
      await pumpList(tester);
      final drag = await tester.startGesture(
        tester.getRect(find.byType(ReorderableListView)).centerLeft +
            const Offset(40, 0),
      );
      for (var step = 0; step < 20; step++) {
        await drag.moveBy(const Offset(0, -20));
        await tester.pump(const Duration(milliseconds: 16));
        if (step > 1) expect(find.byType(ScrollToBottomButton), findsNothing);
      }
      await tester.pump(const Duration(milliseconds: 500));
      await drag.up();
      await tester.pumpAndSettle();
      expect(find.byType(ScrollToBottomButton), findsOneWidget);
    });

    testWidgets('a wheel step leaves it shown', (tester) async {
      await pumpList(tester);
      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(
        mouse.hover(tester.getCenter(find.byType(ReorderableListView))),
      );
      final position = listPosition(tester);
      final start = position.pixels;
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
      await tester.pump();
      expect(position.pixels, greaterThan(start));
      expect(find.byType(ScrollToBottomButton), findsOneWidget);
    });
  });
}
