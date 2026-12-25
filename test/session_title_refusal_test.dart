import 'package:buddy/services/llm/session_title.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final reply in [
    '[Title: NONE]',
    '# Answer: NONE',
    '```text\nNONE\n```',
    '无主题。',
    '标题：无',
    '[Title: NONE].',
    'Title: [NONE].',
    '暂无主题.',
  ]) {
    test('recognizes wrapped refusal: $reply', () {
      expect(isNoTitleReply(reply), isTrue);
    });
  }
}
