import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../db/database_provider.dart';
import '../repos/session_repo.dart';
import 'attachment_store.dart';

final attachmentStoreProvider = Provider<AttachmentStore>((ref) {
  return AttachmentStore(ref.watch(appDatabaseProvider));
});

/// Deletes a chat or Workshop session and gives back the attachment
/// references its messages held, so the images and files go with it (and stay
/// only while another message still uses them).
Future<void> deleteSessionReleasing(
  SessionRepo sessions,
  AttachmentStore store,
  String sessionId,
) async {
  final ids = await sessions.attachmentIdsFor(sessionId);
  await sessions.deleteSession(sessionId);
  final cleanup = await store.releaseReferencesInTransaction(ids);
  await cleanup();
}
