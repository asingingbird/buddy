import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/providers/ocr_models_section.dart';
import 'package:buddy/features/settings/voice_models_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/download_indicator.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

/// Owner request 23 (2026-11-16): a model download's Pause and Stop in
/// Settings › Providers & models were bigger than the Download and View
/// details buttons beside them (a 32 px ring and a 32 px disc beside 24 px
/// icons), and the pause glyph was blurry (17.6 px at a 15.2 px offset).
/// Rebuilt like read aloud's controls: Pause/Resume is the row's own icon
/// button, and Stop is the Stop for an icon at that icon's size, its ring
/// showing the download's progress.
final _kokoro = SpeechModelCatalog.byId('sherpa-kokoro-multi-lang-v1_0')!;
final _sense = SpeechModelCatalog.byId('sherpa-sensevoice-int8')!;

const _moving = DownloadProgress(
  phase: DownloadPhase.downloading,
  fraction: 0.42,
  receivedBytes: 42,
  totalBytes: 100,
);

/// OCR's and Kokoro's downloads at 42%, each with a live Stop.
class _Downloading extends ModelDownloadCoordinator {
  int stops = 0;
  int pauses = 0;

  @override
  Map<String, ModelDownloadState> build() {
    super.build();
    return {
      OcrModelCatalog.ppOcrV6.id: ModelDownloadState(
        displayName: OcrModelCatalog.ppOcrV6.displayName,
        progress: _moving,
      ),
      _kokoro.id: ModelDownloadState(
        displayName: _kokoro.displayName,
        progress: _moving,
      ),
    };
  }

  @override
  void Function()? stopCallback(String modelId) =>
      () => stops++;

  @override
  void pause(ModelDownloadKind kind, String modelId) => pauses++;
}

final _root = GlobalKey();
const _reference = ValueKey('reference pause glyph');

