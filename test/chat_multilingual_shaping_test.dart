import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

String japaneseText(WidgetTester tester) {
  final out = StringBuffer();
  void visit(InlineSpan span, bool inherited) {
    if (span is! TextSpan) return;
    final tagged = inherited || span.style?.locale == const Locale('ja', 'JP');
    if (span.style?.locale == const Locale('ja', 'JP')) {
      expect(span.style?.fontFamilyFallback, AppTypography.japaneseFallback);
    }
    if (tagged) out.write(span.text ?? '');
    for (final child in span.children ?? const <InlineSpan>[]) {
      visit(child, tagged);
    }
  }

  for (final widget in tester.allWidgets.whereType<RichText>()) {
    visit(widget.text, false);
  }
  return out.toString().replaceAll('\u200B', '');
}

int han(String text) =>
    RegExp(r'[\u3400-\u4DBF\u4E00-\u9FFF]').allMatches(text).length;

void main() {
  for (final query in ['', '骨']) {
    for (final quoted in ['（ありがとう）', '(ありがとう)', '"ありがとう"', '「ありがとう」']) {
      testWidgets(
        'Chinese paragraphs keep Chinese glyphs around $quoted, search=$query',
        (tester) async {
          await tester.pumpWidget(
            l10nHost(
              Scaffold(
                body: SearchHighlight(
                  query: query,
                  current: 0,
                  child: AppMarkdown(
                    data: '日语的谢谢$quoted很常用。\n\n这是第二段中文，讲**骨**、直、角的写法。',
                    fontSize: 16,
                  ),
                ),
              ),
              locale: const Locale('zh'),
            ),
          );
          expect(japaneseText(tester), 'ありがとう');
        },
      );
    }
  }

  for (final sentence in ['日语问候有こんにちは{}谢谢不是日语。', '日語問候有こんにちは{}謝謝不是日語。']) {
    for (final boundary in ['、', ',', '。', '；', '！']) {
      testWidgets(
        'Chinese clause after Japanese word does not cross $boundary: $sentence',
        (tester) async {
          await tester.pumpWidget(
            l10nHost(
              Scaffold(
                body: AppMarkdown(
                  data: sentence.replaceFirst('{}', boundary),
                  fontSize: 16,
                ),
              ),
              locale: const Locale('zh'),
            ),
          );
          expect(japaneseText(tester), 'こんにちは');
        },
      );
    }
  }

  const japaneseReplies = {
    'a 、-phrase': '機械学習とは、コンピューターがデータから学ぶ仕組みです。\n\n深層学習技術、画像認識分野で大きな成果を上げています。',
    'a long first phrase': '日本国憲法第九条、戦争の放棄について説明します。',
    'a table':
        '主な分野は次のとおりです。\n\n| 分野 | 代表例 |\n|---|---|\n| 自然言語処理 | 機械翻訳 |\n\nどちらも骨と直と角の字形に注意してください。',
    'a date line': '令和八年十一月六日\n\n本日の会議の議事録をまとめます。',
    'a bold label': '**主要参考文献**\n\n以下の本を読んでください。',
    'a heading and a list item':
        '# 自然言語処理、機械翻訳技術\n\n- 画像認識技術、音声認識技術\n\nこの章では両者を説明します。',
    'a lone Han-only sentence':
        '日本国憲法について説明します。憲法は国の最高法規であり、すべての法律はこれに従う必要があります。\n\n日本国憲法第九条。\n\nこの条文は戦争の放棄を定めています。',
    'kanji cut off from kana by brackets, a colon or digits':
        '今日のテーマは「骨折」です。\n\n直前：準備運動をしてください。\n\n2026年11月7日（土）に角田先生が説明します。',
    'an inline label and a time':
        '**注意点**：午前10時半までに受付を済ませてください。\n\n意味：骨が折れること。',
    // A heading, a bold label and a list item stay labels when they end in a
    // colon, and a colon line under five Han letters never counts (APP-17.2).
    'colon labels':
        '# 自然言語処理技術：\n\n**主要参考文献**：\n\n- 画像認識技術研究：\n\n用例一覧：\n\n次の本を読んでください。どれも大切です。',
  };
  japaneseReplies.forEach((name, reply) {
    testWidgets('Japanese reply with $name shapes every kanji Japanese', (
      tester,
    ) async {
      await tester.pumpWidget(
        l10nHost(
          Scaffold(
            body: SingleChildScrollView(
              child: AppMarkdown(data: reply, fontSize: 16),
            ),
          ),
        ),
      );
      expect(han(japaneseText(tester)), han(reply));
    });
  });

  const chineseReplies = {
    'a Simplified heading and table':
        '# 日语常用问候语\n\n| 日语 | 中文 |\n|---|---|\n| こんにちは | 你好 |\n| ありがとう | 谢谢 |\n| さようなら | 再见 |',
    'Traditional prose':
        '以下是日語的常用問候。\n\n- こんにちは：你好\n- ありがとう：謝謝\n- さようなら：再見\n\n這些說法在日常生活中都很常用。',
    // A kana-free line ending in a colon with 是 is prose, so the intro counts
    // against Japanese and the glosses keep Chinese shapes (APP-17.2,
    // REG-237.13).
    'a Traditional colon intro':
        '以下是常用的日語問候：\n\n- おはよう：早安\n- こんにちは：午安\n- こんばんは：晚安\n- ありがとう：謝謝\n\n記得多練習。',
    'a Traditional intro ending in an ASCII colon':
        '以下是常用的日語問候:\n\n- おはよう: 早安\n- こんにちは: 午安\n- こんばんは: 晚安\n- ありがとう: 謝謝\n\n記得多練習。',
  };
  chineseReplies.forEach((name, reply) {
    testWidgets('kana-heavy Chinese reply with $name keeps Chinese kanji', (
      tester,
    ) async {
      await tester.pumpWidget(
        l10nHost(
          Scaffold(
            body: SingleChildScrollView(
              child: AppMarkdown(data: reply, fontSize: 16),
            ),
          ),
          locale: const Locale('zh'),
        ),
      );
      final shaped = japaneseText(tester);
      expect(shaped, contains('ありがとう'));
      expect(han(shaped), 0);
    });
  });

  // Colon introductions also count the frozen Traditional forms (REG-237.14).
  // Japanese kanji labels and their existing counts stay unchanged.
  testWidgets('colon line counts as prose only with a letter Japanese lacks', (
    tester,
  ) async {
    const japanese = [
      '日本語能力試験対策：\n\n- 毎日単語を覚える\n- 過去問を解く',
      '東京観光名所一覧：\n\n1. 浅草寺は東京で一番古いお寺です。\n2. 雷門はとても有名な場所です。',
      '自然言語処理：\n\nコンピューターが言葉を扱う技術です。',
    ];
    const chinese = [
      '以下是常用的日語問候：\n\n- おはよう：早安\n- こんにちは：午安\n- ありがとう：謝謝\n\n記得多練習。',
      '日語裡怎麼打招呼呢：\n\n- おはよう：早安\n- こんにちは：午安\n- ありがとう：謝謝\n\n記得多練習。',
      '來看看幾個常用的日語問候吧：\n\n- おはよう：早安\n- こんにちは：午安\n- ありがとう：謝謝\n\n記得多練習。',
      '常用的日語問候有這些：\n\n- おはよう：早安\n- こんにちは：午安\n- ありがとう：謝謝\n\n記得多練習。',
      '你們可以這樣跟日本朋友打招呼：\n\n- おはよう：早安\n- こんにちは：午安\n- ありがとう：謝謝\n\n記得多練習。',
      '日語中常見的問候說法如下：\n\n- おはよう：早安\n- こんにちは：午安\n- ありがとう：謝謝\n\n記得多練習。',
    ];
    final shapedKanji = <String, int>{};
    for (final reply in [...japanese, ...chinese]) {
      await tester.pumpWidget(
        l10nHost(
          Scaffold(
            body: SingleChildScrollView(
              child: AppMarkdown(data: reply, fontSize: 16),
            ),
          ),
          locale: Locale(japanese.contains(reply) ? 'en' : 'zh'),
        ),
      );
      final shaped = japaneseText(tester);
      if (!japanese.contains(reply)) expect(shaped, contains('ありがとう'));
      shapedKanji[reply] = han(shaped);
    }
    expect(shapedKanji, {
      for (final reply in japanese) reply: han(reply),
      for (final reply in chinese) reply: 0,
    });
  });

  /// How many of [reply]'s Han [AppMarkdown] shapes Japanese in an app in
  /// [locale].
  Future<int> shapedHan(
    WidgetTester tester,
    String reply,
    Locale locale,
  ) async {
    await tester.pumpWidget(
      l10nHost(
        Scaffold(
          body: SingleChildScrollView(
            child: AppMarkdown(data: reply, fontSize: 16),
          ),
        ),
        locale: locale,
      ),
    );
    return han(japaneseText(tester));
  }

  const greetingGlosses = '\n\n- おはよう：早安\n- こんにちは：午安\n- こんばんは：晚安\n- ありがとう：謝謝';
  const japaneseSteps = '\n\n1. 指摘された内容を確認します。\n2. 改善計画を提出します。';

  // Japanese writes 是 in 是正, 是非, 是認 and 国是, so a kana-free label with
  // one of them stays a label and its short Japanese reply keeps Japanese
  // shapes, while a Chinese intro with 是 stays Chinese (owner, 2026-11-11,
  // REG-237.13: B).
  testWidgets('是 inside 是正, 是非, 是認 or 国是 does not make a colon line '
      'Chinese', (tester) async {
    const labels = [
      '是正勧告対応手順：',
      '是正措置実施計画：',
      '国是変更経緯概要：',
      '安楽死是非論争：',
      '予算案是認手続概要：',
      '改善措置実施計画：',
      '日本語能力試験対策：',
    ];
    const intros = ['以下是常用的日語問候：', '以下是常見的問候：'];
    final shaped = <String, int>{
      for (final label in labels)
        label: await shapedHan(
          tester,
          '$label$japaneseSteps',
          const Locale('en'),
        ),
      for (final intro in intros)
        intro: await shapedHan(
          tester,
          '$intro$greetingGlosses',
          const Locale('zh'),
        ),
    };
    expect(shaped, {
      for (final label in labels) label: han('$label$japaneseSteps'),
      for (final intro in intros) intro: 0,
    });
  });

  // A Traditional colon intro to Japanese words keeps its reply Chinese when
  // it has a common Traditional form modern Japanese writes another way (會,
  // 學, 對, 實, 關…) or the word 日語; Japanese labels in modern forms stay
  // labels (owner, 2026-11-11, REG-237.14: C).
  testWidgets('colon intros count the common Traditional forms and 日語', (
    tester,
  ) async {
    const intros = [
      '日語中常見的問候方式如下：',
      '常用日語問候語整理：',
      '幾個實用的日語問候：',
      '以下為常用的日語問候：',
      '下面列出幾個常用的日語問候：',
      '對初學者而言最實用的日語問候：',
      '日語問候語的基本用法：',
      '這裡整理了常用的日語問候：',
      '您可以這樣用日語打招呼：',
      '日本人每天都會用到的問候語：',
      '學日語一定要會的問候語：',
      '關於日語問候，可以參考以下用法：',
      '日語的早安、午安、晚安分別是：',
      '以下是常用的日語問候：',
    ];
    const labels = ['改善措置実施計画：', '日本語能力試験対策：'];
    final shaped = <String, int>{
      for (final intro in intros)
        intro: await shapedHan(
          tester,
          '$intro$greetingGlosses',
          const Locale('zh'),
        ),
      for (final label in labels)
        label: await shapedHan(
          tester,
          '$label$japaneseSteps',
          const Locale('en'),
        ),
    };
    expect(shaped, {
      for (final intro in intros) intro: 0,
      for (final label in labels) label: han('$label$japaneseSteps'),
    });
  });

  testWidgets('short Chinese paragraph in a Japanese reply inherits Japanese', (
    tester,
  ) async {
    await tester.pumpWidget(
      l10nHost(
        const Scaffold(
          body: AppMarkdown(
            data: '中国語の簡体字では、次のように書きます。\n\n骨头很硬。\n\n日本語の字形とは少し違うので注意してください。',
            fontSize: 16,
          ),
        ),
      ),
    );
    expect(japaneseText(tester), contains('骨头很硬'));
  });

  testWidgets('Simplified Chinese gloss in a Japanese reply keeps Chinese', (
    tester,
  ) async {
    await tester.pumpWidget(
      l10nHost(
        const Scaffold(
          body: AppMarkdown(
            data: '日本語の挨拶を紹介します。\n\n- ありがとう：谢谢\n- 直前：ちょくぜん\n\nどれもよく使われる表現です。',
            fontSize: 16,
          ),
        ),
        locale: const Locale('zh'),
      ),
    );
    final shaped = japaneseText(tester);
    expect(shaped, contains('ありがとう'));
    expect(shaped, contains('直前'));
    expect(shaped, isNot(contains('谢谢')));
  });

  testWidgets('Japanese prose and kana-free labels inherit Japanese shaping', (
    tester,
  ) async {
    await tester.pumpWidget(
      l10nHost(
        const Scaffold(
          body: AppMarkdown(
            data: '# 骨、直、角\n\nこれは日本語です。骨、直、角は漢字です。\n\n- **骨**、直、角\n\n骨、直、角',
            fontSize: 16,
          ),
        ),
        locale: const Locale('zh'),
      ),
    );
    final shaped = japaneseText(tester);
    expect(shaped, contains('これは日本語です'));
    expect(shaped, contains('骨、直、角は漢字です'));
    expect('骨'.allMatches(shaped).length, 4);
  });

  testWidgets('mixed blocks preserve Japanese paragraphs but not Chinese prose', (
    tester,
  ) async {
    await tester.pumpWidget(
      l10nHost(
        const Scaffold(
          body: AppMarkdown(
            data:
                'これは日本語の説明です。骨は丈夫です。\n\n这是中文段落，讲骨、直、角和令的写法。\n\n- ありがとう：谢谢\n\n第二段中文也不应变成日文字形。',
            fontSize: 16,
          ),
        ),
        locale: const Locale('zh'),
      ),
    );
    final shaped = japaneseText(tester);
    expect(shaped, contains('これは日本語の説明です'));
    expect(shaped, contains('骨は丈夫です'));
    expect(shaped, contains('ありがとう'));
    expect(shaped, isNot(contains('中文')));
    expect(shaped, isNot(contains('直')));
    expect(shaped, isNot(contains('谢谢')));
  });
}
