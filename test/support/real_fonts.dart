import 'dart:io';

import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// The Chinese font the tests draw with: a subset of Noto Sans CJK SC, made by
/// tool/dev/make_test_cjk_font.py (licence beside it).
const cjkTestFont = 'test/fonts/NotoSansCJKsc-Regular-subset.otf';

/// Draws Buddy's text with the fonts a phone does, for tests that measure
/// real widths: the test font draws every glyph a full em wide.
///
/// Roboto (Regular, Medium, Bold) from the Flutter SDK, as Android draws
/// Latin text, and Noto Sans CJK SC under every name of the app's Chinese and
/// Japanese fallbacks ([AppTypography.japaneseFallback] holds them all) and of
/// the first Linux Latin font tried ahead of them there
/// ([AppTypography.linuxLatinFallback]), so Chinese is drawn 1 em wide with
/// the font's line height, as on a phone, on every platform's window. Roboto
/// comes first, so only the letters it lacks reach them, as on a desktop
/// whose Latin fonts lack Chinese. A fallback name with no font loaded
/// resolves to the test font, which has a few Chinese glyphs (本 among them):
/// those were drawn in it, a 1 em line in a 1.45 em one, before the font
/// under a later name. [materialIcons] also loads the SDK's icon font. Call
/// it from `setUpAll`; the fonts stay loaded for the file.
///
/// Fails, rather than drawing Chinese in another font, when text in either
/// fallback, on Linux's window as well, doesn't come out as Noto Sans CJK SC
/// draws it.
Future<void> loadRealFonts({bool materialIcons = false}) async {
  final sdk =
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/'
      'material_fonts';
  await _load('Roboto', [
    for (final face in ['Regular', 'Medium', 'Bold']) '$sdk/Roboto-$face.ttf',
  ]);
  if (materialIcons) {
    await _load('MaterialIcons', ['$sdk/MaterialIcons-Regular.otf']);
  }
  final cjk = ByteData.sublistView(File(cjkTestFont).readAsBytesSync());
  // Only the first Linux Latin name: Chinese stops at the first family that
  // has it, and a later name may serve other text (DejaVu Sans is also in
  // AppTypography.ipa's fallback, whose pronunciations must keep their own
  // font, not the Chinese one).
  for (final family in {
    ...AppTypography.japaneseFallback,
    AppTypography.linuxLatinFallback.first,
  }) {
    await (FontLoader(family)..addFont(Future.value(cjk))).load();
  }

  // Each alone, as a line of one font: 本 is one of the test font's glyphs,
  // あ is kana. The theme's fallback is read on a Linux window too, where
  // the desktop's Latin fonts come first.
  for (final platform in [null, TargetPlatform.linux]) {
    debugDefaultTargetPlatformOverride = platform;
    try {
      for (final char in ['本', '智', 'あ']) {
        final noto = _size(
          char,
          const TextStyle(fontFamily: 'Noto Sans CJK SC'),
        );
        for (final (name, style) in [
          ('theme\'s', realFontStyle(40)),
          (
            'Japanese',
            realFontStyle(
              40,
            ).copyWith(fontFamilyFallback: AppTypography.japaneseFallback),
          ),
        ]) {
          final size = _size(char, style);
          expect(
            [size.width, size.height],
            [closeTo(40, 0.01), closeTo(noto.height, 0.01)],
            reason:
                '$char at 40 px in Roboto and the $name fallback'
                '${platform == null ? '' : ' on ${platform.name}'} should be '
                '1 em wide and ${noto.height} px tall, as Noto Sans CJK SC '
                'draws it',
          );
        }
      }
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }
}

/// The app theme's body text in Roboto at [size], with its Chinese fallback.
TextStyle realFontStyle(double size) => AppTheme.light().textTheme.bodyMedium!
    .copyWith(fontFamily: 'Roboto', fontSize: size);

Size _size(String text, TextStyle style) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style.copyWith(fontSize: 40)),
    textDirection: TextDirection.ltr,
  )..layout();
  final size = painter.size;
  painter.dispose();
  return size;
}

Future<void> _load(String family, List<String> paths) async {
  final loader = FontLoader(family);
  for (final path in paths) {
    loader.addFont(
      Future.value(ByteData.sublistView(File(path).readAsBytesSync())),
    );
  }
  await loader.load();
}
