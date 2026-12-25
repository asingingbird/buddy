import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repos/repos_provider.dart';
import '../../services/notification/durable_removal.dart';
import '../../services/settings/app_localizations_provider.dart';

class SavedWordRemovals extends Notifier<Set<(String, String)>> {
  final _attempts = <(String, String), PendingRemoval>{};
  final _writes = <(String, String), Future<void>>{};
  @override
  Set<(String, String)> build() => {};

  /// Completes once the removals of this word queued for writing have landed,
  /// at once when none is. A view reads the word after it, so a star tapped
  /// during those writes shows how they left the word.
  Future<void> written(String word, String direction) =>
      _writes[(word, direction)] ?? Future.value();

  void keep(String word, String direction) {
    _attempts.remove((word, direction))?.end();
    state = {...state}..remove((word, direction));
  }

  void remove(String word, String direction) {
    final key = (word, direction);
    if (state.contains(key)) return;
    state = {...state, key};
    final removal = PendingRemoval();
    _attempts[key] = removal;
    unawaited(
      offerRemovalUndo(
        ref,
        removal: removal,
        successMessage: ref.read(appLocalizationsProvider).removalItemRemoved,
        failureMessage: ref
            .read(appLocalizationsProvider)
            .removalSavedWordFailed,
        restore: () => keep(word, direction),
        commit: () => _queue(key, removal),
      ),
    );
  }

  /// Commits [removal] after this word's commits queued before it, if it is
  /// still the word's removal then, so a stale attempt's restore lands before
  /// a later removal reads the row.
  Future<void> _queue((String, String) key, PendingRemoval removal) {
    final operation = (_writes[key] ?? Future<void>.value()).then((_) async {
      if (!ref.mounted || !identical(_attempts[key], removal)) return;
      await _commit(key, removal);
    });
    final written = operation.then((_) {}, onError: (Object _) {});
    _writes[key] = written;
    unawaited(
      written.whenComplete(() {
        if (identical(_writes[key], written)) _writes.remove(key);
      }),
    );
    return operation;
  }

  Future<void> _commit((String, String) key, PendingRemoval removal) async {
    final (word, direction) = key;
    final repo = ref.read(savedWordsRepoProvider);
    final removed = await repo.take(word, direction);
    if (removal.isPending) {
      keep(word, direction);
    } else if (removed != null) {
      // Starred again while the row was being deleted, and perhaps unstarred
      // since: put the row back as it was, so the last tap wins. A newer
      // removal's Undo still has the word to keep, and its commit, queued
      // behind this one, deletes the restored row.
      await repo.upsert(removed);
    }
  }
}

final savedWordRemovalsProvider =
    NotifierProvider<SavedWordRemovals, Set<(String, String)>>(
      SavedWordRemovals.new,
    );
