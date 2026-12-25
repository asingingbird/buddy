// Dart adaptation of `apply_stress`, `restress` and `stress_weight` in
// hexgrad/misaki/misaki/en.py at fba1236595f2d2bf21d414ba6e57d25256afada3
// (Misaki 0.9.4, Apache-2.0), via misakid 0.1.0
// lib/src/languages/en/phonology.dart (Apache-2.0).
//
// Modifications: works on code-point sets; a stress mark with no following
// vowel is left in place instead of throwing, so a malformed pack entry can
// never abort speech.

/// Primary lexical stress marker.
const String primaryStress = 'ˈ';

/// Secondary lexical stress marker.
const String secondaryStress = 'ˌ';

final int _primary = primaryStress.codeUnitAt(0);
final int _secondary = secondaryStress.codeUnitAt(0);

final Set<int> _diphthongs = 'AIOQWYʤʧ'.runes.toSet();

/// Misaki's vowel symbols (also used by the right-to-left token context).
final Set<int> vowelCodePoints = 'AIOQWYaiuæɑɒɔəɛɜɪʊʌᵻ'.runes.toSet();

/// Upstream stress-comparison weight: diphthongs and affricates count twice.
int stressWeight(String phonemes) {
  var weight = 0;
  for (final rune in phonemes.runes) {
    weight += _diphthongs.contains(rune) ? 2 : 1;
  }
  return weight;
}

/// Applies Misaki's numeric stress control to [phonemes].
///
/// `null` keeps the phonemes; below -1 strips all stress; -1 (or 0/-0.5 with
/// a primary stress) demotes primary to secondary; 0/0.5/1 on unstressed
/// phonemes adds a secondary stress; 1 and above promotes a lone secondary;
/// above 1 on unstressed phonemes adds a primary stress.
String applyStress(String phonemes, num? stress) {
  if (stress == null) {
    return phonemes;
  }
  if (stress < -1) {
    return phonemes
        .replaceAll(primaryStress, '')
        .replaceAll(secondaryStress, '');
  }
  if (stress == -1 ||
      ((stress == 0 || stress == -0.5) && phonemes.contains(primaryStress))) {
    return phonemes
        .replaceAll(secondaryStress, '')
        .replaceAll(primaryStress, secondaryStress);
  }
  final hasStress =
      phonemes.contains(primaryStress) || phonemes.contains(secondaryStress);
  if ((stress == 0 || stress == 0.5 || stress == 1) && !hasStress) {
    if (!_containsVowel(phonemes)) {
      return phonemes;
    }
    return _restress('$secondaryStress$phonemes');
  }
  if (stress >= 1 &&
      !phonemes.contains(primaryStress) &&
      phonemes.contains(secondaryStress)) {
    return phonemes.replaceAll(secondaryStress, primaryStress);
  }
  if (stress > 1 && !hasStress) {
    if (!_containsVowel(phonemes)) {
      return phonemes;
    }
    return _restress('$primaryStress$phonemes');
  }
  return phonemes;
}

bool _containsVowel(String phonemes) =>
    phonemes.runes.any(vowelCodePoints.contains);

/// Moves every stress mark to just before the next vowel.
String _restress(String phonemes) {
  final runes = phonemes.runes.toList(growable: false);
  final positions = <(double, int)>[
    for (var index = 0; index < runes.length; index++)
      (index.toDouble(), runes[index]),
  ];
  for (var index = 0; index < runes.length; index++) {
    final rune = runes[index];
    if (rune != _primary && rune != _secondary) {
      continue;
    }
    int? vowelIndex;
    for (var future = index; future < runes.length; future++) {
      if (vowelCodePoints.contains(runes[future])) {
        vowelIndex = future;
        break;
      }
    }
    if (vowelIndex == null) {
      return phonemes;
    }
    positions[index] = (vowelIndex - 0.5, rune);
  }
  positions.sort((left, right) {
    final byPosition = left.$1.compareTo(right.$1);
    return byPosition != 0 ? byPosition : left.$2.compareTo(right.$2);
  });
  return String.fromCharCodes(positions.map((entry) => entry.$2));
}
