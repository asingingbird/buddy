import 'dart:io';

import 'package:buddy/core/log_sink.dart';
import 'package:buddy/core/log_sink_io.dart';
import 'package:flutter_test/flutter_test.dart';

/// [LogSinkIo] is the debug log's ONLY writer, and it runs for as long as a
/// debug session stays open — so without a cap, `buddy.log` grows without
/// bound over a long session. These tests pin the rotation contract that
/// keeps it bounded: past [LogSinkIo.maxBytes] the file rotates to a single
/// `.1` backup rather than growing further, so total disk usage for the pair
/// never exceeds roughly 2 × [LogSinkIo.maxBytes].
void main() {
  late Directory tmp;
  late int originalMaxBytes;

  setUp(() async {
    // A per-test tmp dir: rotation tests write real files, and running two
    // test workers against a shared fixed path is exactly the kind of
    // cross-process flake the isolation rule in the skill guards against.
    tmp = await Directory.systemTemp.createTemp('buddy_log_rotation_test_');
    originalMaxBytes = LogSinkIo.maxBytes;
  });

  tearDown(() async {
    LogSinkIo.maxBytes = originalMaxBytes;
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  test('a file under the cap is never rotated', () async {
    LogSinkIo.maxBytes = 4096;
    final sink = await LogSink.open(tmp.path);
    addTearDown(() => sink?.flush());
    expect(sink, isNotNull);
    sink!.writeln('a short line');
    await sink.flush();

    final backup = File('${sink.path}.1');
    expect(await backup.exists(), isFalse);
  });

  test('writing past the cap rotates the file to a .1 backup', () async {
    // A tiny cap so the test writes bytes, not megabytes.
    LogSinkIo.maxBytes = 200;
    final sink = await LogSink.open(tmp.path);
    expect(sink, isNotNull);
    final path = sink!.path;

    // Each line is ~50 bytes; a handful of them crosses the 200-byte cap and
    // triggers rotation on a later write.
    for (var i = 0; i < 10; i++) {
      sink.writeln('line number $i padded to a stable length......');
    }
    await sink.flush();

    final main = File(path);
    final backup = File('$path.1');
    expect(
      await backup.exists(),
      isTrue,
      reason: 'the file must rotate once it exceeds the cap',
    );
    // The live file continues to exist for further appends after rotation.
    expect(await main.exists(), isTrue);
  });

  test('total disk usage stays bounded across many rotations', () async {
    LogSinkIo.maxBytes = 200;
    final sink = await LogSink.open(tmp.path);
    expect(sink, isNotNull);
    final path = sink!.path;

    // Enough writes to rotate several times over. Rotation is synchronous, so
    // each rotation completes within its triggering writeln() call — no gap
    // needed between writes for it to "catch up".
    for (var i = 0; i < 200; i++) {
      sink.writeln('line $i: a moderately long line to fill up the cap fast');
    }
    await sink.flush();

    final main = File(path);
    final backup = File('$path.1');
    final mainSize = await main.exists() ? await main.length() : 0;
    final backupSize = await backup.exists() ? await backup.length() : 0;

    // Some slack over 2x the cap: a rotation only triggers AFTER a write
    // crosses the threshold, so the file that just tripped it can be
    // slightly over cap before it moves to backup.
    expect(
      mainSize + backupSize,
      lessThan(LogSinkIo.maxBytes * 3),
      reason:
          'unbounded growth defeats the point of rotation: main=$mainSize '
          'backup=$backupSize cap=${LogSinkIo.maxBytes}',
    );
    // Exactly one backup, never a growing chain of them.
    expect(await File('$path.2').exists(), isFalse);
  });

  test(
    'a session that reopens an already-oversized file rotates promptly',
    () async {
      LogSinkIo.maxBytes = 100;
      // Simulate a previous session's file that already exceeds the cap (e.g.
      // the cap was lowered, or a prior run crashed mid-rotation).
      final dir = Directory('${tmp.path}/logs');
      await dir.create(recursive: true);
      final existing = File('${dir.path}/buddy.log');
      await existing.writeAsString('x' * 500);

      final sink = await LogSink.open(tmp.path);
      expect(sink, isNotNull);
      sink!.writeln('one more line past the reopened cap');
      await sink.flush();

      expect(
        await File('${existing.path}.1').exists(),
        isTrue,
        reason:
            'an oversized file from a previous session must rotate rather '
            'than keep growing this session',
      );
    },
  );
}
