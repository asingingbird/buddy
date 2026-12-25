import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Both streaming TTS backends must feed their prefetch pipeline through
/// [TtsSegmentQueue], whose `cancel()`/`wake()` unpark a `next()` that is
/// waiting on text.
///
/// Open-coding the wait around a bare local `Completer` is the actual bug: the
/// only wake-ups were the input stream's `onData`/`onDone`/`onError`, so a
/// barge-in that cancels the run WITHOUT closing the text sink (exactly what
/// `CallController.interrupt()` does) left `next()` parked forever. The run
/// future never unwound, and the next utterance sat through the full defensive
/// 2-second `previous?.timeout(...)` in silence.
///
/// Asserted structurally because the wedge lives in code paths gated behind a
/// native synth isolate and a real AudioPlayer, which cannot be driven in a
/// unit test — while the shape that causes it is exactly what is checkable.
/// The behaviour itself is covered by `tts_segment_queue_cancel_test.dart`.
void main() {
  const backends = [
    'lib/services/speech/sherpa_onnx_tts.dart',
    'lib/services/speech/cloud/cloud_tts.dart',
  ];

  for (final path in backends) {
    test('$path parks on TtsSegmentQueue, not a bare Completer', () {
      final src = File(path).readAsStringSync();

      expect(
        src,
        contains('TtsSegmentQueue'),
        reason:
            'the segment wait must go through the queue that a cancel can '
            'unpark',
      );
      expect(
        src,
        isNot(contains(RegExp(r'Completer<void>\?\s+waiter'))),
        reason:
            'a local waiter Completer is only ever woken from the input '
            'stream — a cancelled run whose input stays open never wakes it',
      );
      expect(
        src,
        isNot(contains(RegExp(r'while\s*\(\s*queue\.isEmpty'))),
        reason: 'the open-coded park loop must be gone',
      );
    });

    test('$path wakes the queue when it flips its own cancel flag', () {
      final lines = File(path).readAsLinesSync();

      // `_cancelled = true` is set from a superseding speak(), the event
      // stream's onCancel, and stop(). Each must be paired with a wake so a
      // PARKED next() re-reads the flag instead of sleeping through it: the
      // wake is looked for beside each flip, among the statements after it
      // in its own block (not in a closure it opens, and not past the
      // block's end), so one wake elsewhere in the file can't stand in for
      // a flip that has none.
      final flip = RegExp(r'^(\s*)_cancelled = true;');
      final wake = RegExp(r'^_segments\??\.(cancel|wake)\(\);');
      final flips = <int>[];
      final unwoken = <String>[];
      for (var i = 0; i < lines.length; i++) {
        final match = flip.firstMatch(lines[i]);
        if (match == null) continue;
        flips.add(i + 1);
        final indent = match[1]!.length;
        var woken = false;
        for (var j = i + 1; j < lines.length; j++) {
          final code = lines[j].trimLeft();
          if (code.isEmpty || code.startsWith('//')) continue;
          final depth = lines[j].length - code.length;
          if (depth < indent || code.startsWith('_cancelled =')) break;
          if (depth == indent && wake.hasMatch(code)) {
            woken = true;
            break;
          }
        }
        if (!woken) unwoken.add('$path:${i + 1}');
      }
      expect(flips, isNotEmpty, reason: 'sanity: the flag is still used');
      expect(
        unwoken,
        isEmpty,
        reason:
            'flipping the cancel flag must wake the parked segment wait, '
            'otherwise the run only unwinds via the 2-second timeout',
      );
    });
  }
}
