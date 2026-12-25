import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/attachments/attachment_store_provider.dart';
import '../../data/repos/repos_provider.dart';
import '../../domain/entities/drawing.dart';
import 'draw_controller.dart';

/// A past Draw session for the history list: all images generated in one
/// working session, grouped like a chat conversation. Newest first.
class DrawSessionEntry {
  const DrawSessionEntry({
    required this.sessionId,
    required this.title,
    required this.imageCount,
    required this.updatedAt,
    required this.thumbnailId,
    this.prompts = const [],
  });

  final String sessionId;

  /// Session title — the first prompt of the session (like chat's title).
  final String title;

  /// Prompts from every attempt, including later edits in this session.
  final List<String> prompts;
  final int imageCount;
  final int updatedAt;

  /// Attachment id of the newest image the user has not hidden — the session
  /// thumbnail — or `''` when every image is hidden.
  final String thumbnailId;
}

/// Loads persisted [Drawing]s and groups them into Draw SESSIONS (not per
/// image), mirroring Chat's session history.
class DrawHistoryController extends AsyncNotifier<List<DrawSessionEntry>> {
  @override
  Future<List<DrawSessionEntry>> build() => _load();

  Future<List<DrawSessionEntry>> _load() async {
    final all = await ref.read(drawingsRepoProvider).all(); // newest first
    final bySession = <String, List<Drawing>>{};
    for (final d in all) {
      // Legacy rows (pre-session) have an empty sessionId; fall back to the
      // attempt id so they still group sensibly instead of collapsing into one.
      final sid = d.sessionId.isNotEmpty
          ? d.sessionId
          : (d.id.contains('.') ? d.id.substring(0, d.id.indexOf('.')) : d.id);
      bySession.putIfAbsent(sid, () => []).add(d);
    }
    final entries = <DrawSessionEntry>[];
    for (final e in bySession.entries) {
      final ds = e.value; // already newest-first from all()
      final newest = ds.first;
      final oldest = ds.last;
      entries.add(
        DrawSessionEntry(
          sessionId: e.key,
          // The written title when one exists, else the first prompt. Taken
          // from whichever row still carries it, so deleting an image cannot
          // strip a session of its name.
          title: ds
              .map((d) => d.sessionTitle)
              .firstWhere((t) => t.isNotEmpty, orElse: () => oldest.prompt),
          imageCount: ds.length,
          updatedAt: newest.createdAt,
          // A picture the user hid is not shown here either; with none left,
          // the thumbnail stays blank.
          thumbnailId:
              ds.where((d) => !d.hidden).firstOrNull?.attachmentId ?? '',
          prompts: [for (final drawing in ds) drawing.prompt],
        ),
      );
    }
    entries.sort((a, b) => b.updatedAt.compareTo(a.updatedAt)); // newest first
    return entries;
  }

  Future<void> refresh() async {
    state = AsyncData(await _load());
  }

  /// Gives a Draw session the title the user typed. The generated title is
  /// only ever written while the session has none, so this one stays.
  Future<void> renameSession(String sessionId, String title) async {
    await ref.read(drawingsRepoProvider).setSessionTitle(sessionId, title);
    await refresh();
  }

  /// Deletes an entire Draw session from history.
  Future<void> deleteSession(String sessionId) async {
    // If the deleted session is the one open on the canvas, reset to a fresh
    // canvas so the panel doesn't linger on a now-gone session.
    final draw = ref.read(drawControllerProvider.notifier);
    draw.cancelSessionWork(sessionId);
    if (draw.currentSessionId == sessionId) {
      draw.newCanvas();
    }
    final repo = ref.read(drawingsRepoProvider);
    final store = ref.read(attachmentStoreProvider);
    late Future<void> Function() cleanup;
    await repo.transaction(() async {
      final drawings = await repo.forSession(sessionId);
      await repo.deleteSession(sessionId);
      final referenceIds = <String>[];
      for (final d in drawings) {
        referenceIds.add(d.attachmentId);
        final refs = d.request['referenceIds'];
        if (refs is List) {
          referenceIds.addAll(refs.whereType<String>());
        }
        final maskId = d.request['maskId'];
        if (maskId is String) referenceIds.add(maskId);
      }
      cleanup = await store.releaseReferencesInTransaction(referenceIds);
    });
    await cleanup();
    await refresh();
  }
}

final drawHistoryProvider =
    AsyncNotifierProvider<DrawHistoryController, List<DrawSessionEntry>>(
      DrawHistoryController.new,
    );
