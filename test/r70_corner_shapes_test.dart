import 'dart:async';
import 'dart:io';

import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/currency_catalog.dart';
import 'package:buddy/features/convert/currency_picker.dart';
import 'package:buddy/features/draw/image_viewer_page.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/models/ocr_readiness_notice.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/providers/ocr_models_section.dart';
import 'package:buddy/features/settings/backup/backup_export_screen.dart';
import 'package:buddy/features/settings/font_picker_sheet.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_image_viewer.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/services/fonts/system_fonts.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/image_viewer_button.dart';
import 'package:buddy/ui/widgets/markdown_remote_content.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';
import 'support/l10n_host.dart';
import 'support/ocr_tool_state.dart';

/// The owner's fourteenth-review "Square corners" choices (2026-11-15):
/// R1 A (the Font and Currency pickers' rows light up as 16 px rounded
/// rectangles), R6 A (three thin bars clipped to a pill), R7 A (a Markdown
/// table's outer corners at the code blocks' 8 px) and R8 A (a loaded web
/// image at 10 px; Translate's image panes and their focus ring at 16 px).
void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  /// [bar] is drawn clipped to a pill the bar's own size.
  void expectPill(WidgetTester tester, Finder bar) {
    final clip = find.ancestor(of: bar, matching: find.byType(ClipRRect)).first;
    expect(
      tester.widget<ClipRRect>(clip).borderRadius,
      BorderRadius.circular(999),
    );
    expect(tester.getRect(clip), tester.getRect(bar));
  }

  group('R1 A: the pickers\' rows light up as 16 px rounded rectangles', () {
    testWidgets('Font picker', (tester) async {
      phone(tester);
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          systemFontsProvider.overrideWith(
            (ref) async => const [SystemFont('Noto Serif')],
          ),
        ],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        l10nProviderHost(c, const Scaffold(body: FontPickerSheet())),
      );
      await tester.pumpAndSettle();
      for (final key in ['font-row:system', 'font-row:Noto Serif']) {
        final ink = tester.widget<InkWell>(
          find
              .descendant(
                of: find.byKey(ValueKey(key)),
                matching: find.byType(InkWell),
              )
              .first,
        );
        expect(ink.borderRadius, BorderRadius.circular(16), reason: key);
      }
    });

    testWidgets('Currency picker', (tester) async {
      phone(tester);
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          currencyCatalogProvider.overrideWith(_Catalog.new),
        ],
      );
      addTearDown(c.dispose);
      await tester.runAsync(() async {
        c.read(convertPrefsProvider);
        await pumpEventQueue();
      });
      await tester.pumpWidget(
        l10nProviderHost(c, const Scaffold(body: CurrencyPicker(value: 'USD'))),
      );
      await tester.pumpAndSettle();
      for (final code in ['USD', 'EUR']) {
        // The row's first ink is the one that selects (the pin follows it).
        final ink = tester.widget<InkWell>(
          find
              .descendant(
                of: find.byKey(ValueKey('currency-row-$code')),
                matching: find.byType(InkWell),
              )
              .first,
        );
        expect(ink.borderRadius, BorderRadius.circular(16), reason: code);
      }
    });
  });

  group('R6 A: thin bars with round ends', () {
    setUp(() => OrtSupport.debugOverride(true));
    tearDown(() => OrtSupport.debugOverride(null));

    const moving = DownloadProgress(
      phase: DownloadPhase.downloading,
      fraction: 0.42,
      receivedBytes: 42,
      totalBytes: 100,
    );

    void seedDownload(ProviderContainer c) =>
        c.read(modelDownloadCoordinatorProvider.notifier).state = {
          OcrModelCatalog.ppOcrV6.id: ModelDownloadState(
            displayName: OcrModelCatalog.ppOcrV6.displayName,
            progress: moving,
          ),
        };

    Future<void> frames(WidgetTester tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    testWidgets('the OCR download notice', (tester) async {
      phone(tester);
      final c = ProviderContainer(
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
      addTearDown(c.dispose);
      seedDownload(c);
      await tester.pumpWidget(l10nProviderHost(c, const OcrScreen()));
      await frames(tester);
      expectPill(
        tester,
        find.descendant(
          of: find.byType(OcrReadinessNotice),
          matching: find.byType(LinearProgressIndicator),
        ),
      );
    });

    testWidgets('Settings → Providers → OCR while it downloads', (
      tester,
    ) async {
      phone(tester);
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          unusedSpeechModelsProvider.overrideWith((ref) async => const []),
          speechCatalogProvider.overrideWith((ref) async => const []),
          ocrInstallReadinessProvider.overrideWith(
            (ref) async => const ModelReadinessState.missing(),
          ),
          ocrCatalogProvider.overrideWith(
            (ref) async => [
              OcrCatalogEntry(
                model: OcrModelCatalog.ppOcrV6,
                download: ModelDownload(
                  modelId: OcrModelCatalog.ppOcrV6.id,
                  downloadUrl: '',
                  status: ModelDownloadStatus.downloading,
                  downloadedBytes: 42,
                ),
              ),
            ],
          ),
        ],
      );
      addTearDown(c.dispose);
      seedDownload(c);
      await tester.pumpWidget(
        l10nProviderHost(c, const OcrModelsSection(), scaffold: true),
      );
      await frames(tester);
      expectPill(tester, find.byType(LinearProgressIndicator));
    });

    backupTestWidgets('Back up\'s history card while sizes load', (
      tester,
    ) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester, previewDelay: const Duration(seconds: 1));
      tester.view.physicalSize = const Size(390, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        await tester.pumpWidget(
          l10nProviderHost(fixture.container, const BackupExportScreen()),
        );
        await tester.pump();
      });
      await tester.pump();
      final bar = find.byType(LinearProgressIndicator);
      expect(bar, findsOneWidget);
      expectPill(tester, bar);
      await backupWait(tester, () => bar.evaluate().isEmpty);
    });
  });

  testWidgets('R7 A: a table\'s outer corners are the code blocks\' 8 px', (
    tester,
  ) async {
    await tester.pumpWidget(
      l10nHost(
        const Scaffold(
          body: AppMarkdown(
            data: '| Name | Size |\n|---|---|\n| Tea | 2 |\n| Cake | 3 |',
            fontSize: 16,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final border = tester.widget<Table>(find.byType(Table)).border!;
    expect(border.borderRadius, BorderRadius.circular(8));
    // The grid inside is as before: hairlines in the outline colour.
    final outline = Theme.of(
      tester.element(find.byType(Table)),
    ).colorScheme.outlineVariant;
    expect(border.horizontalInside, BorderSide(color: outline));
    expect(border.verticalInside, BorderSide(color: outline));
  });

  group('R8 A: rounded images', () {
    testWidgets('a web image, once loaded, has 10 px corners', (tester) async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = _ImageOverrides(_png(40, 30));
      addTearDown(() => HttpOverrides.global = previous);
      await tester.pumpWidget(
        l10nHost(
          const Scaffold(
            body: AppMarkdown(
              data: '![photo](https://example.com/photo.png)',
              fontSize: 16,
            ),
          ),
        ),
      );
      await tester.tap(find.byType(ActionChip));
      for (var i = 0; i < 20 && find.byType(Image).evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      final image = find.descendant(
        of: find.byType(MarkdownRemoteImage),
        matching: find.byType(Image),
      );
      expect(image, findsOneWidget);
      final clip = find
          .ancestor(of: image, matching: find.byType(ClipRRect))
          .first;
      expect(
        tester.widget<ClipRRect>(clip).borderRadius,
        BorderRadius.circular(10),
      );
      expect(tester.getRect(clip), tester.getRect(image));
    });

    /// The rect [raw] draws its picture in (contained, centred), on screen.
    Rect pictureRect(WidgetTester tester, Finder raw) {
      final image = tester.widget<RawImage>(raw).image!;
      final box = tester.getRect(raw);
      final size = Size(image.width.toDouble(), image.height.toDouble());
      return Alignment.center.inscribe(
        applyBoxFit(BoxFit.contain, size, box.size).destination,
        box,
      );
    }

    /// [pane]'s clip, on screen, and its top-left corner's radius.
    (Rect, Radius) clipOf(WidgetTester tester, Finder pane) {
      final clip = find.descendant(of: pane, matching: find.byType(ClipRRect));
      expect(clip, findsWidgets, reason: 'the picture is clipped');
      final widget = tester.widget<ClipRRect>(clip.first);
      final box = tester.getRect(clip.first);
      final rrect =
          widget.clipper?.getClip(box.size) ??
          widget.borderRadius
              .resolve(TextDirection.ltr)
              .toRRect(Offset.zero & box.size);
      return (rrect.outerRect.shift(box.topLeft), rrect.tlRadius);
    }

    /// The picture's own rect is rounded at 16 px, and is the pane's own
    /// when the picture fills it ([fills]).
    void expectPictureRounded(
      WidgetTester tester,
      Finder pane,
      Finder raw, {
      required bool fills,
    }) {
      final picture = pictureRect(tester, raw);
      final (clip, radius) = clipOf(tester, pane);
      expect(radius, const Radius.circular(16));
      for (final (a, b) in [
        (clip.left, picture.left),
        (clip.top, picture.top),
        (clip.right, picture.right),
        (clip.bottom, picture.bottom),
      ]) {
        expect(a, closeTo(b, 1), reason: '$clip vs the picture $picture');
      }
      final box = tester.getRect(pane);
      expect(
        (picture.width - box.width).abs() < 1 &&
            (picture.height - box.height).abs() < 1,
        fills,
        reason: 'the picture ${fills ? 'fills' : 'is letterboxed in'} $box',
      );
    }

    /// A tap anywhere on [pane]'s box opens [viewer], as before the picture
    /// was rounded: 3 px inside its top-left corner (outside the rounded
    /// picture), and in the band beside a letterboxed picture (ChkUi70).
    Future<void> expectWholeBoxOpens(
      WidgetTester tester,
      Finder pane,
      Finder raw,
      Type viewer,
    ) async {
      final box = tester.getRect(pane);
      final picture = pictureRect(tester, raw);
      final spots = [
        box.topLeft + const Offset(3, 3),
        if (picture.top - box.top > 2)
          Offset(box.center.dx, (box.top + picture.top) / 2)
        else if (picture.left - box.left > 2)
          Offset((box.left + picture.left) / 2, box.center.dy),
      ];
      for (final at in spots) {
        await tester.tapAt(at);
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        final opened = find.byType(viewer);
        expect(opened, findsOneWidget, reason: 'a tap at $at in $box');
        Navigator.of(tester.element(opened)).pop();
        await tester.pumpAndSettle();
        expect(opened, findsNothing);
      }
    }

    for (final (size, png, fills) in [
      (const Size(390, 844), (1600, 400), false),
      (const Size(320, 640), (1600, 400), false),
      (const Size(1280, 800), (800, 600), true),
    ]) {
      testWidgets('Translate ${size.width.toInt()}: both panes round the '
          'picture ${fills ? 'that fills them' : 'inside them'}', (
        tester,
      ) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        // One attachment per case: the card keeps each one's shape.
        final id = 'picture-${png.$1}x${png.$2}-${size.width.toInt()}';
        final store = _Store(db)..images[id] = _png(png.$1, png.$2);
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            attachmentStoreProvider.overrideWithValue(store),
            translateControllerProvider.overrideWith(() => _Translations(id)),
            ocrReadinessProvider.overrideWithValue(
              const AsyncData(ModelReadinessState.ready()),
            ),
            ocrServiceProvider.overrideWithValue(
              OcrService(resolveModel: () async => null),
            ),
          ],
        );
        addTearDown(c.dispose);
        await tester.pumpWidget(l10nProviderHost(c, const TranslateScreen()));
        final source = find.byKey(const ValueKey('translate.source.card'));
        final target = find.byKey(const ValueKey('translate.target.card'));
        Finder raw(Finder pane) =>
            find.descendant(of: pane, matching: find.byType(RawImage));
        bool drawn(Finder pane) =>
            raw(pane).evaluate().isNotEmpty &&
            tester.widget<RawImage>(raw(pane).first).image != null;
        for (var i = 0; i < 100 && !(drawn(source) && drawn(target)); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        for (final pane in [source, target]) {
          expect(drawn(pane), isTrue);
          expect(
            tester.widget<ImageViewerButton>(pane).borderRadius,
            BorderRadius.circular(16),
          );
          expectPictureRounded(tester, pane, raw(pane).first, fills: fills);
          await expectWholeBoxOpens(
            tester,
            pane,
            raw(pane).first,
            TranslateImageViewer,
          );
        }
        // Gone before its container, with nothing of it left to run.
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      });
    }

    for (final (size, png, fills) in [
      (const Size(390, 844), (400, 40), false),
      (const Size(320, 640), (400, 40), false),
      (const Size(390, 844), (400, 300), true),
    ]) {
      testWidgets('OCR ${size.width.toInt()}, a ${png.$1}×${png.$2} '
          'picture: rounded ${fills ? 'as its box' : 'inside its box'}', (
        tester,
      ) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final bytes = _png(png.$1, png.$2);
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            ocrToolControllerProvider.overrideWith(() => _Ocr(bytes)),
            ocrReadinessProvider.overrideWithValue(
              const AsyncData(ModelReadinessState.ready()),
            ),
            ocrServiceProvider.overrideWithValue(
              OcrService(resolveModel: () async => null),
            ),
          ],
        );
        addTearDown(c.dispose);
        await tester.pumpWidget(l10nProviderHost(c, const OcrScreen()));
        final pane = find.byType(ImageViewerButton);
        final raw = find.descendant(of: pane, matching: find.byType(RawImage));
        for (var i = 0; i < 100; i++) {
          if (raw.evaluate().isNotEmpty &&
              tester.widget<RawImage>(raw).image != null) {
            break;
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        expectPictureRounded(tester, pane, raw, fills: fills);
        await expectWholeBoxOpens(tester, pane, raw, ImageViewerPage);
      });
    }
  });
}

