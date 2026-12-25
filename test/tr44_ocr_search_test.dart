import 'dart:typed_data';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

final _en = AppLocalizationsEn();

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

/// TR-44.6 A (owner, 2026-11-25): with Search open, a card being read is
/// listed whatever the query, with its scan and its Stop.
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

  // TR-44.6 A: Run again empties the card while it is read, so Search
  // took it out of the list, with its scan and its Stop, the only way to
  // stop it.
  testWidgets('a card being read stays listed under Search, with its '
      'Stop, and leaves once read if its new text does not match', (
    tester,
  ) async {
    final picture = _png();
    OcrEntry read(String id, String line) => OcrEntry(
      id: id,
      imageBytes: picture,
      blocks: [
        [line],
      ],
      phase: OcrPhase.done,
    );
    await pump(tester, [read('a', 'Soup of the day'), read('b', 'Bread')]);
    await tester.tap(find.byType(HistorySearchToggle));
    await tester.pump();
    await tester.enterText(
      find.descendant(
        of: find.byType(HistorySearchField),
        matching: find.byType(EditableText),
      ),
      'soup',
    );
    await tester.pump();
    expect(card('a'), findsOneWidget);
    expect(card('b'), findsNothing);

    // Run again on it: the card starts afresh, with no text yet.
    history.replace([
      OcrEntry(id: 'a', imageBytes: picture, phase: OcrPhase.working),
      read('b', 'Bread'),
    ]);
    await tester.pump();
    expect(card('a'), findsOneWidget);
    expect(
      find.descendant(of: card('a'), matching: find.byType(CircleStopButton)),
      findsOneWidget,
    );
    expect(find.text(_en.historyNoMatches), findsNothing);
    expect(card('b'), findsNothing, reason: 'Search still filters');

    // Read, its new text no longer matches: it leaves the list.
    history.replace([read('a', 'Bread roll'), read('b', 'Bread')]);
    await tester.pump();
    expect(card('a'), findsNothing);
    expect(find.text(_en.historyNoMatches), findsOneWidget);
  });
}
