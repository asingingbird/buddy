import 'package:betto_lang_detector/betto_lang_detector.dart';

import 'english_words.dart';
import 'tts_segmenter.dart';

/// The detector's languages minus Latin, Esperanto and Breton: written
/// languages no reply is in, which outscored real ones on short Romance text
/// (Portuguese came out as Latin). The rest stay in on purpose: restricted to
/// a few candidates, German came out as French and Dutch as English, so Kokoro
/// read them with English pronunciation and no warning.
const _candidateLanguages = {
  'af', 'ar', 'bg', 'bn', 'ca', 'cs', 'da', 'de', 'el', 'en', 'es', 'et', //
  'eu', 'fa', 'fi', 'fr', 'ga', 'gl', 'gu', 'ha', 'he', 'hi', 'hr', 'hu', //
  'hy', 'id', 'it', 'ja', 'ko', 'ku', 'lt', 'lv', 'mr', 'ms', 'nl', 'no', //
  'pl', 'pt', 'ro', 'ru', 'sk', 'sl', 'so', 'st', 'sv', 'sw', 'th', 'tl', //
  'tr', 'uk', 'ur', 'vi', 'yo', 'zh', 'zu',
};

final _languageDetector = LanguageDetector.pureDart(
  restrictTo: _candidateLanguages,
  minConfidence: 0.35,
);

/// Below this many Latin letters the n-gram guess is noise ("Hello! How can I
/// help?" scores as Breton), so short text keeps the [fallback].
const _minLatinLettersToDetect = 30;

/// How close to the best guess English must score for one English-only word
/// to keep it. On short English the n-gram detector often ranks Danish,
/// Norwegian, Swedish, Afrikaans or Turkish first, with English at 0.7-0.95 of
/// the best score. Short French or Spanish can score English as close, so the
/// words must be English too.
const _englishCloseToBest = 0.7;

/// How close Vietnamese must score to the best guess for
/// [_unmarkedVietnameseWords] not to count as English-only words.
const _vietnameseInRange = 0.5;

/// The share of the words that count (common English words,
/// [commonEnglishWords], and words known to be another language's) that must
/// be common English words; at least two. Words Buddy doesn't know count for
/// neither side, so a few names, dishes or foreign words don't refuse English
/// text, wherever the n-gram guess ranks English.
const _commonEnglishShare = 0.6;

/// Common English words that are not words in the other Latin-script
/// candidates, so one of them in close text is enough to keep English.
/// Excluded on purpose: "been" (Dutch leg), "use" (Spanish imperative),
/// "will" (German), "just" (Swedish), loanwords such as "sorry" and "okay".
const _englishOnlyWords = {
  'about', 'after', 'again', 'always', 'and', 'any', 'anything', //
  'because', 'before', 'could', 'each', 'every', 'everything', 'from', //
  'get', 'here', 'him', 'his', 'how', 'if', 'into', 'it', 'its', 'keep', //
  'know', 'many', 'much', 'need', 'never', 'not', 'nothing', 'now', 'only', //
  'other', 'our', 'out', 'please', 'really', 'she', 'should', 'some', //
  'something', 'than', 'that', 'the', 'their', 'them', 'then', 'there', //
  'these', 'they', 'this', 'those', 'through', 'try', 'up', 'very', 'were', //
  'what', 'when', 'where', 'which', 'who', 'whom', 'whose', 'why', 'with', //
  'without', 'would', 'yet', 'you', 'your', 'yours', //
  "aren't", "can't", "couldn't", "didn't", "doesn't", "don't", "i'd", //
  "i'll", "i'm", "i've", "isn't", "it's", "let's", "shouldn't", "that's", //
  "there's", "they're", "wasn't", "we'll", "we're", "weren't", "what's", //
  "won't", "wouldn't", "you'd", "you'll", "you're", "you've",
};