/// OCR with a picture chosen, read.
class _Ocr extends OcrToolController {
  _Ocr(this.bytes);
  final Uint8List bytes;

  @override
  OcrToolState build() =>
      ocrToolStateOf(imageBytes: bytes, phase: OcrPhase.done);
}

Uint8List _png(int width, int height) =>
    Uint8List.fromList(img.encodePng(img.Image(width: width, height: height)));

class _Catalog extends CurrencyCatalog {
  @override
  List<String> build() => ['CNY', 'EUR', 'USD'];
}

class _Store extends AttachmentStore {
  _Store(super.db);
  final images = <String, Uint8List>{};

  @override
  Future<Uint8List?> bytesOf(String id) => SynchronousFuture(images[id]);

  @override
  Future<ImageSize?> dimensionsOf(String id) {
    final image = images[id];
    final decoded = image == null ? null : img.decodeImage(image);
    return SynchronousFuture(
      decoded == null ? null : ImageSize(decoded.width, decoded.height),
    );
  }
}

/// One translated picture: the source on the left, the translation over it
/// on the right.
class _Translations extends TranslateController {
  _Translations([this.attachmentId = 'picture']);
  final String attachmentId;

  @override
  TranslateState build() => TranslateState(
    imageEntries: [
      ImageEntry(
        id: 'card',
        attachmentId: attachmentId,
        phase: TranslatePhase.done,
        boxes: const [
          OcrBox(box: [0.1, 0.2, 0.6, 0.1], src: 'Hello', tgt: '你好'),
        ],
        resultText: '你好',
      ),
    ],
  );
}

/// Answers every request with [bytes] as a PNG, as a site serving the
/// picture would; the app's own fetcher (pinned addresses, redirects,
/// limits) runs on top unchanged.
class _ImageOverrides extends HttpOverrides {
  _ImageOverrides(this.bytes);
  final Uint8List bytes;

  @override
  HttpClient createHttpClient(SecurityContext? context) => _Client(bytes);
}

class _Client implements HttpClient {
  _Client(this.bytes);
  final Uint8List bytes;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _Request(bytes);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Request implements HttpClientRequest {
  _Request(this.bytes);
  final Uint8List bytes;

  @override
  Future<HttpClientResponse> close() async => _Response(bytes);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response(this.bytes);
  final Uint8List bytes;

  @override
  int get statusCode => 200;

  @override
  HttpHeaders get headers => _Headers();

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(bytes).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Headers implements HttpHeaders {
  @override
  ContentType? get contentType => ContentType('image', 'png');

  @override
  String? value(String name) => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
