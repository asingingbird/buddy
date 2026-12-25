import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// The choices the owner kept as built on 2026-11-29 (the twenty-third
// review's choices page), which DESIGN.md had called builders' defaults the
// owner had not confirmed: they read as the owner's now.

/// [path]'s text with line breaks folded, so a sentence is found however the
/// file wraps it.
String _prose(String path) =>
    File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');

/// [text] from [start] up to (not including) [end].
String _between(String text, String start, String end) {
  final from = text.indexOf(start);
  expect(from, greaterThanOrEqualTo(0), reason: 'no "$start"');
  final to = text.indexOf(end, from + start.length);
  expect(to, greaterThan(from), reason: 'no "$end" after "$start"');
  return text.substring(from, to);
}

void main() {
  final design = _prose('DESIGN.md');

  test('CALL-ERR-ICON A: Call\'s error icon beside the first line, centred '
      'with the text, is the owner\'s', () {
    final rule = _between(
      design,
      "Call's error line is centred under the conversation",
      'The settings info banners',
    );
    expect(
      rule,
      contains(
        "It keeps its `FirstLineIcon` beside the text's first line, the two "
        'centred together as one block, the text as wide as its longest '
        'line, each line starting beside the icon (owner, 2026-11-29, '
        'CALL-ERR-ICON A).',
      ),
    );
    expect(rule, isNot(contains("builders' defaults")));
    expect(rule, isNot(contains('has not confirmed')));
  });

  test('CALL-ERR-PHRASE A: Call\'s error keeps Options → Models whole, the '
      'owner\'s', () {
    final rule = _between(
      design,
      'An inline Call error that names Options → Models',
      'Call\'s “No model is set to reply” is a notification only',
    );
    expect(
      rule,
      contains(
        'the semibold phrase kept whole on a line where it fits, as in every '
        "notice and the error's copy in Notifications (owner, 2026-11-29, "
        'CALL-ERR-PHRASE A).',
      ),
    );
    expect(rule, isNot(contains("builder's default")));
  });

  test('HIST-SEARCH-IME A: the keyboard never moves Search, the owner\'s', () {
    final rule = _between(
      design,
      'Search is a layer between the bar and the cards',
      "No matches is part of Search's layer",
    );
    expect(
      rule,
      contains(
        "an input method's window never moves it, as it never moves the bar "
        '(owner, 2026-11-29, HIST-SEARCH-IME A).',
      ),
    );
    expect(rule, isNot(contains("builder's default")));
    expect(rule, isNot(contains('has not confirmed')));
  });
}