/// English-only words that are also Vietnamese typed without tone marks: thể
/// and thế ("the"), thật ("that"), thêm ("them"), thân ("than"), thẹn
/// ("then"), ít ("it"). When Vietnamese scores close they don't count as
/// English-only words.
const _unmarkedVietnameseWords = {'the', 'that', 'them', 'than', 'then', 'it'};

/// Common English words that other candidates share ("in", "is", "to", "for"):
/// only a run of them, a third of the words, keeps English.
const _sharedEnglishWords = {
  'all', 'an', 'are', 'at', 'be', 'but', 'by', 'can', 'for', 'had', 'have', //
  'i', 'in', 'is', 'just', 'me', 'my', 'of', 'or', 'so', 'to', 'us', 'was', //
  'we', 'will',
};

/// Function words of French, Spanish, Portuguese and Italian (articles,
/// prepositions, "and", "is"); [foreignFunctionWords] holds the other
/// candidates' and reads the same way. Read as the word, each counts against
/// English and keeps [englishWordsCommonInRomance] and the sign words from
/// counting as English, so "Um hotel central e um restaurante popular." stays
/// Portuguese. A few are English too ("per", "um", "de"); English with one of
/// them is judged as without the Romance words. Written in capitals beside
/// English words with lower-case letters, or after a time in such text, they
/// are abbreviations ("UN Climate Summit", "Doors 8 PM ET"), as is the e of
/// "e-mail": they count for neither side. Beside other words in title case
/// ("UN Plaza", "UN Restaurante") they may be the word: the shared words count
/// for neither side, and they aren't counted ([_functionWordReading]).
const _romanceFunctionWords = {
  'à', 'au', 'aux', 'avec', 'ce', 'cette', 'dans', 'des', 'du', 'est', 'et', //
  'le', 'les', 'ou', 'pour', 'qui', 'sont', 'sur', 'très', 'une', //
  'al', 'con', 'del', 'el', 'en', 'es', 'las', 'lo', 'los', 'muy', 'para', //
  'por', 'que', 'un', 'una', 'y', //
  'ao', 'com', 'da', 'das', 'de', 'dos', 'e', 'é', 'em', 'muito', 'na', //
  'não', 'o', 'os', 'pela', 'pelo', 'são', 'um', 'uma', //
  'che', 'della', 'di', 'è', 'gli', 'il', 'la', 'nel', 'nella', 'per', 'sono',
};

/// Latin letters, including Latin Extended Additional (U+1E00-1EFF), which
/// holds Vietnamese letters with tone marks (ạ, ế, ở, ữ); not × and ÷, which
/// sit among them ("Tables 2×4").
const _latinLetters =
    r'A-Za-z\u00c0-\u00d6\u00d8-\u00f6\u00f8-\u024f\u1e00-\u1eff';

final _word = RegExp("[$_latinLetters]+(?:['’][A-Za-z]+)*");

/// A Latin letter.
final _latinLetter = RegExp('[$_latinLetters]');

/// A letter outside ASCII, in a lower-case word of [_word].
final _nonAsciiLetter = RegExp(r"[^a-z']");

final _mailAfterE = RegExp('-mail', caseSensitive: false);
final _lowerCaseLetter = RegExp('[a-z]');

/// A clock time or AM/PM just before a word: "7 ", "7:30 ", "19.30 ", "7pm ",
/// "8 p.m. ", "PM ".
final _timeBefore = RegExp(
  r'(?:(?:^|[^\d.:])\d{1,2}(?:[:.]\d\d)?\s*(?:[ap]\.?\s?m\b\.?)?|\b[ap]\.?\s?m\b\.?)\s+$',
  caseSensitive: false,
);
final _numberBefore = RegExp(r'\d\s*$');
final _numberAfter = RegExp(r'\s*\d');

/// English titles before a name ("Doctor Muñoz", "Dr Peña").
const _titles = {
  'doctor', 'dr', 'mr', 'mrs', 'ms', 'miss', 'professor', 'prof', //
};

