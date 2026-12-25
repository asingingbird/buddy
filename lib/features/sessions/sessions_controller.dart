import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/attachments/attachment_store_provider.dart';
import '../../data/repos/repos_provider.dart';
import '../../data/repos/session_repo.dart';
import '../chat/chat_controller.dart';

class SessionsController extends AsyncNotifier<List<SessionRow>> {
  SessionRepo get _repo => ref.read(sessionRepoProvider);
  String _query = '';
  String get query => _query;

  @override
  Future<List<SessionRow>> build() => _load();

  Future<List<SessionRow>> _load() =>
      _query.isEmpty ? _repo.allSessions() : _repo.searchSessions(_query);

  Future<void> refresh() async {
    state = const AsyncLoading();
    state = AsyncData(await _load());
  }

  Future<void> search(String query) async {
    _query = query.trim();
    state = AsyncData(await _load());
  }

  /// Gives a conversation the title the user typed. The generated title is
  /// only ever written over the provisional one, so this one stays.
  Future<void> rename(String id, String title) async {
    await _repo.updateTitle(id, title);
    state = AsyncData(await _load());
  }

  Future<void> delete(String id) async {
    final chat = ref.read(chatControllerProvider.notifier);
    // Cancel only this chat, then wait for its already-started writes before
    // deleting rows. Other chats continue and a late delta cannot recreate it.
    await chat.detachSessionForDeletion(id);
    try {
      // Releases the session's image and file attachments with it.
      await deleteSessionReleasing(
        _repo,
        ref.read(attachmentStoreProvider),
        id,
      );
    } catch (_) {
      // History lists the chat again and says the delete failed, so what is
      // said in it afterwards must be saved (CHAT-63).
      chat.cancelSessionDeletion(id);
      rethrow;
    }
    await refresh();
  }
}

final sessionsControllerProvider =
    AsyncNotifierProvider<SessionsController, List<SessionRow>>(
      SessionsController.new,
    );

/// Pending Undo deletions outlive a drawer instance, as in Call history.
class ChatPendingDeletionIds extends Notifier<Set<String>> {
  @override
  Set<String> build() => {};
  void add(String id) => state = {...state, id};
  void remove(String id) => state = {...state}..remove(id);
}

final chatPendingDeletionIdsProvider =
    NotifierProvider<ChatPendingDeletionIds, Set<String>>(
      ChatPendingDeletionIds.new,
    );
