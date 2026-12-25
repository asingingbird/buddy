import 'dart:typed_data';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

Uint8List _png() =>
    Uint8List.fromList(image.encodePng(image.Image(width: 160, height: 30)));

/// The OCR tool holding [entries], changed by hand as a run changes them.
class _History extends OcrToolController {
  _History(this.entries);
  final List<OcrEntry> entries;

  @override
  OcrToolState build() => OcrToolState(entries: entries);

  void replace(List<OcrEntry> entries) =>
      state = OcrToolState(entries: entries);
}

/// XC-70.2 A (owner, 2026-11-25, with their note): the OCR card bar's Save
/// is drawn at 20 px, as its other circles; Copy all keeps 15 px.
void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late _History history;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  Finder card(String id) => find.byKey(ValueKey('ocr-card-$id'));

  Future<void> pump(WidgetTester tester, List<OcrEntry> entries) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    db = AppDatabase(NativeDatabase.memory());
    history = _History(entries);
    container = ProviderContainer(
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
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      await tester.runAsync(db.close);
    });
    await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
    await settle(tester);
  }

  // XC-70.2 A, the owner's note: "only make the save button 20px, copy
  // button keep 15px".
  testWidgets("the card bar's Save is drawn at 20 px, as its other "
      'circles; Copy all keeps 15 px', (tester) async {
    await pump(tester, [
      OcrEntry(
        id: 'a',
        imageBytes: _png(),
        blocks: const [
          ['Hello'],
        ],
        phase: OcrPhase.done,
      ),
    ]);
    double iconOf(Finder button) => tester
        .widget<Icon>(
          find.descendant(
            of: find.descendant(of: card('a'), matching: button),
            matching: find.byType(Icon),
          ),
        )
        .size!;
    expect(iconOf(find.byType(SaveToFileButton)), 20);
    expect(iconOf(find.byType(CopyButton)), kMessageActionIconSize);
    expect(kMessageActionIconSize, 15);
  });
}