/// Letters that French, Spanish, Portuguese, Italian, Catalan and Romanian
/// don't write ("Björk", "Søren", "Škoda").
final _nonRomanceLetter = RegExp('[äåæøößčćďěłńňőřśšťůűýźżž]');

/// The language of [text] as an ISO 639-1 code, for read-aloud routing.
///
/// Only what is read aloud counts: fenced code, inline code, link targets and
/// markup are skipped, and the Latin guess also skips tables. Script decides
/// first: kana is Japanese, Han Chinese, Hangul Korean, Devanagari Hindi.
/// Other scripts (Cyrillic, Arabic, ...) and Latin text of at least
/// [_minLatinLettersToDetect] letters go to the n-gram detector, which keeps
/// English when it scores close to the best guess and the words are English,
/// or, wherever English ranks, when most of the words that count are common
/// English words. Latin text that is foreign with no foreign function word
/// read as the word is "und": too short for the guess to name it.
/// Shorter Latin text is too little evidence: it keeps [fallback] (the last
/// language Chat read) when that is English, Spanish, French, Italian or
/// Portuguese, and is English otherwise.
String detectReadAloudTextLanguage(String text, {String fallback = 'en'}) =>
    detectReadAloudTextLanguageOrNull(text) ??
    // A previous non-Latin read must not select a voice that skips Latin text.
    (const {'en', 'es', 'fr', 'it', 'pt'}.contains(fallback) ? fallback : 'en');

/// [detectReadAloudTextLanguage] without its fallback: null for Latin text of
/// fewer than [_minLatinLettersToDetect] letters, too little to tell.
String? detectReadAloudTextLanguageOrNull(String text) {
  // The script is judged on the sanitized text, which keeps every script and
  // also counts tables.
  final prose = sanitizeForSpeech(text);
  // Japanese commonly contains more kanji than kana, so a dominant-script
  // detector can report Han even when the text is unambiguously Japanese.
  if (prose.runes.any((rune) => rune >= 0x3040 && rune <= 0x30FF)) return 'ja';
  final script = _languageDetector.dominantScript(prose);
  switch (script) {
    case 'Deva':
      return 'hi';
    case 'Hani':
      return 'zh';
    case 'Hang':
      return 'ko';
    case null || 'Latn':
      break;
    default:
      return switch (_languageDetector.detect(prose)) {
        Detected(best: final guess) => guess.code,
        Undetermined() => 'und',
      };
  }
  // The Latin guess reads the segments with Latin letters: another script's
  // sentences match no Latin profile and only shift the guess between close
  // languages.
  final spoken = segmentForSpeech(text).where(_latinLetter.hasMatch).join(' ');
  if (_latinLetter.allMatches(spoken).length < _minLatinLettersToDetect) {
    return null;
  }
  return switch (_languageDetector.detect(spoken)) {
    Detected(:final best, :final ranked) => switch (_wordVerdict(
      spoken,
      best,
      ranked,
    )) {
      _WordVerdict.english => 'en',
      _WordVerdict.foreign => best.code,
      _WordVerdict.foreignUnnamed => 'und',
    },
    Undetermined() => 'en',
  };
}

/// What the words make of Latin text ([_wordVerdict]).
enum _WordVerdict {
  english,

  /// Not English: the n-gram guess names the language.
  foreign,

  /// Not English, with no foreign function word read as the word: only sign
  /// words, accented foreign words or a capital function word inside a name
  /// mark it. On text this short the n-gram guess often
  /// names the wrong language ("Hotel Central / Restaurant / Tiefgarage"
  /// came out Spanish), so no language is named: Kokoro's notice says "this
  /// language" (owner, 2026-11-15: REG-263 line 14, B).
  foreignUnnamed,
}

