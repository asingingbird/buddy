/// Script classification for text-to-speech routing.
///
/// Kokoro, the only on-device voice, reads American English: `english_g2p.dart`
/// turns **Latin** text into Kokoro phonemes and cannot pronounce Han, Hangul,
/// Kana or other scripts (sherpa-onnx 2.0 has no eSpeak NG to fall back on). So
/// before synthesizing a segment we classify its script and only hand it to a
/// voice whose supported set includes it; otherwise the caller reports
/// `TtsUnsupportedScript` instead of reading the text partly or wrongly.
///
/// Pure Dart, unit-tested in `test/services/speech/tts_script_test.dart`.
library;

import '../../domain/speech/speech_script.dart';
import '../../l10n/app_localizations.dart';

export '../../domain/speech/speech_script.dart' show SpeechScript;

/// Fraction of script-bearing runes that must be Han for a segment to count as
/// Han-dominant even when Latin runes are more numerous. Han is information-
/// dense: a CJK sentence with a few embedded English words is still a CJK
/// sentence the English voice would mangle, so we bias toward Han when present.
const double _kHanBias = 0.20;

/// Classifies the dominant [SpeechScript] of [text].
///
/// Only **script-bearing** runes vote (letters and ideographs). Script-neutral
/// runes — ASCII/fullwidth digits, punctuation, whitespace, symbols — are
/// ignored, so `2026年（星期一）` is Han (the digits/fullwidth punctuation don't
/// pull it toward Latin) and `[9]` is [SpeechScript.neutral].
///
/// Rules:
/// - No script-bearing runes → [SpeechScript.neutral].
/// - Any CJK script (Han/Hangul/Kana) present at ≥ [_kHanBias] of script-bearing
///   runes → that CJK script wins (Han preferred if several CJK present), since
///   a Latin voice can't speak it and even a minority means a CJK sentence.
/// - Otherwise the plurality script wins.
SpeechScript dominantScript(String text) {
  var latin = 0, han = 0, hangul = 0, kana = 0, devanagari = 0, other = 0;
  for (final r in text.runes) {
    switch (_scriptOf(r)) {
      case SpeechScript.latin:
        latin++;
      case SpeechScript.han:
        han++;
      case SpeechScript.hangul:
        hangul++;
      case SpeechScript.kana:
        kana++;
      case SpeechScript.devanagari:
        devanagari++;
      case SpeechScript.other:
        other++;
      case SpeechScript.neutral:
        break; // does not vote
    }
  }
  final bearing = latin + han + hangul + kana + devanagari + other;
  if (bearing == 0) return SpeechScript.neutral;

  // CJK bias: any CJK script at/above the threshold wins over Latin, because
  // a Latin-only voice cannot pronounce it.
  // Kana is checked FIRST: it's unique to Japanese, so any kana means the
  // segment is Japanese even though Japanese also mixes in Han (kanji).
  final cjkThreshold = bearing * _kHanBias;
  if (kana >= cjkThreshold && kana > 0) return SpeechScript.kana;
  if (han >= cjkThreshold && han > 0) return SpeechScript.han;
  if (hangul >= cjkThreshold && hangul > 0) return SpeechScript.hangul;
  if (devanagari > latin && devanagari > other) return SpeechScript.devanagari;

  // Plurality among the rest.
  var best = SpeechScript.latin;
  var bestCount = latin;
  if (other > bestCount) {
    best = SpeechScript.other;
    bestCount = other;
  }
  return best;
}

/// The script of a single [rune], or [SpeechScript.neutral] for digits,
/// punctuation, whitespace, and symbols (which don't determine a voice).
SpeechScript _scriptOf(int rune) {
  // Latin letters (basic + Latin-1 + Extended-A/B, common ranges, and Latin
  // Extended Additional, which holds Vietnamese letters with tone marks).
  if ((rune >= 0x41 && rune <= 0x5A) ||
      (rune >= 0x61 && rune <= 0x7A) ||
      (rune >= 0xC0 && rune <= 0x24F && rune != 0xD7 && rune != 0xF7) ||
      (rune >= 0x1E00 && rune <= 0x1EFF)) {
    return SpeechScript.latin;
  }
  // Han ideographs (CJK Unified + Extension A + compatibility).
  if ((rune >= 0x4E00 && rune <= 0x9FFF) ||
      (rune >= 0x3400 && rune <= 0x4DBF) ||
      (rune >= 0xF900 && rune <= 0xFAFF) ||
      (rune >= 0x20000 && rune <= 0x2A6DF)) {
    return SpeechScript.han;
  }
  // Hangul (syllables + Jamo).
  if ((rune >= 0xAC00 && rune <= 0xD7A3) ||
      (rune >= 0x1100 && rune <= 0x11FF) ||
      (rune >= 0x3130 && rune <= 0x318F)) {
    return SpeechScript.hangul;
  }
  // Kana (Hiragana + Katakana). Note: Japanese also uses Han; a segment with
  // kana is unmistakably Japanese, handled by the CJK bias above.
  if (rune >= 0x3040 && rune <= 0x30FF) {
    return SpeechScript.kana;
  }
  if (rune >= 0x0900 && rune <= 0x097F) return SpeechScript.devanagari;
  // Other letters we can't route to a bundled voice.
  if ((rune >= 0x0370 && rune <= 0x03FF) || // Greek
      (rune >= 0x0400 && rune <= 0x04FF) || // Cyrillic
      (rune >= 0x0590 && rune <= 0x05FF) || // Hebrew
      (rune >= 0x0600 && rune <= 0x06FF) || // Arabic
      (rune >= 0x0E00 && rune <= 0x0E7F)) {
    // Thai
    return SpeechScript.other;
  }
  // A letter of any other script (Bengali, Tamil, Georgian, Armenian,
  // Ethiopic, halfwidth katakana, the Greek, Cyrillic and Arabic extension
  // blocks…) has no phonemes either, so it must not pass as neutral and be
  // read as silence. Latin letters outside the ranges above (fullwidth, IPA)
  // and letters shared by every script (µ) stay neutral.
  if (rune >= 0x80 && _otherScriptLetter.hasMatch(String.fromCharCode(rune))) {
    return SpeechScript.other;
  }
  // Everything else — digits, punctuation, whitespace, symbols, emoji — is
  // script-neutral and does not vote.
  return SpeechScript.neutral;
}

