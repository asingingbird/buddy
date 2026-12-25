// A screen reader names each tag colour swatch (a model's Tags dialog,
// Manage tags) and each of Annotate's colours by the colour's name, “Tag
// color: Blue” / “标签颜色：蓝色”, “Annotation color: Red” / “标注颜色：红色”;
// the hex stays only for a colour outside the palette (the owner's SET-54.16
// A, 2026-11-28). Nothing on screen changes.
import 'dart:typed_data';

import 'package:buddy/features/draw/annotation_editor.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/image_content_palette.dart';
import 'package:buddy/ui/tag_content_palette.dart';
import 'package:buddy/ui/widgets/tag_color_swatch.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

const _tagNames = {
  'en': {
    'model': [
      'Tag color: Blue',
      'Tag color: Green',
      'Tag color: Cyan',
      'Tag color: Purple',
      'Tag color: Yellow',
      'Tag color: Pink',
    ],
    'provider': [
      'Tag color: Blue',
      'Tag color: Green',
      'Tag color: Pink',
      'Tag color: Yellow',
      'Tag color: Purple',
      'Tag color: Cyan',
    ],
  },
  'zh': {
    'model': ['标签颜色：蓝色', '标签颜色：绿色', '标签颜色：青色', '标签颜色：紫色', '标签颜色：黄色', '标签颜色：粉色'],
    'provider': [
      '标签颜色：蓝色',
      '标签颜色：绿色',
      '标签颜色：粉色',
      '标签颜色：黄色',
      '标签颜色：紫色',
      '标签颜色：青色',
    ],
  },
};

const _inkNames = {
  'en': [
    'Annotation color: Red',
    'Annotation color: Orange',
    'Annotation color: Yellow',
    'Annotation color: Green',
    'Annotation color: Blue',
    'Annotation color: Purple',
    'Annotation color: White',
    'Annotation color: Black',
  ],
  'zh': [
    '标注颜色：红色',
    '标注颜色：橙色',
    '标注颜色：黄色',
    '标注颜色：绿色',
    '标注颜色：蓝色',
    '标注颜色：紫色',
    '标注颜色：白色',
    '标注颜色：黑色',
  ],
};

/// The labels starting with [prefix], in the tree's order (the palette's).
List<String> _labels(WidgetTester tester, String prefix) {
  final found = find.bySemanticsLabel(RegExp('^${RegExp.escape(prefix)}'));
  return [
    for (var i = 0; i < found.evaluate().length; i++)
      tester.getSemantics(found.at(i)).label,
  ];
}

void main() {
  for (final locale in const [Locale('en'), Locale('zh')]) {
    final lc = locale.languageCode;
    final l10n = lookupAppLocalizations(locale);
    final tagPrefix = lc == 'en' ? 'Tag color' : '标签颜色';

    for (final (kind, colors) in [
      ('model', TagContentPalette.modelChoices),
      ('provider', TagContentPalette.providerChoices),
    ]) {
      testWidgets('the $kind tags\' swatches are named by colour ($lc)', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            l10nHost(
              Center(
                child: SizedBox(
                  width: 360,
                  child: TagColorRow(
                    key: const ValueKey('row'),
                    colors: colors,
                    selected: colors.first,
                    onSelected: (_) {},
                  ),
                ),
              ),
              locale: locale,
              scaffold: true,
            ),
          );
          final labels = _labels(tester, tagPrefix);
          expect(labels, _tagNames[lc]![kind]);
          expect(labels.where((l) => l.contains('#')), isEmpty);
        } finally {
          semantics.dispose();
        }
      });
    }

    testWidgets('a tag colour outside the palette keeps its hex ($lc)', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          l10nHost(
            Center(
              child: TagColorSwatch(
                key: const ValueKey('swatch'),
                color: 0xFF123ABC,
                selected: false,
                onTap: () {},
              ),
            ),
            locale: locale,
            scaffold: true,
          ),
        );
        expect(
          tester.getSemantics(find.byKey(const ValueKey('swatch'))).label,
          l10n.tagColorLabel('#123abc'),
        );
      } finally {
        semantics.dispose();
      }
    });

    test(
      'every tag palette colour has a name, the stored orange too ($lc)',
      () {
        for (final c in [
          ...TagContentPalette.modelChoices,
          ...TagContentPalette.providerChoices,
          TagContentPalette.orange,
        ]) {
          expect(TagContentPalette.nameOf(l10n, c), isNotNull);
        }
        expect(
          TagContentPalette.nameOf(l10n, TagContentPalette.orange),
          lc == 'en' ? 'Orange' : '橙色',
        );
        expect(TagContentPalette.nameOf(l10n, 0xFF123ABC), isNull);
      },
    );

    testWidgets('Annotate\'s colours are named by colour ($lc)', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      try {
        final bytes = Uint8List.fromList(
          img.encodePng(img.Image(width: 40, height: 40)),
        );
        await tester.pumpWidget(
          ProviderScope(
            child: l10nHost(
              AnnotationEditor(imageBytes: bytes, allowMask: true),
              locale: locale,
            ),
          ),
        );
        await tester.runAsync(() => pumpEventQueue(times: 100));
        await tester.pumpAndSettle();
        final labels = _labels(
          tester,
          lc == 'en' ? 'Annotation color' : '标注颜色',
        );
        expect(labels, _inkNames[lc]);
        expect(labels.where((l) => l.contains('#')), isEmpty);
        expect(
          ImageContentPalette.inkName(l10n, const Color(0xFF123ABC)),
          isNull,
        );
      } finally {
        semantics.dispose();
      }
    });
  }
}