/// [_WordVerdict.english] when [spoken] is English although English is ranked
/// below [best]: it scores within [_englishCloseToBest] and has an
/// English-only word (two when Vietnamese scores at least [_vietnameseInRange]
/// of [best], wherever it ranks, not counting [_unmarkedVietnameseWords]), or
/// shared English words making up a third of the words (at least three); or,
/// wherever English ranks, at least two words and [_commonEnglishShare] of the
/// words that count are common English words (see there). Text that isn't
/// English is [_WordVerdict.foreignUnnamed] when no foreign function word read
/// as the word marks it.
_WordVerdict _wordVerdict(
  String spoken,
  LanguageGuess best,
  List<LanguageGuess> ranked,
) {
  if (best.code == 'en') return _WordVerdict.english;
  final english = ranked.where((guess) => guess.code == 'en').firstOrNull;
  final matches = _word.allMatches(spoken).toList();
  final words = [
    for (final match in matches) match[0]!.toLowerCase().replaceAll('’', "'"),
  ];
  if (english != null &&
      english.confidence >= best.confidence * _englishCloseToBest) {
    final vietnameseClose = ranked.any(
      (guess) =>
          guess.code == 'vi' &&
          guess.confidence >= best.confidence * _vietnameseInRange,
    );
    final englishOnly = {
      for (final word in words)
        if (_englishOnlyWords.contains(word) &&
            !(vietnameseClose && _unmarkedVietnameseWords.contains(word)))
          word,
    };
    if (englishOnly.length >= (vietnameseClose ? 2 : 1)) {
      return _WordVerdict.english;
    }
    final shared = words.where(_sharedEnglishWords.contains).length;
    if (shared >= 3 && shared * 3 >= words.length) return _WordVerdict.english;
  }
  // Only words known to be another candidate's count against English: its
  // function words read as the word ([_functionWordReading]), its sign words
  // ([foreignSignWords]) and words with ß. A word Buddy doesn't know (a name,
  // a dish, a brand, a rare English word, a word of another language) counts
  // for neither side: Kokoro reads it all the same, spelling it if it isn't
  // in its lexicon (owner request, 2026-11-14).
  final readings = [
    for (var i = 0; i < words.length; i++)
      _romanceFunctionWords.contains(words[i]) ||
              foreignFunctionWords.contains(words[i])
          ? _functionWordReading(spoken, matches, words, i)
          : null,
  ];
  bool isForeign(String word) =>
      word.contains('ß') || foreignSignWords.contains(word);
  // A word spelled the same in a Romance candidate, or its inflection
  // ("services", "trains"), is English evidence unless something marks
  // another language: a function word, a foreign word or, as signs have no
  // function words, a word of a Romance candidate with a letter outside ASCII
  // ("Hôtel", "Típic"; it counts for neither side itself). Then it counts for
  // neither side.
  var marked = false;
  for (var i = 0; i < words.length && !marked; i++) {
    marked = switch (readings[i]) {
      null => isForeign(words[i]) || _isAccentedForeign(words, i),
      _Reading.abbreviation => false,
      _Reading.word || _Reading.inName => true,
    };
  }
  var counted = 0, common = 0, signWords = 0, signPlurals = 0;
  var foreignFunction = 0, englishFunction = 0;
  var ownEnglish = false;
  for (var i = 0; i < words.length; i++) {
    final word = words[i];
    if (_englishOnlyWords.contains(word) ||
        _sharedEnglishWords.contains(word)) {
      englishFunction++;
    }
    // Before the English check, which would take a foreign word for an
    // inflection ("hiss", "toiletter", "soldes": his, toilet, sold).
    if (readings[i] == _Reading.word) {
      foreignFunction++;
      counted++;
      continue;
    }
    if (readings[i] == null && isForeign(word)) {
      counted++;
      continue;
    }
    if (readings[i] == _Reading.abbreviation ||
        readings[i] == _Reading.inName ||
        _sharedEnglishWords.contains(word) ||
        englishWordsCommonElsewhere.contains(word)) {
      continue;
    }
    if (englishSignWordsCommonElsewhere.contains(word)) {
      signWords++;
      continue;
    }
    if (_isSignWordPlural(word)) {
      signPlurals++;
      continue;
    }
    final english = isCommonEnglishWord(word, also: englishAccentedLoanwords);
    if (english ||
        (!marked &&
            isCommonEnglishWord(word, also: englishWordsCommonInRomance))) {
      counted++;
      common++;
      if (english) ownEnglish = true;
    }
  }
  // The sign words English shares with other languages' signs ("Lounge",
  // "Buffet") and their plurals are English words when nothing marks another
  // language (SPEECH-35 line 1). Beside a word that counts against English
  // they are not: the singulars count against it unless the text has a common
  // English word of its own, and the plurals count against it, or foreign
  // signs reach the share on hotel and restaurant (REG-254 line 2).
  if (!marked) {
    counted += signWords + signPlurals;
    common += signWords + signPlurals;
  } else if (counted > common) {
    if (!ownEnglish) counted += signWords;
    counted += signPlurals;
  }
  // Prose with more foreign function words than English ones is foreign,
  // however many of its other words are English ("Le site internet propose
  // une version mobile.").
  if (foreignFunction >= 2 && foreignFunction > englishFunction) {
    return _WordVerdict.foreign;
  }
  if (common >= 2 && common >= counted * _commonEnglishShare) {
    return _WordVerdict.english;
  }
  // Marked, but by no function word read as the word: a sign word, an
  // accented foreign word or a capital function word inside a name.
  return marked && !readings.contains(_Reading.word)
      ? _WordVerdict.foreignUnnamed
      : _WordVerdict.foreign;
}