final _otherScriptLetter = RegExp(
  r'^(?![\p{Script=Latin}\p{Script=Common}\p{Script=Inherited}])\p{L}$',
  unicode: true,
);

/// The scripts the on-device voice can pronounce, used to gate segments: a
/// segment holding any other script is skipped (never fed to the phonemizer).
class SupportedScripts {
  const SupportedScripts(this._scripts);

  final Set<SpeechScript> _scripts;

  /// Kokoro English: Latin + neutral only.
  static const english = SupportedScripts({SpeechScript.latin});

  /// Whether a segment of [script] may be synthesized by this model.
  /// [SpeechScript.neutral] (digits/punctuation only) is always allowed — every
  /// voice can read numbers and punctuation.
  bool allows(SpeechScript script) =>
      script == SpeechScript.neutral || _scripts.contains(script);

  /// Whether [text] contains ANY script-bearing rune this set can't pronounce.
  ///
  /// Stricter than checking only [dominantScript]: a segment that's mostly
  /// English but has a few CJK characters (e.g. "the word 哈喽 means hello")
  /// has dominant=latin, yet the English voice can only spell the Han runes
  /// out as nothing. So the gate rejects a segment holding even one
  /// unsupported rune, and the user is told which script was skipped.
  bool hasUnsupported(String text) {
    for (final rune in text.runes) {
      final s = _scriptOf(rune);
      if (s == SpeechScript.neutral) continue; // punctuation/digits/space
      if (!_scripts.contains(s)) return true;
    }
    return false;
  }

  /// The first unsupported script found in [text], or null if all supported.
  SpeechScript? firstUnsupported(String text) {
    for (final rune in text.runes) {
      final s = _scriptOf(rune);
      if (s == SpeechScript.neutral) continue;
      if (!_scripts.contains(s)) return s;
    }
    return null;
  }
}

/// The language name for a [SpeechScript], in the user's language — the "install
/// the matching voice" hint names the script the voice could not pronounce.
///
/// Returns null for scripts without a natural label (latin/neutral, which are
/// always supported and never surfaced). Localized here rather than at the
/// classification site: it used to hand back the English word, which then
/// landed inside the translated sentence (`本地暂不支持Chinese朗读`).
String? scriptLanguageName(AppLocalizations l10n, SpeechScript script) =>
    switch (script) {
      SpeechScript.han => l10n.settingsVoiceLanguageZh,
      SpeechScript.hangul => l10n.settingsVoiceLanguageKo,
      SpeechScript.kana => l10n.settingsVoiceLanguageJa,
      SpeechScript.devanagari => l10n.callLanguageHindi,
      SpeechScript.other => l10n.voiceScriptThisLanguage,
      SpeechScript.latin || SpeechScript.neutral => null,
    };

/// The name of read-aloud language [code] in the user's language, for the
/// "Kokoro reads English only" notice. Unnamed languages read as "this
/// language".
String readAloudLanguageName(AppLocalizations l10n, String code) =>
    switch (code.split('-').first.toLowerCase()) {
      'zh' => l10n.settingsVoiceLanguageZh,
      'de' => l10n.translateLangDe,
      'es' => l10n.callLanguageSpanish,
      'fr' => l10n.callLanguageFrench,
      'hi' => l10n.callLanguageHindi,
      'it' => l10n.callLanguageItalian,
      'ja' => l10n.settingsVoiceLanguageJa,
      'ko' => l10n.settingsVoiceLanguageKo,
      'pt' => l10n.callLanguagePortuguese,
      _ => l10n.voiceScriptThisLanguage,
    };
