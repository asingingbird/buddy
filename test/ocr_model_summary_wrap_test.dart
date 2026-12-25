import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/providers/ocr_models_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/ocr/unused_ocr_models.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

// TR-44 line 14: PP-OCRv6's summary (the owner's TR-44.13 B wording) in
// Chinese at 390 px broke inside 翻译 and left 译。 alone on its last line,
// on the card and in the details sheet. The words are unchanged; word
// joiners keep 图片翻译 whole. Real fonts: the line breaks depend on them.

/// Whether every character of [word] in [finder]'s paragraph is on one line
/// (the word joiners between them are not measured: they have no height).
bool _onOneLine(WidgetTester tester, Finder finder, String word) {
  final paragraph = tester.renderObject<RenderParagraph>(finder);
  final text = paragraph.text.toPlainText();
  final tops = <int>{};
  var from = text.indexOf(word[0]);
  expect(from, isNonNegative, reason: 'the text holds $word');
  for (final char in word.characters) {
    final at = text.indexOf(char, from);
    expect(at, isNonNegative, reason: 'the text holds $char of $word');
    final boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: at, extentOffset: at + char.length),
    );
    expect(boxes, hasLength(1));
    tops.add(boxes.single.top.round());
    from = at + char.length;
  }
  return tops.length == 1;
}

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  testWidgets('zh at 390 px: 图片翻译 is whole on the card and in the details', (
    tester,
  ) async {
    OrtSupport.debugOverride(true);
    addTearDown(() => OrtSupport.debugOverride(null));
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
        unusedOcrModelsProvider.overrideWith((ref) async => const []),
        ocrCatalogProvider.overrideWith(
          (ref) async => [OcrCatalogEntry(model: OcrModelCatalog.ppOcrV6)],
        ),
      ],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const SingleChildScrollView(child: OcrModelsSection()),
        locale: const Locale('zh'),
        theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
        scaffold: true,
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final l10n = lookupAppLocalizations(const Locale('zh'));
    final summary = find.textContaining('可识别 50 种语言');
    expect(summary, findsOneWidget);
    expect(_onOneLine(tester, summary, '图片翻译'), isTrue, reason: 'card');

    await tester.tap(findTooltip(l10n.modelActionViewDetails).first);
    await tester.pumpAndSettle();
    final sheet = find.descendant(
      of: find.byType(BottomSheet),
      matching: find.textContaining('可识别 50 种语言'),
    );
    expect(sheet, findsOneWidget);
    expect(_onOneLine(tester, sheet, '图片翻译'), isTrue, reason: 'details');

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(db.close);
  });
}