/// Whether [word] is the plural of a word in
/// [englishSignWordsCommonElsewhere]: "lounges", "lobbies".
bool _isSignWordPlural(String word) {
  for (final (ending, replacement) in const [
    ('ies', 'y'),
    ('es', ''),
    ('s', ''),
  ]) {
    if (word.endsWith(ending) &&
        englishSignWordsCommonElsewhere.contains(
          word.substring(0, word.length - ending.length) + replacement,
        )) {
      return true;
    }
  }
  return false;
}

/// How a function word of another candidate ([_romanceFunctionWords],
/// [foreignFunctionWords]) reads.
enum _Reading {
  /// The word of that language: evidence of it, counted against English.
  word,

  /// Written in capitals inside a name in title case, next to a word that isn't
  /// English or is shared with that language ("UN Plaza", "Restaurant LE
  /// Gourmet", "UN Restaurante"): it may be the word, so the shared words
  /// count for neither side, but it isn't counted itself.
  inName,

  /// An abbreviation: neither evidence of the language nor counted.
  abbreviation,
}

/// How [matches]' word at [i] ([words] holds them in lower case), a function
/// word of another candidate in [spoken], reads:
/// - an abbreviation when written in capitals with only English words with
///   lower-case letters beside it ("UN Climate Summit", "Visit the UN
///   Store"), or after a clock time or AM/PM in text with lower-case letters
///   ("Doors 8 PM ET", a time zone), the e of "e-mail", and mi after a number
///   in any case ("Downtown 6 mi", "Rest Area 12 Mi", "DOWNTOWN 6 MI": the
///   unit; REG-263 line 28, REG-267 line 15);
/// - [_Reading.inName] when written in capitals beside another word with
///   lower-case letters;
/// - the word otherwise: written in lower case, in an all-caps heading
///   ("HOTEL DE LA GARE"), or between numbers ("2 ET 3").
_Reading _functionWordReading(
  String spoken,
  List<Match> matches,
  List<String> words,
  int i,
) {
  final match = matches[i];
  final word = match[0]!;
  if (word.toLowerCase() == 'e' && spoken.startsWith(_mailAfterE, match.end)) {
    return _Reading.abbreviation;
  }
  // The dozen characters before it hold "19.30 p.m. ".
  final before = spoken.substring(
    match.start > 12 ? match.start - 12 : 0,
    match.start,
  );
  if (words[i] == 'mi' && _numberBefore.hasMatch(before)) {
    return _Reading.abbreviation;
  }
  if (word.length < 2 || word != word.toUpperCase()) return _Reading.word;
  if (_numberBefore.hasMatch(before) &&
      spoken.startsWith(_numberAfter, match.end)) {
    return _Reading.word;
  }
  if (_timeBefore.hasMatch(before) && spoken.contains(_lowerCaseLetter)) {
    return _Reading.abbreviation;
  }
  final beside = [
    for (final at in [i - 1, i + 1])
      if (at >= 0 &&
          at < matches.length &&
          matches[at][0]! != matches[at][0]!.toUpperCase())
        words[at],
  ];
  if (beside.isEmpty) return _Reading.word;
  return beside.every(isCommonEnglishWord)
      ? _Reading.abbreviation
      : _Reading.inName;
}

