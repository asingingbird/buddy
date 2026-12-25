import 'dart:async';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/currency_catalog.dart';
import 'package:buddy/features/convert/currency_info.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/draw/annotation_editor.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/draw/image_viewer_page.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/models/model_setup_button.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/features/settings/about_settings_screen.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/features/settings/notifications_screen.dart';
import 'package:buddy/features/settings/voice_settings_screen.dart';
import 'package:buddy/features/settings/web_search_settings_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/features/tools/tool_tile.dart';
import 'package:buddy/features/tools/tools_hub_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/widgets/composer_shell.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart' show TestSpeech;
import 'support/list_search.dart';
import 'support/mock_fx_providers.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

enum _Models { none, chat, image }

const _en = Locale('en');
const _zh = Locale('zh');

AppLocalizations _l10n(Locale locale) => lookupAppLocalizations(locale);

/// Every currency, with no catalog fetched.
class _OfflineCurrencies extends CurrencyCatalog {
  @override
  List<String> build() => currenciesByName;
}

/// Qwen3 ASR at 40 %, with a Stop to offer.
class _Downloading extends ModelDownloadCoordinator {
  @override
  Map<String, ModelDownloadState> build() => {
    'sherpa-qwen3-asr-0.6b': const ModelDownloadState(
      displayName: 'Qwen3 ASR',
      progress: DownloadProgress(
        phase: DownloadPhase.downloading,
        fraction: 0.4,
        receivedBytes: 400,
        totalBytes: 1000,
      ),
    ),
  };

  @override
  void Function()? stopCallback(String modelId) =>
      state.containsKey(modelId) ? () {} : null;
}

/// SenseVoice installed, Qwen3 ASR downloading ([_Downloading]).
List<CatalogEntry> _speechCatalog() {
  CatalogEntry entry(String id, ModelDownloadStatus? status) {
    final model = SpeechModelCatalog.byId(id)!;
    return CatalogEntry(
      model: model,
      download: status == null
          ? null
          : ModelDownload(
              modelId: id,
              downloadUrl: model.downloadUrl,
              status: status,
              downloadedBytes: 4096,
            ),
    );
  }

  return [
    entry('sherpa-sensevoice-int8', ModelDownloadStatus.ready),
    entry('sherpa-qwen3-asr-0.6b', null),
  ];
}

/// PP-OCRv6, installed.
List<OcrCatalogEntry> _ocrCatalog() => [
  OcrCatalogEntry(
    model: OcrModelCatalog.ppOcrV6,
    download: ModelDownload(
      modelId: OcrModelCatalog.ppOcrV6.id,
      downloadUrl: '',
      status: ModelDownloadStatus.ready,
    ),
  ),
];

