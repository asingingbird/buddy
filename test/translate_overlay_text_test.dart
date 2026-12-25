import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_image_card.dart';
import 'package:buddy/features/translate/translate_image_viewer.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Store extends AttachmentStore {
  _Store(super.db)
    : bytes = Uint8List.fromList(
        img.encodePng(img.Image(width: 80, height: 40)),
      );
  final Uint8List bytes;
  @override
  Future<Uint8List?> bytesOf(String id) async => bytes;
  @override
  Future<ImageSize?> dimensionsOf(String id) async => const ImageSize(80, 40);
}

class _Done extends TranslateController {
  @override
  TranslateState build() => const TranslateState(imageEntries: [_entry]);
}

const _entry = ImageEntry(
  id: 'pic',
  attachmentId: 'image',
  phase: TranslatePhase.done,
  translationLanguage: TranslateLang.ja,
  boxes: [
    OcrBox(
      box: [0.1, 0.1, 0.5, 0.2],
      sourceBoxes: [
        [0.1, 0.1, 0.5, 0.2],
      ],
      src: 'Today',
      tgt: '今日',
    ),
  ],
);

/// Review 2026-11-23: a picture's translation is laid out in its language,
/// so Japanese is drawn in Japanese letter forms on a device set to Chinese;
/// an upright column's punctuation takes its vertical forms; and Korean
/// breaks between words, not between any two syllables.
void main() {
  TextStyle styleOf(TextPainter p) => (p.text! as TextSpan).style!;

  TextPainter laid(String text, {Locale? locale, bool vertical = false}) =>
      layoutOverlayText(
        text,
        fontSize: 20,
        width: 200,
        direction: TextDirection.ltr,
        alignment: TextAlign.start,
        color: const Color(0xFF000000),
        locale: locale,
        vertical: vertical,
      );

  test('each target language has its locale; Chinese is simplified', () {
    expect(TranslateLang.ja.locale, const Locale('ja'));
    expect(TranslateLang.ko.locale, const Locale('ko'));
    expect(TranslateLang.en.locale, const Locale('en'));
    expect(
      TranslateLang.zh.locale,
      const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
    );
    expect(TranslateLang.auto.locale, isNull);
    expect(TranslateLang.empty.locale, isNull);
  });

  test('text is laid out in its language: Japanese in the Japanese fonts, '
      'as the text cards draw it', () {
    final ja = styleOf(laid('今日は', locale: const Locale('ja')));
    expect(ja.locale, const Locale('ja', 'JP'));
    expect(ja.fontFamilyFallback, contains('Noto Sans CJK JP'));
    final zh = styleOf(
      laid(
        '今天',
        locale: const Locale.fromSubtags(
          languageCode: 'zh',
          scriptCode: 'Hans',
        ),
      ),
    );
    expect(zh.locale?.languageCode, 'zh');
    expect(zh.fontFamilyFallback, isNull);
    expect(styleOf(laid('today')).locale, isNull);
  });

  test("an upright column's text takes its vertical forms", () {
    expect(
      styleOf(laid('一，二。', vertical: true)).fontFeatures,
      contains(const FontFeature.enable('vert')),
    );
    expect(styleOf(laid('一，二。')).fontFeatures, isNull);
  });

  group('Korean words are kept whole', () {
    const joiner = '\u2060';

    test('joiners go between the letters of a word with Hangul, never at '
        'a space', () {
      expect(overlayKeepWordsWhole('한국어 문장'), '한$joiner국$joiner어 문$joiner장');
      // Latin or digits against Hangul are one word too; other text is
      // left as it is.
      expect(overlayKeepWordsWhole('GPT를 2번'), 'GPT$joiner를 2$joiner번');
      expect(overlayKeepWordsWhole('漢字 text'), '漢字 text');
    });

    test('the longest piece that cannot break is a whole word', () {
      double longest(String text) =>
          overlayLongestWordPerEm(text, direction: TextDirection.ltr);
      // The test font draws each glyph 1 em wide.
      expect(longest('가나 다라마바'), closeTo(1, 0.01));
      expect(longest(overlayKeepWordsWhole('가나 다라마바')), closeTo(4, 0.01));
    });

    test('a line breaks at the space, not inside the word', () {
      String firstLine(String text) {
        final p = layoutOverlayText(
          text,
          fontSize: 20,
          width: 90,
          direction: TextDirection.ltr,
          alignment: TextAlign.start,
          color: const Color(0xFF000000),
        );
        final end = p.getLineBoundary(const TextPosition(offset: 0)).end;
        return text.substring(0, end).replaceAll(joiner, '').trim();
      }

      // 4.5 em wide: "가나 다" fits, and without joiners breaks inside
      // 다라마바.
      expect(firstLine('가나 다라마바'), '가나 다');
      expect(firstLine(overlayKeepWordsWhole('가나 다라마바')), '가나');
    });
  });

  testWidgets('a Korean translation drawn over a picture breaks between '
      'words', (tester) async {
    // A paragraph of two lines, 90 × 20 px, 30 px apart, of light strokes.
    final p = img.Image(width: 200, height: 100);
    img.fill(p, color: img.ColorRgb8(250, 250, 250));
    for (final top in [20, 50]) {
      for (var x = 20; x < 110; x += 5) {
        img.fillRect(
          p,
          x1: x,
          y1: top + 4,
          x2: x + 1,
          y2: top + 15,
          color: img.ColorRgb8(60, 60, 60),
        );
      }
    }
    final lines = [
      [20 / 200, 20 / 100, 90 / 200, 20 / 100],
      [20 / 200, 50 / 100, 90 / 200, 20 / 100],
    ];
    Future<int> firstLineWidth(Locale locale) async {
      final key = GlobalKey<TranslateImageOverlayState>();
      await tester.pumpWidget(
        MaterialApp(
          home: TranslateImageOverlay(
            key: key,
            bytes: img.encodePng(p),
            boxes: [
              OcrBox(
                box: const [20 / 200, 20 / 100, 90 / 200, 50 / 100],
                sourceBoxes: lines,
                lineHeight: 20 / 100,
                src: 'source',
                tgt: '가나 다라마바',
                ink: 0xFF101010,
              ),
            ],
            obstacles: lines,
            textLocale: locale,
            displaySize: const Size(200, 100),
          ),
        ),
      );
      final png = await tester.runAsync<Uint8List?>(
        () => key.currentState!.exportPng(),
      );
      final out = img.decodePng(png!)!;
      // The first line's glyphs: inked columns, rows 22–38.
      var left = 200, right = -1;
      for (var y = 22; y < 38; y++) {
        for (var x = 0; x < 200; x++) {
          if (out.getPixel(x, y).r < 80) {
            left = x < left ? x : left;
            right = x > right ? x : right;
          }
        }
      }
      await tester.pumpWidget(const SizedBox());
      return right - left + 1;
    }

    // At 17 px a glyph: "가나" is 34 px; broken inside the word, "가나 다라"
    // would fill 85.
    expect(await firstLineWidth(const Locale('ko')), lessThan(45));
    expect(await firstLineWidth(const Locale('en')), greaterThan(70));
  });

  testWidgets("a picture's card and its viewer draw the translation in its "
      'language', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(_Store(db)),
        translateControllerProvider.overrideWith(_Done.new),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const Scaffold(
          body: SingleChildScrollView(
            child: TranslateImageCard(
              reorderIndex: 0,
              canReorder: false,
              entry: _entry,
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      for (
        var i = 0;
        i < 100 && find.byType(TranslateImageOverlay).evaluate().isEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    expect(
      tester
          .widget<TranslateImageOverlay>(find.byType(TranslateImageOverlay))
          .textLocale,
      const Locale('ja'),
    );
    // The viewer, opened from the card, follows its entry.
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        TranslateImageViewer(
          bytes: img.encodePng(img.Image(width: 80, height: 40)),
          entryId: 'pic',
          boxes: const [],
          obstacles: const [],
          initialShowOriginal: false,
        ),
      ),
    );
    expect(
      tester
          .widget<TranslateImageOverlay>(find.byType(TranslateImageOverlay))
          .textLocale,
      const Locale('ja'),
    );
    await tester.pumpWidget(const SizedBox());
  });
}
