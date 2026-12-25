import 'dart:ui' show Tristate;

import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speaker.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:buddy/features/settings/web_search_settings_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/search/search_service_provider.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:buddy/ui/widgets/model_tags_dialog.dart';
import 'package:buddy/ui/widgets/pill_list_editor.dart';
import 'package:buddy/ui/widgets/scroll_when_short.dart';
import 'package:buddy/ui/widgets/tag_color_swatch.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

// The tenth review's UI cards for Providers & models, the speech and OCR model
// cards, the Speakers block and Web search (owner, 2026-11-11, recommended
// options): REG-243, REG-247 lines 11-14 and 35, SET-30, SET-31, SET-32.
//
// Text is drawn in the SDK's Roboto, as on a phone: where words wrap, and
// whether a name fits, depends on the font.

const _en = Locale('en');
const _zh = Locale('zh');

/// Twelve models from one provider; a search for "zzzz" matches none.
class _Models extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(
    providers: const [
      ent.Provider(
        id: 'p',
        name: 'OpenAI',
        kind: ProviderKind.openai,
        baseUrl: 'https://api.openai.com/v1',
        keyRef: 'k',
      ),
    ],
    models: [
      for (var i = 0; i < 12; i++)
        ent.Model(
          id: '${100 + i}',
          providerId: 'p',
          apiName: 'model-$i',
          displayName: 'Model $i',
        ),
    ],
  );
}

/// No models set up.
class _NoModels extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(models: []);
}

/// A provider list that fails to load.
class _Failing extends ProvidersController {
  @override
  Future<ProvidersState> build() async => throw StateError('disk refused');
}

/// One user tag, "Work".
class _WorkTag extends ProvidersController {
  @override
  Future<ProvidersState> build() async => const ProvidersState(
    tags: [ent.Tag(id: 'work', label: 'Work', colorValue: 0xFF1E88E5)],
  );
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

  /// The drawn lines of the text [finder] holds, on screen, each without its
  /// spaces' boxes (a wrapped line's last space takes no room in its
  /// centring).
  List<Rect> lines(WidgetTester tester, Finder finder) {
    final paragraph = tester.renderObject<RenderParagraph>(finder);
    final text = paragraph.text.toPlainText();
    final byLine = <double, Rect>{};
    for (var i = 0; i < text.length; i++) {
      if (text[i].trim().isEmpty) continue;
      for (final box in paragraph.getBoxesForSelection(
        TextSelection(baseOffset: i, extentOffset: i + 1),
      )) {
        final rect = MatrixUtils.transformRect(
          paragraph.getTransformTo(null),
          box.toRect(),
        );
        final key = rect.center.dy.roundToDouble();
        byLine[key] = byLine[key]?.expandToInclude(rect) ?? rect;
      }
    }
    return byLine.values.toList();
  }

  /// Each line of [finder]'s text is centred in [area] and at least [margin]
  /// from its sides.
  void expectCentredLines(
    WidgetTester tester,
    Finder finder,
    Rect area, {
    required double margin,
    required String what,
  }) {
    final drawn = lines(tester, finder);
    expect(drawn, isNotEmpty, reason: what);
    for (final line in drawn) {
      final left = line.left - area.left;
      final right = area.right - line.right;
      expect(left, greaterThanOrEqualTo(margin - 0.5), reason: '$what: $line');
      expect(right, greaterThanOrEqualTo(margin - 0.5), reason: '$what: $line');
      expect(left, closeTo(right, 1), reason: '$what is centred: $line');
    }
  }

  /// The widest piece of [finder]'s text that may not break (a word), as its
  /// paragraph draws it; measured with a space after it, so a text without
  /// one still gives its widest word.
  double longestWord(WidgetTester tester, Finder finder) {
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
    return longest;
  }

  /// [finder]'s text breaks only between words: its room is at least its
  /// longest word.
  void expectWholeWords(WidgetTester tester, Finder finder, String what) {
    final paragraph = tester.renderObject<RenderParagraph>(finder);
    expect(
      paragraph.constraints.maxWidth,
      greaterThanOrEqualTo(longestWord(tester, finder) - 0.01),
      reason: '$what must not break inside a word',
    );
  }

