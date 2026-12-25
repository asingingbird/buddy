import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('DOC-V04 separates Call Youdao words from pronunciation recordings', () {
    const rows = {
      'PRIVACY.md':
          '| Play a US/UK word recording in Call | The word you tap US or UK on in pronunciation feedback | Youdao |',
      'website/content/en/privacy.md':
          '| Play a US/UK word recording in Call | Youdao | The word you tap US or UK on in pronunciation feedback |',
      // Named as the Chinese app shows the buttons (owner, 2026-11-18,
      // DOC-W14 A).
      'website/content/zh/privacy.md':
          '| 在通话中播放单词的美音/英音录音 | 有道词典 | 你在发音反馈中点击美音或英音的单词 |',
    };
    for (final entry in rows.entries) {
      final lines = File(entry.key).readAsLinesSync();
      final at = lines.indexOf(entry.value);
      expect(at, greaterThan(0), reason: entry.key);
      expect(
        lines[at - 1],
        contains(
          entry.key.contains('/zh/')
              ? '在通话中获取发音反馈'
              : 'Get pronunciation feedback in Call',
        ),
      );
      expect(lines.where((line) => line == entry.value), hasLength(1));
    }
  });

  // DATA-59 (owner, 2026-11-26, night page): "Call clock" A sends the time
  // as UTC; "Call feedback language" A and "Call auto-detect" A keep what
  // they send, which the privacy pages now name.
  group('DATA-59: the pages say what Call adds to its requests', () {
    /// [path]'s text with every run of white space as one space, so a
    /// sentence reads the same however its lines are wrapped.
    String text(String path) =>
        File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');

    const policy = [
      'Call tells the model the date and time in UTC, never your local time.',
      "Call's grammar and pronunciation feedback requests name the language "
          "you get feedback in (the app's language, English or Chinese).",
      "An Auto-detect call names the app's language for its greeting and "
          'suggested topics.',
    ];
    // The guide's page bolds the option's name, as the app shows it.
    final en = [
      ...policy.take(2),
      "An **Auto-detect** call names the app's language for its greeting "
          'and suggested topics.',
    ];
    const zh = [
      '通话发送给模型的是 UTC 日期和时间，从不发送你的本地时间。',
      '通话的语法和发音反馈请求会写明你接收反馈的语言（即应用语言：英文或中文）。',
      '选择**自动检测**的通话会为问候和推荐话题写明应用语言。',
    ];
    for (final (path, sentences) in [
      ('PRIVACY.md', policy),
      ('website/content/en/privacy.md', en),
      ('website/content/zh/privacy.md', zh),
    ]) {
      test('the privacy page $path', () {
        final page = text(path);
        for (final s in sentences) {
          expect(page, contains(s), reason: s);
        }
      });
    }

    // With the date caveat of CALL-54.3 A (owner, 2026-11-27).
    for (final (path, sentences) in [
      (
        'website/content/en/tools/call.md',
        [
          'The model is told the date and time in UTC, not your local time, '
              "so it doesn't greet you by the time of day or guess what time "
              'it is for you unless you say.',
          "Your date may be a day earlier or later than UTC's: asked the day "
              "or the date, it gives UTC's and says it may differ where you "
              'are.',
        ],
      ),
      (
        'website/content/zh/tools/call.md',
        [
          '模型收到的是 UTC 日期和时间，而不是你的本地时间，因此除非你说起，'
              '它不会按时段问候你，也不会猜测你那里的时间。',
          '你那里的日期可能比 UTC 早一天或晚一天：问它今天几号或星期几时，'
              '它会按 UTC 回答，并说明你那里可能不同。',
        ],
      ),
    ]) {
      test('the Call guide $path', () {
        for (final s in sentences) {
          expect(text(path), contains(s), reason: s);
        }
      });
    }
  });
}