/// Whether [words]' word at [i] is a word of a Romance candidate with a letter
/// outside ASCII: not English, not an accented loanword English writes
/// ("Jalapeño", "Résumé", "Château": [englishAccentedLoanwords]), and not a
/// name: a possessive ("Zoë's"), after a title ("Doctor Muñoz") or with a
/// letter those languages don't write ("Björk").
bool _isAccentedForeign(List<String> words, int i) {
  final word = words[i];
  return _nonAsciiLetter.hasMatch(word) &&
      !_nonRomanceLetter.hasMatch(word) &&
      !word.endsWith("'s") &&
      !(i > 0 && _titles.contains(words[i - 1])) &&
      !isCommonEnglishWord(word, also: englishAccentedLoanwords);
}

/// Endings matched to find a listed base form: plurals and third person,
/// past tense, -ing, -ly, comparatives.
const _inflections = [
  ('ies', 'y'), ('es', ''), ('s', ''), ('ied', 'y'), ('ed', ''), ('ed', 'e'), //
  ('ing', ''), ('ing', 'e'), ('ily', 'y'), ('ly', ''), ('ier', 'y'), //
  ('iest', 'y'), ('er', ''), ('er', 'e'), ('est', ''), ('est', 'e'),
];

/// Whether [word] (lower case) is a common English word, or a word in [also],
/// or an inflection of one: "reminders", "stopped", "today's".
bool isCommonEnglishWord(String word, {Set<String> also = const {}}) {
  bool listed(String form) =>
      commonEnglishWords.contains(form) ||
      _englishOnlyWords.contains(form) ||
      also.contains(form);
  if (listed(word)) return true;
  final base = word.endsWith("'s") ? word.substring(0, word.length - 2) : word;
  if (base != word && listed(base)) return true;
  for (final (ending, replacement) in _inflections) {
    if (!base.endsWith(ending) || base.length - ending.length < 2) continue;
    final stem = base.substring(0, base.length - ending.length);
    if (listed('$stem$replacement')) return true;
    // A doubled final consonant: stopped, running, bigger, biggest.
    if (replacement.isEmpty &&
        const {'ed', 'ing', 'er', 'est'}.contains(ending) &&
        stem.length >= 3 &&
        stem[stem.length - 1] == stem[stem.length - 2] &&
        listed(stem.substring(0, stem.length - 1))) {
      return true;
    }
  }
  return false;
}

/// Whether [language] (a code like `en` or a locale like `en-US`) has an
/// on-device read-aloud voice. Only English does: Kokoro, phonemized by
/// `english_g2p.dart`. A cloud voice reads every other language.
bool hasOnDeviceReadAloud(String language) =>
    language.split('-').first.toLowerCase() == 'en';

/// Heart, the strongest American English Kokoro voice and the default.
const kDefaultKokoroSpeaker = 3;