  group('REG-243: centred messages keep side margins at large text', () {
    /// Opens Chat's model picker in a 320 px phone at OS text ×2 and Buddy's
    /// Text size 20.
    Future<AppLocalizations> openPicker(
      WidgetTester tester,
      ProvidersController Function() models,
    ) async {
      phone(tester, const Size(320, 640), scale: 2);
      final c = ProviderContainer(
        overrides: [providersControllerProvider.overrideWith(models)],
      );
      addTearDown(c.dispose);
      await c.read(providersControllerProvider.future);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: l10nHost(
            Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppPickerSheet<void>(
                  context: context,
                  builder: (_) =>
                      ModelPickerSheet(currentRef: '', onSelected: (_) {}),
                ),
                child: const Text('open'),
              ),
            ),
            theme: AppTheme.light(themeSize: 20),
            scaffold: true,
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return AppLocalizations.delegate.load(_en);
    }

    testWidgets('"No matching models" is inset 16 px and centred', (
      tester,
    ) async {
      final l10n = await openPicker(tester, _Models.new);
      await tester.enterText(find.byType(TextField), 'zzzz');
      await tester.pumpAndSettle();
      final sheet = tester.getRect(find.byType(ModelPickerSheet));
      expectCentredLines(
        tester,
        find.text(l10n.modelSearchNoMatches),
        sheet,
        margin: 16,
        what: 'No matching models',
      );
    });

    testWidgets('the empty picker\'s message and button keep 16 px', (
      tester,
    ) async {
      final l10n = await openPicker(tester, _NoModels.new);
      final sheet = tester.getRect(find.byType(ModelPickerSheet));
      expectCentredLines(
        tester,
        find.text(l10n.modelNone),
        sheet,
        margin: 16,
        what: 'No models',
      );
      final button = tester.getRect(find.byType(FilledButton));
      expect(button.left - sheet.left, greaterThanOrEqualTo(16 - 0.5));
      expect(sheet.right - button.right, greaterThanOrEqualTo(16 - 0.5));
      // Its label's lines centred in the button.
      expectCentredLines(
        tester,
        find.descendant(
          of: find.byType(FilledButton),
          matching: find.text(l10n.providerTitle),
        ),
        button,
        margin: 0,
        what: 'the Providers & models label',
      );
    });

    testWidgets('Providers & models\' load error is padded and centred', (
      tester,
    ) async {
      phone(tester, const Size(320, 640), scale: 2);
      final c = ProviderContainer(
        overrides: [providersControllerProvider.overrideWith(_Failing.new)],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        l10nProviderHost(c, const ProvidersScreen(), theme: AppTheme.light()),
      );
      await tester.pumpAndSettle();
      final l10n = await AppLocalizations.delegate.load(_en);
      final error = find.text(l10n.modelCatalogLoadFailed);
      expect(lines(tester, error).length, greaterThan(1));
      expectCentredLines(
        tester,
        error,
        tester.getRect(find.byType(Scaffold)),
        // The empty state's padding.
        margin: 32,
        what: 'the load error',
      );
    });
  });

  /// Providers & models with [models], the speech catalog [speech], the OCR
  /// catalog [ocr] and downloads [downloads].
  Future<AppLocalizations> pumpProviders(
    WidgetTester tester, {
    ProvidersController Function() models = _WorkTag.new,
    List<CatalogEntry> speech = const [],
    List<OcrCatalogEntry> ocr = const [],
    ModelDownloadCoordinator Function()? downloads,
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
        if (downloads != null)
          modelDownloadCoordinatorProvider.overrideWith(downloads),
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

  /// The painted circle of the first colour.
  Rect firstCircle(WidgetTester tester) => tester.getRect(
    find.descendant(
      of: find.byType(TagColorSwatch).first,
      matching: find.byType(Material),
    ),
  );

  group('REG-247.11: the colour circles line up with what is above them', () {
    testWidgets('Manage tags: the first circle starts at the field', (
      tester,
    ) async {
      phone(tester, const Size(390, 844));
      final l10n = await pumpProviders(tester);
      await tester.tap(findTooltip(l10n.providerManageTags));
      await tester.pumpAndSettle();
      final field = tester.getRect(
        find.widgetWithText(TextField, l10n.providerNewTagLabel),
      );
      expect(firstCircle(tester).left, closeTo(field.left, 0.5));
      // The 48 px target is kept, and the circle still takes a tap.
      expect(
        tester.getSize(find.byType(TagColorSwatch).first),
        const Size(48, 48),
      );
      final second = find.byType(TagColorSwatch).at(1);
      await tester.tap(second);
      await tester.pump();
      expect(
        tester.getSemantics(second).flagsCollection.isSelected,
        Tristate.isTrue,
      );
    });

    testWidgets('a model\'s Tags dialog: the first circle starts at the '
        'heading', (tester) async {
      phone(tester, const Size(390, 844));
      await tester.pumpWidget(
        ProviderScope(
          child: l10nHost(
            Builder(
              builder: (context) => TextButton(
                onPressed: () => showModelTagsDialog(
                  context: context,
                  title: 'Tags',
                  initialSelected: const {},
                  tagsOf: (_) => const [
                    ent.Tag(id: 'work', label: 'Work', colorValue: 0xFF1E88E5),
                  ],
                  onCreateTag: (_, _, _) async {},
                ),
                child: const Text('open'),
              ),
            ),
            theme: AppTheme.light(),
            scaffold: true,
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final l10n = await AppLocalizations.delegate.load(_en);
      final heading = lines(tester, find.text(l10n.modelTagsCreateCustom));
      expect(firstCircle(tester).left, closeTo(heading.first.left, 1));
    });
  });

  group('REG-247.35: a tag\'s × says Delete, as its dialog does', () {
    for (final (locale, delete, remove) in [
      (_en, 'Delete Work', 'Remove Work'),
      (_zh, '删除 Work', '移除 Work'),
    ]) {
      testWidgets('in ${locale.languageCode}', (tester) async {
        phone(tester, const Size(390, 844));
        final semantics = tester.ensureSemantics();
        final l10n = await pumpProviders(tester, locale: locale);
        await tester.tap(findTooltip(l10n.providerManageTags));
        await tester.pumpAndSettle();
        // The tags' × moved into Manage tags' editor sheet (owner,
        // 2026-11-20, PILL-4 B).
        await tester.tap(findTooltip(l10n.providerEditTags));
        await tester.pumpAndSettle();
        expect(findTooltip(delete), findsOneWidget);
        expect(findTooltip(remove), findsNothing);
        // Screen readers hear the same.
        final data = tester
            .getSemantics(findTooltip(delete))
            .getSemanticsData();
        expect('${data.label}|${data.tooltip}', contains(delete));
        semantics.dispose();
      });
    }
  });

  group('REG-247.12: Browse\'s error scrolls in a short sheet', () {
    for (final (name, size, scale) in const [
      ('a phone on its side', Size(640, 360), 1.0),
      ('320 px at OS text ×2', Size(320, 640), 2.0),
    ]) {
      testWidgets('$name: no overflow, and Retry and Edit can be reached', (
        tester,
      ) async {
        phone(tester, size, scale: scale);
        var edits = 0;
        await tester.pumpWidget(
          l10nHost(
            Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppPickerSheet<void>(
                  context: context,
                  builder: (_) => BrowseModelsDialog(
                    provider: const ent.Provider(
                      id: 'p',
                      name: 'OpenAI',
                      kind: ProviderKind.openai,
                      baseUrl: 'https://api.openai.com/v1',
                      keyRef: 'k',
                    ),
                    existing: const {},
                    fetch: (_) async => throw StateError('The key was refused'),
                    onAdd: (_) async {},
                    onEdit: () async => edits++,
                  ),
                ),
                child: const Text('open'),
              ),
            ),
            theme: AppTheme.light(),
            scaffold: true,
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final l10n = await AppLocalizations.delegate.load(_en);
        final sheet = tester.getRect(find.byType(BrowseModelsDialog));
        for (final label in [l10n.actionRetry, l10n.providerEdit]) {
          final button = find.text(label);
          for (
            var i = 0;
            i < 40 &&
                (button.hitTestable().evaluate().isEmpty ||
                    tester.getRect(button).bottom > sheet.bottom);
            i++
          ) {
            await tester.drag(
              find.byType(ScrollWhenShort).last,
              const Offset(0, -40),
            );
            await tester.pumpAndSettle();
          }
          expect(
            tester.getRect(button).bottom,
            lessThanOrEqualTo(sheet.bottom + 0.5),
            reason: '$label is in the sheet',
          );
        }
        await tester.tap(find.text(l10n.providerEdit));
        await tester.pumpAndSettle();
        expect(edits, 1);
      });
    }
  });

  /// SenseVoice and Kokoro installed, Qwen3 ASR 1.7B interrupted, and Qwen3
  /// ASR (downloading, see [_Downloading]).
  List<CatalogEntry> speechCatalog() {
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
      entry('sherpa-qwen3-asr-1.7b', ModelDownloadStatus.failed),
      entry('sherpa-kokoro-multi-lang-v1_0', ModelDownloadStatus.ready),
    ];
  }

  /// PP-OCRv6, installed.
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

  /// The model card whose name is [name], scrolled into view.
  Future<Finder> modelCard(WidgetTester tester, String name) async {
    final title = find.text(name).first;
    await tester.scrollUntilVisible(
      title,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    return find.ancestor(of: title, matching: find.byType(SettingsCard)).first;
  }

  /// The details button's icon on [card].
  Rect details(WidgetTester tester, Finder card, AppLocalizations l10n) =>
      tester.getRect(
        find.descendant(
          of: find.descendant(
            of: card,
            matching: find.byWidgetPredicate(
              (w) =>
                  w is IconButton && w.tooltip == l10n.modelActionViewDetails,
            ),
          ),
          matching: find.byType(Icon),
        ),
      );

  group('SET-30: on a phone, a model card\'s controls take a row under its '
      'text', () {
    for (final (size, scale) in const [
      (Size(360, 780), 1.0),
      (Size(390, 844), 1.3),
    ]) {
      testWidgets('PP-OCRv6 installed at ${size.width.round()} px ×$scale: '
          'name on one line, summary in whole words', (tester) async {
        phone(tester, size, scale: scale);
        final l10n = await pumpProviders(tester, ocr: ocrCatalog());
        final card = await modelCard(
          tester,
          OcrModelCatalog.ppOcrV6.displayName,
        );
        final name = find.descendant(
          of: card,
          matching: find.text(OcrModelCatalog.ppOcrV6.displayName),
        );
        expect(lines(tester, name), hasLength(1));
        final summary = find.descendant(
          of: card,
          matching: find.textContaining(l10n.ocrModelPpOcrV6Summary),
        );
        expectWholeWords(tester, summary, 'the OCR summary');
        // Installed, Delete and details under the text.
        final below = tester.getRect(summary).bottom;
        expect(details(tester, card, l10n).top, greaterThanOrEqualTo(below));
        expect(
          tester
              .getRect(
                find.descendant(
                  of: card,
                  matching: find.text(l10n.modelStatusInstalled),
                ),
              )
              .top,
          greaterThanOrEqualTo(below),
        );
      });
    }

    testWidgets('SenseVoice installed and Qwen3 ASR 1.7B interrupted at '
        '320 px: names whole', (tester) async {
      phone(tester, const Size(320, 640));
      final l10n = await pumpProviders(tester, speech: speechCatalog());
      for (final name in ['SenseVoice', 'Qwen3 ASR 1.7B']) {
        final card = await modelCard(tester, name);
        expect(
          lines(tester, find.descendant(of: card, matching: find.text(name))),
          hasLength(1),
          reason: name,
        );
        final title = tester.getRect(
          find.descendant(of: card, matching: find.text(name)),
        );
        expect(details(tester, card, l10n).top, greaterThan(title.bottom));
      }
    });

    testWidgets('a wide card keeps its controls beside the text', (
      tester,
    ) async {
      phone(tester, const Size(1280, 800));
      final l10n = await pumpProviders(tester, ocr: ocrCatalog());
      final card = await modelCard(tester, OcrModelCatalog.ppOcrV6.displayName);
      final summary = tester.getRect(
        find.descendant(
          of: card,
          matching: find.textContaining(l10n.ocrModelPpOcrV6Summary),
        ),
      );
      final button = details(tester, card, l10n);
      expect(button.left, greaterThan(summary.right));
      expect(button.top, lessThan(summary.bottom));
    });
  });

  group('REG-247.13: every model card\'s details button is in one column', () {
    for (final width in [390.0, 1280.0]) {
      testWidgets('at ${width.round()} px, downloading or not', (tester) async {
        phone(tester, Size(width, 844));
        final l10n = await pumpProviders(
          tester,
          speech: speechCatalog(),
          ocr: ocrCatalog(),
          downloads: _Downloading.new,
        );
        final gaps = <String, double>{};
        for (final name in [
          'SenseVoice',
          'Qwen3 ASR',
          'Qwen3 ASR 1.7B',
          OcrModelCatalog.ppOcrV6.displayName,
        ]) {
          final card = await modelCard(tester, name);
          gaps[name] =
              tester.getRect(card).right - details(tester, card, l10n).right;
        }
        // Qwen3 ASR shows its download.
        expect(find.byType(LinearProgressIndicator), findsWidgets);
        for (final gap in gaps.values) {
          expect(gap, closeTo(gaps['SenseVoice']!, 0.5), reason: '$gaps');
        }
      });
    }
  });

  /// A cloud read-aloud model's Speakers block, [width] wide as in its
  /// editor: six speakers Alloy…Fable.
  Future<AppLocalizations> pumpSpeakers(
    WidgetTester tester,
    double width,
  ) async {
    phone(tester, Size(width + 200, 900));
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final scope = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(scope.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        scope,
        SingleChildScrollView(
          child: Center(
            child: SizedBox(
              width: width,
              child: SpeakersBlock(
                modelId: 'voices',
                initialSpeakers: [
                  for (final (i, name) in const [
                    'Alloy',
                    'Ash',
                    'Ballad',
                    'Coral',
                    'Echo',
                    'Fable',
                  ].indexed)
                    Speaker(
                      name: name,
                      voiceId: name.toLowerCase(),
                      gender: i.isEven
                          ? SpeakerGender.female
                          : SpeakerGender.male,
                      description: '',
                    ),
                ],
                onChanged: (_, _) {},
              ),
            ),
          ),
        ),
        theme: AppTheme.light(),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    return AppLocalizations.delegate.load(_en);
  }

  /// The painted highlight of the header button named [tooltip].
  Size highlight(WidgetTester tester, String tooltip) => tester.getSize(
    find
        .descendant(
          of: find.byWidgetPredicate(
            (w) => w is IconButton && w.tooltip == tooltip,
          ),
          matching: find.byType(Material),
        )
        .first,
  );

  testWidgets('REG-247.14: Edit speakers\' highlight is 32 px, as its '
      'neighbours\'', (tester) async {
    final l10n = await pumpSpeakers(tester, 420);
    final browse = highlight(tester, l10n.settingsVoiceBrowseVoices);
    expect(browse, const Size(32, 32));
    expect(highlight(tester, l10n.settingsVoiceImportTopVoices), browse);
    expect(highlight(tester, l10n.settingsVoiceEditSpeakers), browse);
  });

  // SET-31's in-place pills gave way to the shared pill editor's sheet
  // (owner, 2026-11-20): the window's width, at most 520 px, with its own
  // columns and rows.
  group('Edit speakers opens the shared editor, every name whole', () {
    for (final width in const [262.0, 420.0]) {
      testWidgets('from a $width px block', (tester) async {
        final l10n = await pumpSpeakers(tester, width);
        await tester.tap(findTooltip(l10n.settingsVoiceEditSpeakers));
        await tester.pumpAndSettle();
        expect(find.text(l10n.settingsVoiceEditSpeakers), findsOneWidget);
        for (final name in [
          'Alloy',
          'Ash',
          'Ballad',
          'Coral',
          'Echo',
          'Fable',
        ]) {
          final text = find.descendant(
            of: find.byType(PillListEditor),
            matching: find.text(name),
          );
          final paragraph = tester.renderObject<RenderParagraph>(text);
          expect(paragraph.didExceedMaxLines, isFalse, reason: '$name cut');
          final row = tester.getRect(
            find.ancestor(of: text, matching: find.byType(Material)).first,
          );
          expect(row.height, greaterThanOrEqualTo(48), reason: name);
          final remove = tester.getRect(findTooltip(l10n.removeNamed(name)));
          expect(row.right - remove.center.dx, closeTo(24, 0.5), reason: name);
        }
      });
    }
  });

  group('SET-32: Web search\'s names break only between words', () {
    /// Settings › Web search with Tavily holding a key, others keyless or
    /// without keys.
    Future<AppLocalizations> pumpWebSearch(
      WidgetTester tester,
      Size size,
      double scale,
    ) async {
      phone(tester, size, scale: scale);
      FlutterSecureStorage.setMockInitialValues({});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
        ],
      );
      addTearDown(c.dispose);
      await c.read(searchConfigRepoProvider).setKeys('tavily', ['k']);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const WebSearchSettingsScreen(),
          theme: AppTheme.light(),
        ),
      );
      await tester.pumpAndSettle();
      return AppLocalizations.delegate.load(_en);
    }

    /// Every engine card the list builds, scrolling through it.
    Future<void> eachCard(
      WidgetTester tester,
      Future<void> Function(Finder card) check,
    ) async {
      final seen = <String>{};
      final scrollable = find.byType(Scrollable).first;
      for (var i = 0; i < 60; i++) {
        for (final card in find.byType(SettingsCard).evaluate().toList()) {
          final f = find.byElementPredicate((e) => e == card);
          final name = tester
              .widgetList<Text>(
                find.descendant(of: f, matching: find.byType(Text)),
              )
              .first
              .data;
          if (name == null || !seen.add(name)) continue;
          await check(f);
        }
        final before = tester
            .state<ScrollableState>(scrollable)
            .position
            .pixels;
        await tester.drag(scrollable, const Offset(0, -200));
        await tester.pumpAndSettle();
        if (tester.state<ScrollableState>(scrollable).position.pixels ==
            before) {
          break;
        }
      }
      expect(seen.length, greaterThan(3), reason: 'engine cards seen: $seen');
    }

    for (final size in const [Size(320, 640), Size(360, 780)]) {
      testWidgets('${size.width.round()} px at OS text ×2', (tester) async {
        await pumpWebSearch(tester, size, 2);
        await eachCard(tester, (card) async {
          for (final text
              in tester
                  .widgetList<Text>(
                    find.descendant(of: card, matching: find.byType(Text)),
                  )
                  .toList()) {
            final data = text.data;
            if (data == null || data.isEmpty) continue;
            final f = find.descendant(of: card, matching: find.text(data));
            if (tester.renderObject<RenderParagraph>(f.first).maxLines == 1) {
              continue;
            }
            expectWholeWords(tester, f.first, '"$data"');
          }
        });
      });
    }

    testWidgets('390 px at default text: pills beside the names, one width, '
        'one right edge', (tester) async {
      await pumpWebSearch(tester, const Size(390, 844), 1);
      final l10n = await AppLocalizations.delegate.load(_en);
      final pills = <Rect>[];
      await eachCard(tester, (card) async {
        final label = find.descendant(
          of: card,
          matching: find.byWidgetPredicate(
            (w) =>
                w is Text &&
                (w.data == l10n.statusReady || w.data == l10n.statusOff),
          ),
        );
        if (label.evaluate().isEmpty) return;
        final pill = tester.getRect(
          find
              .ancestor(of: label.first, matching: find.byType(Container))
              .first,
        );
        final name = tester.getRect(
          find.descendant(of: card, matching: find.byType(Text)).first,
        );
        expect(pill.top, lessThan(name.bottom), reason: 'pill beside the name');
        pills.add(pill);
      });
      expect(pills, isNotEmpty);
      for (final p in pills) {
        expect(p.width, closeTo(pills.first.width, 0.01));
        expect(p.right, closeTo(pills.first.right, 0.01));
      }
    });
  });
}
