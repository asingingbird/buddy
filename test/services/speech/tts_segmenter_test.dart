import 'package:buddy/services/speech/tts_segmenter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('segmentForSpeech', () {
    test('empty / whitespace / punctuation-only yields no segments', () {
      expect(segmentForSpeech(''), isEmpty);
      expect(segmentForSpeech('   \n\n  '), isEmpty);
      expect(segmentForSpeech('...'), isEmpty);
      expect(segmentForSpeech('. , ; :'), isEmpty);
    });

    test('drops fenced code blocks entirely', () {
      const md =
          'Here is code:\n\n```dart\nvoid main() {}\nprint("hi");\n```\n\nDone.';
      final segs = segmentForSpeech(md);
      final joined = segs.join(' ');
      expect(joined, contains('Here is code'));
      expect(joined, contains('Done'));
      expect(joined, isNot(contains('void main')));
      expect(joined, isNot(contains('print')));
    });

    test('drops tilde-fenced code blocks', () {
      const md = 'Intro.\n\n~~~\nsecret code line\n~~~\n\nOutro.';
      final joined = segmentForSpeech(md).join(' ');
      expect(joined, contains('Intro'));
      expect(joined, contains('Outro'));
      expect(joined, isNot(contains('secret code')));
    });

    // SPEECH-52 line 3: fences as Chat's parser (CommonMark) reads them.
    // A line holding a whole ``` code span opened a fence for read-aloud,
    // which then skipped the rest of the reply; Chat shows it as inline
    // code with the text after it.
    test('a line holding a whole ``` code span is no fence: the text after '
        'it is read, the code is not', () {
      const md =
          'To install it, run:\n```npm install buddy```\nThen restart the '
          'app.\n\nThat is all you need.';
      final joined = segmentForSpeech(md).join(' ');
      expect(joined, contains('To install it, run'));
      expect(joined, contains('Then restart the app'));
      expect(joined, contains('That is all you need'));
      expect(joined, isNot(contains('npm')));

      const alone =
          'Use this command:\n\n```git status```\n\nIt lists the files you '
          'changed.';
      final read = segmentForSpeech(alone).join(' ');
      expect(read, contains('It lists the files you changed'));
      expect(read, isNot(contains('git status')));
    });

    test('a block opened with four backticks is closed by four, not by a '
        '```bash line inside it', () {
      const md =
          'Your README can hold:\n\n````markdown\n```bash\nnpm install\n```\n'
          '````\n\nThat block is shown as written.';
      final joined = segmentForSpeech(md).join(' ');
      expect(joined, contains('Your README can hold'));
      expect(joined, isNot(contains('npm install')));
      expect(joined, contains('That block is shown as written'));

      const five =
          'Here is a sample:\n\n`````\n````\ninner code\n````\n`````\n\n'
          'Done here.';
      final read = segmentForSpeech(five).join(' ');
      expect(read, isNot(contains('inner code')));
      expect(read, contains('Done here'));
    });

    test('a fence closes only on its own mark, at least as long, with '
        'nothing after it', () {
      // A ```python line inside a ``` block is the block's text.
      const md = 'Before.\n\n```\ncode one\n```python\ncode two\n```\n\nAfter.';
      final joined = segmentForSpeech(md).join(' ');
      expect(joined, contains('Before'));
      expect(joined, isNot(contains('code')));
      expect(joined, contains('After'));
      // A longer run closes; a tilde line doesn't close a backtick block.
      const longer = 'Start.\n\n```\nfirst\n~~~\nsecond\n`````\n\nEnd.';
      final read = segmentForSpeech(longer).join(' ');
      expect(read, isNot(contains('first')));
      expect(read, isNot(contains('second')));
      expect(read, contains('End'));
      // Indented, as inside a list item, it is still a fence.
      const listed = '1. Run:\n   ```bash\n   npm install\n   ```\n\nNext.';
      final listedRead = segmentForSpeech(listed).join(' ');
      expect(listedRead, isNot(contains('npm')));
      expect(listedRead, contains('Next'));
    });

    test('a tilde fence may hold tildes in its info string, as in Chat', () {
      const md = 'Try it:\n~~~ruby puts 1 ~~~\nIt prints one.\n~~~\n\nAfter.';
      final joined = segmentForSpeech(md).join(' ');
      expect(joined, contains('Try it'));
      expect(joined, isNot(contains('It prints one')));
      expect(joined, contains('After'));
    });

    test('drops markdown tables', () {
      const md = '''
Before table.

| Name | Age |
|------|-----|
| Ann  | 30  |
| Bob  | 25  |

After table.''';
      final joined = segmentForSpeech(md).join(' ');
      expect(joined, contains('Before table'));
      expect(joined, contains('After table'));
      expect(joined, isNot(contains('Ann')));
      expect(joined, isNot(contains('Age')));
    });

    test('each list item becomes its own segment', () {
      const md = '- First item\n- Second item\n- Third item';
      final segs = segmentForSpeech(md);
      expect(segs, hasLength(3));
      expect(segs[0], 'First item');
      expect(segs[1], 'Second item');
      expect(segs[2], 'Third item');
    });

    test('ordered list items become their own segments', () {
      const md = '1. Alpha\n2. Beta\n3) Gamma';
      final segs = segmentForSpeech(md);
      expect(segs, hasLength(3));
      expect(segs[0], 'Alpha');
      expect(segs[1], 'Beta');
      expect(segs[2], 'Gamma');
    });

    test('heading is its own segment', () {
      const md = '## Overview\n\nThis is a paragraph.';
      final segs = segmentForSpeech(md);
      expect(segs.first, 'Overview');
      expect(segs, contains('This is a paragraph.'));
    });

    test('packs multiple short sentences up to the cap', () {
      const md = 'One. Two. Three. Four.';
      final segs = segmentForSpeech(md, maxSegmentChars: 240);
      // All four short sentences fit in one segment.
      expect(segs, hasLength(1));
      expect(segs.first, 'One. Two. Three. Four.');
    });

    test('splits sentences across segments when exceeding the cap', () {
      // Each sentence ~20 chars; cap 30 forces one sentence per segment.
      const md =
          'Sentence number one. Sentence number two. Sentence number '
          'three.';
      final segs = segmentForSpeech(md, maxSegmentChars: 30);
      expect(segs.length, greaterThanOrEqualTo(3));
      for (final s in segs) {
        expect(s.length, lessThanOrEqualTo(30));
      }
    });

    test('hard-wraps a single oversized sentence at word boundaries', () {
      final long = 'word ' * 100; // 500 chars, no sentence terminator
      final segs = segmentForSpeech(long.trim(), maxSegmentChars: 50);
      expect(segs.length, greaterThan(1));
      for (final s in segs) {
        expect(s.length, lessThanOrEqualTo(50));
        expect(s.trim(), isNotEmpty);
      }
    });

    test('keeps a long sentence WHOLE instead of cutting mid-clause', () {
      // Regression: this bullet is 256 chars, just over the 240 cap, so the old
      // hard-wrap split it into "…the true cost is much" + "higher." — two synth
      // calls, audible as a gap between two adjacent words.
      const bullet =
          '* **The Toll of the War:** U.S. Defense Secretary Pete Hegseth '
          'testified on Capitol Hill that the war with Iran began on February 28 '
          'and has cost the U.S. at least 37.5 billion so far, though independent '
          'experts suggest the true cost is much higher [3].';
      final segs = segmentForSpeech(bullet);
      expect(segs.length, 1, reason: 'one sentence => one segment');
      expect(
        segs.single,
        contains('much higher'),
        reason: 'must not split between "much" and "higher"',
      );
    });

    test('does not treat an abbreviation period as a sentence end', () {
      // "U.S." previously terminated the sentence, so the remainder was spoken
      // as a separate clip starting mid-sentence ("at least ...").
      const md =
          'It has cost the U.S. at least 37.5 billion dollars so far, '
          'though Dr. Smith and Mr. Jones disagree. A new sentence follows.';
      // Both sentences fit the cap, so they're packed into one segment; the
      // point is that no abbreviation period produced a break.
      final segs = segmentForSpeech(md, maxSegmentChars: 120);
      expect(
        segs.first,
        contains('U.S. at least'),
        reason: '"U.S." must not end the sentence',
      );
      expect(segs.first, contains('Dr. Smith'));
      expect(segs.first, contains('Mr. Jones'));
      expect(
        segs.last,
        startsWith('A new sentence'),
        reason: 'the real terminator still splits',
      );
    });

    test('strips inline markup and bare URLs from spoken text', () {
      const md =
          'See **bold** and _italic_ and `inline code` and [a link](https://x.com) '
          'and https://bare.url here.';
      final joined = segmentForSpeech(md).join(' ');
      expect(joined, contains('bold'));
      expect(joined, contains('italic'));
      expect(joined, contains('a link'));
      expect(joined, isNot(contains('*')));
      expect(joined, isNot(contains('_')));
      expect(joined, isNot(contains('`')));
      expect(joined, isNot(contains('http')));
      expect(joined, isNot(contains('bare.url')));
    });

    // SPEECH-44: the long-token cap measured a link with its address, so a
    // long address took the label (and, in a script without spaces, the
    // whole paragraph around it) with it.
    group('a link with a long address keeps its label', () {
      final longUrl =
          'https://www.google.com/maps/dir/Central+Station,+Amsterdam/'
          'Rijksmuseum,+Museumstraat+1,+1071+XX+Amsterdam/@52.3676,4.8913,'
          '14z/data=!3m1!4b1!4m14!4m13!1m5!1m1!1s0x47c609c3db87e4bb:'
          '0xb3a175ceffbd0a9f!2m2!1d4.9001!2d52.3791!1m5!1m1!1s0x47c609eec1b'
          'b16e5:0xd54373ae6a408585';
      String read(String md, [String language = 'en']) =>
          segmentForSpeech(md, language: language).join(' ');

      test('in English, one word or two, and a full stop after it', () {
        expect(longUrl.length, greaterThan(200));
        expect(
          read('See [Rijksmuseum]($longUrl) for opening hours.'),
          'See Rijksmuseum for opening hours.',
        );
        expect(
          read('Open [Google Maps]($longUrl) to see the route.'),
          'Open Google Maps to see the route.',
        );
        expect(
          read('Book at [Rijksmuseum](https://x.nl/${'a' * 190}).'),
          'Book at Rijksmuseum.',
        );
        expect(
          read('See the ![museum map](https://x.nl/${'a' * 190}) first.'),
          'See the museum map first.',
        );
      });

      test('in Chinese and Japanese, the paragraph around it', () {
        expect(
          read(
            '你可以在[谷歌地图]($longUrl)上查看路线，大约需要二十分钟。'
                '博物馆九点开门。',
            'zh',
          ),
          allOf(contains('你可以在谷歌地图上查看路线'), contains('博物馆九点开门。')),
        );
        expect(
          read(
            'この美術館は月曜日が休館日です。詳しくは'
                '[公式サイト](https://example.jp/${'a' * 150})をご覧ください。',
            'ja',
          ),
          allOf(contains('この美術館は'), contains('詳しくは公式サイトをご覧ください。')),
        );
      });

      test('a bare long address, and a long token, still go', () {
        expect(read('Open $longUrl now.'), 'Open now.');
        expect(read('Hash ${'f' * 250} here.'), 'Hash here.');
        expect(read('Label [${'x' * 250}](https://x.nl) here.'), 'Label here.');
      });
    });

    // SPEECH-50 line 1: the link rule ended the address at its first ")",
    // so the rest of an address holding parentheses was read after the label.
    test('a link whose address holds parentheses is read by its label', () {
      String read(String md) => segmentForSpeech(md, language: 'en').join(' ');
      expect(
        read(
          '[Mercury](https://en.wikipedia.org/wiki/Mercury_(planet)) is the '
          'closest planet.',
        ),
        'Mercury is the closest planet.',
      );
      expect(
        read(
          'See [the Treaty](https://en.wikipedia.org/wiki/'
          'Treaty_of_Paris_(1783)) for details.',
        ),
        'See the Treaty for details.',
      );
      expect(
        read('![a chart](https://example.com/c_(1).png) shows it.'),
        'a chart shows it.',
      );
      expect(read('[Plain](https://example.com/page) stays.'), 'Plain stays.');
      expect(
        read('[Titled](https://example.com/x "The title") stays.'),
        'Titled stays.',
      );
      expect(read('[A file](<my file (1).md>) stays.'), 'A file stays.');
      expect(read('[a](x) and (an aside).'), 'a and (an aside).');
      // An unbalanced "(" still ends the address at the first ")".
      expect(read('[a](https://x.com/(b) more.'), 'a more.');
    });

    // SPEECH-48: a bare address was taken up to the next space, with the
    // punctuation after it and, in Chinese or Japanese, the rest of the
    // paragraph Chat shows after it.
    group('a bare address leaves what Chat shows after it', () {
      String read(String md, [String language = 'en']) =>
          segmentForSpeech(md, language: language).join(' ');

      test('the punctuation and closing bracket after it', () {
        expect(
          read('Visit https://example.com. Then click Save.'),
          'Visit. Then click Save.',
        );
        expect(
          read('Read more at https://example.com, then reply.'),
          'Read more at, then reply.',
        );
        expect(
          read('Have you tried https://example.com? It works.'),
          'Have you tried? It works.',
        );
        expect(
          read('The docs (see https://docs.example.com/guide) cover it.'),
          'The docs (see ) cover it.',
        );
        expect(
          read('Docs: https://example.com/a; then https://example.com/b.'),
          'Docs:; then.',
        );
      });

      test('the address keeps its own marks and brackets', () {
        expect(
          read('Read https://en.wikipedia.org/wiki/Mercury_(planet) now.'),
          'Read now.',
        );
        expect(read('Open https://x.com/a?b=1&c=2.html today.'), 'Open today.');
        expect(read('See **https://example.com**, then go.'), 'See, then go.');
      });

      // SPEECH-51 line 4: a dash or an ellipsis joined to the address took
      // the word after it along ("Visit is free.").
      test('a dash, an ellipsis, a curly quote or a guillemet joined to it, '
          'and the word after it', () {
        expect(
          read('Visit https://example.com—it is free.'),
          'Visit —it is free.',
        );
        expect(
          read(
            'Download it from https://www.python.org/downloads/—pick 3.12 '
            'or later.',
          ),
          'Download it from —pick 3.12 or later.',
        );
        expect(
          read('Visit https://example.com–it is free.'),
          'Visit –it is free.',
        );
        expect(read('See https://example.com…more.'), 'See …more.');
        expect(
          read('Open “https://example.com” in a browser.'),
          'Open “ ” in a browser.',
        );
        expect(
          read('Open ‘https://example.com’ in a browser.'),
          'Open ‘ ’ in a browser.',
        );
        expect(read('Lisez «https://example.com»puis.'), 'Lisez « »puis.');
      });

      test('in Chinese and Japanese, the words after it', () {
        expect(
          read(
            '详情请见官网https://www.python.org/downloads/，下载最新版本后运行'
                '安装程序。安装完成后重启电脑。',
            'zh',
          ),
          allOf(
            startsWith('详情请见官网'),
            contains('下载最新版本后运行安装程序。'),
            contains('安装完成后重启电脑。'),
          ),
        );
        expect(
          read('官网 https://www.python.org/downloads/，下载最新版本后运行安装程序。', 'zh'),
          allOf(startsWith('官网'), contains('下载最新版本后运行安装程序。')),
        );
        expect(
          read(
            '公式サイトはhttps://www.python.org/です。ダウンロードして'
                'インストールしてください。',
            'ja',
          ),
          allOf(
            startsWith('公式サイトは'),
            contains('です。'),
            contains('ダウンロードしてインストールしてください。'),
          ),
        );
      });
    });

    // SPEECH-45 line 1: Chat shows a mark escaped with a backslash as the
    // mark alone, as text; read-aloud sent the backslash, and an escaped *
    // or _ was taken as markup.
    group('a Markdown escape is read as Chat shows it', () {
      String read(String md) => segmentForSpeech(md, language: 'en').join(' ');

      test('as its mark, never as markup, with no backslash', () {
        for (final (text, spoken) in [
          (r'Then 5 \* 3 is 15.', 'Then 5 times 3 is 15.'),
          (
            r'Use snake\_case for variable names.',
            'Use snake case for '
                'variable names.',
          ),
          (
            r'Wrap it in \[brackets\] like this.',
            'Wrap it in [brackets] like '
                'this.',
          ),
          (r'1\. This line is not a list.', '1. This line is not a list.'),
          (r'\# Not a heading', '# Not a heading'),
          (
            r'The ticket costs \$5 and \$10 for two.',
            r'The ticket costs $5 '
                r'and $10 for two.',
          ),
          (r'Use a \# heading.', 'Use a # heading.'),
          (r'An \*important\* word.', 'An important word.'),
          (r'Use \`ticks\` here.', 'Use `ticks` here.'),
          (r'A path: C:\\Users\\me.', r'A path: C:\Users\me.'),
          // Not an escape: a backslash before a letter stays.
          (r'Open C:\Users\me now.', r'Open C:\Users\me now.'),
        ]) {
          expect(read(text), spoken, reason: text);
        }
      });

      test('every ASCII mark loses its backslash', () {
        const marks = r'''!"#$%&'()*+,-./:;<=>?@[\]^_`{|}~''';
        for (final mark in marks.split('')) {
          expect(
            read('a \\$mark b'),
            isNot(
              contains(
                r'\'
                '$mark',
              ),
            ),
            reason: mark,
          );
        }
      });

      test('inside a formula or code, an escape is left with it', () {
        expect(read(r'So $a\*b$ holds.'), 'So holds.');
        expect(read(r'Run `a\*b` now.'), 'Run now.');
        expect(read(r'Then \*\*5 \* 3\*\* is 15.'), 'Then 5 times 3 is 15.');
      });
    });

    test('does not leave a stray "dot" after stripped inline code', () {
      const md = 'Then run `npm install`.';
      final segs = segmentForSpeech(md);
      expect(segs, hasLength(1));
      // The period should hug "run" with no floating punctuation segment.
      expect(segs.first, matches(RegExp(r'Then run\s*\.$')));
      expect(segs.first, isNot(contains(' .')));
    });

    test('handles CJK sentence terminators', () {
      const md = '你好。今天天气很好！你呢？';
      final segs = segmentForSpeech(md);
      final joined = segs.join('');
      expect(joined, contains('你好'));
      expect(joined, contains('今天天气很好'));
      expect(joined, contains('你呢'));
    });

    test('keeps sentences in every script, not only Latin and CJK', () {
      for (final text in [
        'Доброе утро! Сегодня очень хорошая погода, и мы идём в парк.',
        'Добрий ранок! Сьогодні чудова погода.',
        'यह एक सुंदर दिन है और मैं बहुत खुश हूँ।',
        'صباح الخير، الطقس جميل اليوم.',
        'Καλημέρα, ο καιρός είναι υπέροχος σήμερα.',
        'בוקר טוב, מזג האוויר נפלא היום.',
        'สวัสดีตอนเช้า วันนี้อากาศดีมาก',
      ]) {
        expect(segmentForSpeech(text), [text], reason: text);
      }
      // Headings and list items, and digits of other scripts.
      expect(segmentForSpeech('## Погода\n\n- Сегодня солнечно\n- १२'), [
        'Погода',
        'Сегодня солнечно',
        '१२',
      ]);
    });

    test('still drops emoji- and punctuation-only text in any script', () {
      expect(segmentForSpeech('🎉🚀 ✨'), isEmpty);
      expect(segmentForSpeech('- 👍\n- …\n- ؟ ، ।\n- «»'), isEmpty);
    });

    test('splits long paragraphs at the sentence ends of every script', () {
      // Hindi ends a sentence with the danda (।), Urdu with ۔ and Arabic asks
      // with ؟; Russian and Greek sentences start with a capital that is not
      // A-Z, and Greek asks with ;. Each segment is its own synth request and
      // clip, so a paragraph over the cap must break at a sentence end: never
      // mid-sentence, and a long one not as one request.
      const hindi =
          'आज सुबह मैं जल्दी उठा क्योंकि आज मौसम बहुत सुहावना था। '
          'मैंने अपने दोस्तों को फ़ोन किया और उन्हें पार्क में मिलने के लिए '
          'बुलाया। हम सब ने मिलकर पार्क में लंबी सैर की और फिर एक पेड़ के '
          'नीचे बैठ गए। मेरा दोस्त राहुल घर से स्वादिष्ट समोसे और मीठी '
          'जलेबियाँ लेकर आया था। हमने वहाँ बैठकर खाना खाया और बहुत सारी '
          'बातें कीं। दोपहर को बच्चों का एक समूह क्रिकेट खेलने आया और '
          'उन्होंने हमें भी बुलाया। हम सबने उनके साथ दो घंटे तक क्रिकेट '
          'खेला और बहुत मज़ा किया। शाम को हम थके हुए लेकिन खुश होकर अपने '
          'अपने घर लौट आए। कल हम फिर से वहीं मिलेंगे और नए खेल खेलेंगे।';
      const russian =
          'Сегодня утром я проснулся очень рано. За окном светило яркое '
          'солнце. Я быстро позавтракал и позвонил своему старому другу '
          'Андрею. Мы договорились встретиться у входа в городской парк. '
          'Парк был полон людей, которые гуляли с детьми и собаками. Мы долго '
          'шли по тенистой аллее и разговаривали о работе. Андрей рассказал, '
          'что недавно переехал в новую квартиру. Он очень доволен, потому '
          'что рядом есть большая библиотека. Потом мы зашли в маленькое кафе '
          'на берегу реки. Там мы заказали горячий чай и свежие пирожки с '
          'яблоками. Официантка была очень вежливой и быстро принесла заказ. '
          'Мы сидели там почти два часа и смотрели на воду. Вечером я '
          'вернулся домой уставшим, но счастливым.';
      const arabic =
          'هل تعرف أين تقع المكتبة الجديدة في وسط المدينة؟ لقد افتتحت '
          'الأسبوع الماضي بالقرب من الحديقة العامة الكبيرة. يقول الناس إنها '
          'تحتوي على آلاف الكتب باللغتين العربية والإنجليزية. هل تريد أن '
          'نذهب إليها معا يوم السبت القادم في الصباح؟ يمكننا أن نقرأ هناك '
          'لبضع ساعات ثم نتناول الغداء في المطعم المجاور. أخبرني إذا كان '
          'هذا الموعد يناسبك حتى أحجز طاولة مسبقا.';
      const urdu =
          'کل صبح میں بہت جلدی اٹھا کیونکہ موسم بہت خوشگوار تھا۔ میں نے اپنے '
          'دوستوں کو فون کیا اور انہیں پارک میں ملنے کے لیے بلایا۔ کیا آپ کو '
          'معلوم ہے کہ اس پارک میں ایک بہت پرانی جھیل بھی ہے؟ ہم سب نے جھیل '
          'کے کنارے بیٹھ کر کھانا کھایا اور بہت باتیں کیں۔ شام کو ہم تھکے '
          'ہوئے لیکن خوش ہو کر اپنے اپنے گھر واپس آ گئے۔';
      const greek =
          'Τι κάνεις σήμερα; Θέλεις να πάμε μια βόλτα στο πάρκο; Ο καιρός '
          'είναι υπέροχος και ο ήλιος λάμπει. Ελπίζω να έρθεις κι εσύ.';
      for (final (text, cap, ends) in [
        (hindi, kDefaultMaxSegmentChars, '।'),
        (russian, kDefaultMaxSegmentChars, '.'),
        (arabic, kDefaultMaxSegmentChars, '.؟'),
        (urdu, 120, '۔؟'),
        (greek, 60, '.;'),
      ]) {
        final segs = segmentForSpeech(text, maxSegmentChars: cap);
        expect(segs.length, greaterThan(1), reason: text);
        expect(segs.join(' '), text);
        for (final s in segs) {
          expect(s.length, lessThanOrEqualTo(cap), reason: s);
          expect(ends, contains(s[s.length - 1]), reason: s);
        }
      }

      // A Latin sentence may start with an accented capital or ¿.
      expect(
        segmentForSpeech(
          'Il est parti hier soir avec ses amis pour la gare du Nord. '
          'À demain, dit-il en riant.',
          maxSegmentChars: 60,
        ),
        [
          'Il est parti hier soir avec ses amis pour la gare du Nord.',
          'À demain, dit-il en riant.',
        ],
      );
      expect(
        segmentForSpeech(
          'Mañana salimos temprano hacia la estación de tren. '
          '¿Vienes con nosotros?',
          maxSegmentChars: 60,
        ),
        [
          'Mañana salimos temprano hacia la estación de tren.',
          '¿Vienes con nosotros?',
        ],
      );

      // The double danda, the Armenian, Ethiopic, Myanmar and Khmer full
      // stops, the Ethiopic question mark and the Greek question mark end a
      // sentence too.
      for (final end in ['॥', '։', '።', '፧', '။', '។', '\u037E']) {
        expect(
          segmentForSpeech(
            'Ok$end two three four five$end',
            maxSegmentChars: 20,
          ),
          ['Ok$end', 'two three four five$end'],
          reason: end,
        );
      }
    });

    test('does not break after abbreviations and initials in other scripts', () {
      // A Cyrillic capital or a Devanagari letter after a period starts a
      // sentence, but not after "проф." or an initial, and "रु. 500" (Rs. 500)
      // is one phrase.
      expect(
        segmentForSpeech(
          'Вчера проф. Иванов и А. С. Петров открыли в г. Казань музей '
          'им. Пушкина на ул. Ленина. Все были рады.',
          maxSegmentChars: 60,
        ),
        [
          'Вчера проф. Иванов и А. С. Петров открыли в г. Казань музей '
              'им. Пушкина на ул. Ленина.',
          'Все были рады.',
        ],
      );
      expect(
        segmentForSpeech(
          'डॉ. शर्मा और प्रो. वर्मा ने कहा कि इसकी कीमत रु. 500 है। '
          'हम कल फिर आएंगे।',
          maxSegmentChars: 40,
        ),
        [
          'डॉ. शर्मा और प्रो. वर्मा ने कहा कि इसकी कीमत रु. 500 है।',
          'हम कल फिर आएंगे।',
        ],
      );
      // A Greek letter before an English semicolon asks no question.
      expect(
        segmentForSpeech(
          'Take the angle θ; then double it.',
          maxSegmentChars: 20,
        ),
        ['Take the angle θ; then double it.'],
      );
      // A single Chinese character is a word, not an initial.
      expect(
        segmentForSpeech(
          'Most strings use 你. The rest use 您.',
          maxSegmentChars: 20,
        ),
        ['Most strings use 你.', 'The rest use 您.'],
      );
    });

    // Over the cap, a paragraph is cut at a sentence end; a cut after «оз.»,
    // «Δρ.», «कि.मी.» or «гг.» is heard as the sentence stopping in mid-air.
    test('cuts long paragraphs only at real sentence ends', () {
      for (final (text, firstEnd) in [
        (
          'Прошлым летом мы с друзьями отправились в долгое путешествие по '
              'Сибири на поезде и машине. Сначала мы три дня ехали по '
              'Транссибирской магистрали, а потом взяли машину в Иркутске. Мы '
              'были на оз. Байкал целую неделю и жили в маленьком деревянном '
              'доме у самой воды. Вода там удивительно чистая, а вечерами мы '
              'сидели у костра и пели песни.',
          'в Иркутске.',
        ),
        (
          'Χθες το απόγευμα πήγα στο νοσοκομείο για τον ετήσιο έλεγχο που '
              'κάνω κάθε χρόνο τον Νοέμβριο. Περίμενα σχεδόν μία ώρα στην '
              'αίθουσα αναμονής, γιατί είχε πολύ κόσμο εκείνη τη μέρα. Τελικά με '
              'εξέτασε ο Δρ. Παπαδόπουλος, ο οποίος είναι πολύ καλός και '
              'υπομονετικός γιατρός. Μου είπε ότι όλα είναι εντάξει και ότι '
              'πρέπει να περπατάω περισσότερο.',
          'εκείνη τη μέρα.',
        ),
        (
          'पिछले साल हम परिवार के साथ आगरा घूमने गए थे और वह यात्रा बहुत '
              'यादगार रही। हमने सुबह जल्दी दिल्ली से अपनी कार में यात्रा शुरू '
              'की और रास्ते में एक ढाबे पर नाश्ता किया। दिल्ली से आगरा लगभग 230 '
              'कि.मी. दूर है और एक्सप्रेसवे से वहां पहुंचने में करीब तीन घंटे '
              'लगते हैं। ताजमहल को देखकर सभी बच्चे बहुत खुश हुए।',
          'नाश्ता किया।',
        ),
        (
          'Наш учитель истории очень любит рассказывать о прошлом. На '
              'последнем уроке он долго говорил о том, как жила наша страна в '
              'трудные годы. По его словам, в 1941–1945 гг. Советский Союз '
              'потерял десятки миллионов людей, и почти каждая семья помнит '
              'своих погибших. После урока мы ещё долго обсуждали это в '
              'коридоре.',
          'в трудные годы.',
        ),
      ]) {
        final segments = segmentForSpeech(text);
        expect(segments, hasLength(2), reason: text);
        expect(segments.first, endsWith(firstEnd));
        expect(segments.join(' '), text);
      }
    });

    test(
      'does not break after Cyrillic, Greek, Hindi and Arabic abbreviations',
      () {
        for (final sentence in [
          'Мы были на оз. Байкал целую неделю.',
          'Это сказал ген. Кутузов перед боем.',
          'Мы ехали через пос. Октябрьский и дер. Ивановку.',
          'Мы живём на наб. Фонтанки в доме три.',
          'В Московской обл. Подольск — крупный город.',
          'Он приехал из гор. Тулы вчера.',
          'Это был кн. Владимир, а не гр. Толстой.',
          'Ми відпочивали в смт. Ворзель усе літо.',
          'Согласно ст. 15 Конституции это запрещено.',
          'Мы встретились у ст. Курская и пошли пешком.',
          'В 1941–1945 гг. Советский Союз потерял миллионы людей.',
          'В XVIII–XIX вв. Россия сильно изменилась.',
          'Данные приведены в табл. 3 и на рис. 4.',
          'Об этом сказано в гл. 2 нашей книги.',
          'Он живёт в пгт. Новый Свет у самого моря.',
          'Слово «смартфон» (от англ. Smartphone) пришло недавно.',
          'Название происходит от лат. Rosa и означает розу.',
          'Слово «бутерброд» (от нем. Butterbrot) знают все.',
          'Слово «пляж» (от франц. Plage) пришло давно.',
          'Слово «театр» (от греч. Θέατρον) очень старое.',
          'Бюджет составил 20 млн. USD, а сборы превысили 1 млрд. USD.',
          'Ноутбук стоит около 2 тыс. USD в этом магазине.',
          'Ο Δρ. Παπαδόπουλος είναι γιατρός.',
          'Ο Καθ. Παπαδόπουλος δίδαξε σήμερα.',
          'Πήγαμε στον Αγ. Νικόλαο το καλοκαίρι.',
          'अशोक ने 268 ई.पू. से 232 ई.पू. तक शासन किया।',
          'उन्होंने पी.एच.डी. की उपाधि ली।',
          'चावल का दाम 50 रुपये प्रति कि.ग्रा. है।',
          'उसने बी.ए. पूरा किया और उ.प्र. लौट गया।',
          'स्व. इंदिरा गांधी प्रधानमंत्री थीं।',
          'قدم أ.د. محمد علي المحاضرة.',
        ]) {
          expect(segmentForSpeech(sentence, maxSegmentChars: 1), [
            sentence,
          ], reason: sentence);
        }
        // A full word before the period still ends the sentence.
        expect(
          segmentForSpeech(
            'Мы поехали на озеро. Байкал был красив.',
            maxSegmentChars: 1,
          ),
          ['Мы поехали на озеро.', 'Байкал был красив.'],
        );
        expect(
          segmentForSpeech('हम घर गए। वह बहुत सुंदर था।', maxSegmentChars: 1),
          ['हम घर गए।', 'वह बहुत सुंदर था।'],
        );
      },
    );

    test('strips web-search citation indices (TTS only)', () {
      // "[2]", "[5, 9]", "[3-5]" are inline citations from search — not spoken.
      const md =
          'The sky is blue [2]. Water is wet [5, 9]. Grass is green [3-5].';
      final segs = segmentForSpeech(md);
      final joined = segs.join(' ');
      expect(joined, contains('The sky is blue'));
      expect(joined, contains('Water is wet'));
      expect(joined, contains('Grass is green'));
      expect(joined, isNot(contains('[')));
      expect(joined, isNot(contains(']')));
      expect(joined, isNot(contains('2')));
      expect(joined, isNot(contains('5')));
      // No dangling " ." left where a citation preceded the period.
      expect(joined, isNot(contains(' .')));
    });

    test('citation strip does not leave a spoken "dot"', () {
      const md = 'It rained today [7].';
      final segs = segmentForSpeech(md);
      expect(segs, hasLength(1));
      expect(segs.first, 'It rained today.');
    });

    test('does NOT strip non-numeric bracketed text', () {
      // Only digit-citations are stripped; keep real bracketed words.
      const md = 'See the note [TODO] and the value [x].';
      final joined = segmentForSpeech(md).join(' ');
      expect(joined, contains('TODO'));
      expect(joined, contains('x'));
    });

    test('mixed structure: heading + paragraph + list + code', () {
      const md = '''
# Title

Intro paragraph here.

- Item one
- Item two

```
ignored = true
```

Final words.''';
      final segs = segmentForSpeech(md);
      expect(segs, contains('Title'));
      expect(segs, contains('Intro paragraph here.'));
      expect(segs, contains('Item one'));
      expect(segs, contains('Item two'));
      expect(segs, contains('Final words.'));
      expect(segs.join(' '), isNot(contains('ignored')));
    });

    test('strips emoji from spoken text', () {
      const md = 'Great job 🎉 keep going 🚀';
      final joined = segmentForSpeech(md).join(' ');
      expect(joined, contains('Great job'));
      expect(joined, contains('keep going'));
      expect(joined, isNot(contains('🎉')));
      expect(joined, isNot(contains('🚀')));
    });

    test('segments preserve reading order', () {
      const md = '# A\n\nB paragraph.\n\n- C item\n\nD paragraph.';
      final segs = segmentForSpeech(md);
      expect(segs, ['A', 'B paragraph.', 'C item', 'D paragraph.']);
    });
  });

  group('hardenForEspeak (crash guard)', () {
    test('strips an unpaired high surrogate', () {
      // U+D800 with no following low surrogate.
      final s = 'Hello${String.fromCharCode(0xD800)} world';
      final out = hardenForEspeak(s);
      expect(out.codeUnits, isNot(contains(0xD800)));
      expect(out, contains('Hello'));
      expect(out, contains('world'));
    });

    test('strips an unpaired low surrogate', () {
      final s = 'Hi${String.fromCharCode(0xDC00)}there';
      final out = hardenForEspeak(s);
      expect(out.codeUnits, isNot(contains(0xDC00)));
      expect(out, contains('Hi'));
      expect(out, contains('there'));
    });

    test('keeps a valid surrogate pair (emoji-plane char)', () {
      // U+1F600 is a valid pair; hardenForEspeak keeps it (emoji stripping is a
      // separate sanitize step). Here we only assert it is not corrupted.
      const grinning = '\u{1F600}';
      final out = hardenForEspeak('a${grinning}b');
      expect(out, contains('a'));
      expect(out, contains('b'));
      expect(out.runes, contains(0x1F600));
    });

    test('strips NUL and other C0 controls but keeps tab/newline as space', () {
      final s = 'a\u0000b\u0001c\td';
      final out = hardenForEspeak(s);
      expect(out.codeUnits, isNot(contains(0x0000)));
      expect(out.codeUnits, isNot(contains(0x0001)));
      expect(out, contains('a'));
      expect(out, contains('b'));
      expect(out, contains('c'));
      expect(out, contains('d'));
    });

    test('strips C1 controls', () {
      final s = 'x\u0085y\u009fz';
      final out = hardenForEspeak(s);
      expect(out.codeUnits, isNot(contains(0x0085)));
      expect(out.codeUnits, isNot(contains(0x009F)));
      expect(out, contains('x'));
    });

    test('strips BMP noncharacters U+FFFE / U+FFFF', () {
      final s = 'p\uFFFEq\uFFFFr';
      final out = hardenForEspeak(s);
      expect(out.codeUnits, isNot(contains(0xFFFE)));
      expect(out.codeUnits, isNot(contains(0xFFFF)));
    });

    test('strips U+FDD0..U+FDEF noncharacters', () {
      final s = 'm\uFDD0n\uFDEFo';
      final out = hardenForEspeak(s);
      expect(out.codeUnits, isNot(contains(0xFDD0)));
      expect(out.codeUnits, isNot(contains(0xFDEF)));
    });

    test('drops an over-long token (URL/base64/hash)', () {
      final longToken = 'A' * 300;
      final out = hardenForEspeak('before $longToken after');
      expect(out, isNot(contains(longToken)));
      expect(out, contains('before'));
      expect(out, contains('after'));
    });

    test('keeps a token at the length cap', () {
      final token = 'B' * 200;
      final out = hardenForEspeak('x $token y');
      expect(out, contains(token));
    });

    test('collapses whitespace and trims', () {
      final out = hardenForEspeak('  a   b  ');
      expect(out, 'a b');
    });

    test('segmentForSpeech drops a segment that is only pathological chars', () {
      // A "sentence" of only surrogates/controls has no letter/digit → skipped.
      final md =
          'Good line.\n\n${String.fromCharCode(0xD800)}\u0001\n\nAnother.';
      final segs = segmentForSpeech(md);
      expect(segs, contains('Good line.'));
      expect(segs, contains('Another.'));
      // No segment should contain the stray surrogate.
      for (final s in segs) {
        expect(s.codeUnits, isNot(contains(0xD800)));
      }
    });

    test(
      'segmentForSpeech survives a fully pathological input (no throw, empty)',
      () {
        final junk = String.fromCharCodes([
          0xD800,
          0x0000,
          0x0001,
          0xDC00,
          0xFFFF,
        ]);
        expect(segmentForSpeech(junk), isEmpty);
      },
    );
  });
}
