import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:buddy/ui/widgets/send_key_handler.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

// The eleventh review's settings cards (owner, 2026-11-12, recommended
// options): SET-34, REG-249.6, REG-249.10 and UNC-225.
//
// Text is drawn in the SDK's Roboto and Noto Sans CJK, as on a phone: where
// words wrap, and whether a name fits, depends on the font.

const _en = Locale('en');
const _zh = Locale('zh');

/// One OpenAI-compatible provider with four models, GPT-4.1 tagged Work.
class _FourModels extends ProvidersController {
  @override
  Future<ProvidersState> build() async => const ProvidersState(
    providers: [
      ent.Provider(
        id: 'p',
        name: 'My gateway',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://gateway.example/v1',
        keyRef: 'k',
      ),
    ],
    models: [
      ent.Model(
        id: 'm1',
        providerId: 'p',
        apiName: 'gpt-4.1',
        displayName: 'GPT-4.1',
        tagIds: ['work'],
      ),
      ent.Model(
        id: 'm2',
        providerId: 'p',
        apiName: 'gpt-image-1',
        displayName: 'GPT Image 1',
      ),
      ent.Model(
        id: 'm3',
        providerId: 'p',
        apiName: 'claude-sonnet-4-20250514',
        displayName: 'Claude Sonnet 4',
      ),
      ent.Model(
        id: 'm4',
        providerId: 'p',
        apiName: 'qwen3-235b-a22b-instruct-2507',
        displayName: 'Qwen3 235B A22B Instruct 2507',
      ),
    ],
    tags: [ent.Tag(id: 'work', label: 'Work', colorValue: 0xFF1E88E5)],
  );
}

/// No providers or models.
class _Empty extends ProvidersController {
  @override
  Future<ProvidersState> build() async => const ProvidersState();
}

