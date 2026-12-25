import 'package:buddy/core/operation_owner.dart';
import 'package:flutter_test/flutter_test.dart';

class _Handle {
  bool cancelled = false;
}

void main() {
  KeyedOperationOwner<String, _Handle> owner() =>
      KeyedOperationOwner(cancel: (handle) => handle.cancelled = true);

  test('different entries remain independent; same entry supersedes', () {
    final ops = owner();
    final first = ops.begin('first');
    final firstHandle = _Handle();
    ops.attach('first', first, firstHandle);
    final second = ops.begin('second');
    final secondHandle = _Handle();
    ops.attach('second', second, secondHandle);
    final replacement = ops.begin('first');
    expect(first.isStale, isTrue);
    expect(firstHandle.cancelled, isTrue);
    expect(second.isCurrent, isTrue);
    expect(secondHandle.cancelled, isFalse);
    expect(replacement.isCurrent, isTrue);
  });

  test('transport Stop preserves accepted-output persistence ticket', () {
    final ops = owner();
    final ticket = ops.begin('generation');
    final handle = _Handle();
    ops.attach('generation', ticket, handle);
    ops.cancelActive('generation');
    expect(handle.cancelled, isTrue);
    expect(ticket.isCurrent, isTrue);
    expect(ops.handle('generation'), isNull);
    ops.release('generation', ticket);
    expect(ticket.isStale, isTrue);
    expect(ops.isActive, isFalse);
  });

  test(
    'Stop before transport attachment invalidates and cancels late handle',
    () {
      final ops = owner();
      final ticket = ops.begin('entry');
      ops.cancel('entry');
      final late = _Handle();
      ops.attach('entry', ticket, late);
      expect(ticket.isStale, isTrue);
      expect(late.cancelled, isTrue);
      expect(ops.isActive, isFalse);
    },
  );

  test('teardown cancels every handle and discards every late result', () {
    final ops = owner();
    final first = ops.begin('first');
    final second = ops.begin('second');
    final handles = [_Handle(), _Handle()];
    ops.attach('first', first, handles[0]);
    ops.attach('second', second, handles[1]);
    ops.cancelAll();
    expect(handles.every((handle) => handle.cancelled), isTrue);
    expect(first.isStale, isTrue);
    expect(second.isStale, isTrue);
    expect(ops.isActive, isFalse);
  });

  test('stale completion cannot release its replacement', () {
    final ops = owner();
    final stale = ops.begin('entry');
    final live = ops.begin('entry');
    final handle = _Handle();
    ops.attach('entry', live, handle);
    ops.release('entry', stale);
    expect(ops.handle('entry'), same(handle));
    expect(live.isCurrent, isTrue);
    ops.release('entry', live);
    expect(live.isStale, isTrue);
    expect(handle.cancelled, isFalse);
    expect(ops.isActive, isFalse);
  });
}
