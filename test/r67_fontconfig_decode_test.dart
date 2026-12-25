import 'dart:ffi';

import 'package:buddy/services/fonts/fontconfig_families.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';

/// REG-263 line 24: fontconfig names a font with no readable name after its
/// file, and a Linux file name is bytes, so one family name may not be
/// UTF-8. It is skipped (the engine couldn't resolve it either) rather than
/// breaking the whole font list.
void main() {
  Pointer<Utf8> bytes(List<int> name) {
    final p = malloc<Uint8>(name.length + 1);
    addTearDown(() => malloc.free(p));
    for (final (i, b) in name.indexed) {
      p[i] = b;
    }
    p[name.length] = 0;
    return p.cast<Utf8>();
  }

  test('a name that isn\'t UTF-8 decodes to null, not a throw', () {
    expect(decodeFamilyName(bytes([0x42, 0x61, 0x64, 0xFF])), isNull);
  });

  test('a UTF-8 name decodes as it is', () {
    expect(decodeFamilyName(bytes('Noto Serif'.codeUnits)), 'Noto Serif');
    expect(decodeFamilyName(bytes([0xE5, 0xAE, 0x8B, 0xE4, 0xBD, 0x93])), '宋体');
  });

  /// A font as fontconfig lists it: its names' bytes and their languages.
  String? listedAs(List<(List<int>, String?)> names) => fontFamilyName(
    (n) => n < names.length ? bytes(names[n].$1) : null,
    (n) => names[n].$2,
  );

  const bad = [0x42, 0x61, 0x64, 0xFF];
  final serif = 'Noto Serif'.codeUnits;
  const song = [0xE5, 0xAE, 0x8B, 0xE4, 0xBD, 0x93];

  test('the font loop lists the other fonts and names when one name isn\'t '
      'UTF-8', () {
    final fonts = [
      [(bad, null)],
      [(serif, 'en')],
      [(bad, 'en'), (song, 'zh')],
      [(song, 'zh'), (bad, 'zh'), ('SimSun'.codeUnits, 'en')],
    ];
    expect(
      [for (final font in fonts) ?listedAs(font)],
      ['Noto Serif', '宋体', 'SimSun'],
    );
  });

  test('a font\'s English name is listed, else its first', () {
    expect(listedAs([(song, 'zh'), (serif, 'en')]), 'Noto Serif');
    expect(listedAs([(song, 'zh'), ('Song'.codeUnits, 'zh-tw')]), '宋体');
    expect(listedAs(const []), isNull);
  });
}
