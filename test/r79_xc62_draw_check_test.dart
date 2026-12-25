import 'dart:io';
import 'dart:ui' as ui;

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

class _Paths extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
  @override
  Future<String?> getTemporaryPath() async => path;
}

class _Draw extends DrawController {
  _Draw(this.fileId, this.zh);
  final String fileId;
  final bool zh;
  @override
  DrawState build() => DrawState(
    draft: const DrawDraft(modelRef: 'p/m'),
    generating: true,
    attempts: [
      DrawAttempt(
        id: 'first',
        request: ImageRequest(
          modelRef: 'p/m',
          prompt: zh ? '海上日落，水彩' : 'A sunset over the sea, watercolour',
        ),
        candidates: [
          DrawCandidate(fileId: fileId, mime: 'image/png', index: 0),
        ],
      ),
      DrawAttempt(
        id: 'second',
        request: ImageRequest(
          modelRef: 'p/m',
          prompt: zh ? '雪中的京都寺庙' : 'A Kyoto temple in the snow',
        ),
        generating: true,
      ),
    ],
  );
  void finish() => state = state.copyWith(
    generating: false,
    attempts: [state.attempts.first],
  );
}

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));
  for (final language in ['en', 'zh']) {
    testWidgets('XC-62 Draw rendered second picture busy $language', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('xc62-draw-'),
      ))!;
      final oldPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await db.close();
        PathProviderPlatform.instance = oldPaths;
        await root.delete(recursive: true);
      });
      final fileId = (await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        canvas.drawColor(const Color(0xfff27a49), BlendMode.src);
        canvas.drawCircle(
          const Offset(40, 40),
          19,
          Paint()..color = const Color(0xffffdd55),
        );
        final picture = recorder.endRecording();
        final image = await picture.toImage(80, 80);
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        image.dispose();
        picture.dispose();
        return AttachmentStore(db).save(
          bytes: bytes.buffer.asUint8List(),
          mime: 'image/png',
          width: 80,
          height: 80,
        );
      }))!;
      final draw = _Draw(fileId, language == 'zh');
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          drawControllerProvider.overrideWith(() => draw),
        ],
      );
      addTearDown(container.dispose);
      await tester.runAsync(() async {
        final repo = ProviderRepo(db);
        await repo.upsertProvider(
          const ent.Provider(
            id: 'p',
            name: 'Test',
            kind: ProviderKind.openAiCompatible,
            baseUrl: 'https://example.test',
            keyRef: 'p.key',
          ),
        );
        await repo.upsertModel(
          const ent.Model(
            id: 'm',
            providerId: 'p',
            apiName: 'gpt-image-1',
            displayName: 'GPT Image 1',
            caps: ent.ModelCapabilities(),
          ),
        );
        await container.read(providersControllerProvider.future);
      });
      await tester.pumpWidget(
        RepaintBoundary(
          key: const ValueKey('draw-shot'),
          child: l10nProviderHost(
            container,
            const DrawScreen(),
            locale: Locale(language),
            theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
          ),
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(pumpEventQueue);
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.byType(Image), findsOneWidget);
      // Attachment decoding can still be pending in the widget's fake-async
      // zone. Awaiting precacheImage inside runAsync without pumping that zone
      // can deadlock; wait for the displayed frame while advancing both zones.
      final raw = find.descendant(
        of: find.byType(Image),
        matching: find.byType(RawImage),
      );
      await tester.runAsync(() async {
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while ((raw.evaluate().isEmpty ||
                tester.widget<RawImage>(raw).image == null) &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
        }
      });
      expect(raw, findsOneWidget);
      expect(tester.widget<RawImage>(raw).image, isNotNull);
      await tester.pump();
      final l = AppLocalizations.of(tester.element(find.byType(DrawScreen)));
      Finder action(String label) => find.byWidgetPredicate(
        (w) => w is MessageActionButton && w.label == label,
      );
      final shots = Platform.environment['R79_SHOTS'];
      if (shots != null) {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('draw-shot')),
        );
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 2);
          final bytes = (await image.toByteData(
            format: ui.ImageByteFormat.png,
          ))!;
          final file = File('$shots/xc62_draw_390_$language.png');
          await file.parent.create(recursive: true);
          await file.writeAsBytes(bytes.buffer.asUint8List());
          image.dispose();
        });
      }
      // Under pictures Retry goes while busy and Share and Report take its
      // place (owner, 2026-11-18, REG-303.19 A).
      expect(action(l.actionRetry), findsNothing);
      expect(action(l.actionShare), findsOneWidget);
      expect(action(l.actionReport), findsOneWidget);
      expect(tester.takeException(), isNull);
      draw.finish();
      await tester.pumpAndSettle();
      expect(action(l.actionRetry), findsOneWidget);
    });
  }
}