void main() {
  late AppDatabase db;
  late _Downloading coordinator;
  late AppLocalizations en;

  setUpAll(() async {
    await loadRealFonts(materialIcons: true);
    en = await AppLocalizations.delegate.load(const Locale('en'));
  });
  setUp(() {
    OrtSupport.debugOverride(true);
    db = AppDatabase(NativeDatabase.memory());
    coordinator = _Downloading();
  });
  tearDown(() async {
    OrtSupport.debugOverride(null);
    await db.close();
  });

  Future<void> pumpList(
    WidgetTester tester, {
    required bool ocr,
    Size size = const Size(1280, 800),
    double dpr = 1,
  }) async {
    tester.view.physicalSize = size * dpr;
    tester.view.devicePixelRatio = dpr;
    addTearDown(tester.view.reset);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        modelDownloadCoordinatorProvider.overrideWith(() => coordinator),
        unusedSpeechModelsProvider.overrideWith((ref) async => const []),
        speechCatalogProvider.overrideWith(
          (ref) async => [
            CatalogEntry(model: _kokoro),
            CatalogEntry(model: _sense),
          ],
        ),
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
    await tester.pumpWidget(
      RepaintBoundary(
        key: _root,
        child: UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
            // A reference pause glyph on whole device pixels, to compare the
            // row's against.
            home: Stack(
              children: [
                Scaffold(
                  body: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: ocr
                        ? const OcrModelsSection()
                        : const VoiceModelsSection(),
                  ),
                ),
                // In the card's colours: glyph edges are blended by colour.
                Positioned(
                  left: 0,
                  top: 0,
                  child: Builder(
                    builder: (context) => ColoredBox(
                      color: context.appSurface,
                      child: Icon(
                        Icons.pause_rounded,
                        key: _reference,
                        size: 24,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(DownloadIndicator), findsOneWidget);
  }

  Finder button(String tooltip) => find
      .ancestor(of: findTooltip(tooltip), matching: find.byType(IconButton))
      .first;

  /// The circle an icon button lights on hover and press.
  Size highlight(WidgetTester tester, Finder button) => tester.getSize(
    find
        .descendant(
          of: button,
          matching: find.byWidgetPredicate((w) => w is InkResponse),
        )
        .first,
  );

  /// The screen's RGBA pixels and width, captured at [dpr].
  Future<(Uint8List, int)> capture(WidgetTester tester, double dpr) async {
    final boundary =
        _root.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final shot = await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: dpr);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final width = image.width;
      image.dispose();
      return (data!.buffer.asUint8List(), width);
    });
    return shot!;
  }

  int distance((Uint8List, int) shot, (int, int) a, (int, int) b) {
    final (pixels, width) = shot;
    var d = 0;
    for (var c = 0; c < 3; c++) {
      d +=
          (pixels[(a.$2 * width + a.$1) * 4 + c] -
                  pixels[(b.$2 * width + b.$1) * 4 + c])
              .abs();
    }
    return d;
  }

  /// The bounding box of what [button] paints inside its 48 px target, in
  /// logical px.
  Rect painted(
    WidgetTester tester,
    (Uint8List, int) shot,
    Finder button,
    double dpr,
  ) {
    final target = tester.getRect(button);
    final x0 = (target.left * dpr).round(), y0 = (target.top * dpr).round();
    final x1 = (target.right * dpr).round(), y1 = (target.bottom * dpr).round();
    int? l, t, r, b;
    for (var y = y0; y < y1; y++) {
      for (var x = x0; x < x1; x++) {
        if (distance(shot, (x, y), (x0, y0)) <= 24) continue;
        l = l == null || x < l ? x : l;
        r = r == null || x > r ? x : r;
        t = t == null || y < t ? y : t;
        b = b == null || y > b ? y : b;
      }
    }
    return Rect.fromLTRB(l! / dpr, t! / dpr, (r! + 1) / dpr, (b! + 1) / dpr);
  }

  /// How much of each device pixel of a [side]-pixel square at [origin] the
  /// glyph covers, 0 (the [background] pixel) to 1 (its most inked pixel).
  List<double> coverage(
    (Uint8List, int) shot,
    (int, int) origin,
    int side,
    (int, int) background,
  ) {
    final (x0, y0) = origin;
    final ink = [
      for (var y = y0; y < y0 + side; y++)
        for (var x = x0; x < x0 + side; x++) distance(shot, (x, y), background),
    ];
    final full = ink.reduce((a, b) => a > b ? a : b);
    return [for (final d in ink) d / full];
  }

  for (final ocr in [true, false]) {
    final list = ocr ? 'OCR' : 'voice';
    for (final size in [const Size(1280, 800), const Size(390, 844)]) {
      testWidgets(
        '$list row at ${size.width.toInt()}: Pause is the row\'s own icon '
        'button and Stop is that icon\'s size',
        (tester) async {
          await pumpList(tester, ocr: ocr, size: size);
          final details = button(en.modelActionViewDetails);
          final pause = button(en.modelPauseDownload);
          final stop = button(en.actionStop);
          final detailsIcon = tester.widget<Icon>(
            find.descendant(of: details, matching: find.byType(Icon)),
          );
          final iconSize =
              detailsIcon.size ??
              IconTheme.of(
                tester.element(
                  find.descendant(of: details, matching: find.byType(Icon)),
                ),
              ).size!;
          expect(iconSize, 24);

          // Pause/Resume: the pause icon at the details icon's size, colour
          // and place in the same highlight.
          final pauseIcon = find.descendant(
            of: pause,
            matching: find.byIcon(Icons.pause_rounded),
          );
          expect(tester.getSize(pauseIcon), Size.square(iconSize));
          expect(
            tester.getRect(pauseIcon).topLeft - tester.getRect(pause).topLeft,
            tester
                    .getRect(
                      find.descendant(of: details, matching: find.byType(Icon)),
                    )
                    .topLeft -
                tester.getRect(details).topLeft,
          );
          expect(
            tester.widget<Icon>(pauseIcon).color,
            detailsIcon.color,
            reason: 'Pause draws in the row\'s icon colour',
          );
          expect(
            find.descendant(
              of: pause,
              matching: find.byType(CircularProgressIndicator),
            ),
            findsNothing,
          );

          // Stop: ring and fill at the icon's size, in the same highlight.
          final glyph = tester.widget<StopGlyph>(
            find.descendant(of: stop, matching: find.byType(StopGlyph)),
          );
          expect(glyph.size, iconSize);
          expect(tester.getSize(find.byType(StopGlyph)), Size.square(iconSize));

          // The same 32 px highlight and 48 px target as the details button,
          // and the same hover and press colour (the icon buttons' own).
          for (final b in [pause, stop]) {
            expect(highlight(tester, b), highlight(tester, details));
            expect(tester.getSize(b), const Size(48, 48));
            expect(tester.getSize(b), tester.getSize(details));
          }
          expect(
            tester.widget<IconButton>(stop).style?.overlayColor,
            isNull,
            reason: 'Stop lights like the icon buttons, not red',
          );
        },
      );
    }

    // A 1600 × 800 device px window at each pixel ratio.
    for (final dpr in [1.0, 1.25, 1.5, 2.0]) {
      testWidgets(
        '$list row at pixel ratio $dpr: the pause glyph paints on whole '
        'device pixels and the Stop paints the icon size',
        (tester) async {
          await pumpList(
            tester,
            ocr: ocr,
            dpr: dpr,
            size: Size(1600 / dpr, 800),
          );
          final shot = await capture(tester, dpr);
          final pause = button(en.modelPauseDownload);
          final pauseIcon = find.descendant(
            of: pause,
            matching: find.byIcon(Icons.pause_rounded),
          );
          // The row's glyph, read at its place rounded to the device grid,
          // must cover each device pixel as the reference drawn on the grid
          // does: a glyph drawn off the grid, or at another size, blends its
          // edges across neighbouring pixels.
          final side = (24 * dpr).round();
          final origin = tester.getTopLeft(pauseIcon) * dpr;
          final target = tester.getTopLeft(pause) * dpr;
          final row = coverage(
            shot,
            (origin.dx.round(), origin.dy.round()),
            side,
            (target.dx.round(), target.dy.round()),
          );
          final reference = tester.getTopLeft(find.byKey(_reference)) * dpr;
          expect(reference, Offset.zero);
          final drawn = coverage(shot, (0, 0), side, (0, 0));
          var worst = 0.0;
          for (var i = 0; i < row.length; i++) {
            final d = (row[i] - drawn[i]).abs();
            if (d > worst) worst = d;
          }
          expect(
            worst,
            lessThan(0.1),
            reason:
                'pause glyph at ${tester.getRect(pauseIcon)}: it should '
                'paint like a 24 px pause glyph on the device grid',
          );
          final stop = painted(tester, shot, button(en.actionStop), dpr);
          expect(
            [stop.width, stop.height],
            [24, 24],
            reason: 'the Stop paints at the 24 px icon size, was 32',
          );
        },
      );
    }
  }

  testWidgets('Pause, Resume and Stop keep their behaviour; the Stop ring '
      'shows the progress', (tester) async {
    double? fraction = 0.42;
    var paused = false;
    var pauses = 0;
    var stops = 0;
    late StateSetter update;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.light(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return DownloadIndicator(
                fraction: fraction,
                paused: paused,
                onPauseResume: () => setState(() {
                  pauses++;
                  paused = !paused;
                }),
                onCancel: () => stops++,
              );
            },
          ),
        ),
      ),
    );
    StopGlyph glyph() => tester.widget<StopGlyph>(find.byType(StopGlyph));
    expect(glyph().progress, 0.42);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await tester.tap(findTooltip(en.modelPauseDownload));
    await tester.pump();
    expect([pauses, stops], [1, 0]);
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    expect(glyph().progress, 0.42, reason: 'paused keeps its progress');
    expect(glyph().spinning, isFalse);

    await tester.tap(findTooltip(en.modelResumeDownload));
    await tester.pump();
    expect([pauses, stops], [2, 0]);
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);

    // Above 5%, Stop asks first; Cancel keeps the download.
    await tester.tap(findTooltip(en.actionStop));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(en.modelCancelDownloadConfirmTitle), findsOneWidget);
    await tester.tap(find.text(en.actionCancel));
    await tester.pump(const Duration(milliseconds: 300));
    expect(stops, 0);
    await tester.tap(findTooltip(en.actionStop));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(
      find.widgetWithText(FilledButton, en.modelCancelDownloadConfirmAction),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(stops, 1);

    // Unknown size: the Stop's ring spins while it runs, and is an empty
    // still ring once paused.
    update(() => fraction = null);
    await tester.pump();
    expect(glyph().progress, isNull);
    expect(glyph().spinning, isTrue);
    update(() => paused = true);
    await tester.pump();
    expect(glyph().progress, 0);
    expect(glyph().spinning, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Pause in a row pauses that download, Stop at 42% asks first', (
    tester,
  ) async {
    await pumpList(tester, ocr: true);
    await tester.tap(findTooltip(en.modelPauseDownload));
    await tester.pump();
    expect(coordinator.pauses, 1);
    await tester.tap(findTooltip(en.actionStop));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(
      find.widgetWithText(FilledButton, en.modelCancelDownloadConfirmAction),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(coordinator.stops, 1);
  });
}
