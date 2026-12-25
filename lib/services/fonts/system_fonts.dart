import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'fontconfig_families.dart';

/// An installed font family, by the name the engine resolves it by.
@immutable
class SystemFont {
  const SystemFont(
    this.family, {
    this.hasLatin = true,
    this.hasChinese = false,
  });

  final String family;

  /// Whether the family draws English (Latin letters) itself, rather than
  /// through a fallback font.
  final bool hasLatin;

  /// Whether the family draws Chinese letters itself.
  final bool hasChinese;

  /// Whether it can draw text in the app language [languageCode] (`en` or
  /// `zh`): Settings → General → Font lists only such fonts, and a language
  /// switch the chosen one can't draw sets the system font back.
  bool supports(String languageCode) =>
      languageCode == 'zh' ? hasChinese : hasLatin;

  @override
  bool operator ==(Object other) =>
      other is SystemFont &&
      other.family == family &&
      other.hasLatin == hasLatin &&
      other.hasChinese == hasChinese;

  @override
  int get hashCode => Object.hash(family, hasLatin, hasChinese);

  @override
  String toString() =>
      'SystemFont($family${hasLatin ? ', en' : ''}${hasChinese ? ', zh' : ''})';
}

/// The font families installed on this device, one list for every platform.
///
/// Linux reads fontconfig through its C library ([fontconfigFamilies]) on a
/// background isolate; Android, iOS, macOS and Windows answer on the
/// `buddy/system_fonts` channel from their runners, which list on a
/// background thread: Android the named families of the system's font
/// configuration (`/system/etc/fonts.xml`, which is what the engine resolves
/// names against), Latin and Chinese from each family's own glyph coverage;
/// Apple platforms CoreText's families, Latin and Chinese from the fonts'
/// character sets; Windows DirectWrite's system font collection (the
/// engine's own font manager), Latin and Chinese from each family's coverage
/// of a few common letters.
abstract final class SystemFonts {
  @visibleForTesting
  static const channel = MethodChannel('buddy/system_fonts');

  static Future<List<SystemFont>>? _cached;

  /// The families, A→Z, without hidden or symbol ones ([tidy]). Listed once
  /// per run unless [forget] is called; a failed listing is tried again on
  /// the next call.
  static Future<List<SystemFont>> families() async {
    final pending = _cached ??= _list();
    try {
      return await pending;
    } catch (_) {
      if (identical(_cached, pending)) _cached = null;
      rethrow;
    }
  }

  /// Drops the listing, so the next [families] reads the device again: the
  /// font picker does on opening, and the font state on returning to the
  /// foreground while a stored font is missing (ui_font_provider.dart).
  static void forget() => _cached = null;

  static Future<List<SystemFont>> _list() async {
    if (Platform.isLinux) {
      final raw = await Isolate.run(fontconfigFamilies);
      return tidy([
        for (final f in raw)
          SystemFont(f.family, hasLatin: f.hasLatin, hasChinese: f.hasChinese),
      ]);
    }
    final raw = await channel.invokeListMethod<Object?>('families') ?? [];
    return tidy([
      for (final entry in raw)
        if (entry case {'family': final String family})
          SystemFont(
            family,
            hasLatin: entry['hasLatin'] == true,
            hasChinese: entry['hasChinese'] == true,
          ),
    ]);
  }

  /// Words that mark a family as pictures rather than letters.
  static final _pictureFamily = RegExp(
    r'emoji|symbol|icon|dingbat|wingding|webding|marlett|mdl2 assets',
    caseSensitive: false,
  );

  /// [raw] as the picker lists it: one entry per family (Latin, or Chinese,
  /// if any of its entries is), sorted A→Z ignoring case, without the
  /// families no one picks for text: system-internal ones (a name starting
  /// with `.` or `@`) and emoji, symbol and icon fonts.
  @visibleForTesting
  static List<SystemFont> tidy(Iterable<SystemFont> raw) {
    final merged = <String, SystemFont>{};
    for (final font in raw) {
      final family = font.family.trim();
      if (family.isEmpty ||
          family.startsWith('.') ||
          family.startsWith('@') ||
          _pictureFamily.hasMatch(family)) {
        continue;
      }
      final seen = merged[family];
      merged[family] = SystemFont(
        family,
        hasLatin: font.hasLatin || (seen?.hasLatin ?? false),
        hasChinese: font.hasChinese || (seen?.hasChinese ?? false),
      );
    }
    final families = merged.keys.toList()
      ..sort((a, b) {
        final folded = a.toLowerCase().compareTo(b.toLowerCase());
        return folded != 0 ? folded : a.compareTo(b);
      });
    return [for (final family in families) merged[family]!];
  }
}

/// This device's installed families; tests override it with a fake list.
final systemFontsProvider = FutureProvider<List<SystemFont>>(
  (ref) => SystemFonts.families(),
);
