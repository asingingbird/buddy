import 'dart:convert';
import 'dart:math' as math;

import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/call/call_topics.dart';
import 'package:buddy/services/llm/llm_service.dart' show ChatTurnRequest;
import 'package:flutter_test/flutter_test.dart';

import 'r2_d_call_support.dart';

/// The owner, 2026-11-24: the three suggested topics were the same on every
/// call, the first nearly always about cooking. Each call now starts the
/// model somewhere else, drawn at random, and shows it the labels recent
/// calls suggested, kept with the settings, to stay away from; the prompt
/// describes a label without examples to copy.
void main() {
  group('the topics prompt', () {
    test('describes a label and an opener without examples to copy', () {
      final prompt = CallController.topicsPrompt('en', CallLevel.intermediate);
      for (final example in [
        'Cooking when you cannot be bothered',
        'Ordering clothes that never fit',
        'Why alarms never work on me',
        'instant noodles',
      ]) {
        expect(prompt, isNot(contains(example)));
      }
      // The label's rules stay: specific, a phrase, in the learner's
      // language and level.
      expect(prompt, contains('4-8 word label'));
      expect(prompt, contains('too vague to choose between'));
      expect(prompt, contains('a phrase, not a sentence'));
      expect(prompt, contains('Reply ONLY in English'));
      expect(prompt, contains(CallLevel.intermediate.promptDirective));
    });

    test('carries the call\'s starts and the labels to stay away from', () {
      final prompt = CallController.topicsPrompt(
        'zh',
        CallLevel.beginner,
        starts: const [
          (area: 'parks', angle: 'a memory'),
          (area: 'gifts', angle: 'a mishap'),
          (area: 'music', angle: 'a habit'),
        ],
        recent: const ['Rainy walks home', 'The "perfect" gift'],
      );
      expect(
        prompt,
        contains(
          'one topic from each: parks (a memory); gifts (a mishap); '
          'music (a habit).',
        ),
      );
      expect(prompt, contains('suggested in recent calls'));
      expect(prompt, contains('"Rainy walks home"; "The \'perfect\' gift".'));
      expect(prompt, contains('Reply ONLY in'));
    });

    test('with nothing recent, no list to stay away from', () {
      expect(
        CallController.topicsPrompt('en', CallLevel.advanced),
        isNot(contains('suggested in recent calls')),
      );
    });
  });

  group('a call\'s starts', () {
    test('three different areas, each with a different kind of angle', () {
      for (var seed = 0; seed < 200; seed++) {
        final starts = pickCallTopicStarts(math.Random(seed));
        expect(starts, hasLength(3));
        expect(starts.map((s) => s.area).toSet(), hasLength(3));
        expect(starts.map((s) => s.angle).toSet(), hasLength(3));
        for (final s in starts) {
          expect(kCallTopicAreas, contains(s.area));
          expect(kCallTopicAngles, contains(s.angle));
        }
      }
    });

    test('rarely the same twice', () {
      final seen = {
        for (var seed = 0; seed < 200; seed++)
          pickCallTopicStarts(math.Random(seed)).map((s) => s.area).join(' / '),
      };
      expect(seen.length, greaterThan(190));
      // Every area turns up.
      final areas = {
        for (var seed = 0; seed < 2000; seed++)
          ...pickCallTopicStarts(math.Random(seed)).map((s) => s.area),
      };
      expect(areas, kCallTopicAreas.toSet());
      // So does every angle, in each of the three places (PLAT-30 line 5:
      // angles never shuffled passed every test).
      for (var place = 0; place < 3; place++) {
        final angles = {
          for (var seed = 0; seed < 2000; seed++)
            pickCallTopicStarts(math.Random(seed))[place].angle,
        };
        expect(angles, kCallTopicAngles.toSet(), reason: 'place $place');
      }
    });
  });

  group('recent topics', () {
    test('the last 12 are kept, one shown again moved to the end', () {
      var recent = <String>[];
      for (var call = 0; call < 5; call++) {
        recent = CallRecentTopics.remember(recent, [
          for (var i = 0; i < 3; i++) 'c$call t$i',
        ]);
      }
      expect(recent, hasLength(12));
      expect(recent.first, 'c1 t0');
      expect(recent.last, 'c4 t2');
      recent = CallRecentTopics.remember(recent, ['c2 t1']);
      expect(recent, hasLength(12));
      expect(recent.last, 'c2 t1');
      expect(recent.where((l) => l == 'c2 t1'), hasLength(1));
    });

    test('a label goes back into a prompt on one line, at most 80 long', () {
      expect(CallRecentTopics.clean('  Two\nlines\t here '), 'Two lines here');
      expect(CallRecentTopics.clean('x' * 200), 'x' * 80);
      expect(CallRecentTopics.remember(const [], ['   ', '\n']), isEmpty);
    });
  });

  group('calls in a row', () {
    String promptOf(ChatTurnRequest request) => request.messages
        .expand((m) => m.parts)
        .whereType<TextPart>()
        .map((p) => p.text)
        .join('\n');

    List<String> topicPrompts(CallHarness h) => [
      for (final call in h.llm.calls)
        if (promptOf(call.request).contains('TOPIC:')) promptOf(call.request),
    ];

    Future<void> settle() async {
      for (var i = 0; i < 20; i++) {
        await pumpEventQueue();
      }
    }

    test('the next call is told the topics the last one showed, and keeps '
        'them with the settings; the two prompts differ', () async {
      final h = CallHarness(
        overrides: [callTopicRandomProvider.overrideWithValue(math.Random(3))],
      );
      addTearDown(h.dispose);
      h.llm.reply =
          'TOPIC: Label one | An opener with something in it, honestly.\n'
          'TOPIC: Label two | Another opener with something in it, truly.\n'
          'TOPIC: Label three | A third opener with something in it, too.';
      await h.ctl.start(language: 'en');
      await settle();
      expect(h.state.topics.map((t) => t.label), [
        'Label one',
        'Label two',
        'Label three',
      ]);
      expect(topicPrompts(h).single, isNot(contains('recent calls')));

      await h.ctl.newSession(language: 'en');
      await settle();
      final prompts = topicPrompts(h);
      expect(prompts, hasLength(2));
      expect(prompts.first, isNot(prompts.last));
      expect(
        prompts.last,
        contains('"Label one"; "Label two"; "Label three".'),
      );
      expect(
        jsonDecode(
          (await h.container
              .read(settingsRepoProvider)
              .getString(CallRecentTopics.key))!,
        ),
        ['Label one', 'Label two', 'Label three'],
      );
    });

    test('the first call of a run stays away from what the last run '
        'suggested', () async {
      final h = CallHarness();
      addTearDown(h.dispose);
      await h.container
          .read(settingsRepoProvider)
          .setString(CallRecentTopics.key, jsonEncode(['From the last run']));
      await h.ctl.start(language: 'en');
      await settle();
      expect(topicPrompts(h).single, contains('"From the last run".'));
    });

    test('with no topics to remember, each call still starts somewhere '
        'else', () async {
      final h = CallHarness(
        overrides: [callTopicRandomProvider.overrideWithValue(math.Random(5))],
      );
      addTearDown(h.dispose);
      h.llm.reply = 'Nothing usable.';
      await h.ctl.start(language: 'en');
      await settle();
      for (var call = 0; call < 3; call++) {
        await h.ctl.newSession(language: 'en');
        await settle();
      }
      final prompts = topicPrompts(h);
      expect(prompts, hasLength(4));
      expect(prompts.toSet(), hasLength(4));
      expect(prompts.every((p) => !p.contains('recent calls')), isTrue);
    });
  });
}
