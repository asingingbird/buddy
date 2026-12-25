import 'dart:convert';

import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/call/call_voices.dart' show kCallLanguageAuto;
import 'package:flutter_test/flutter_test.dart';

import 'support/kiritimati_clock.dart';

/// The reply hints: three ways to START a sentence, for a learner who has gone
/// quiet and cannot think of what to say.
///
/// The whole design rests on them being OPENINGS. A complete sentence handed
/// over is read back word for word, which practises nothing and takes the
/// learner's turn away from them.
void main() {
  group('parsing the model reply', () {
    test('three dashed lines become three hints', () {
      final hints = CallController.parseHints(
        "- I'd probably go with the second one…\n"
        '- It reminds me of when I moved…\n'
        "- Honestly, I've never tried that…",
      );

      // The ellipsis is stripped here and re-added at render time, so the
      // hint is stored as words and the punctuation is the view's business.
      expect(hints, [
        "I'd probably go with the second one",
        'It reminds me of when I moved',
        "Honestly, I've never tried that",
      ]);
    });

    test('other list markers parse too', () {
      // Models drift between -, *, • and 1. no matter what the prompt says.
      expect(
        CallController.parseHints(
          '* I think the second one…\n'
          '• Maybe I would try it…\n'
          '1. I would rather stay home…',
        ),
        [
          'I think the second one',
          'Maybe I would try it',
          'I would rather stay home',
        ],
      );
    });

    test('surrounding quotes are stripped', () {
      expect(CallController.parseHints('- "I\'d say the warmer one…"'), [
        "I'd say the warmer one",
      ]);
    });

    test('a preamble line is kept out of the hints', () {
      // A model that ignores "write nothing else" must not put its own chatter
      // on screen as if it were something to say.
      final hints = CallController.parseHints(
        'Sure! Here are three ways to start:\n'
        '- I guess I would stay…\n'
        '- For me it depends on…',
      );

      expect(hints, isNot(contains('Sure! Here are three ways to start:')));
      expect(hints, ['I guess I would stay', 'For me it depends on']);
    });

    test('never more than three, however many come back', () {
      expect(
        CallController.parseHints(
          '- I would pick the first\n'
          '- I would pick the second\n'
          '- I would rather not choose\n'
          '- I have no strong feeling\n'
          '- I could go either way',
        ).length,
        3,
      );
    });

    test('an unusable reply yields nothing, not an empty strip', () {
      expect(CallController.parseHints(''), isEmpty);
      expect(CallController.parseHints('   \n  \n'), isEmpty);
    });

    test('a hint with no idea in it is dropped', () {
      // What actually shipped: "You could start with… | I …". A model told to
      // stop early stops at nothing at all, and two words of scaffolding is
      // the blank page again — worse than showing no help, because it spends
      // the moment the learner was relying on.
      expect(
        CallController.parseHints('- I\n- I think\n- I\'d probably'),
        isEmpty,
      );
    });

    test('scaffolding with a real idea attached is kept', () {
      // The distinction is CONTENT, not the opening words: "I'd probably" is
      // nothing, "I'd probably miss the snow" points somewhere.
      expect(CallController.parseHints("- I'd probably miss the snow most"), [
        "I'd probably miss the snow most",
      ]);
    });

    test('a Chinese hint is not thrown away for having no spaces', () {
      // Chinese does not space its words, so counting on whitespace saw one
      // "word" and dropped every zh hint — the feature was dead in Chinese.
      expect(CallController.parseHints('- 我会怀念冬天的雪，因为'), ['我会怀念冬天的雪，因为']);
    });

    test('a localized Chinese hints marker is split from spoken text', () {
      final result = CallController.splitHints(
        '这个周末我想去爬山。\n[提示]\n'
        '- 我更喜欢在家休息，因为…\n'
        '- 我想去山里走走，所以…',
      );

      expect(result.body, '这个周末我想去爬山。');
      expect(result.hints, ['我更喜欢在家休息，因为', '我想去山里走走，所以']);
    });

    for (final partial in ['[提', '[提示']) {
      test('withholds partial Chinese marker $partial', () {
        final result = CallController.splitHints('说话内容\n$partial');
        expect(result.body, '说话内容');
        expect(result.hints, isEmpty);
      });
    }

    test('a bare Chinese template is still dropped', () {
      expect(CallController.parseHints('- 我觉得'), isEmpty);
    });

    test('a trailing ellipsis does not count as content', () {
      // The renderer adds the ellipsis; a model that also sends one must not
      // thereby pad a hollow hint over the length floor.
      expect(CallController.parseHints('- I think…'), isEmpty);
    });
  });

  group('what the model is asked for', () {
    final prompt = CallController.hintsPrompt(
      lang: 'en',
      level: CallLevel.intermediate,
      lastAssistantTurn: 'I could never live somewhere without seasons.',
    );

    test('asks for openings, and forbids finished replies', () {
      expect(prompt, contains('stop just before the justification'));
      expect(prompt, contains('leave them the reason'));
    });

    test('asks for an opinion, not a grammar template', () {
      // The learner is short of an ANGLE, not of words. "I think…" is the
      // blank page with two words in front of it.
      expect(prompt, contains('short of an ANGLE'));
      expect(prompt, contains('name a POSITION'));
      // And says outright what bad output looks like.
      expect(prompt, contains('I think…'));
      expect(prompt, contains('I want…'));
    });

    test('leaves the reason to the learner', () {
      // Give them the stance, keep the "because" — that is the practice.
      expect(prompt, contains('stop just before the justification'));
    });

    test('requires the three to actually differ', () {
      expect(prompt, contains('DISAGREE with each other'));
    });

    test('carries what the learner is replying to', () {
      // Hints written without the tutor's last line are advice about nothing.
      expect(prompt, contains('I could never live somewhere without seasons.'));
    });

    test('demands three different directions, not one reworded', () {
      expect(prompt, contains('DISAGREE with each other'));
      expect(prompt, contains('one idea reworded'));
    });
  });

  group('hints ride along with the reply', () {
    test('the block is split off the spoken text', () {
      final r = CallController.splitHints(
        'That sounds like a good trip.\n'
        '[hints]\n'
        "- I'd go back in winter, because…\n"
        '- I never enjoyed the crowds there, since…',
      );

      expect(r.body, 'That sounds like a good trip.');
      // Stored as words; the trailing ellipsis is the view's business.
      expect(r.hints, [
        "I'd go back in winter, because",
        'I never enjoyed the crowds there, since',
      ]);
    });

    test('a half-arrived marker is never spoken', () {
      // The marker streams in token by token. Without holding the tail back,
      // "[hin" is read aloud before the rest of it lands.
      expect(
        CallController.splitHints('Nice day out. [hin').body,
        'Nice day out.',
      );
      expect(
        CallController.splitHints('Nice day out. [').body,
        'Nice day out.',
      );
    });

    test('a reply with no block is untouched', () {
      final r = CallController.splitHints('Just a normal reply.');

      expect(r.body, 'Just a normal reply.');
      expect(r.hints, isEmpty);
    });

    test('the reply prompt only asks for hints when they are enabled', () {
      // Off means the model is never asked — no wasted tokens, and no block to
      // strip out of the conversation.
      expect(
        CallController.conversationPrompt('en', CallLevel.intermediate),
        isNot(contains('[hints]')),
      );
      expect(
        CallController.conversationPrompt(
          'en',
          CallLevel.intermediate,
          withHints: true,
        ),
        contains('[hints]'),
      );
    });

    test('the block does not shorten the reply itself', () {
      // Reported with a LOCAL model: replies collapsed to a few words. The
      // block ends the prompt, so the last thing a small model reads was
      // "6 to 12 words" and "nothing after them" — and it applied that to the
      // reply. The block now says outright that it governs only the tips.
      final prompt = CallController.conversationPrompt(
        'en',
        CallLevel.intermediate,
        withHints: true,
      );

      expect(prompt, contains('does NOT shorten your reply'));
      expect(prompt, contains('still 2–3 full spoken sentences'));
    });

    test('the block stays small enough for a local context window', () {
      // A local model has a few thousand tokens for prompt AND history. The
      // block is instructions, not content, so every token it wastes is one
      // the conversation cannot use.
      final without = CallController.conversationPrompt(
        'en',
        CallLevel.intermediate,
      );
      final with_ = CallController.conversationPrompt(
        'en',
        CallLevel.intermediate,
        withHints: true,
      );

      expect(
        with_.length - without.length,
        lessThan(1200),
        reason: 'the hints instruction must not rival the reply prompt',
      );
    });

    test('the topics request does not drag the hints block along', () {
      // Measured on gemini-3.6-flash: a prompt with the hints block appended
      // took 11.9s versus 4.9s without. Suggestions are wanted while the
      // greeting plays; the tips can follow at their own pace.
      expect(
        CallController.topicsPrompt('en', CallLevel.beginner),
        isNot(contains('[hints]')),
      );
    });
  });

  group('the prompt cannot be mistaken for an answer', () {
    // What shipped: the tip read 'In English, in first person ("I…")' — a RULE
    // from the prompt. The rules were bulleted with "- ", the answer format is
    // "- ", so a model that echoed an instruction produced a line the parser
    // could not tell from a hint.
    test('rules are numbered, so only answers use dashes', () {
      final prompt = CallController.hintsPrompt(
        lang: 'en',
        level: CallLevel.intermediate,
        lastAssistantTurn: 'What did you see there?',
      );

      final dashed = const LineSplitter()
          .convert(prompt)
          .where((l) => l.trimLeft().startsWith('- '))
          .toList();

      // Only the three worked examples — every rule is numbered.
      expect(dashed, hasLength(3));
      for (final line in dashed) {
        expect(
          line,
          isNot(contains('learner')),
          reason: 'a dashed line in the prompt must be an example, not a rule',
        );
      }
    });

    test('the inline block does the same', () {
      final prompt = CallController.conversationPrompt(
        'en',
        CallLevel.intermediate,
        withHints: true,
      );

      final dashed = const LineSplitter()
          .convert(prompt)
          .where((l) => l.trimLeft().startsWith('- '))
          .toList();

      expect(dashed, hasLength(3));
    });
  });

  group('a truncated reply', () {
    // A resumed conversation showed ONE tip instead of three: the output cap
    // fitted the hints with nothing spare, so any preamble — or Chinese, at
    // roughly a token per character — cut the list off mid-way.
    //
    // The cap is raised, but the parser must degrade honestly when it happens
    // anyway: keep the whole lines, drop the half-written one.
    test('keeps the complete lines and drops the fragment', () {
      final hints = CallController.parseHints(
        "- I'd miss the snow at Christmas, mostly because\n"
        "- Honestly, I'd trade all four for summer, since\n"
        '- I grew',
      );

      expect(hints, [
        "I'd miss the snow at Christmas, mostly because",
        "Honestly, I'd trade all four for summer, since",
      ]);
    });
  });

  group('suggested topics', () {
    test('a well-formed reply gives three label+opener pairs', () {
      final t = CallController.parseTopics(
        'TOPIC: Weekend plans | I keep meaning to go hiking but end up on the '
        'sofa — are you a planner or a see-what-happens person?\n'
        'TOPIC: Learning to cook | I burned rice yesterday, which I did not '
        'know was possible. Do you actually cook, or is it takeaway?\n'
        'TOPIC: Trains vs planes | I would take a slow train over a plane any '
        'day, delays and all. Tell me I am wrong.',
      );

      expect(t, hasLength(3));
      expect(t.first.label, 'Weekend plans');
      expect(t.first.opener, startsWith('I keep meaning to go hiking'));
    });

    test('a line with no opener is dropped', () {
      // A label with nothing behind it has nothing to say when tapped.
      expect(CallController.parseTopics('TOPIC: Food'), isEmpty);
      expect(CallController.parseTopics('TOPIC: Food |   '), isEmpty);
    });

    test('preamble is ignored', () {
      final t = CallController.parseTopics(
        'Sure! Here are three ideas:\n'
        'TOPIC: Rainy days | I love them, you probably do not — go on, argue.',
      );

      expect(t, hasLength(1));
      expect(t.single.label, 'Rainy days');
    });

    test('localized Chinese topic lines become topics', () {
      final topics = CallController.parseTopics(
        '话题：周末在家还是出门 | 我周末总想出门，但最后常常待在家，你呢？\n'
        '话题: 做饭还是点外卖 | 我下班后经常懒得做饭，你通常会怎么选？',
      );

      expect(topics.map((topic) => topic.label), ['周末在家还是出门', '做饭还是点外卖']);
    });

    test('never more than three', () {
      final line = 'TOPIC: A | Something worth saying about it, honestly.';
      expect(
        CallController.parseTopics(List.filled(5, line).join('\n')).length,
        3,
      );
    });

    test('the prompt asks for a real opener, not a subject heading', () {
      final p = CallController.topicsPrompt('en', CallLevel.intermediate);

      expect(p, contains('TOPIC:'));
      expect(p, contains('is not an opener'));
      expect(p, contains('genuinely DIFFERENT'));
    });

    test('the label must say what the conversation IS, not name a category', () {
      // "Weekend plans" told the reader nothing they could choose on: it names
      // an area, not a conversation.
      final p = CallController.topicsPrompt('en', CallLevel.intermediate);

      expect(p, contains('4-8 word label'));
      expect(p, contains('too vague to choose between'));
    });
  });

  group('the model is told the time, in UTC', () {
    // DATA-59 line 7, "Call clock" A (owner, 2026-11-26): the local time,
    // set against when the request arrives, told the provider the device's
    // exact UTC offset on every reply. The model gets the UTC date and time,
    // labelled so, and is told it doesn't know the learner's local time.
    final tutorLevels = CallLevel.values.where((l) => l.isTutor);
    const partsOfDay = [
      'the middle of the night',
      'the morning',
      'around midday',
      'the afternoon',
      'the evening',
      'late evening',
    ];

    test('a device at UTC+14 sends the UTC date and time, never its own', () {
      for (final level in tutorLevels) {
        for (final lang in ['en', 'zh', kCallLanguageAuto]) {
          for (final withHints in [false, true]) {
            final p = CallController.conversationPrompt(
              lang,
              level,
              withHints: withHints,
              now: ClockAtPlus14(),
            );
            final why = '$level $lang hints: $withHints';
            expect(
              p,
              contains('It is now Tuesday, 2030-12-31, 12:30 UTC.'),
              reason: why,
            );
            for (final local in [...plus14LocalWords, ...partsOfDay]) {
              expect(p, isNot(contains(local)), reason: '$why: $local');
            }
          }
        }
      }
    });

    test('it says the local time is unknown, so no greeting by the time of '
        'day', () {
      final p = CallController.conversationPrompt(
        'en',
        CallLevel.intermediate,
        now: ClockAtPlus14(),
      );

      expect(
        p,
        contains(
          'You do not know the local time or time zone of the person you '
          'are talking to, so do not greet them by the time of day or guess '
          'what time it is for them',
        ),
      );
      expect(p, isNot(contains('For the person you are talking to')));
    });

    // CALL-54.3 A (owner, 2026-11-27): the built words, and after "ignore it
    // otherwise." the caveat that the learner's date may differ from UTC's.
    test('the whole sentence, with the caveat that their date may differ, '
        'at every tutor level and in every language', () {
      for (final level in tutorLevels) {
        for (final lang in ['en', 'zh', kCallLanguageAuto]) {
          final p = CallController.conversationPrompt(
            lang,
            level,
            now: ClockAtPlus14(),
          );
          expect(
            p,
            contains(
              'It is now Tuesday, 2030-12-31, 12:30 UTC. You do not know the '
              'local time or time zone of the person you are talking to, so '
              'do not greet them by the time of day or guess what time it is '
              'for them; if they tell you, go by what they say. Use the date '
              'when it is relevant and ignore it otherwise. Their date may '
              'be a day earlier or later than this; if they ask the day or '
              "the date, give it as UTC's and say it may differ where they "
              'are. Never announce the time unprompted.',
            ),
            reason: '$level $lang',
          );
        }
      }
    });

    test('it is guidance, not something to announce', () {
      final p = CallController.conversationPrompt(
        'en',
        CallLevel.intermediate,
        now: DateTime.utc(2026, 8, 14, 9, 0),
      );

      expect(p, contains('Never announce the time'));
    });

    test('a reopened conversation gets the CURRENT time, not a stale one', () {
      // The prompt is rebuilt per request (see _replyAndSpeak), so the clock is
      // read at send time rather than captured when the session started. A call
      // reopened from History days later must not still be told the day it
      // began on.
      final first = CallController.conversationPrompt(
        'en',
        CallLevel.intermediate,
        now: DateTime.utc(2026, 8, 14, 9, 0),
      );
      final later = CallController.conversationPrompt(
        'en',
        CallLevel.intermediate,
        now: DateTime.utc(2026, 8, 16, 21, 30),
      );

      expect(first, contains('Friday, 2026-08-14, 09:00 UTC'));
      expect(later, contains('Sunday, 2026-08-16, 21:30 UTC'));
      expect(first, isNot(later));
    });

    test('omitted when no clock is supplied', () {
      final p = CallController.conversationPrompt('en', CallLevel.intermediate);
      expect(p, isNot(contains('It is now')));
      expect(p, isNot(contains('UTC')));
    });
  });

  group('a picked topic reaches the tips', () {
    // The opener is a way INTO a subject, not the subject itself. "I had
    // instant noodles again — do you cook on a weeknight?" reads as a question
    // about last night, so tips written from that line alone drifted off the
    // topic the learner actually chose and just answered the sentence.
    test('the chosen subject is named in the prompt', () {
      final p = CallController.hintsPrompt(
        lang: 'en',
        level: CallLevel.intermediate,
        lastAssistantTurn: 'I had instant noodles again — do you cook?',
        topic: 'Cooking when you cannot be bothered',
      );

      expect(p, contains('Cooking when you cannot be bothered'));
      expect(p, contains('Keep the three lines on it'));
    });

    test('and the tips are told to go deeper, not just reply', () {
      final p = CallController.hintsPrompt(
        lang: 'en',
        level: CallLevel.intermediate,
        lastAssistantTurn: 'anything',
        topic: 'Trains versus planes',
      );

      expect(p, contains('a way further INTO that subject'));
    });

    test('no topic means no subject line at all', () {
      // A canned greeting has no subject, and inventing one would push the
      // tips somewhere the conversation has not been.
      final p = CallController.hintsPrompt(
        lang: 'en',
        level: CallLevel.intermediate,
        lastAssistantTurn: 'Hi, lovely to talk with you.',
      );

      expect(p, isNot(contains('chose this subject')));
    });

    test('an empty topic is treated as none', () {
      final p = CallController.hintsPrompt(
        lang: 'en',
        level: CallLevel.intermediate,
        lastAssistantTurn: 'x',
        topic: '   ',
      );

      expect(p, isNot(contains('chose this subject')));
    });
  });

  group('the conversation policy', () {
    final prompt = CallController.conversationPrompt(
      'en',
      CallLevel.intermediate,
    );

    test('does not make every reply end in a question', () {
      // THE change. "End with ONE engaging, open-ended follow-up question"
      // guaranteed question/answer/question forever, which is an interview,
      // and being interviewed in a foreign language is exhausting.
      expect(prompt, contains('Do NOT end every reply with a question'));
      expect(prompt, isNot(contains('End with ONE')));
    });

    test('asks the tutor to contribute, not just to ask', () {
      expect(prompt, contains('CONTRIBUTE something of your own'));
    });

    test('asks it to stay on one thread instead of hopping', () {
      expect(prompt, contains('STAY ON ONE THREAD'));
    });

    test('makes a stalled turn easier rather than harder', () {
      // "Can you tell me more?" asks someone who just failed to find words for
      // more of exactly what they could not produce.
      expect(prompt, contains('make the next turn EASIER'));
      expect(prompt, contains('can you tell me more?'));
    });
  });

  group('the topics prompt', () {
    final prompt = CallController.topicsPrompt('en', CallLevel.beginner);

    test('asks for a label AND a spoken opener', () {
      expect(prompt, contains('TOPIC: <4-8 word label>'));
      expect(prompt, contains('spoken aloud'));
    });

    test('carries the level, so a beginner is not opened with an essay', () {
      expect(prompt, contains(CallLevel.beginner.promptDirective));
    });
  });
}
