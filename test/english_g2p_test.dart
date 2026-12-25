import 'dart:io';

import 'package:buddy/services/speech/english_g2p.dart';
import 'package:buddy/services/speech/tts_segmenter.dart';
import 'package:flutter_test/flutter_test.dart';

/// sherpa-onnx 2.0 dropped eSpeak NG, so Kokoro's own English frontend
/// silently drops every word missing from the pack lexicon (created, API,
/// 2026, GitHub). EnglishG2p converts text to Kokoro phonemes itself.
///
/// The fixture at the bottom is lines copied verbatim from
/// kokoro-multi-lang-v1_0's `lexicon-us-en.txt` plus the symbols of its
/// `tokens.txt`, so every expectation is what the real pack produces.
void main() {
  EnglishG2p fixtureG2p({Set<String>? vocabulary}) =>
      EnglishG2p.fromLines(_usLexicon, vocabulary: vocabulary ?? _vocabulary);

  group('phonemize', () {
    final g2p = fixtureG2p();
    List<String> chunks(String text) => g2p.phonemize(text).chunks;
    test('SPEECH-45 line 2: a decimal is read with the digits written after '
        'its point, trailing zeros included', () {
      String read(String text) =>
          segmentForSpeech(text, language: 'en').join(' ');
      // "point" is read unstressed in a number.
      for (final (text, spoken, other) in [
        ('It is 3.10 now.', 'θɹˈi pYnt wˈʌn zˈɪɹO', 'It is 3.1 now.'),
        ('It is 2.50 now.', 'tˈu pYnt fˈIv zˈɪɹO', 'It is 2.5 now.'),
        ('It is 3.0 now.', 'θɹˈi pYnt zˈɪɹO', 'It is 3 now.'),
      ]) {
        expect(chunks(read(text)), ['ˌɪt ɪz $spoken nˈW.'], reason: text);
        expect(chunks(read(text)), isNot(chunks(read(other))), reason: text);
      }
      // As before: a decimal with no zero to lose, and an amount of money.
      expect(chunks(read('It is 10.5 now.')), ['ˌɪt ɪz tˈɛn pYnt fˈIv nˈW.']);
      expect(
        chunks(read(r'It costs $2.50 now.')),
        isNot(chunks(read('It costs 2.50 now.'))),
      );
    });

    test('SPEECH-38.3 English multiplication reaches Kokoro as times', () {
      final spoken = segmentForSpeech('12 * 4', language: 'en').join(' ');
      expect(chunks(spoken), chunks('12 times 4'));
      expect(chunks(spoken), isNot(chunks('12 4')));
    });

    test('SPEECH-45 line 1: a Markdown escape reaches Kokoro as Chat shows '
        'it, a product as times', () {
      for (final (text, read, lost) in [
        (r'Then 5 \* 3 is 15.', 'Then 5 times 3 is 15.', 'Then 5 3 is 15.'),
        (
          r'Use snake\_case for names.',
          'Use snake case for names.',
          'Use snake for names.',
        ),
      ]) {
        final spoken = segmentForSpeech(text, language: 'en').join(' ');
        expect(spoken, isNot(contains(r'\')), reason: text);
        expect(chunks(spoken), chunks(read), reason: text);
        expect(chunks(spoken), isNot(chunks(lost)), reason: text);
      }
    });

    test('SPEECH-41.2 a product before a signed number, an amount or a '
        'bracket, and 2×4, reach Kokoro as times', () {
      for (final (text, read, lost) in [
        ('Then 5 * -2 is -10.', 'Then 5 times -2 is -10.', 'Then 5 -2 is -10.'),
        (r'It is 3 * $4.50.', r'It is 3 times $4.50.', r'It is 3 $4.50.'),
        ('Add 2 * (3 + 4).', 'Add 2 times (3 + 4).', 'Add 2 (3 + 4).'),
        ('A 2×4 board.', 'A 2 times 4 board.', 'A 2 4 board.'),
      ]) {
        final spoken = segmentForSpeech(text, language: 'en').join(' ');
        expect(chunks(spoken), chunks(read), reason: text);
        expect(chunks(spoken), isNot(chunks(lost)), reason: text);
      }
    });

    test('SPEECH-41.1 a formula reaches Kokoro as nothing', () {
      final spoken = segmentForSpeech(
        r'The area is $\pi r^2$ for a circle.',
        language: 'en',
      ).join(' ');
      expect(chunks(spoken), chunks('The area is for a circle.'));
    });

    // Kokoro skipped lone marks before SPEECH-41.3 A dropped them for every
    // voice; it reads these as it did.
    test('SPEECH-41.3 Kokoro reads text with lone marks as before', () {
      for (final text in [
        'Note* applies.',
        r'$5* per month.',
        'a * b',
        'a*b',
        'A stray * mark and unfinished **bold',
        'unmatched _ at end_',
      ]) {
        final spoken = segmentForSpeech(text, language: 'en').join(' ');
        expect(chunks(spoken), chunks(text), reason: text);
      }
    });

    test('inflects words the pack only has as stems', () {
      expect(
        chunks(
          'I created the file and opened it, then generated new credentials '
          'for the workflows.',
        ),
        [
          'ˌI kɹiˈATᵻd ðə fˈIl ænd ˈOpᵊnd ɪt, ðˈɛn ʤˈɛnəɹˌATᵻd nˈu '
              'kɹədˈɛnʧᵊlz fɔɹ ðə wˈɜɹkflˌOz.',
        ],
      );
      expect(chunks('They verified it and blogged, then kept blogging.'), [
        'ðˌA vˈɛɹəfˌId ɪt ænd blˈɑɡd, ðˈɛn kˈɛpt blˈɑɡɪŋ.',
      ]);
    });

    test('reads numbers, years, ordinals, clock times, percent, currency', () {
      expect(
        chunks(
          'Chapter 3 has 42 pages, 1,250 readers, and a 3.5 percent error '
          'rate.',
        ),
        [
          'ʧˈæptəɹ θɹˈi hæz fˈɔɹTi tˈu pˈAʤᵻz, wˈʌn θˈWzᵊnd tˈu hˈʌndɹəd '
              'fˈɪfti ɹˈidəɹz, ænd ɐ θɹˈi pYnt fˈIv pəɹsˈɛnt ˈɛɹəɹ ɹˈAt.',
        ],
      );
      expect(chunks(r'It costs $42.50 in 2026, or £19 on March 5th.'), [
        'ˌɪt kˈɔsts fˈɔɹTi tˈu dˈɑləɹz ænd fˈɪfti sˈɛnts ɪn twˈɛnti '
            'twˈɛnti sˈɪks, ɔɹ nˌIntˈin pˈWndz ˌɔn mˈɑɹʧ fˈɪfθ.',
      ]);
      expect(chunks('Meet me at 3:30 on the 21st floor.'), [
        'mˈit mˌi æt θɹˈi θˈɜɹTi ˌɔn ðə twˈɛnti fˈɜɹst flˈɔɹ.',
      ]);
      expect(chunks('Call at 10:05 or 3:00, 50% off.'), [
        'kˈɔl æt tˈɛn O fˈIv ɔɹ θɹˈi əklˈɑk, fˈɪfti pəɹsˈɛnt ˈɔf.',
      ]);
    });

    test('spells acronyms by rule without reporting them', () {
      final result = g2p.phonemize(
        'Check the API docs, the LLM output, and the USA FAQ.',
      );
      expect(result.chunks, [
        'ʧˈɛk ði ˌApˌiˈI dˈɑks, ði ˌɛlˌɛlˈɛm ˈWtpˌʊt, ænd ðə jˌuˌɛsˈA '
            'ˌɛfˌAkjˈu.',
      ]);
      expect(result.spelled, isEmpty);
      // The pack only has the pronoun "us"; after an article it is a name.
      expect(chunks('We met in the US.'), ['wˌi mˈɛt ɪn ðə jˌuˈɛs.']);
    });

    test('splits CamelCase names and letter-digit runs', () {
      final result = g2p.phonemize(
        'Open GitHub, ask ChatGPT, then update it on your iPhone or MP3 '
        'player.',
      );
      expect(result.chunks, [
        'ˈOpᵊn ɡˌɪthˈʌb, ˈæsk ʧˌætʤˌipˌitˈi, ðˈɛn ˈʌpdˌAt ɪt ˌɔn jʊɹ ˈIfˌOn '
            'ɔɹ ˌɛmpˈi θɹˈi plˈAəɹ.',
      ]);
      expect(result.spelled, isEmpty);
    });

    test('reads contractions and possessives', () {
      expect(
        chunks(
          "It's the user's choice; don't worry, we'll handle the team's "
          'files.',
        ),
        ['ˌɪts ðə jˈuzəɹz ʧˈYs; dˈOnt wˈɜɹi, wil hˈændəl ðə tˈimz fˈIlz.'],
      );
      expect(chunks("The users' notes would've helped."), [
        'ðə jˈuzəɹz nˈOts wʊd hæv hˈɛlpt.',
      ]);
    });

    test('picks article forms from the following sound', () {
      expect(chunks('A cat and an owl saw the apple in a tree.'), [
        'ɐ kˈæt ænd ɐn ˈWl sˈɔ ði ˈæpᵊl ɪn ɐ tɹˈi.',
      ]);
    });

    test('attaches punctuation and reads a spaced hyphen as a pause', () {
      expect(chunks('He said "hi" (twice) — then left... Really?!'), [
        'hˌi sˈɛd “hˈI” (twˈIs) — ðˈɛn lˈɛft… ɹˈiᵊli?!',
      ]);
      expect(chunks('Wait - then left.'), ['wˈAt — ðˈɛn lˈɛft.']);
    });

    test('reads unknown compounds as one word of pack words', () {
      // Pack words joined with misaki's compound stress, as GitHub is; the
      // plural "s" moves to the second word (pub + spec, not pubs + pec) and
      // a possessive inflects the last part.
      final result = g2p.phonemize(
        "Update Riverpod, the realtime Deepgram docs and Deepgram's pubspec.",
      );
      expect(result.chunks, [
        'ˈʌpdˌAt ɹˈɪvəɹpˌɑd, ðə ɹˌiᵊltˈIm dˌipɡɹˈæm dˈɑks ænd dˌipɡɹˈæmz '
            'pˌʌbspˈɛk.',
      ]);
      expect(result.spelled, isEmpty);
    });

    test('spells unknown words letter by letter and reports them', () {
      // Neither may split: open + ai would read letter names, and
      // fin + ali + zer are fragments, not words.
      final result = g2p.phonemize('Ask openai, then the finalizer.');
      expect(result.chunks, [
        'ˈæsk ˌOpˌiˌiˌɛnˌAˈI, ðˈɛn ði ˌɛfˌIˌɛnˌAˌɛlˌIzˌiˌiˈɑɹ.',
      ]);
      expect(result.spelled, ['openai', 'finalizer']);
    });

    test('reports spelled words in reading order', () {
      final result = g2p.phonemize('Update Qwen, then the finalizer.');
      expect(result.spelled, ['Qwen', 'finalizer']);
    });

    test('returns nothing for empty or unspeakable input', () {
      for (final text in ['', '   ', '...', '?!', '— —', '"" ()', '*#~ =']) {
        final result = g2p.phonemize(text);
        expect(result.chunks, isEmpty, reason: text);
        expect(result.spelled, isEmpty, reason: text);
      }
    });

    test('uses the American lexicon and suffix rules', () {
      expect(chunks('The quick brown fox jumps over the lazy dog.'), [
        'ðə kwˈɪk bɹˈWn fˈɑks ʤˈʌmps ˈOvəɹ ðə lˈAzi dˈɔɡ.',
      ]);
      // ᵻz after a sibilant and ᵻd after d, as American misaki writes them.
      expect(chunks('Two databases reloaded.'), ['tˈu dˈæTəbˌAsᵻz ɹilˈOdᵻd.']);
    });

    test('reads vs. as versus, not as a domain', () {
      // Split at its dot, "vs." was read as a domain: "vees dot".
      expect(chunks('A vs. B, React vs. Vue and 5 vs. 3.'), [
        'ɐ vˈɜɹsəs bˈi, ɹiˈækt vˈɜɹsəs vˌijˌuˈi ænd fˈIv vˈɜɹsəs θɹˈi.',
      ]);
    });

    test('reads St. as Saint before a name and Street after one', () {
      // A capital that starts the sentence is not a street name; a number
      // before St. is.
      expect(
        chunks('Visit St. Louis, then live on Main St. in town or on 5th St.'),
        [
          'vˈɪzət sˈAnt lˈui, ðˈɛn lˈIv ˌɔn mˈAn stɹˈit ɪn tˈWn ɔɹ ˌɔn fˈɪfθ '
              'stɹˈit.',
        ],
      );
      // "I" is not a street name.
      expect(chunks('I love St. Louis.'), ['ˌI lˈʌv sˈAnt lˈui.']);
    });

    test('expands abbreviations the pack lacks, with no pause at the dot', () {
      final result = g2p.phonemize(
        'Take Fifth Ave. to Oak Rd., the Sales Dept. and Mt. Everest; read '
        'Vol. 2.',
      );
      expect(result.chunks, [
        'tˈAk fˈɪfθ ˈævənˌu tʊ ˈOk ɹˈOd, ðə sˈAlz dəpˈɑɹtmənt ænd mˈWnt '
            'ˈɛvəɹɪst; ɹˈid vˈɑljˌum tˈu.',
      ]);
      expect(result.spelled, isEmpty);
      // Name suffixes also without their dot, after a name.
      expect(chunks('King Jr. and Acme Inc. met King Jr and Acme, Inc.'), [
        'kˈɪŋ ʤˈunjəɹ ænd ˈækmi ɪnkˈɔɹpəɹˌATᵻd mˈɛt kˈɪŋ ʤˈunjəɹ ænd ˈækmi, '
            'ɪnkˈɔɹpəɹˌATᵻd.',
      ]);
    });

    test('expands days and months only with their dot', () {
      expect(
        chunks('See you Mon. to Fri., Nov. 6 or Dec. 1, and Sun. 9 Jan. 2027.'),
        [
          'sˈi ju mˈʌndˌA tə fɹˈIdˌA, nOvˈɛmbəɹ sˈɪks ɔɹ disˈɛmbəɹ wˈʌn, ænd '
              'sˈʌndˌA nˈIn ʤˈænjəwˌɛɹi twˈɛnti twˈɛnti sˈɛvən.',
        ],
      );
      // Jan and Sun are also a name and a word: dates only before a number.
      // Undotted "Ave" and "May" stay words.
      expect(chunks('I met Jan. It is the Sun. Ave Maria, May 6 or you may.'), [
        'ˌI mˈɛt ʤˌAˌAˈɛn. ˌɪt ɪz ðə sˈʌn. ˈɑvˌA mˈɑɹiə, mˈA sˈɪks ɔɹ ju mˈA.',
      ]);
    });

    test('reads units after a number', () {
      final result = g2p.phonemize(
        '6 ft, 1 ft, 1 lb, 2 lbs, 8 oz. and a 6ft wall.',
      );
      expect(result.chunks, [
        'sˈɪks fˈit, wˈʌn fˈʊt, wˈʌn pˈWnd, tˈu pˈWndz, ˈAt ˈWnsᵻz ænd ɐ sˈɪks '
            'fˈit wˈɔl.',
      ]);
      expect(result.spelled, isEmpty);
      // Not after a number, a unit stays as written.
      expect(chunks('Press the lb and oz keys.'), [
        'pɹˈɛs ði ˌɛlbˈi ænd ˈɑz kˈiz.',
      ]);
    });

    test('reads plural years, am after a number, signed amounts, sharps, '
        'yen and rupees', () {
      expect(
        chunks(
          r"The 1990's and 80's, 10am or 2pm, $-5, C# and F#, ¥500 or ₹100.",
        ),
        [
          'ðə nˌIntˈin nˈIndiz ænd ˈATiz, tˈɛn ˌAˈɛm ɔɹ tˈu pˌiˈɛm, mˈInəs fˈIv '
              'dˈɑləɹz, sˈi ʃˈɑɹp ænd ˈɛf ʃˈɑɹp, fˈIv hˈʌndɹəd jˈɛn ɔɹ wˈʌn '
              'hˈʌndɹəd ɹupˈiz.',
        ],
      );
    });

    test('folds ligatures, and Æ and Œ before a lowercase letter', () {
      // Text copied from PDFs keeps ligatures; an all-caps ÆON stays AEON.
      final result = g2p.phonemize('Our ﬁnance ﬂow, Æsir, Œuvre and ÆON.');
      expect(result.chunks, ['ˌWəɹ fˈInˌæns flˈO, ˈAsɪɹ, ˈʊvɹə ænd ˈiən.']);
      expect(result.spelled, isEmpty);
    });
  });

  group('chunks', () {
    final vocabularyRunes = {for (final symbol in _vocabulary) ...symbol.runes};

    test('split long input after sentences, within 510 code points', () {
      final g2p = fixtureG2p();
      const sentence =
          'I created the file and opened it, then generated new credentials '
          'for the workflows.';
      final single = g2p.phonemize(sentence).chunks.single;
      final result = g2p.phonemize(List.filled(20, sentence).join(' '));
      expect(result.chunks.length, greaterThan(1));
      expect(result.chunks.join(' '), List.filled(20, single).join(' '));
      for (final chunk in result.chunks) {
        expect(chunk.runes.length, lessThanOrEqualTo(510));
        expect(chunk, endsWith('.'));
        expect(chunk.runes.every(vocabularyRunes.contains), isTrue);
      }
    });

    test('split unpunctuated input at word boundaries', () {
      final result = fixtureG2p().phonemize(List.filled(300, 'then').join(' '));
      expect(result.chunks.length, greaterThan(1));
      expect(result.chunks.join(' '), List.filled(300, 'ðˈɛn').join(' '));
      for (final chunk in result.chunks) {
        expect(chunk.runes.length, lessThanOrEqualTo(510));
        expect(chunk, isNot(startsWith(' ')));
        expect(chunk, isNot(endsWith(' ')));
      }
    });

    test('drop code points outside the vocabulary', () {
      final g2p = fixtureG2p(
        vocabulary: _vocabulary.difference(const {'ᵻ', '“', '”'}),
      );
      expect(g2p.phonemize('He said "pages".').chunks, ['hˌi sˈɛd pˈAʤz.']);
    });
  });

  group('load', () {
    late Directory directory;
    setUp(() {
      directory = Directory.systemTemp.createTempSync('english_g2p_test');
    });
    tearDown(() => directory.deleteSync(recursive: true));

    void writePack({String? tokens}) {
      File(
        '${directory.path}/lexicon-us-en.txt',
      ).writeAsStringSync('${_usLexicon.join('\n')}\n');
      File('${directory.path}/tokens.txt').writeAsStringSync(
        tokens ??
            [
              for (final (id, symbol) in _vocabulary.indexed) '$symbol $id',
            ].join('\n'),
      );
    }

    test('reads lexicon-us-en.txt and tokens.txt from the model dir', () {
      writePack();
      const text = 'Two databases reloaded.';
      expect(
        EnglishG2p.load(directory.path).phonemize(text).chunks,
        fixtureG2p().phonemize(text).chunks,
      );
    });

    test('throws for missing or malformed files', () {
      expect(
        () => EnglishG2p.load(directory.path),
        throwsA(isA<FileSystemException>()),
      );
      writePack(tokens: 'no-id-here');
      expect(() => EnglishG2p.load(directory.path), throwsFormatException);
      writePack();
      File(
        '${directory.path}/lexicon-us-en.txt',
      ).writeAsStringSync('hello h ə l ˈ O\nworld\n');
      expect(() => EnglishG2p.load(directory.path), throwsFormatException);
    });
  });
}

/// Every single-code-point symbol of kokoro-multi-lang-v1_0's tokens.txt.
final Set<String> _vocabulary = {
  for (final rune
      in ';:,.!?—…"()“” \u0303ʣʥʦʨᵝꭧAIOQSTWYᵊabcdefhijklmnopqrstuvwxyzɑɐɒæβɔɕçɖð'
              'ʤəɚɛɜɟɡɥɨɪʝɯɰŋɳɲɴøɸθœɹɾɻʁɽʂʃʈʧʊʋʌɣɤχʎʒʔˈˌːʰʲ↓→↗↘ᵻ'
          .runes)
    String.fromCharCode(rune),
};

/// Lines of kokoro-multi-lang-v1_0/lexicon-us-en.txt, copied verbatim.
const List<String> _usLexicon = <String>[
  "'d d",
  "'ll ə l",
  "'m m",
  "'s s",
  "'t t",
  'a A',
  'am æ m',
  'an æ n',
  'and æ n d',
  'apple ˈ æ p ᵊ l',
  'are ɑ ɹ',
  'ask ˈ æ s k',
  'at æ t',
  'b b ˈ i',
  'blog b l ˈ ɑ ɡ',
  'brown b ɹ ˈ W n',
  'c s ˈ i',
  'call k ˈ ɔ l',
  'cat k ˈ æ t',
  'cent s ˈ ɛ n t',
  'cents s ˈ ɛ n t s',
  'chapter ʧ ˈ æ p t ə ɹ',
  'chat ʧ ˈ æ t',
  'check ʧ ˈ ɛ k',
  'choice ʧ ˈ Y s',
  'cost k ˈ ɔ s t',
  'costs k ˈ ɔ s t s',
  'create k ɹ i ˈ A t',
  'credential k ɹ ə d ˈ ɛ n ʧ ᵊ l',
  'd d ˈ i',
  'database d ˈ æ ɾ ə b ˌ A s',
  'doc d ˈ ɑ k',
  'docs d ˈ ɑ k s',
  'dog d ˈ ɔ ɡ',
  'dollar d ˈ ɑ l ə ɹ',
  'dollars d ˈ ɑ l ə ɹ z',
  'don d ˈ ɑ n',
  "don't d ˈ O n t",
  'dot d ˈ ɑ t',
  'e ˈ i',
  'eight ˈ A t',
  'eighteen ˌ A t ˈ i n',
  'eighty ˈ A ɾ i',
  'eleven ə l ˈ ɛ v ᵊ n',
  'error ˈ ɛ ɹ ə ɹ',
  'euro j ˈ ʊ ɹ O',
  'f ˈ ɛ f',
  'fifteen f ˌ ɪ f t ˈ i n',
  'fifth f ˈ ɪ f θ',
  'fifty f ˈ ɪ f t i',
  'file f ˈ I l',
  'files f ˈ I l z',
  'first f ˈ ɜ ɹ s t',
  'five f ˈ I v',
  'floor f l ˈ ɔ ɹ',
  'for f ɔ ɹ',
  'forty f ˈ ɔ ɹ ɾ i',
  'four f ˈ ɔ ɹ',
  'fourteen f ˌ ɔ ɹ t ˈ i n',
  'fourth f ˈ ɔ ɹ θ',
  'fox f ˈ ɑ k s',
  'g ʤ ˈ i',
  'genera ʤ ˈ ɛ n ə ɹ ə',
  'generate ʤ ˈ ɛ n ə ɹ ˌ A t',
  'git ɡ ˈ ɪ t',
  'h ˈ A ʧ',
  'ha h ˈ ɑ',
  'handle h ˈ æ n d ə l',
  'has h æ z',
  'have h æ v',
  'he h i',
  'help h ˈ ɛ l p',
  'helped h ˈ ɛ l p t',
  'hi h ˈ I',
  'hub h ˈ ʌ b',
  'hundred h ˈ ʌ n d ɹ ə d',
  'i ˈ I',
  'in ɪ n',
  'is ɪ z',
  'it ɪ t',
  "it's ɪ t s",
  'j ʤ ˈ A',
  'jump ʤ ˈ ʌ m p',
  'jumps ʤ ˈ ʌ m p s',
  'k k ˈ A',
  'kept k ˈ ɛ p t',
  'l ˈ ɛ l',
  'lazy l ˈ A z i',
  'left l ˈ ɛ f t',
  'm ˈ ɛ m',
  'march m ˈ ɑ ɹ ʧ',
  'me m ˌ i',
  'meet m ˈ i t',
  'met m ˈ ɛ t',
  'million m ˈ ɪ l j ᵊ n',
  'minus m ˈ I n ə s',
  'n ˈ ɛ n',
  'new n ˈ u',
  'nine n ˈ I n',
  'nineteen n ˌ I n t ˈ i n',
  'ninety n ˈ I n d i',
  'not n ˌ ɑ t',
  'note n ˈ O t',
  'notes n ˈ O t s',
  'now n ˈ W',
  'o ˈ O',
  "o'clock ə k l ˈ ɑ k",
  'off ˈ ɔ f',
  'oh ˈ O',
  'on ˌ ɔ n',
  'one w ˈ ʌ n',
  'ope ˈ O p',
  'open ˈ O p ᵊ n',
  'or ɔ ɹ',
  'output ˈ W t p ˌ ʊ t',
  'over ˈ O v ə ɹ',
  'owl ˈ W l',
  'p p ˈ i',
  'page p ˈ A ʤ',
  'pages p ˈ A ʤ ᵻ z',
  'pence p ˈ ɛ n s',
  'percent p ə ɹ s ˈ ɛ n t',
  'phone f ˈ O n',
  'player p l ˈ A ə ɹ',
  'plus p l ˈ ʌ s',
  'point p ˈ Y n t',
  'pound p ˈ W n d',
  'pounds p ˈ W n d z',
  'q k j ˈ u',
  'quick k w ˈ ɪ k',
  'r ˈ ɑ ɹ',
  'rate ɹ ˈ A t',
  'reader ɹ ˈ i d ə ɹ',
  'readers ɹ ˈ i d ə ɹ z',
  'really ɹ ˈ i ᵊ l i',
  'reload ɹ i l ˈ O d',
  's ˈ ɛ s',
  'sai s ˈ I',
  'said s ˈ ɛ d',
  'saw s ˈ ɔ',
  'second s ˈ ɛ k ə n d',
  'seven s ˈ ɛ v ə n',
  'seventeen s ˌ ɛ v ə n t ˈ i n',
  'seventy s ˈ ɛ v ə n t i',
  'six s ˈ ɪ k s',
  'sixteen s ˌ ɪ k s t ˈ i n',
  'sixty s ˈ ɪ k s t i',
  'slash s l ˈ æ ʃ',
  't t ˈ i',
  'team t ˈ i m',
  'ten t ˈ ɛ n',
  'the ð i',
  'then ð ˈ ɛ n',
  'they ð A',
  'third θ ˈ ɜ ɹ d',
  'thirteen θ ˌ ɜ ɹ t ˈ i n',
  'thirty θ ˈ ɜ ɹ ɾ i',
  'thousand θ ˈ W z ᵊ n d',
  'three θ ɹ ˈ i',
  'to t u',
  'tree t ɹ ˈ i',
  'twelve t w ˈ ɛ l v',
  'twentieth t w ˈ ɛ n t i ə θ',
  'twenty t w ˈ ɛ n t i',
  'twice t w ˈ I s',
  'two t ˈ u',
  'u j ˈ u',
  'update ˈ ʌ p d ˌ A t',
  'us ˌ ʌ s',
  'used j ˈ u z d',
  'user j ˈ u z ə ɹ',
  'users j ˈ u z ə ɹ z',
  'v v ˈ i',
  'verify v ˈ ɛ ɹ ə f ˌ I',
  'versus v ˈ ɜ ɹ s ə s',
  'w d ˈ ʌ b ᵊ l j u',
  'wait w ˈ A t',
  'we w i',
  "we'll w i l",
  'will w ɪ l',
  'workflow w ˈ ɜ ɹ k f l ˌ O',
  'worry w ˈ ɜ ɹ i',
  'would w ʊ d',
  'x ˈ ɛ k s',
  'y w ˈ I',
  'your j ʊ ɹ',
  'z z ˈ i',
  'zero z ˈ ɪ ɹ O',
  // Every pack key inside riverpod, realtime, deepgram, pubspec, openai,
  // finalizer and qwen, so compound splitting sees what the full pack offers.
  'ai ˈ A ˌ I',
  'al ˈ æ l',
  'ali ɑ l ˈ i',
  'alt ˈ ɔ l t',
  'dee d ˈ i',
  'deep d ˈ i p',
  'eep ˈ i p',
  'en ˈ ɛ n',
  'er ˈ ɜ ɹ',
  'fin f ˈ ɪ n',
  'final f ˈ I n ᵊ l',
  'finalize f ˈ I n ᵊ l ˌ I z',
  'gra ɡ ɹ ˈ ɑ',
  'gram ɡ ɹ ˈ æ m',
  'li l ˈ i',
  'na n ˈ ʌ',
  'od ˈ ɑ d',
  'op ˈ ɑ p',
  'pec p ˈ ɛ k',
  'pen p ˈ ɛ n',
  'po p ˈ O',
  'pod p ˈ ɑ d',
  'pub p ˈ ʌ b',
  'pubs p ˈ ʌ b z',
  'ra ɹ ˈ ɑ',
  'ram ɹ ˈ æ m',
  're ɹ ˌ A',
  'real ɹ ˈ i ᵊ l',
  'rive ɹ ˈ I v',
  'river ɹ ˈ ɪ v ə ɹ',
  'spec s p ˈ ɛ k',
  'ti t ˈ i',
  'tim t ˈ ɪ m',
  'time t ˈ I m',
  'ver v ˈ ɜ ɹ',
  'wen w ˈ ɛ n',
  'ze z ˈ i',
  'zer z ˈ ɜ ɹ',
  // Words of the abbreviation, number and ligature tests.
  'acme ˈ æ k m i',
  'aeon ˈ i ə n',
  'aesir ˈ A s ɪ ɹ',
  'ave ˈ ɑ v ˌ A',
  'avenue ˈ æ v ə n ˌ u',
  'december d i s ˈ ɛ m b ə ɹ',
  'department d ə p ˈ ɑ ɹ t m ə n t',
  'everest ˈ ɛ v ə ɹ ɪ s t',
  'feet f ˈ i t',
  'finance f ˈ I n ˌ æ n s',
  'flow f l ˈ O',
  'foot f ˈ ʊ t',
  'friday f ɹ ˈ I d ˌ A',
  'incorporated ɪ n k ˈ ɔ ɹ p ə ɹ ˌ A ɾ ᵻ d',
  'january ʤ ˈ æ n j ə w ˌ ɛ ɹ i',
  'junior ʤ ˈ u n j ə ɹ',
  'key k ˈ i',
  'keys k ˈ i z',
  'king k ˈ ɪ ŋ',
  'live l ˈ I v',
  'louis l ˈ u i',
  'love l ˈ ʌ v',
  'main m ˈ A n',
  'maria m ˈ ɑ ɹ i ə',
  'may m ˈ A',
  'monday m ˈ ʌ n d ˌ A',
  'mount m ˈ W n t',
  'nineties n ˈ I n d i z',
  'november n O v ˈ ɛ m b ə ɹ',
  'oak ˈ O k',
  'oeuvre ˈ ʊ v ɹ ə',
  'ounce ˈ W n s',
  'ounces ˈ W n s ᵻ z',
  'our ˌ W ə ɹ',
  'oz ˈ ɑ z',
  'pm p ˌ i ˈ ɛ m',
  'press p ɹ ˈ ɛ s',
  'react ɹ i ˈ æ k t',
  'read ɹ ˈ i d',
  'road ɹ ˈ O d',
  'rupee ɹ u p ˈ i',
  'saint s ˈ A n t',
  'sales s ˈ A l z',
  'see s ˈ i',
  'sharp ʃ ˈ ɑ ɹ p',
  'street s t ɹ ˈ i t',
  'sun s ˈ ʌ n',
  'sunday s ˈ ʌ n d ˌ A',
  'take t ˈ A k',
  'town t ˈ W n',
  'visit v ˈ ɪ z ə t',
  'volume v ˈ ɑ l j ˌ u m',
  'vs v ˈ i z',
  'wall w ˈ ɔ l',
  'yen j ˈ ɛ n',
  'you j u',
];
