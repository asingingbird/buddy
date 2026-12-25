import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/activity_registry.dart';
import '../../core/log.dart';
import 'notification_service.dart';
import 'report.dart';

/// One removal of one item, from the moment the item is removed until its
/// Undo toast restores or commits it. Re-adding the item or removing it again
/// starts another attempt, which this one's toast can neither undo nor commit.
final class PendingRemoval {
  /// An attempt whose owner keeps the removed item itself and [end]s it.
  PendingRemoval() : _id = null;
  PendingRemoval._detached(Object this._id);

  final Object? _id;
  bool _pending = true;

  /// False once the item was restored, committed or added back.
  bool get isPending => _pending;

  /// Ends this attempt. [PendingListRemovals] ends the attempts it returns.
  void end() => _pending = false;
}

/// The row remains in storage until its action-specific Undo toast closes:
/// after its eight seconds whether or not Buddy is visible, or sooner when a
/// phone sends Buddy to the background or a computer quits (owner,
/// 2026-11-08, REG-213). Disposing the app scope before then abandons the
/// operation, so restart restores the row.
/// Once [removal] is no longer pending, the toast neither undoes nor commits,
/// and a failed commit is only logged. The open window and its commit are a
/// registered activity: no backup starts while the row may still go, and a
/// commit whose toast closes during a backup waits for the backup to end.
/// A removal of something no backup carries passes [backedUp] false, so it
/// leaves Back up and Restore available.
/// When [closeWhen] completes while the toast is open, the toast closes at
/// once, as when its eight seconds pass, so the removal commits then.
Future<void> offerRemovalUndo(
  Ref ref, {
  required String successMessage,
  required String failureMessage,
  required void Function() restore,
  required Future<void> Function() commit,
  PendingRemoval? removal,
  bool backedUp = true,
  Future<void>? closeWhen,
}) async {
  final window = ActivityRegistry.instance.begin(
    Activity.undo,
    backedUp: backedUp,
  );
  try {
    await _offerRemovalUndo(
      ref,
      successMessage: successMessage,
      failureMessage: failureMessage,
      restore: restore,
      commit: commit,
      removal: removal,
      backedUp: backedUp,
      closeWhen: closeWhen,
    );
  } finally {
    window.release();
  }
}

Future<void> _offerRemovalUndo(
  Ref ref, {
  required String successMessage,
  required String failureMessage,
  required void Function() restore,
  required Future<void> Function() commit,
  required PendingRemoval? removal,
  required bool backedUp,
  required Future<void>? closeWhen,
}) async {
  final notifications = ref.read(notificationServiceProvider.notifier);
  var undone = false;
  final toast = notifications.flashUndo(
    successMessage,
    onUndo: () {
      if (undone || !ref.mounted || removal?.isPending == false) return;
      undone = true;
      restore();
    },
  );
  unawaited(
    closeWhen?.then((_) {
      if (ref.mounted) notifications.closeUndoWindow(toast);
    }),
  );
  final reason = await toast.closed;
  if (undone ||
      reason == ToastDismissReason.action ||
      !ref.mounted ||
      removal?.isPending == false) {
    return;
  }
  try {
    // The window's own registration does not hold this back; another
    // zone's backup or restore does.
    await ActivityRegistry.instance.run(
      Activity.undo,
      commit,
      automatic: true,
      backedUp: backedUp,
    );
  } on Object catch (error, stack) {
    if (ref.mounted && removal?.isPending != false) {
      restore();
      Report.error(ref, 'removal', failureMessage, error: error, stack: stack);
    } else {
      AppLog.error('removal', 'could not commit removal', error, stack);
    }
  }
}

class DurableRemovalService {
  DurableRemovalService(this._ref);
  final Ref _ref;

  Future<void> offer({
    required String successMessage,
    required String failureMessage,
    required void Function() restore,
    required Future<void> Function() commit,
    PendingRemoval? removal,
    bool backedUp = true,
  }) => offerRemovalUndo(
    _ref,
    successMessage: successMessage,
    failureMessage: failureMessage,
    restore: restore,
    commit: commit,
    removal: removal,
    backedUp: backedUp,
  );
}

final durableRemovalServiceProvider = Provider<DurableRemovalService>(
  DurableRemovalService.new,
);

/// Removals of downloaded model packages, keyed by item id while their Undo
/// window is open: the files and their download rows, which no backup
/// carries, so the window leaves Back up and Restore available.
class DeferredItemRemovals extends Notifier<Set<String>> {
  @override
  Set<String> build() => {};

