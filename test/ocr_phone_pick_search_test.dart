import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

final _en = AppLocalizationsEn();

Uint8List _png(int width, int height) => Uint8List.fromList(
  image.encodePng(image.Image(width: width, height: height)),
);

class _Picker extends ImagePickerPlatform {
  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async =>
      XFile.fromData(_png(200, 60), mimeType: 'image/png', name: 'shot.png');
}

class _Files extends FileSelectorPlatform {
  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async =>
      XFile.fromData(_png(200, 60), mimeType: 'image/png', name: 'shot.png');
}

/// A history whose recognize adds the card as the real one does (working).
class _History extends OcrToolController {
  _History(this.entries);
  final List<OcrEntry> entries;
  final added = <String>[];

  @override
  OcrToolState build() => OcrToolState(entries: entries);

  @override
  Future<void> recognize(Uint8List bytes, {String? mime}) async {
    added.add('picked');
    state = OcrToolState(
      entries: [
        ...state.entries,
        OcrEntry(id: 'picked', imageBytes: bytes, phase: OcrPhase.working),
      ],
    );
  }
}

/// TR-41 line 4: on a phone, a picture chosen (or a photo taken) while
/// Search holds a query was added but hidden by it: the guide says reading
/// a new picture clears Search, and on a computer a pick, drop or paste
/// did; a phone's camera and album went past it.
void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.linux]) {
    testWidgets('a picture chosen while Search holds a query shows its card '
        '(${platform.name})', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      final previous = ImagePickerPlatform.instance;
      ImagePickerPlatform.instance = _Picker();
      final previousFiles = FileSelectorPlatform.instance;
      FileSelectorPlatform.instance = _Files();
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      final history = _History([
        OcrEntry(
          id: 'old',
          imageBytes: _png(160, 30),
          blocks: const [
            ['Train to Paris'],
          ],
          phase: OcrPhase.done,
        ),
      ]);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          ocrToolControllerProvider.overrideWith(() => history),
          ocrServiceProvider.overrideWithValue(
            OcrService(resolveModel: () async => null),
          ),
          ocrReadinessProvider.overrideWithValue(
            const AsyncData(ModelReadinessState.ready()),
          ),
        ],
      );
      addTearDown(() async {
        ImagePickerPlatform.instance = previous;
        FileSelectorPlatform.instance = previousFiles;
        container.dispose();
        await tester.runAsync(db.close);
      });
      try {
        await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
        for (var i = 0; i < 5; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.tap(find.byType(HistorySearchToggle));
        await tester.pump();
        await tester.enterText(
          find.descendant(
            of: find.byType(HistorySearchField),
            matching: find.byType(EditableText),
          ),
          'train',
        );
        await tester.pump();
        expect(find.byKey(const ValueKey('ocr-card-old')), findsOneWidget);

        await tester.tap(find.text(_en.ocrActionChooseImage));
        for (var i = 0; i < 6; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(history.added, ['picked'], reason: 'the pick reached the tool');
        final field = find.descendant(
          of: find.byType(HistorySearchField),
          matching: find.byType(EditableText),
        );
        if (field.evaluate().isNotEmpty) {
          expect(tester.widget<EditableText>(field).controller.text, isEmpty);
        }
        expect(
          find.byKey(const ValueKey('ocr-card-picked')),
          findsOneWidget,
          reason: 'the picture just chosen is listed',
        );
        await tester.pumpWidget(const SizedBox());
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }
}
