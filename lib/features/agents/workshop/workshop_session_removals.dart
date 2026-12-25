import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/attachments/attachment_store_provider.dart';
import '../../../data/repos/repos_provider.dart';
import '../../../services/notification/durable_removal.dart';
import '../../../services/settings/app_localizations_provider.dart';
import 'workshop_tab.dart';

/// Shared across route-local Workshop controllers and reopened history lists.
class WorkshopSessionRemovals extends Notifier<Set<String>> {
  /// Each live Workshop's detach: it lets go of the session if it shows it
  /// and returns what Undo runs there, or null.
  final owners = <Object, Future<void Function()?> Function(String)>{};
  final _pinAttempts = <String, PendingRemoval>{};

  @override
  Set<String> build() => {};
  void unpin(String id) {
    final key = 'pin:$id';
    if (state.contains(key)) return;
    state = {...state, key};
    final removal = PendingRemoval();
    _pinAttempts[id] = removal;
    unawaited(
      offerRemovalUndo(
        ref,
        removal: removal,
        successMessage: ref.read(appLocalizationsProvider).removalItemUnpinned,
        failureMessage: ref
            .read(appLocalizationsProvider)
            .removalSessionUnpinFailed,
        restore: () => keepPinned(id),
        commit: () async {
          if (!state.contains(key)) return;
          await ref.read(sessionRepoProvider).setPinned(id, false);
          // A pin and another unpin during the write belong to that newer
          // unpin's toast, which still has to commit or undo it.
          if (removal.isPending) keepPinned(id);
        },
      ),
    );
  }

  void keepPinned(String id) {
    _pinAttempts.remove(id)?.end();
    state = {...state}..remove('pin:$id');
  }

  Future<void> remove(String id) async {
    if (state.contains(id)) return;
    state = {...state, id};
    final undos = <void Function()>[];
    for (final detach in owners.values.toList()) {
      final undo = await detach(id);
      if (undo != null) undos.add(undo);
    }
    unawaited(
      offerRemovalUndo(
        ref,
        successMessage: ref.read(appLocalizationsProvider).historyItemDeleted,
        failureMessage: ref.read(appLocalizationsProvider).removalHistoryFailed,
        restore: () {
          state = {...state}..remove(id);
          for (final undo in undos) {
            undo();
          }
        },
        commit: () async {
          await deleteSessionReleasing(
            ref.read(sessionRepoProvider),
            ref.read(attachmentStoreProvider),
            id,
          );
          // Files kept with its unsent draft go with it.
          ref.read(workshopTabProvider.notifier).dropDraft(id);
          state = {...state}..remove(id);
        },
      ),
    );
  }
}

final workshopSessionRemovalsProvider =
    NotifierProvider<WorkshopSessionRemovals, Set<String>>(
      WorkshopSessionRemovals.new,
    );
