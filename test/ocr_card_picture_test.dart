import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_history_card.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/translate/translate_missing_image_notice.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/ui/widgets/image_viewer_button.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// A store whose files are gone: every picture reads as missing.
class _Gone extends AttachmentStore {
  _Gone(super.db);

  @override
  Future<Uint8List?> bytesOf(String id) async => null;

  @override
  Future<ImageSize?> dimensionsOf(String id) async => null;
}

/// A JPEG's header, then nothing a decoder can read: a cut-off download.
final _unreadable = Uint8List.fromList([
  0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, //
  for (var i = 0; i < 194; i++) i % 251,
]);

final _picture = Uint8List.fromList(
  image.encodePng(image.Image(width: 120, height: 80)),
);

/// The OCR card's picture when it can't be shown: its file gone (TR-41
/// line 8 A) or its bytes unreadable (XC-69.6 A); and a failed card's error,
/// worded when shown (XC-69.5).
void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> pump(
    WidgetTester tester,
    OcrEntry entry, {
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          attachmentStoreProvider.overrideWithValue(_Gone(db)),
          ocrReadinessProvider.overrideWithValue(
            const AsyncData(ModelReadinessState.ready()),
          ),
        ],
        child: l10nHost(
          SingleChildScrollView(child: OcrHistoryCard(entry: entry)),
          locale: locale,
          scaffold: true,
        ),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  /// Ends the card and the timers it left.
  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }

  for (final (locale, l10n) in [
    (const Locale('en'), AppLocalizationsEn()),
    (const Locale('zh'), AppLocalizationsZh()),
  ]) {
    testWidgets('a card whose file is gone says it cannot be read again, not '
        're-translated ($locale; TR-41 line 8 A)', (tester) async {
      await pump(
        tester,
        const OcrEntry(
          id: 'card',
          attachmentId: 'gone',
          blocks: [
            ['Still here'],
          ],
          phase: OcrPhase.done,
        ),
        locale: locale,
      );
      expect(find.text(l10n.translateImageMissing), findsOneWidget);
      expect(find.text(l10n.ocrImageMissingDesc), findsOneWidget);
      expect(find.text(l10n.translateImageMissingDesc), findsNothing);
      // Translate's own card keeps its sentence.
      await tester.pumpWidget(
        l10nHost(
          const TranslateMissingImageReason(),
          locale: locale,
          scaffold: true,
        ),
      );
      expect(find.text(l10n.translateImageMissingDesc), findsOneWidget);
      await finish(tester);
    });
  }

  testWidgets('a picture that cannot be decoded shows the broken-picture '
      'notice, with nothing to tap open; Run again and Delete stay '
      '(XC-69.6 A)', (tester) async {
    final en = AppLocalizationsEn();
    await pump(
      tester,
      OcrEntry(
        id: 'card',
        imageBytes: _unreadable,
        phase: OcrPhase.error,
        error: 'Could not read the image.',
      ),
    );
    expect(find.byType(TranslateMissingImagePane), findsOneWidget);
    expect(find.text(en.translateImageMissing), findsOneWidget);
    expect(find.byType(ImageViewerButton), findsNothing);
    expect(findTooltip(en.ocrRunAgain), findsOneWidget);
    expect(findTooltip(en.actionDelete), findsOneWidget);
    // Not the large square the picture's box was.
    expect(
      tester.getSize(find.byType(TranslateMissingImagePane)).height,
      lessThan(200),
    );
    await finish(tester);
  });

  testWidgets('a picture that decodes shows as before', (tester) async {
    await pump(
      tester,
      OcrEntry(
        id: 'card',
        imageBytes: _picture,
        blocks: const [
          ['Text'],
        ],
        phase: OcrPhase.done,
      ),
    );
    expect(find.byType(TranslateMissingImagePane), findsNothing);
    expect(find.byType(ImageViewerButton), findsOneWidget);
    await finish(tester);
  });

  testWidgets('a failed card words its error in the language shown, not the '
      'one it failed in (XC-69.5)', (tester) async {
    final zh = AppLocalizationsZh();
    await pump(
      tester,
      OcrEntry(
        id: 'card',
        imageBytes: _picture,
        phase: OcrPhase.error,
        failure: OcrFailure.noVisionModel,
      ),
      locale: const Locale('zh'),
    );
    expect(find.text(zh.ocrErrorNoVisionModel), findsOneWidget);
    await finish(tester);
  });
}
