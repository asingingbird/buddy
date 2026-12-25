import 'package:buddy/services/llm/session_title.dart';
import 'package:flutter_test/flutter_test.dart';

/// Whether a session has a subject yet is the MODEL's judgement, not a rule's.
///
/// An earlier version stripped greetings with a pattern. That cannot work:
/// greetings are unbounded across languages and registers, so a list catching
/// "hi" and "hello" still admits "morning!", "长话短说" and every regional
/// variant — and each miss became a history row named after a hello. The
/// prompts now ask for NONE instead, which only works if NONE is recognised in
/// the shapes models actually return it.
void main() {
  group('a refusal is recognised', () {
    test('bare, and with the punctuation models add', () {
      for (final reply in [
        'NONE',
        'none',
        'None.',
        'NONE ',
        '"NONE"',
        '**NONE**',
        '`none`',
      ]) {
        expect(isNoTitleReply(reply), isTrue, reason: reply);
      }
    });

    test('when the model explains itself anyway', () {
      // Told to answer with one word, a model often answers with one word and
      // a justification. That is still a refusal.
      expect(isNoTitleReply('NONE — just greetings so far'), isTrue);
      expect(isNoTitleReply('None, there is no subject yet.'), isTrue);
    });

    test('and in its other common wordings', () {
      expect(isNoTitleReply('no title'), isTrue);
      expect(isNoTitleReply('N/A'), isTrue);
    });

    test('an empty reply counts as one', () {
      expect(isNoTitleReply(''), isTrue);
      expect(isNoTitleReply('   '), isTrue);
    });
  });

  group('a real title is not mistaken for one', () {
    test('an ordinary headline', () {
      for (final reply in [
        'Roman aqueducts',
        'Weekend plans',
        '罗马水道读书分享',
        'Cats in Action',
      ]) {
        expect(isNoTitleReply(reply), isFalse, reason: reply);
      }
    });

    test('a title that merely CONTAINS the refusal word', () {
      // Matched at the START only: "none" is an ordinary word, and a title is
      // free to use it anywhere but the opening.
      expect(isNoTitleReply('Nonetheless, a study in stubbornness'), isFalse);
      expect(isNoTitleReply('The none-too-subtle art of complaining'), isFalse);
      expect(isNoTitleReply('A film club called None of the Above'), isFalse);
    });

    test('a title that BEGINS with it is read as a refusal', () {
      // Accepted cost, and the right way round. "None of the Above, a film
      // club" is a real title this rejects — but it is also exactly what a
      // model writes when refusing and then explaining, and the two are
      // genuinely indistinguishable. Losing a rare title costs a timestamp
      // row; the reverse puts the word NONE in someone's history.
      expect(isNoTitleReply('None of the Above, a film club'), isTrue);
    });
  });
}
