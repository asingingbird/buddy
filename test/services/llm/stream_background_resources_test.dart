import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  String value(String document, String name) => RegExp(
    '<string name="$name">([^<]+)</string>',
  ).firstMatch(document)!.group(1)!;
  String plurals(String document) => RegExp(
    r'<plurals name="stream_background_replies">([\s\S]*?)</plurals>',
  ).firstMatch(document)!.group(1)!;
  final english = File(
    'android/app/src/main/res/values/stream_background.xml',
  ).readAsStringSync();
  final chinese = File(
    'android/app/src/main/res/values-zh/stream_background.xml',
  ).readAsStringSync();

  test('Android background notification has English and Chinese resources', () {
    for (final name in [
      'stream_background_channel',
      'stream_background_channel_description',
      'stream_background_title',
    ]) {
      expect(value(chinese, name), isNotEmpty);
      expect(value(chinese, name), isNot(value(english, name)));
    }
    final replies = plurals(chinese);
    expect(
      RegExp('<item quantity="other">[^<]*%d[^<]*</item>').hasMatch(replies),
      isTrue,
    );
    expect(RegExp('<item').allMatches(replies), hasLength(1));
  });

  // DRAW-48 A (owner, 2026-11-30): a Draw generation and a Translate image
  // count with the replies, so the notification names pictures too.
  test('the notification names replies and pictures', () {
    expect(value(english, 'stream_background_title'), 'Buddy is still working');
    expect(
      value(english, 'stream_background_channel'),
      'Finishing replies and pictures',
    );
    // BD-DRAW-48 B (owner, 2026-12-01): the channel page's description in
    // plain words; the Chinese, already plain, stays as built.
    expect(
      value(english, 'stream_background_channel_description'),
      'Lets Buddy finish replies and pictures while it is in the '
      'background.',
    );
    expect(
      value(chinese, 'stream_background_channel_description'),
      'Buddy 在后台时继续完成正在生成的回复和图片。',
    );
    final replies = plurals(english);
    expect(
      replies,
      contains(
        '<item quantity="one">Finishing %d reply or picture. Tap to return '
        'to Buddy.</item>',
      ),
    );
    expect(
      replies,
      contains(
        '<item quantity="other">Finishing %d replies or pictures. Tap to '
        'return to Buddy.</item>',
      ),
    );
    // The Chinese words are the card's, read here only by their shape:
    // the test font holds no new character for them.
    expect(value(chinese, 'stream_background_title'), startsWith('Buddy '));
    expect(plurals(chinese), contains('%d'));
    expect(plurals(chinese), contains('Buddy'));
  });

  test('the iOS background task is named for replies and pictures', () {
    final delegate = File('ios/Runner/AppDelegate.swift').readAsStringSync();
    expect(
      delegate,
      contains(
        'beginBackgroundTask(withName: "Finishing replies and pictures")',
      ),
    );
  });
}
