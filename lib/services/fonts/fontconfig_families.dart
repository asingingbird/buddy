import 'dart:ffi';

import 'package:ffi/ffi.dart';

/// The font families fontconfig lists on this Linux system, each with whether
/// any of its fonts supports English (`:lang=en`) and Chinese (`:lang=zh`),
/// as `fc-list : family`, `fc-list :lang=en family` and `fc-list :lang=zh
/// family` would list them.
///
/// Read through fontconfig's C library rather than its `fc-list` tool: the
/// library is always there (Flutter's engine links it, and the Flatpak
/// runtime carries it, configured with the host's fonts), while the tool is a
/// separate package a system may lack. It lists what the engine resolves by
/// name: like Skia's fontconfig font manager, only scalable TrueType or CFF
/// fonts. Blocking; run it off the UI thread.
List<({String family, bool hasLatin, bool hasChinese})> fontconfigFamilies() {
  final fc = _Fontconfig(DynamicLibrary.open('libfontconfig.so.1'));
  final all = fc.families(':scalable=true');
  final latin = fc.families(':scalable=true:lang=en');
  final chinese = fc.families(':scalable=true:lang=zh');
  return [
    for (final family in all)
      (
        family: family,
        hasLatin: latin.contains(family),
        hasChinese: chinese.contains(family),
      ),
  ];
}

/// A fontconfig string, or null when it isn't UTF-8. fontconfig cleans the
/// names in a font's name table, but a font with no readable name is named
/// after its file, and a Linux file name is bytes (REG-263 line 24). Such a
/// name is skipped: the engine couldn't resolve it by name either.
String? decodeFamilyName(Pointer<Utf8> name) {
  try {
    return name.toDartString();
  } on FormatException {
    return null;
  }
}

/// The family name a font is listed under, from fontconfig's names for it:
/// [name] gives its n-th name (null past the last) and [language] that
/// name's language. Its English name, else its first; a name that isn't
/// UTF-8 ([decodeFamilyName]) is passed over, and null when none is left.
String? fontFamilyName(
  Pointer<Utf8>? Function(int n) name,
  String? Function(int n) language,
) {
  String? first;
  for (var n = 0; ; n++) {
    final raw = name(n);
    if (raw == null) return first;
    final decoded = decodeFamilyName(raw);
    if (decoded == null) continue;
    if (language(n) == 'en') return decoded;
    first ??= decoded;
  }
}

final class _FcFontSet extends Struct {
  @Int32()
  external int nfont;
  @Int32()
  external int sfont;
  external Pointer<Pointer<Void>> fonts;
}

/// fontconfig's `FcResultMatch`.
const _fcResultMatch = 0;

class _Fontconfig {
  _Fontconfig(DynamicLibrary lib)
    : _nameParse = lib
          .lookupFunction<
            Pointer<Void> Function(Pointer<Utf8>),
            Pointer<Void> Function(Pointer<Utf8>)
          >('FcNameParse'),
      _objectSetCreate = lib
          .lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>(
            'FcObjectSetCreate',
          ),
      _objectSetAdd = lib
          .lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Utf8>),
            int Function(Pointer<Void>, Pointer<Utf8>)
          >('FcObjectSetAdd'),
      _fontList = lib
          .lookupFunction<
            Pointer<_FcFontSet> Function(
              Pointer<Void>,
              Pointer<Void>,
              Pointer<Void>,
            ),
            Pointer<_FcFontSet> Function(
              Pointer<Void>,
              Pointer<Void>,
              Pointer<Void>,
            )
          >('FcFontList'),
      _getString = lib
          .lookupFunction<
            Int32 Function(
              Pointer<Void>,
              Pointer<Utf8>,
              Int32,
              Pointer<Pointer<Utf8>>,
            ),
            int Function(
              Pointer<Void>,
              Pointer<Utf8>,
              int,
              Pointer<Pointer<Utf8>>,
            )
          >('FcPatternGetString'),
      _fontSetDestroy = lib
          .lookupFunction<
            Void Function(Pointer<_FcFontSet>),
            void Function(Pointer<_FcFontSet>)
          >('FcFontSetDestroy'),
      _patternDestroy = lib
          .lookupFunction<
            Void Function(Pointer<Void>),
            void Function(Pointer<Void>)
          >('FcPatternDestroy'),
      _objectSetDestroy = lib
          .lookupFunction<
            Void Function(Pointer<Void>),
            void Function(Pointer<Void>)
          >('FcObjectSetDestroy');

  final Pointer<Void> Function(Pointer<Utf8>) _nameParse;
  final Pointer<Void> Function() _objectSetCreate;
  final int Function(Pointer<Void>, Pointer<Utf8>) _objectSetAdd;
  final Pointer<_FcFontSet> Function(
    Pointer<Void>,
    Pointer<Void>,
    Pointer<Void>,
  )
  _fontList;
  final int Function(Pointer<Void>, Pointer<Utf8>, int, Pointer<Pointer<Utf8>>)
  _getString;
  final void Function(Pointer<_FcFontSet>) _fontSetDestroy;
  final void Function(Pointer<Void>) _patternDestroy;
  final void Function(Pointer<Void>) _objectSetDestroy;

  /// The family names of the fonts matching [pattern] (fontconfig's name
  /// syntax). A font names its family in several languages; its English name
  /// is the one kept, else its first.
  Set<String> families(String pattern) => using((arena) {
    final family = 'family'.toNativeUtf8(allocator: arena);
    final familyLang = 'familylang'.toNativeUtf8(allocator: arena);
    final format = 'fontformat'.toNativeUtf8(allocator: arena);
    final query = _nameParse(pattern.toNativeUtf8(allocator: arena));
    final objects = _objectSetCreate();
    _objectSetAdd(objects, family);
    _objectSetAdd(objects, familyLang);
    _objectSetAdd(objects, format);
    final set = _fontList(nullptr, query, objects);
    _objectSetDestroy(objects);
    _patternDestroy(query);
    if (set == nullptr) return const {};
    final value = arena<Pointer<Utf8>>();
    bool has(Pointer<Void> font, Pointer<Utf8> object, int n) =>
        _getString(font, object, n, value) == _fcResultMatch;
    String? read(Pointer<Void> font, Pointer<Utf8> object, int n) =>
        has(font, object, n) ? decodeFamilyName(value.value) : null;
    final names = <String>{};
    try {
      for (var i = 0; i < set.ref.nfont; i++) {
        final font = set.ref.fonts[i];
        final kind = read(font, format, 0);
        if (kind != 'TrueType' && kind != 'CFF') continue;
        final name = fontFamilyName(
          (n) => has(font, family, n) ? value.value : null,
          (n) => read(font, familyLang, n),
        );
        if (name != null) names.add(name);
      }
    } finally {
      _fontSetDestroy(set);
    }
    return names;
  });
}
