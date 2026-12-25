import 'dart:async';

import 'package:buddy/services/notification/durable_removal.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> waitFor(bool Function() outcome) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!outcome() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(outcome(), isTrue);
}

void main() {
  test(
    'REG164 queued stale commit cannot consume a later removal Undo',
    () async {
      final removals = PendingListRemovals<String>();
      final held = Completer<void>();
      var started = false;
      final older = removals.detach('earlier', ['earlier'], (value) => value);
      final earlier = removals.commit(older, () async {
        started = true;
        await held.future;
      });
      await waitFor(() => started);

      final first = removals.detach('city', ['city'], (value) => value);
      var staleWrites = 0;
      final stale = removals.commit(first, () async => staleWrites++);
      removals.forget('city'); // Re-add.
      // Remove again.
      final current = removals.detach('city', ['city'], (value) => value);
      held.complete();
      await earlier;
      await stale;

      expect(staleWrites, 0);
      expect(first.isPending, isFalse);
      expect(current.isPending, isTrue);
      final restored = removals.restore(current, [], (value) => value);
      expect(restored, ['city']);
      expect(removals.contains('city'), isFalse);
    },
  );

  test('REG164 in-flight persistence retains a replacement attempt', () async {
    final removals = PendingListRemovals<String>();
    final held = Completer<void>();
    var started = false;
    final first = removals.detach('city', ['city'], (value) => value);
    final commit = removals.commit(first, () async {
      started = true;
      await held.future;
    });
    await waitFor(() => started);
    removals.forget('city');
    final current = removals.detach('city', ['city'], (value) => value);
    expect(removals.including([], (value) => value), ['city']);
    held.complete();
    await commit;
    expect(current.isPending, isTrue);
    expect(removals.restore(current, [], (value) => value), ['city']);
  });
}
