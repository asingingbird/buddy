// Dart adaptation of `TokenContext` and `G2P.token_context` in
// hexgrad/misaki/misaki/en.py at fba1236595f2d2bf21d414ba6e57d25256afada3
// (Misaki 0.9.4, Apache-2.0), via misakid 0.1.0
// lib/src/languages/en/context.dart (Apache-2.0).
//
// Modifications: takes the token text and heuristic tag directly instead of
// a spaCy token.

import 'stress.dart';

/// What follows the token being resolved (resolution runs right to left).
final class G2pContext {
  const G2pContext({this.futureVowel, this.futureTo = false});

  /// Whether the next sounded phoneme is a vowel (`true`), a consonant
  /// (`false`), or unknown/after a pause (`null`).
  final bool? futureVowel;

  /// Whether the next token is the word `to` (selects `used` as in "used to").
  final bool futureTo;

  /// The context for the token left of one with [phonemes], [text] and [tag].
  G2pContext advance(String? phonemes, String text, String? tag) {
    var vowel = futureVowel;
    if (phonemes != null && phonemes.isNotEmpty) {
      for (final rune in phonemes.runes) {
        if (_pausePunctuation.contains(rune)) {
          vowel = null;
          break;
        }
        if (vowelCodePoints.contains(rune)) {
          vowel = true;
          break;
        }
        if (_consonants.contains(rune)) {
          vowel = false;
          break;
        }
      }
    }
    final to =
        text == 'to' ||
        text == 'To' ||
        (text == 'TO' && (tag == 'TO' || tag == 'IN'));
    return G2pContext(futureVowel: vowel, futureTo: to);
  }
}

final Set<int> _consonants = 'bdfhjklmnpstvwzðŋɡɹɾʃʒʤʧθ'.runes.toSet();
final Set<int> _pausePunctuation = ';:,.!?—…'.runes.toSet();
