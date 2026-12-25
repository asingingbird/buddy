import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// The Forms & Synonyms card shows a part of speech as a short italic tag. Its
/// labels come from a model, so they're often GRAMMATICAL ("plural noun", "past
/// tense") rather than a bare part of speech — those must abbreviate too, or the
/// tag reads as a sentence next to the word it labels.
void main() {
  String abbr(String s) => YoudaoDictionaryService.abbrevPos(s);

  test('bare parts of speech', () {
    expect(abbr('noun'), 'n.');
    expect(abbr('verb'), 'v.');
    expect(abbr('adjective'), 'adj.');
    expect(abbr('adverb'), 'adv.');
  });

  test('grammatical labels the model emits', () {
    expect(abbr('plural noun'), 'n. pl.');
    expect(abbr('past tense'), 'pt.');
    expect(abbr('past participle'), 'pp.');
    expect(abbr('present participle'), 'prp.');
    expect(abbr('3rd person singular present'), '3sg.');
    expect(abbr('comparative'), 'comp.');
    expect(abbr('superlative'), 'sup.');
  });

  test('case and surrounding whitespace are ignored', () {
    expect(abbr('  Verb '), 'v.');
    expect(abbr('PLURAL NOUN'), 'n. pl.');
  });

  test('an unknown multi-word label abbreviates word by word', () {
    // Never leave a long phrase sitting next to the headword.
    expect(abbr('plural verb'), 'pl. v.');
  });

  test('an unknown single word is left alone', () {
    expect(abbr('xyz'), 'xyz');
    expect(abbr(''), '');
  });
}