void main() {
  setUpAll(loadRealFonts);

  /// A phone window of [size] with a 24 px status bar, at OS text [scale].
  void phone(WidgetTester tester, Size size, {double scale = 1}) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  /// How many lines the text [finder] holds is drawn in.
  int lineCount(WidgetTester tester, Finder finder) {
    final paragraph = tester.renderObject<RenderParagraph>(finder);
    final text = paragraph.text.toPlainText();
    final tops = <double>{};
    for (final box in paragraph.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: text.length),
    )) {
      tops.add(box.top.roundToDouble());
    }
    return tops.length;
  }

  /// [finder]'s text breaks only between words: its room is at least its
  /// longest word.
  void expectWholeWords(WidgetTester tester, Finder finder, String what) {
    final paragraph = tester.renderObject<RenderParagraph>(finder);
    final painter = TextPainter(
      text: TextSpan(
        style: paragraph.text.style,
        children: [
          paragraph.text,
          const TextSpan(text: ' '),
        ],
      ),
      textDirection: paragraph.textDirection,
      textScaler: paragraph.textScaler,
      locale: paragraph.locale,
    )..layout();
    final longest = painter.minIntrinsicWidth;
    painter.dispose();
    expect(
      paragraph.constraints.maxWidth,
      greaterThanOrEqualTo(longest - 0.01),
      reason: '$what must not break inside a word',
    );
  }

  /// Providers & models with [models] and the on-device catalogs [speech]
  /// and [ocr].
  Future<AppLocalizations> pumpProviders(
    WidgetTester tester, {
    ProvidersController Function() models = _FourModels.new,
    List<CatalogEntry> speech = const [],
    List<OcrCatalogEntry> ocr = const [],
    Locale locale = _en,
  }) async {
    FlutterSecureStorage.setMockInitialValues({});
    OrtSupport.debugOverride(true);
    addTearDown(() => OrtSupport.debugOverride(null));
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
        providersControllerProvider.overrideWith(models),
        speechCatalogProvider.overrideWith((ref) async => speech),
        ocrCatalogProvider.overrideWith((ref) async => ocr),
        ocrInstallReadinessProvider.overrideWith(
          (ref) async => ocr.isNotEmpty && ocr.first.download?.isReady == true
              ? const ModelReadinessState.ready()
              : const ModelReadinessState.missing(),
        ),
        unusedSpeechModelsProvider.overrideWith((ref) async => const []),
      ],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const ProvidersScreen(),
        theme: AppTheme.light(),
        locale: locale,
      ),
    );
    await tester.pumpAndSettle();
    return AppLocalizations.delegate.load(locale);
  }

  /// The card whose title is [name], scrolled into view.
  Future<Finder> card(WidgetTester tester, String name) async {
    final title = find.text(name).first;
    await tester.scrollUntilVisible(
      title,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    return find.ancestor(of: title, matching: find.byType(SettingsCard)).first;
  }

  /// Opens My gateway's card and returns it.
  Future<Finder> openGateway(WidgetTester tester) async {
    await tester.tap(find.text('My gateway'));
    await tester.pumpAndSettle();
    return card(tester, 'My gateway');
  }

  /// The model row's tile whose name is [name].
  Finder modelTile(String name) =>
      find.ancestor(of: find.text(name), matching: find.byType(ListTile)).first;

  /// The Tags, Edit model and Remove model buttons of the model row whose tile
  /// is [tile]: of each, the first whose centre is below the tile's top.
  List<Rect> buttonsOf(WidgetTester tester, AppLocalizations l10n, Rect tile) {
    Rect first(String tooltip) {
      final rects =
          find
              .byWidgetPredicate((w) => w is IconButton && w.tooltip == tooltip)
              .evaluate()
              .map((e) => tester.getRect(find.byWidget(e.widget)))
              .where((r) => r.center.dy > tile.top)
              .toList()
            ..sort((a, b) => a.top.compareTo(b.top));
      return rects.first;
    }

    return [
      first(l10n.modelActionTags),
      first(l10n.modelActionEdit),
      first(l10n.modelActionRemove),
    ];
  }

  group('SET-34: on a phone, a model\'s buttons take a row under its name', () {
    const names = ['GPT-4.1', 'GPT Image 1', 'Claude Sonnet 4'];
    const apiNames = [
      'gpt-4.1',
      'gpt-image-1',
      'claude-sonnet-4-20250514',
      'qwen3-235b-a22b-instruct-2507',
    ];
    const qwen = 'Qwen3 235B A22B Instruct 2507';

    for (final (width, locale) in const [
      (320.0, _en),
      (320.0, _zh),
      (360.0, _en),
      (390.0, _en),
    ]) {
      testWidgets('${width.round()} px, ${locale.languageCode}: every name and '
          'API name whole, the buttons under it', (tester) async {
        phone(tester, Size(width, 1000));
        final l10n = await pumpProviders(tester, locale: locale);
        final gateway = await openGateway(tester);
        final cardRect = tester.getRect(gateway);
        for (final name in [...names, ...apiNames]) {
          final text = find.descendant(of: gateway, matching: find.text(name));
          expect(lineCount(tester, text), 1, reason: name);
        }
        expectWholeWords(
          tester,
          find.descendant(of: gateway, matching: find.text(qwen)),
          qwen,
        );
        expectWholeWords(
          tester,
          find.descendant(of: gateway, matching: find.text('Work')),
          'the Work tag',
        );
        for (final name in [...names, qwen]) {
          final tile = tester.getRect(modelTile(name));
          final buttons = buttonsOf(tester, l10n, tile);
          for (final b in buttons) {
            expect(
              b.top,
              greaterThanOrEqualTo(tile.bottom - 0.5),
              reason: name,
            );
            // The 48 px targets stay.
            expect(b.size, const Size(48, 48), reason: name);
          }
          // In a row, right-aligned 16 px inside the card, where the side
          // buttons ended.
          expect(buttons[1].left, closeTo(buttons[0].right, 0.5));
          expect(buttons[2].left, closeTo(buttons[1].right, 0.5));
          expect(buttons[2].right, closeTo(cardRect.right - 16, 0.5));
        }
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('a wide card keeps the buttons beside the name', (
      tester,
    ) async {
      phone(tester, const Size(1280, 1000));
      final l10n = await pumpProviders(tester);
      final gateway = await openGateway(tester);
      for (final (name, api) in const [
        ('GPT-4.1', 'gpt-4.1'),
        ('Claude Sonnet 4', 'claude-sonnet-4-20250514'),
      ]) {
        final tile = tester.getRect(modelTile(name));
        final apiRect = tester.getRect(
          find.descendant(of: gateway, matching: find.text(api)),
        );
        for (final b in buttonsOf(tester, l10n, tile)) {
          expect(b.bottom, lessThanOrEqualTo(tile.bottom + 0.5), reason: name);
          expect(b.left, greaterThan(apiRect.right), reason: name);
          expect(b.size, const Size(48, 48), reason: name);
        }
      }
    });
  });

  group('REG-249.6: a model card\'s text keeps 16 px on the right while its '
      'controls are under it', () {
    List<CatalogEntry> speechCatalog() {
      final model = SpeechModelCatalog.byId('sherpa-sensevoice-int8')!;
      return [
        CatalogEntry(
          model: model,
          download: ModelDownload(
            modelId: model.id,
            downloadUrl: model.downloadUrl,
            status: ModelDownloadStatus.ready,
            downloadedBytes: 4096,
          ),
        ),
      ];
    }

    List<OcrCatalogEntry> ocrCatalog() => [
      OcrCatalogEntry(
        model: OcrModelCatalog.ppOcrV6,
        download: ModelDownload(
          modelId: OcrModelCatalog.ppOcrV6.id,
          downloadUrl: '',
          status: ModelDownloadStatus.ready,
        ),
      ),
    ];

    /// The room from the end of [name]'s card's text column to the card's
    /// right edge.
    Future<double> rightRoom(WidgetTester tester, String name) async {
      final modelCard = await card(tester, name);
      final title = find.descendant(of: modelCard, matching: find.text(name));
      final paragraph = tester.renderObject<RenderParagraph>(title);
      return tester.getRect(modelCard).right -
          (tester.getRect(title).left + paragraph.constraints.maxWidth);
    }

    for (final locale in const [_en, _zh]) {
      testWidgets('320 px, ${locale.languageCode}: speech and OCR', (
        tester,
      ) async {
        phone(tester, const Size(320, 640));
        await pumpProviders(
          tester,
          models: _Empty.new,
          speech: speechCatalog(),
          ocr: ocrCatalog(),
          locale: locale,
        );
        for (final name in [
          'SenseVoice',
          OcrModelCatalog.ppOcrV6.displayName,
        ]) {
          expect(await rightRoom(tester, name), closeTo(16, 0.5), reason: name);
        }
      });
    }

    testWidgets('a wide card, controls beside the text, keeps 8 px', (
      tester,
    ) async {
      phone(tester, const Size(1280, 800));
      await pumpProviders(
        tester,
        models: _Empty.new,
        speech: speechCatalog(),
        ocr: ocrCatalog(),
      );
      for (final name in ['SenseVoice', OcrModelCatalog.ppOcrV6.displayName]) {
        final modelCard = await card(tester, name);
        final tile = tester.widget<ListTile>(
          find.descendant(of: modelCard, matching: find.byType(ListTile)).first,
        );
        expect(
          tile.contentPadding!.resolve(TextDirection.ltr).right,
          8,
          reason: name,
        );
      }
    });
  });

  group('REG-249.10: General\'s Modifier key pill grows to its longest '
      'option', () {
    /// General in a 1280×800 window at OS text [scale] and Text size
    /// [textSize], with Enter set to send so the Modifier key shows.
    Future<Finder> pumpGeneral(
      WidgetTester tester, {
      double scale = 1,
      double textSize = 14,
    }) async {
      phone(tester, const Size(1280, 800), scale: scale);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const GeneralSettingsScreen(),
          theme: AppTheme.light(themeSize: textSize),
        ),
      );
      await tester.pumpAndSettle();
      final send = find.descendant(
        of: find.byType(SegmentedButton<bool>),
        matching: find.text('Send message'),
      );
      await tester.scrollUntilVisible(
        send,
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(send);
      await tester.pumpAndSettle();
      final pill = find.byType(MenuPickerField<SendModifier>);
      await tester.scrollUntilVisible(
        pill,
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      // Shift, the longest option, is the default.
      expect(
        find.descendant(of: pill, matching: find.text('Shift')),
        findsOneWidget,
      );
      return pill;
    }

    testWidgets('at the default text it stays 112 px', (tester) async {
      final pill = await pumpGeneral(tester);
      expect(tester.getSize(pill).width, 112);
    });

    for (final (scale, textSize) in const [(2.0, 14.0), (1.3, 20.0)]) {
      testWidgets('OS text ×$scale, Text size ${textSize.round()}: Shift whole '
          'on the pill and in its menu', (tester) async {
        final pill = await pumpGeneral(
          tester,
          scale: scale,
          textSize: textSize,
        );
        expect(tester.getSize(pill).width, greaterThan(112));
        final label = tester.renderObject<RenderParagraph>(
          find.descendant(of: pill, matching: find.text('Shift')),
        );
        expect(label.didExceedMaxLines, isFalse, reason: 'not "Sh…"');
        await tester.tap(pill);
        await tester.pumpAndSettle();
        for (final key in ['Ctrl', 'Shift', 'Alt']) {
          final row = find.text(key).last;
          expect(lineCount(tester, row), 1, reason: key);
          expectWholeWords(tester, row, '$key in the menu');
        }
      });
    }
  });

  group('UNC-225: Chinese spaces every verb from the name it names', () {
    test('Remove and History\'s Open, Rename and Delete', () {
      final zh = lookupAppLocalizations(_zh);
      expect(zh.removeNamed('Berlin'), '移除 Berlin');
      expect(zh.historyOpenNamed('Spanish verbs'), '打开 Spanish verbs');
      expect(zh.historyRenameNamed('Spanish verbs'), '重命名 Spanish verbs');
      expect(zh.historyDeleteNamed('Spanish verbs'), '删除 Spanish verbs');
      expect(zh.historyDeleteNamed('周末去杭州'), '删除 周末去杭州');
      // As the tag's × and the confirmation titles already were.
      expect(zh.deleteNamed('Work'), '删除 Work');
      expect(zh.confirmRemovalTitle('Work'), '移除 Work？');
      // English is unchanged.
      final en = lookupAppLocalizations(_en);
      expect(en.removeNamed('Berlin'), 'Remove Berlin');
      expect(en.historyDeleteNamed('Spanish verbs'), 'Delete Spanish verbs');
    });
  });
}