/// The eleventh review's side cards (owner, 2026-11-12, recommended options):
///
/// - XC-51 A: the bodies of General, Voice & speech, Providers & models, Web
///   search, Notifications, About, Lookup, Convert, Scribe, the Tools page and
///   the Annotate editor keep clear of a system bar or cutout at the side of
///   a phone on its side, as XC-46 A's pages do; beside the side rail the
///   rail keeps a bar on the left and the page doesn't add it again.
/// - UNC-220 B: so does the shared picture viewer (`ImageViewerPage`), its
///   picture and its pinch-zoom, wherever it opens.
/// - REG-247.22 B: an empty Chat or Draw without a model folds its model row
///   where the strip above the box can't show the setup's Providers & models
///   button whole, and keeps the one page then, so the button shows whole
///   from 320 to 480 px tall; with a model nothing changes.
///
/// The real app and shell, with Android's bars as view padding; the fonts a
/// phone draws with (support/real_fonts.dart).
void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  late Uint8List photo;
  late Uint8List wide;

  setUpAll(() async {
    await loadRealFonts();
    Uint8List png(int width, int height) => Uint8List.fromList(
      img.encodePng(img.Image(width: width, height: height)),
    );
    photo = png(1600, 900);
    wide = png(2100, 900);
  });

  const phone = Size(844, 390);
  const bar = 48.0;
  const cutout = 32.0;
  const left = FakeViewPadding(top: 24, left: bar);
  const right = FakeViewPadding(top: 24, right: bar);
  // The side rail's width beside a bar on the left (the bar, then the rail).
  const railWithBar = 125.0;
  const visibleRight = 844.0 - bar;

  /// The app (real router and shell) in a [size] window with [padding] as
  /// Android reports its bars, in [locale], with [models]: none, one chat
  /// model or one image model.
  Future<ProviderContainer> pumpApp(
    WidgetTester tester, {
    Size size = phone,
    required FakeViewPadding padding,
    Locale locale = _en,
    _Models models = _Models.chat,
    List<Override> overrides = const [],
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = padding;
    tester.view.viewPadding = padding;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues(
      models == _Models.none ? {} : {'k1': 'sk-test'},
    );
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final repo = ProviderRepo(db);
    if (models != _Models.none) {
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
        models == _Models.chat
            ? const ent.Model(
                id: 'm1',
                providerId: 'p1',
                apiName: 'gpt-test',
                displayName: 'GPT Test',
                caps: ent.ModelCapabilities(vision: true),
                tagIds: [],
              )
            : const ent.Model(
                id: 'm2',
                providerId: 'p1',
                apiName: 'gpt-image-1',
                displayName: 'GPT Image',
                caps: ent.ModelCapabilities(imageGen: true, imageEdit: true),
                tagIds: [],
              ),
      );
    }
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        // No recorder or speech engine: Voice & speech reads this one.
        speechServiceProvider.overrideWithValue(TestSpeech(db)),
        ...overrides,
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    return container;
  }

  /// Lets the route's transition end, what it loads (a page's spinner, a
  /// picture) arrive, and the frame settle.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 30));
      if (i >= 4 && find.byType(CircularProgressIndicator).evaluate().isEmpty) {
        break;
      }
    }
    await tester.pumpAndSettle();
  }

  Future<void> go(WidgetTester tester, ProviderContainer c, String to) async {
    c.read(routerProvider).go(to);
    await settle(tester);
  }

  Future<void> setPadding(WidgetTester tester, FakeViewPadding padding) async {
    tester.view.padding = padding;
    tester.view.viewPadding = padding;
    await tester.pumpAndSettle();
  }

  /// Every text and icon drawn in [page]'s body (under its top bar, on
  /// screen): none of it may reach into the bar at [side].
  void expectClearOfBar(WidgetTester tester, Finder page, AxisDirection side) {
    final under = <String>[];
    final body = find.descendant(of: page, matching: find.byType(RichText));
    for (final element in body.evaluate()) {
      if (element.findAncestorWidgetOfExactType<AppBar>() != null) continue;
      final box = element.renderObject! as RenderBox;
      if (!box.hasSize || !box.attached || box.size.isEmpty) continue;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      if (rect.top >= phone.height || rect.bottom <= 0) continue;
      final text = (element.widget as RichText).text.toPlainText();
      if (text.trim().isEmpty) continue;
      final inBar = side == AxisDirection.left
          ? rect.left < bar - 0.01
          : rect.right > visibleRight + 0.01;
      if (inBar) under.add('"$text" $rect');
    }
    expect(under, isEmpty, reason: 'under the side bar');
  }

  /// The centre of [page]'s title.
  double titleCentre(WidgetTester tester, Finder page) => tester
      .getRect(
        find
            .descendant(
              of: find.descendant(of: page, matching: find.byType(AppBar)),
              matching: find.byType(NavigationToolbar),
            )
            .first,
      )
      .center
      .dx;

  /// Providers & models' on-device models: SenseVoice and PP-OCRv6
  /// installed, Qwen3 ASR downloading.
  List<Override> onDevice() {
    OrtSupport.debugOverride(true);
    addTearDown(() => OrtSupport.debugOverride(null));
    return [
      speechCatalogProvider.overrideWith((ref) async => _speechCatalog()),
      ocrCatalogProvider.overrideWith((ref) async => _ocrCatalog()),
      ocrInstallReadinessProvider.overrideWith(
        (ref) async => const ModelReadinessState.ready(),
      ),
      unusedSpeechModelsProvider.overrideWith((ref) async => const []),
      modelDownloadCoordinatorProvider.overrideWith(_Downloading.new),
    ];
  }

  /// The [page]'s parts on screen: those of [matching] that start above the
  /// window's foot.
  List<Rect> onScreen(WidgetTester tester, Finder page, Finder matching) => [
    for (final element
        in find.descendant(of: page, matching: matching).evaluate())
      if (element.renderObject case final RenderBox box
          when box.hasSize && box.attached)
        if ((box.localToGlobal(Offset.zero) & box.size) case final rect
            when rect.top < phone.height && rect.bottom > 0)
          rect,
  ];

  group('XC-51: Settings pages pushed over the shell keep clear of a side '
      'bar', () {
    for (final (name, route, type) in [
      ('General', '/settings/general', GeneralSettingsScreen),
      ('Voice & speech', '/settings/voice', VoiceSettingsScreen),
      ('Providers & models', '/settings/providers', ProvidersScreen),
      ('Web search', '/settings/search', WebSearchSettingsScreen),
      ('Notifications', '/settings/notifications', NotificationsScreen),
      ('About', '/settings/about', AboutSettingsScreen),
    ]) {
      for (final side in [AxisDirection.left, AxisDirection.right]) {
        testWidgets('$name, bar on the ${side.name}', (tester) async {
          final c = await pumpApp(
            tester,
            padding: side == AxisDirection.left ? left : right,
            overrides: type == ProvidersScreen ? onDevice() : const [],
          );
          await go(tester, c, route);
          final page = find.byType(type);
          expect(page, findsOneWidget);
          // Before: the cards ran 24-820 with the bar on the right (General's
          // "14.0" to 804, Web search's arrows at 788-804) and from 24 with
          // it on the left, their icons under it.
          expectClearOfBar(tester, page, side);
          final cards = onScreen(tester, page, find.byType(SettingsCard));
          expect(cards, isNotEmpty);
          for (final card in cards) {
            if (side == AxisDirection.left) {
              expect(card.left, greaterThanOrEqualTo(bar + 24 - 0.5));
            } else {
              expect(card.right, lessThanOrEqualTo(visibleRight - 24 + 0.5));
            }
          }
          // The page's cards centre under its title.
          final outer = cards.reduce((a, b) => a.width >= b.width ? a : b);
          expect(
            outer.center.dx,
            moreOrLessEquals(titleCentre(tester, page), epsilon: 0.5),
          );
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('Providers & models: every details button lines up 16 px '
        'inside its card beside a bar on the right (REG-247 line 13)', (
      tester,
    ) async {
      final c = await pumpApp(tester, padding: right, overrides: onDevice());
      await go(tester, c, '/settings/providers');
      final l10n = _l10n(_en);
      final gaps = <String, double>{};
      final rights = <String, double>{};
      for (final name in [
        'SenseVoice',
        'Qwen3 ASR',
        OcrModelCatalog.ppOcrV6.displayName,
      ]) {
        final title = find.text(name);
        final list = find
            .descendant(
              of: find.byType(ProvidersScreen),
              matching: find.byType(Scrollable),
            )
            .first;
        for (var i = 0; i < 30 && title.evaluate().isEmpty; i++) {
          await tester.drag(list, const Offset(0, -150));
          await tester.pumpAndSettle();
        }
        expect(title, findsWidgets, reason: name);
        await tester.ensureVisible(title.first);
        await tester.pumpAndSettle();
        final card = find
            .ancestor(of: title.first, matching: find.byType(SettingsCard))
            .first;
        final button = tester.getRect(
          find.descendant(
            of: card,
            matching: findTooltip(l10n.modelActionViewDetails),
          ),
        );
        gaps[name] = tester.getRect(card).right - button.right;
        rights[name] = button.right;
        // Qwen3 ASR shows its download, checked while its row is built: the
        // list builds only the rows near its view.
        if (name == 'Qwen3 ASR') {
          expect(find.byType(LinearProgressIndicator), findsWidgets);
        }
      }
      // Before: installed models' buttons ended at 764 (56 px inside their
      // cards), the downloading model's at 804, under the bar.
      for (final name in gaps.keys) {
        expect(gaps[name], moreOrLessEquals(16, epsilon: 0.5), reason: name);
        expect(rights[name], lessThanOrEqualTo(visibleRight), reason: name);
      }
    });
  });

  group(
    'XC-51: Lookup, Convert, Scribe and the Tools page beside the rail',
    () {
      for (final (name, route, type, anchor) in [
        (
          'Lookup',
          '/tools/dictionary',
          DictionaryScreen,
          find.byType(TextField),
        ),
        ('Convert', '/tools/convert', ConvertScreen, find.byType(TextField)),
        ('Scribe', '/tools/summarize', ScribeScreen, find.byType(TextField)),
        ('the Tools page', '/tools', ToolsHubScreen, find.byType(ToolTile)),
      ]) {
        testWidgets('$name keeps clear of a bar on the right, and a bar on the '
            'left is not added twice', (tester) async {
          final c = await pumpApp(
            tester,
            padding: right,
            // Convert's rates offline: nothing is fetched.
            overrides: type == ConvertScreen
                ? [
                    currencyCatalogProvider.overrideWith(
                      _OfflineCurrencies.new,
                    ),
                    currencyControllerProvider.overrideWith(
                      MockCurrencyController.new,
                    ),
                    fxHistoryControllerProvider.overrideWith(
                      MockFxHistoryController.new,
                    ),
                  ]
                : const [],
          );
          await go(tester, c, route);
          final page = find.byType(type);
          expect(page, findsOneWidget);
          if (type == ScribeScreen) {
            await openListSearch(tester);
            await tester.pumpAndSettle();
            // Its search field and the new note's card under it (Rewrite and
            // Delete) centre under the title (before: 460.5 under 436.5, the
            // card to 828).
            expect(find.text(_l10n(_en).scribeModeRewrite), findsWidgets);
            expect(
              tester
                  .getRect(
                    find.descendant(
                      of: page,
                      matching: find.byType(HistorySearchField),
                    ),
                  )
                  .center
                  .dx,
              moreOrLessEquals(titleCentre(tester, page), epsilon: 0.5),
            );
          }
          // Before: Look up at 780-828, Convert's To field and arrow to 824,
          // the Tools page's last column to 820.
          expectClearOfBar(tester, page, AxisDirection.right);
          if (type == ToolsHubScreen) {
            final tiles = onScreen(tester, page, find.byType(ToolTile));
            expect(tiles, isNotEmpty);
            for (final tile in tiles) {
              expect(
                tile.right,
                lessThanOrEqualTo(visibleRight - ToolsHubScreen.pad + 0.5),
              );
            }
          }
          final first = find.descendant(of: page, matching: anchor).first;
          final gap = tester.getRect(first).left - tester.getRect(page).left;

          await setPadding(tester, left);
          // The rail (and its grey) takes the bar; the page starts past both
          // and its content as without a bar on that side.
          expect(tester.getRect(page).left, moreOrLessEquals(railWithBar));
          expect(
            tester.getRect(first).left - tester.getRect(page).left,
            moreOrLessEquals(gap),
          );
          expect(tester.takeException(), isNull);
        });
      }
    },
  );

  /// Pushes [page] on the navigator of the tab showing [tab], as its
  /// buttons do, and lets its picture decode.
  Future<void> pushOn(WidgetTester tester, Type tab, Widget page) async {
    unawaited(
      Navigator.of(
        tester.element(find.byType(tab)),
      ).push(MaterialPageRoute<void>(builder: (_) => page)),
    );
    await settle(tester);
  }

  /// The Annotate editor's canvas, which centres the picture in it.
  Finder canvas() => find.descendant(
    of: find.byType(AnnotationEditor),
    matching: find.byWidgetPredicate(
      (w) =>
          w is CustomPaint &&
          w.painter.runtimeType.toString() == '_EditorPainter',
    ),
  );

  testWidgets('XC-51: the Annotate editor\'s picture centres under its title '
      'beside a bar on the right, and is as before with it on the left', (
    tester,
  ) async {
    final c = await pumpApp(tester, padding: right, models: _Models.image);
    await go(tester, c, '/draw');
    await pushOn(tester, DrawScreen, AnnotationEditor(imageBytes: photo));
    final page = find.byType(AnnotationEditor);
    expect(canvas(), findsOneWidget);
    // Before: 460.5 under a title at 436.5.
    expect(titleCentre(tester, page), moreOrLessEquals(436.5));
    expect(tester.getCenter(canvas()).dx, moreOrLessEquals(436.5));
    expect(tester.getRect(canvas()).right, moreOrLessEquals(visibleRight));
    expectClearOfBar(tester, page, AxisDirection.right);

    await setPadding(tester, left);
    expect(tester.getRect(page).left, moreOrLessEquals(railWithBar));
    expect(
      tester.getCenter(canvas()).dx,
      moreOrLessEquals((railWithBar + phone.width) / 2),
    );
  });

  group('UNC-220: the shared picture viewer keeps clear of a side bar', () {
    Finder picture() => find.descendant(
      of: find.byType(ImageViewerPage),
      matching: find.byType(Image),
    );
    Finder zoom() => find.descendant(
      of: find.byType(ImageViewerPage),
      matching: find.byType(InteractiveViewer),
    );

    testWidgets('a Chat photo centres on the visible area, its pinch-zoom '
        'inside it', (tester) async {
      await pumpApp(tester, padding: right);
      await pushOn(tester, ChatScreen, ImageViewerPage(bytes: photo));
      // Before: drawn 184.9-736.1, centred on 460.5.
      expect(tester.getCenter(picture()).dx, moreOrLessEquals(436.5));
      expect(
        titleCentre(tester, find.byType(ImageViewerPage)),
        moreOrLessEquals(436.5),
      );
      // Pinch-zoom draws within the viewer's box, inside the visible area.
      final area = tester.getRect(zoom());
      expect(area.left, greaterThanOrEqualTo(77));
      expect(area.right, lessThanOrEqualTo(visibleRight));
    });

    testWidgets('a wide Draw reference ends at the bar on the right', (
      tester,
    ) async {
      final c = await pumpApp(tester, padding: right, models: _Models.image);
      await go(tester, c, '/draw');
      await pushOn(
        tester,
        DrawScreen,
        ImageViewerPage(bytes: wide, onAnnotate: () {}),
      );
      // Before: 98.8-822.2, 26 px under the bar.
      final rect = tester.getRect(picture());
      expect(rect.left, moreOrLessEquals(77, epsilon: 0.5));
      expect(rect.right, moreOrLessEquals(visibleRight, epsilon: 0.5));
      expect(rect.width, moreOrLessEquals(719, epsilon: 0.5));
      // Pinch-zoom stays in the same area.
      final area = tester.getRect(zoom());
      expect(area.left, moreOrLessEquals(rect.left, epsilon: 0.5));
      expect(area.right, moreOrLessEquals(rect.right, epsilon: 0.5));
    });

    testWidgets('beside a cutout on the right (the bar on the left) a wide '
        'reference ends at the cutout\'s strip', (tester) async {
      final c = await pumpApp(
        tester,
        padding: const FakeViewPadding(top: 24, left: bar, right: cutout),
        models: _Models.image,
      );
      await go(tester, c, '/draw');
      await pushOn(tester, DrawScreen, ImageViewerPage(bytes: wide));
      // Before: 125-844, into the cutout's strip.
      final rect = tester.getRect(picture());
      expect(rect.left, moreOrLessEquals(railWithBar, epsilon: 0.5));
      expect(rect.right, moreOrLessEquals(phone.width - cutout, epsilon: 0.5));
    });

    testWidgets('with a bar on the left the side rail takes it and the viewer '
        'is as before', (tester) async {
      await pumpApp(tester, padding: left);
      await pushOn(tester, ChatScreen, ImageViewerPage(bytes: photo));
      final page = tester.getRect(find.byType(ImageViewerPage));
      expect(page.left, moreOrLessEquals(railWithBar));
      expect(
        tester.getCenter(picture()).dx,
        moreOrLessEquals((page.left + phone.width) / 2),
      );
      final area = tester.getRect(zoom());
      expect(area.left, greaterThanOrEqualTo(page.left));
      expect(area.right, lessThanOrEqualTo(phone.width));
    });
  });

  group('REG-247.22: an empty Chat or Draw on a phone on its side', () {
    const small = Size(568, 320);
    const gesture = FakeViewPadding(top: 24, bottom: 24);
    const buttons = FakeViewPadding(top: 24, right: bar);

    Rect header(WidgetTester tester, Type screen) => tester.getRect(
      find
          .descendant(of: find.byType(screen), matching: find.byType(AppBar))
          .first,
    );

    Rect box(WidgetTester tester, Type screen) => tester.getRect(
      find.descendant(
        of: find.byType(screen),
        matching: find.byType(ComposerShell),
      ),
    );

    for (final (screen, locale, padding, nav) in [
      (ChatScreen, _en, gesture, 'gesture'),
      (ChatScreen, _zh, gesture, 'gesture'),
      (ChatScreen, _en, buttons, '3-button'),
      (DrawScreen, _en, gesture, 'gesture'),
      (DrawScreen, _zh, buttons, '3-button'),
    ]) {
      testWidgets('at 568×320 without a model shows Providers & models whole '
          'above the box: $screen, ${locale.languageCode}, $nav navigation', (
        tester,
      ) async {
        final c = await pumpApp(
          tester,
          size: small,
          padding: padding,
          locale: locale,
          models: _Models.none,
        );
        if (screen == DrawScreen) await go(tester, c, '/draw');
        final button = tester.getRect(
          find.descendant(
            of: find.byType(screen),
            matching: find.byType(ModelSetupButton),
          ),
        );
        // Before: under a header to 133 (gesture: 86-134; 3-button:
        // 110-158).
        expect(button.top, greaterThanOrEqualTo(header(tester, screen).bottom));
        expect(button.bottom, lessThanOrEqualTo(box(tester, screen).top));
        expect(tester.takeException(), isNull);
      });
    }

    for (final (screen, models, locale, name) in [
      (ChatScreen, _Models.chat, _en, 'GPT Test'),
      (DrawScreen, _Models.image, _zh, 'GPT Image'),
    ]) {
      testWidgets('at 568×320 with a model keeps its model row: $screen, '
          '${locale.languageCode}, gesture navigation', (tester) async {
        final c = await pumpApp(
          tester,
          size: small,
          padding: gesture,
          locale: locale,
          models: models,
        );
        if (screen == DrawScreen) await go(tester, c, '/draw');
        final bar = header(tester, screen);
        final model = tester.getRect(
          find
              .descendant(
                of: find.byType(screen),
                matching: find.text(name, findRichText: true),
              )
              .first,
        );
        expect(model.top, greaterThanOrEqualTo(bar.top));
        expect(model.bottom, lessThanOrEqualTo(bar.bottom));
        if (screen == ChatScreen) {
          expect(findTooltip(_l10n(locale).chatIncognito), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      });
    }

    // The sweep from 320 to 480 px tall, 568 and 600 px wide, every case
    // here at every height, is REG-247.40's in support/reg247_40_sweeps.dart,
    // whose checks are stricter: it keeps the button whole where this one
    // let a header with room pass.
  });
}
