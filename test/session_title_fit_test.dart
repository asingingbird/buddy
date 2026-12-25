import 'package:buddy/ui/tokens.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// How a session title is fitted to the history drawer.
///
/// Not by counting characters. A count cannot mean the same thing twice: 40
/// Chinese characters are about twice the width of 40 Latin ones, while Thai
/// vowels, Devanagari matras and Arabic cursive joining all produce clusters
/// narrower than their code-point count suggests. Any cap chosen in the
/// controller — or asked of the model, which has no font metrics — is therefore
/// wrong in most languages.
///
/// `Text` already answers the question exactly, at render time, using the real
/// font and script. These assert that it does, across scripts, at the width the
/// drawer actually gives a title.
void main() {
  // The drawer, minus its row padding and the trailing delete button.
  final titleWidth = AppSpacing.historyDrawerWidth(390) - 72;
  const style = TextStyle(fontSize: 16);

  /// Lays a title out the way the drawer does and reports whether it stayed
  /// inside its two lines.
  ({int lines, bool clipped}) layout(String title) {
    final tp = TextPainter(
      text: TextSpan(text: title, style: style),
      textDirection: TextDirection.ltr,
      maxLines: 2,
      ellipsis: '…',
    )..layout(maxWidth: titleWidth);
    return (
      lines: tp.computeLineMetrics().length,
      clipped: tp.didExceedMaxLines,
    );
  }

  const longTitles = {
    'English':
        'A conversation about the history of ancient Greek epic poetry and why it matters',
    'Chinese': '关于古希腊史诗诗歌历史的一次深入对话与详细分析研究讨论以及其深远影响和意义',
    'Japanese': '古代ギリシャの叙事詩の歴史とその影響についての詳細な会話と分析の記録です',
    'Korean': '고대 그리스 서사시의 역사와 그 영향에 대한 자세한 대화와 분석 기록입니다',
    'Thai':
        'การสนทนาเกี่ยวกับประวัติศาสตร์ของบทกวีมหากาพย์กรีกโบราณและอิทธิพลของมัน',
    'Hindi':
        'प्राचीन यूनानी महाकाव्य कविता के इतिहास और उसके प्रभाव के बारे में एक विस्तृत बातचीत',
    'Arabic':
        'محادثة مفصلة حول تاريخ الشعر الملحمي اليوناني القديم وتأثيره على الأدب',
    'Hebrew': 'שיחה מפורטת על ההיסטוריה של השירה האפית היוונית העתיקה והשפעתה',
    'Russian':
        'Подробный разговор об истории древнегреческой эпической поэзии и её влиянии',
    'Greek':
        'Μια λεπτομερής συζήτηση για την ιστορία της αρχαίας ελληνικής επικής ποίησης',
    'Vietnamese':
        'Một cuộc trò chuyện chi tiết về lịch sử thơ ca sử thi Hy Lạp cổ đại',
    'Tamil': 'பண்டைய கிரேக்க காவியக் கவிதையின் வரலாறு பற்றிய விரிவான உரையாடல்',
    'Emoji':
        '🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯'
        '🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯🎯',
  };

  group('an over-long title is clipped, never overflowed', () {
    longTitles.forEach((language, title) {
      test(language, () {
        final r = layout(title);

        expect(
          r.lines,
          lessThanOrEqualTo(2),
          reason: '$language spilled past two lines',
        );
        expect(
          r.clipped,
          isTrue,
          reason:
              '$language is long enough that it SHOULD be ellipsised — '
              'if not, this fixture no longer tests anything',
        );
      });
    });
  });

  group('a short title is shown whole', () {
    const shortTitles = {
      'English': 'Greek poetry',
      'Chinese': '希腊诗歌',
      'Thai': 'บทกวีกรีก',
      'Hindi': 'यूनानी कविता',
      'Arabic': 'الشعر اليوناني',
      'Russian': 'Греческая поэзия',
    };
    shortTitles.forEach((language, title) {
      test(language, () {
        expect(
          layout(title).clipped,
          isFalse,
          reason: '$language was cut when it had room',
        );
      });
    });
  });

  testWidgets('the drawer row renders a long title without overflowing', (
    tester,
  ) async {
    // The end-to-end shape: Text with maxLines + ellipsis inside the real
    // drawer width. A layout overflow would be reported as an exception.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: AppSpacing.historyDrawerWidth(390),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    longTitles['Thai']!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                  ),
                ),
                const Icon(Icons.delete, size: 18),
              ],
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
  });
}
