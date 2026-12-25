/// American English text to Kokoro phonemes for sherpa-onnx 2.x.
///
/// sherpa-onnx 2.0 dropped eSpeak NG, and its Kokoro English frontend now
/// only looks words up in the model pack's lexicon, silently dropping every
/// word it lacks (inflections, digits, acronyms, names). Buddy therefore
/// converts text itself with a port of misaki's American lexicon rules
/// (hexgrad/misaki, Apache-2.0, via misakid 0.1.0) over the pack's own
/// `lexicon-us-en.txt`, and hands sherpa the phonemes. Files under
/// `english_g2p/` carry the attribution of the code they adapt.
///
/// Pure Dart (dart:io only) so it runs in the TTS worker isolate and under
/// `dart run`.
library;

import 'dart:io';

import 'english_g2p/chunker.dart';
import 'english_g2p/lexicon_rules.dart';
import 'english_g2p/pack_lexicon.dart';
import 'english_g2p/resolver.dart';
import 'english_g2p/tokenizer.dart';

/// American English grapheme-to-phoneme conversion over a Kokoro model pack.
final class EnglishG2p {
  EnglishG2p._(PackLexicon lexicon, this._vocabulary)
    : _rules = LexiconRules(lexicon);

  /// Reads `lexicon-us-en.txt` and `tokens.txt` from [modelDir].
  /// Synchronous (runs in the TTS worker isolate).
  ///
  /// Throws a [FileSystemException] if a file is missing and a
  /// [FormatException] if one is malformed.
  factory EnglishG2p.load(String modelDir) {
    final lexicon = PackLexicon.parse(
      File(_join(modelDir, 'lexicon-us-en.txt')).readAsBytesSync(),
    );
    final tokens = File(_join(modelDir, 'tokens.txt')).readAsLinesSync();
    return EnglishG2p._(lexicon, _parseVocabulary(tokens));
  }

  /// For tests: lexicon lines in the pack format plus the vocabulary symbols.
  ///
  /// Symbols longer than one code point cannot appear in a per-code-point
  /// phoneme string and are ignored.
  factory EnglishG2p.fromLines(
    Iterable<String> lexiconLines, {
    required Set<String> vocabulary,
  }) => EnglishG2p._(PackLexicon.fromLines(lexiconLines), <int>{
    for (final symbol in vocabulary)
      if (symbol.runes.length == 1) symbol.runes.single,
  });

  final LexiconRules _rules;
  final Set<int> _vocabulary;

  /// Phonemes for one speech segment (already stripped of markdown, URLs and
  /// emoji by Buddy's segmenter; at most ~240 chars, but must not assume it).
  ///
  /// Returns chunks of at most 510 code points, split at punctuation, then at
  /// word boundaries; every code point in every chunk is in the vocabulary.
  /// Empty chunks list when nothing speakable remains.
  EnglishPhonemes phonemize(String text) {
    final items = tokenizeEnglish(text, hasKey: _rules.hasKey);
    final spelled = EnglishResolver(_rules).resolve(items);
    final chunks = <String>[
      for (final chunk in chunkPieces(_render(items)))
        if (chunk.runes.any(_isSounded)) chunk,
    ];
    return EnglishPhonemes(
      chunks: List<String>.unmodifiable(chunks),
      spelled: List<String>.unmodifiable(spelled),
    );
  }

  /// Phoneme pieces with misaki's legacy symbols (`ɾ` -> `T`, `ʔ` -> `t`, as
  /// Kokoro v1.0 was trained), filtered to the vocabulary, and spaced the way
  /// misaki renders spaCy's whitespace: none before closing punctuation or
  /// after an opening one.
  List<PhonemePiece> _render(List<G2pItem> items) {
    final phonemes = <String>[];
    for (final item in items) {
      final raw = switch (item) {
        G2pMark(:final mark) => mark,
        G2pWord(phonemes: final value) => value,
      };
      final filtered = _filter(raw);
      if (filtered.isNotEmpty) {
        phonemes.add(filtered);
      }
    }
    return <PhonemePiece>[
      for (var index = 0; index < phonemes.length; index++)
        (
          phonemes: phonemes[index],
          space:
              index + 1 < phonemes.length &&
              !_opening.contains(phonemes[index]) &&
              !_closing.contains(phonemes[index + 1]),
        ),
    ];
  }

  String _filter(String phonemes) {
    final buffer = StringBuffer();
    var lastSpace = true;
    for (var rune in phonemes.runes) {
      rune = switch (rune) {
        0x027e => 0x54, // ɾ -> T
        0x0294 => 0x74, // ʔ -> t
        _ => rune,
      };
      if (!_vocabulary.contains(rune)) {
        continue;
      }
      if (rune == 0x20) {
        if (lastSpace) {
          continue;
        }
        lastSpace = true;
      } else {
        lastSpace = false;
      }
      buffer.writeCharCode(rune);
    }
    return buffer.toString().trim();
  }
}

/// The result of [EnglishG2p.phonemize].
final class EnglishPhonemes {
  const EnglishPhonemes({required this.chunks, required this.spelled});

  /// Phoneme strings for sherpa's `phonemeCodepoints`, in reading order.
  final List<String> chunks;

  /// Words no rule could pronounce, which were spelled out letter by letter
  /// (never silently dropped). For diagnostics and the coverage tool.
  final List<String> spelled;
}

String _join(String directory, String name) =>
    directory.endsWith('/') || directory.endsWith(Platform.pathSeparator)
    ? '$directory$name'
    : '$directory${Platform.pathSeparator}$name';

/// Parses Kokoro's `tokens.txt` (`symbol id` per line; the space symbol is
/// written as a line starting with a space).
Set<int> _parseVocabulary(List<String> lines) {
  final vocabulary = <int>{};
  for (var index = 0; index < lines.length; index++) {
    var line = lines[index];
    if (line.endsWith('\r')) {
      line = line.substring(0, line.length - 1);
    }
    if (line.trim().isEmpty) {
      continue;
    }
    final separator = line.lastIndexOf(' ');
    if (separator < 1 || int.tryParse(line.substring(separator + 1)) == null) {
      throw FormatException('tokens.txt line ${index + 1} is malformed.');
    }
    final symbol = line.substring(0, separator).runes;
    if (symbol.length == 1) {
      vocabulary.add(symbol.single);
    }
  }
  if (vocabulary.isEmpty) {
    throw const FormatException('tokens.txt has no symbols.');
  }
  return vocabulary;
}

bool _isSounded(int rune) => rune != 0x20 && !_punctuation.contains(rune);

final Set<int> _punctuation = ';:,.!?—…"()“”'.runes.toSet();
const Set<String> _opening = <String>{'(', '“'};
const Set<String> _closing = <String>{
  ',',
  '.',
  '!',
  '?',
  ';',
  ':',
  '…',
  ')',
  '”',
};
