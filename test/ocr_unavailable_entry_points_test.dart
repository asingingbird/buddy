import 'dart:io';

import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/image_picker_buttons.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/ocr_tool_state.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

class _FakePaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _FakePaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  setUp(() {
    final tempDir = Directory.systemTemp.createTempSync('ocr_test');
    addTearDown(() {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });
    PathProviderPlatform.instance = _FakePaths(tempDir.path);
  });
  testWidgets('OCR names the PP-OCRv6 download and disables image selection', (
    tester,
  ) async {
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ocrInstallReadinessProvider.overrideWith(
          (ref) => Future.value(const ModelReadinessState.missing()),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
    await tester.pumpAndSettle();

    expect(find.text('Download PP-OCRv6 model'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.descendant(
              of: find.byType(ChooseImageButton),
              matching: find.byType(FilledButton),
            ),
          )
          .onPressed,
      isNull,
    );
  });

  testWidgets('OCR download remedy routes and lands at PP-OCRv6 section', (
    tester,
  ) async {
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final repo = ProviderRepo(db);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        speechCatalogProvider.overrideWith((ref) => const []),
        ocrCatalogProvider.overrideWith(
          (ref) => const [OcrCatalogEntry(model: OcrModelCatalog.ppOcrV6)],
        ),
        ocrInstallReadinessProvider.overrideWith(
          (ref) => const ModelReadinessState.missing(),
        ),
      ],
    );
    addTearDown(container.dispose);

    final router = container.read(routerProvider);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: l10nRouterHost(router),
      ),
    );
    await tester.pumpAndSettle();

    router.go('/ocr');
    await tester.pumpAndSettle();

    expect(find.byType(OcrModelDownloadButton), findsOneWidget);
    await tester.tap(find.byType(OcrModelDownloadButton));
    await tester.pumpAndSettle();

    // Verify router is now on Providers screen with section=ocr query param
    expect(find.byType(ProvidersScreen), findsOneWidget);
    // PP-OCRv6 and OCR MODELS section must land in viewport without manual scrolling
    expect(find.text('PP-OCRv6'), findsOneWidget);
    expect(find.text('OCR MODELS'), findsOneWidget);
  });

  testWidgets('image translate shows the same PP-OCRv6 unavailable hint', (
    tester,
  ) async {
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ocrInstallReadinessProvider.overrideWith(
          (ref) => Future.value(const ModelReadinessState.missing()),
        ),
        translateControllerProvider.overrideWith(TranslateController.new),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen()),
    );
    await tester.pumpAndSettle();
    // Choose image stays tappable and explains the missing model instead of
    // opening a picker that could not recognize anything.
    await tester.tap(findTooltip('Choose image'));
    await tester.pumpAndSettle();

    expect(find.text('Download PP-OCRv6 model'), findsOneWidget);
    expect(find.textContaining('requires the PP-OCRv6 model'), findsOneWidget);
  });

  testWidgets('OCR download action is one line, same width in both tools', (
    tester,
  ) async {
    Future<double> actionWidth(Widget screen, {bool imageTab = false}) async {
      final db = await returningUserDatabase();
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          ocrInstallReadinessProvider.overrideWith(
            (ref) => Future.value(const ModelReadinessState.missing()),
          ),
          if (imageTab)
            translateControllerProvider.overrideWith(TranslateController.new),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(l10nProviderHost(container, screen));
      await tester.pumpAndSettle();
      if (imageTab) {
        await tester.tap(findTooltip('Choose image'));
        await tester.pumpAndSettle();
      }
      final width = tester.getSize(find.byType(OcrModelDownloadButton)).width;
      // The window has room, so the label must not break onto a second line
      // (a fixed 240 px slot used to wrap "model(s)" under the rest).
      final label = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.byType(OcrModelDownloadButton),
          matching: find.byType(Text),
        ),
      );
      final length = label.text.toPlainText().length;
      final lineTops = label
          .getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: length),
          )
          .map((box) => box.top)
          .toSet();
      expect(lineTops, hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await db.close();
      return width;
    }

    final ocrWidth = await actionWidth(const OcrScreen());
    final translateWidth = await actionWidth(
      const TranslateScreen(),
      imageTab: true,
    );

    expect(translateWidth, ocrWidth);
  });

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    for (final readiness in [
      const ModelReadinessState.missing(),
      const ModelReadinessState.corrupt(detail: 'bad crc'),
      const ModelReadinessState.unsupported(),
    ]) {
      testWidgets(
        'OCR ${readiness.readiness.name} state fits 320x640 at text scale 2.0 ($locale)',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
          try {
            await tester.binding.setSurfaceSize(const Size(320, 640));
            addTearDown(() => tester.binding.setSurfaceSize(null));
            final db = await returningUserDatabase();
            addTearDown(db.close);
            final container = ProviderContainer(
              overrides: [
                appDatabaseProvider.overrideWithValue(db),
                ocrInstallReadinessProvider.overrideWith(
                  (ref) => Future.value(readiness),
                ),
              ],
            );
            addTearDown(container.dispose);

            await tester.pumpWidget(
              l10nProviderHost(
                container,
                MediaQuery(
                  data: const MediaQueryData(
                    size: Size(320, 640),
                    textScaler: TextScaler.linear(2.0),
                  ),
                  child: const OcrScreen(),
                ),
                locale: locale,
              ),
            );
            await tester.pumpAndSettle();

            expect(tester.takeException(), isNull);
          } finally {
            debugDefaultTargetPlatformOverride = null;
          }
        },
      );

      testWidgets(
        'Translate image tab ${readiness.readiness.name} state fits 320x640 at text scale 2.0 ($locale)',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
          try {
            await tester.binding.setSurfaceSize(const Size(320, 640));
            addTearDown(() => tester.binding.setSurfaceSize(null));
            final db = await returningUserDatabase();
            addTearDown(db.close);
            final container = ProviderContainer(
              overrides: [
                appDatabaseProvider.overrideWithValue(db),
                ocrInstallReadinessProvider.overrideWith(
                  (ref) => Future.value(readiness),
                ),
                translateControllerProvider.overrideWith(
                  TranslateController.new,
                ),
              ],
            );
            addTearDown(container.dispose);

            await tester.pumpWidget(
              l10nProviderHost(
                container,
                MediaQuery(
                  data: const MediaQueryData(
                    size: Size(320, 640),
                    textScaler: TextScaler.linear(2.0),
                  ),
                  child: const TranslateScreen(),
                ),
                locale: locale,
              ),
            );
            await tester.pumpAndSettle();
            // The stacked card shows its image actions without folding them;
            // Choose image opens the OCR state's notice, which must fit too.
            await tester.tap(find.byIcon(AppIcons.attachPhoto).first);
            await tester.pumpAndSettle();

            expect(tester.takeException(), isNull);
          } finally {
            debugDefaultTargetPlatformOverride = null;
          }
        },
      );
    }

    testWidgets(
      'OCR error state with remedy fits 320x640 at text scale 2.0 ($locale)',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        try {
          await tester.binding.setSurfaceSize(const Size(320, 640));
          addTearDown(() => tester.binding.setSurfaceSize(null));
          final db = await returningUserDatabase();
          addTearDown(db.close);
          final container = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              ocrToolControllerProvider.overrideWith(OcrToolController.new),
            ],
          );
          addTearDown(container.dispose);

          await tester.pumpWidget(
            l10nProviderHost(
              container,
              MediaQuery(
                data: const MediaQueryData(
                  size: Size(320, 640),
                  textScaler: TextScaler.linear(2.0),
                ),
                child: const OcrScreen(),
              ),
              locale: locale,
            ),
          );
          await tester.pumpAndSettle();

          final ctl = container.read(ocrToolControllerProvider.notifier);
          ctl.state = ocrToolStateOf(
            phase: OcrPhase.error,
            imageBytes: Uint8List.fromList(
              img.encodePng(img.Image(width: 1, height: 1)),
            ),
            error:
                'PP-OCRv6 model verification failed due to corrupted file signature.',
            modelReadiness: const ModelReadinessState.corrupt(),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  }

  testWidgets('unsupported OCR explains the OS requirement without download', (
    tester,
  ) async {
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ocrInstallReadinessProvider.overrideWith(
          (ref) => Future.value(const ModelReadinessState.unsupported()),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
    await tester.pumpAndSettle();

    expect(find.text('Download PP-OCRv6 model'), findsNothing);
    expect(find.textContaining('Choose a vision model'), findsOneWidget);
  });

  test(
    'invalidating OCR readiness recomputes retained status watchers',
    () async {
      // The coarse status is DERIVED from the typed readiness, so invalidating the
      // one source must move both — a screen on either must never keep a stale
      // verdict after a disk mutation.
      var readiness = const ModelReadinessState.missing();
      final container = ProviderContainer(
        overrides: [
          ocrInstallReadinessProvider.overrideWith(
            (ref) => Future.value(readiness),
          ),
        ],
      );
      addTearDown(container.dispose);
      expect(
        await container.read(ocrStatusProvider.future),
        OcrStatus.needsModel,
      );

      readiness = const ModelReadinessState.ready();
      container.invalidate(ocrInstallReadinessProvider);

      expect(await container.read(ocrStatusProvider.future), OcrStatus.ready);
    },
  );
}