  void remove(
    String id,
    Future<void> Function(Ref) commit, {
    required String successMessage,
    required String failureMessage,
  }) {
    if (state.contains(id)) return;
    state = {...state, id};
    unawaited(
      offerRemovalUndo(
        ref,
        successMessage: successMessage,
        failureMessage: failureMessage,
        restore: () => state = {...state}..remove(id),
        commit: () async {
          await commit(ref);
          if (ref.mounted) state = {...state}..remove(id);
        },
        backedUp: false,
      ),
    );
  }
}

final deferredItemRemovalsProvider =
    NotifierProvider<DeferredItemRemovals, Set<String>>(
      DeferredItemRemovals.new,
    );

/// Detached values are merged into every intervening save. Not just delaying
/// the first save: editing another card must not accidentally commit a deletion.
/// Each [detach] is its own [PendingRemoval]: [commit] and [restore] act on that
/// attempt only, so a toast that outlives it can't settle a later removal of
/// the same item.
class PendingListRemovals<T> {
  PendingListRemovals({this.newestFirst = false});
  final bool newestFirst;

  final _pending =
      <Object, ({T value, List<Object> order, PendingRemoval removal})>{};
  final _committing = <PendingRemoval>{};
  Future<void> _commits = Future.value();

  bool contains(Object id) => _pending.containsKey(id);

  bool _owns(PendingRemoval removal) =>
      identical(_pending[removal._id]?.removal, removal);

  /// Detaches [id]'s entry, which [entries] must hold, and returns this
  /// removal attempt for its toast's [commit] and [restore].
  PendingRemoval detach(Object id, List<T> entries, Object Function(T) key) {
    final value = entries.firstWhere((e) => key(e) == id);
    final order = including(entries, key).map(key).toList();
    forget(id);
    final removal = PendingRemoval._detached(id);
    _pending[id] = (value: value, order: order, removal: removal);
    return removal;
  }

  /// Ends [id]'s pending removal without restoring it, as re-adding the item
  /// does.
  void forget(Object id) => _pending.remove(id)?.removal.end();

  /// Applies [change] to every detached value, so a change that spans the
  /// whole list, such as renumbering positions, reaches values waiting for
  /// Undo too.
  void updateDetached(T Function(T value) change) {
    for (final id in [..._pending.keys]) {
      final removal = _pending[id]!;
      _pending[id] = (
        value: change(removal.value),
        order: removal.order,
        removal: removal.removal,
      );
    }
  }

  /// Persists [removal] after the commits queued before it, if it is still
  /// pending then, and retires it. An attempt undone or re-added in the
  /// meantime is left alone, and so is a later removal of the same item.
  Future<void> commit(
    PendingRemoval removal,
    Future<void> Function() persist, {
    bool Function()? isActive,
  }) {
    final operation = _commits.then((_) async {
      if (isActive?.call() == false || !_owns(removal)) return;
      _committing.add(removal);
      try {
        await persist();
        if (_owns(removal)) forget(removal._id!);
      } finally {
        _committing.remove(removal);
      }
    });
    _commits = operation.then((_) {}, onError: (Object _) {});
    return operation;
  }

  List<T> including(List<T> entries, Object Function(T) key) {
    final result = [...entries];
    for (final entry in _pending.entries) {
      if (_committing.contains(entry.value.removal)) continue;
      if (result.any((e) => key(e) == entry.key)) continue;
      final original = entry.value.order;
      final index = original.indexOf(entry.key);
      final successors = original.skip(index + 1).toSet();
      final next = result.indexWhere((e) => successors.contains(key(e)));
      if (next >= 0) {
        result.insert(next, entry.value.value);
      } else {
        final predecessors = original.take(index).toSet();
        final previous = result.lastIndexWhere(
          (e) => predecessors.contains(key(e)),
        );
        result.insert(
          previous < 0 ? (newestFirst ? result.length : 0) : previous + 1,
          entry.value.value,
        );
      }
    }
    return result;
  }

  /// [entries] with [removal]'s value back in its original place, or
  /// [entries] as they are once that attempt is no longer pending.
  List<T> restore(
    PendingRemoval removal,
    List<T> entries,
    Object Function(T) key,
  ) {
    if (!_owns(removal)) return entries;
    final restored = including(entries, key);
    forget(removal._id!);
    return restored.where((e) => !contains(key(e))).toList();
  }
}
