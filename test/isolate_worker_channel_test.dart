import 'dart:isolate';

import 'package:buddy/services/ocr/isolate_worker_channel.dart';
import 'package:flutter_test/flutter_test.dart';

/// Exercises [IsolateWorkerChannel] against a REAL spawned isolate (not a
/// fake): the two properties this class exists for — an isolate that exits on
/// its own after the handshake reports death exactly once, and disposing
/// stops that same exit from ALSO reporting death — are properties of the
/// actual `dart:isolate` exit-listener wiring. A fake worker could only ever
/// assert that the class calls a callback; it could not prove the real
/// isolate's exit is correctly distinguished from a deliberate kill.
///
/// The worker below is a disposable echo actor: it echoes any [_Echo]
/// message back, and reacts to two explicit requests — [_Crash] (throws,
/// which — with `errorsAreFatal` left at its default `true` — takes the
/// isolate down) and [_Exit] (calls [Isolate.exit] directly, no throw). Both
/// represent "died on its own"; neither is ever sent by [IsolateWorkerChannel]
/// itself, so a channel that was cleanly [IsolateWorkerChannel.dispose]d never
/// sees either.
void main() {
  Future<IsolateWorkerChannel> spawnEcho({
    required void Function(dynamic message) onMessage,
    required void Function() onWorkerDied,
  }) => IsolateWorkerChannel.spawn<SendPort>(
    buildInitMessage: (handshakePort) => handshakePort,
    entryPoint: _echoEntry,
    onMessage: onMessage,
    onWorkerDied: onWorkerDied,
    debugName: 'echo-worker-test',
  );

  test('a worker that exits on its own after the handshake reports death '
      'exactly once', () async {
    var deathCount = 0;
    final channel = await spawnEcho(
      onMessage: (_) {},
      onWorkerDied: () => deathCount++,
    );
    addTearDown(channel.dispose);

    expect(channel.isAlive, isTrue);
    channel.send(const _Exit());

    // The exit listener fires asynchronously once the isolate actually
    // terminates; poll rather than assume a fixed delay is long enough on a
    // loaded CI box.
    await _waitUntil(() => !channel.isAlive);

    expect(channel.isDead, isTrue);
    expect(channel.isDisposed, isFalse, reason: 'death is not disposal');
    expect(deathCount, 1);

    // A second death signal (there is none here — the isolate is gone for
    // good) must never double-fire; this asserts the flag latches by
    // holding steady across an event-loop turn.
    await pumpEventQueue();
    expect(deathCount, 1);
  });

  test(
    'a worker that throws uncaught after the handshake also reports death',
    () async {
      var deathCount = 0;
      final channel = await spawnEcho(
        onMessage: (_) {},
        onWorkerDied: () => deathCount++,
      );
      addTearDown(channel.dispose);

      channel.send(const _Crash());
      await _waitUntil(() => !channel.isAlive);

      expect(channel.isDead, isTrue);
      expect(deathCount, 1);
    },
  );

  test('disposing a live channel does NOT report death — dispose and death are '
      'distinct signals', () async {
    var deathCount = 0;
    final channel = await spawnEcho(
      onMessage: (_) {},
      onWorkerDied: () => deathCount++,
    );

    channel.dispose();
    // Give the exit listener a chance to fire from the kill triggered by
    // dispose — the assertion is that even so, onWorkerDied never runs.
    await Future<void>.delayed(const Duration(milliseconds: 350));

    expect(channel.isDisposed, isTrue);
    expect(
      deathCount,
      0,
      reason:
          'a caller-initiated dispose must never ALSO surface as a worker '
          'death — a caller (OcrService) tells the two apart to decide '
          'whether to respawn or accept the teardown',
    );
  });

  test('echo messages after the handshake are routed to onMessage', () async {
    final received = <String>[];
    final channel = await spawnEcho(
      onMessage: (msg) => received.add(msg as String),
      onWorkerDied: () {},
    );
    addTearDown(channel.dispose);

    channel.send(const _Echo('hello'));
    await _waitUntil(() => received.isNotEmpty);
    expect(received, ['hello']);
  });
}

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('condition not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void _echoEntry(SendPort handshakePort) {
  final commands = ReceivePort();
  handshakePort.send(commands.sendPort);
  commands.listen((msg) {
    if (msg is _Echo) {
      handshakePort.send(msg.text);
    } else if (msg is _Crash) {
      throw StateError('deliberate crash for test');
    } else if (msg is _Exit) {
      Isolate.exit();
    }
  });
}

class _Echo {
  const _Echo(this.text);
  final String text;
}

class _Crash {
  const _Crash();
}

class _Exit {
  const _Exit();
}
