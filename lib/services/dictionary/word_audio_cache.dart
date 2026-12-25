import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/buddy_temp_dir.dart';

/// The pronunciation recordings fetched this run, one file per URL (a word
/// and its accent), so a repeat tap plays at once with no request (owner,
/// 2026-11-26, "Recording cache" B: kept until Buddy quits).
///
/// The files are in Buddy's temp folder ([buddyTempDir]). Quitting Buddy
/// starts their deletion ([deleteAtQuit], from `QuitCleanup`), Delete all
/// data removes the folder, and a later launch's sweep clears what a quit
/// left (`scavengeBuddyTempCache`): a phone quits without notice, a crash
/// gives none, Windows may still hold a file. A download that failed, or came back empty,
/// is never kept. The cache holds at most [maxBytes] of recordings (8 MB:
/// one is about 5 to 20 KB, so several hundred words); past that the clips
/// played least recently are deleted first, never the one just fetched.
class WordAudioCache {
  WordAudioCache({
    required this.fetch,
    this.maxBytes = defaultMaxBytes,
    Future<Directory> Function()? folder,
  }) : _folder = folder ?? buddyTempDir;

  static const defaultMaxBytes = 8 * 1024 * 1024;

  /// The start of every kept recording's file name.
  static const filePrefix = 'buddy_word_audio_';

  /// Deletes this run's kept recordings from Buddy's temp folder, as Buddy
  /// quits. Makes no temp folder when the run made none; a file that cannot
  /// go now (Windows still holds it) is left for the next launch's sweep.
  static Future<void> deleteAtQuit() async {
    final root = await buddyTempDirIfMade();
    if (root == null) return;
    await for (final entry in root.list(followLinks: false)) {
      if (entry is File && p.basename(entry.path).startsWith(filePrefix)) {
        await _delete(entry);
      }
    }
  }

  /// Downloads the recording at a URL.
  final Future<List<int>> Function(String url) fetch;
  final int maxBytes;
  final Future<Directory> Function() _folder;

  /// Kept recordings, least recently played first.
  final _kept = <String, ({File file, int bytes})>{};
  final _fetching = <String, Future<File>>{};
  int _bytes = 0;
  int _names = 0;

  /// The recording at [url] as a local file, fetched only when not kept. The
  /// file stays the cache's: callers play it and never delete it. Taps on a
  /// URL while it downloads share the one request.
  Future<File> file(String url) {
    final fetching = _fetching[url];
    if (fetching != null) return fetching;
    final started = _file(url);
    _fetching[url] = started;
    return started.whenComplete(() {
      if (identical(_fetching[url], started)) _fetching.remove(url);
    });
  }

  Future<File> _file(String url) async {
    final kept = _kept.remove(url);
    if (kept != null) {
      if (await kept.file.exists()) {
        _kept[url] = kept;
        return kept.file;
      }
      // Gone with the temp folder (Delete all data): fetch it again.
      _bytes -= kept.bytes;
    }
    final bytes = await fetch(url);
    if (bytes.isEmpty) {
      throw const FormatException('empty pronunciation recording');
    }
    final dir = await _folder();
    final file = File(
      p.join(
        dir.path,
        '$filePrefix${DateTime.now().microsecondsSinceEpoch}_'
        '${_names++}.mp3',
      ),
    );
    try {
      await file.writeAsBytes(bytes, flush: true);
    } catch (_) {
      await _delete(file);
      rethrow;
    }
    _kept[url] = (file: file, bytes: bytes.length);
    _bytes += bytes.length;
    while (_bytes > maxBytes && _kept.length > 1) {
      final oldest = _kept.keys.first;
      final gone = _kept.remove(oldest)!;
      _bytes -= gone.bytes;
      unawaited(_delete(gone.file));
    }
    return file;
  }

  /// Best effort: a file still held open (a player on Windows) is swept from
  /// the temp folder at a later launch.
  static Future<void> _delete(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      // Already gone, or still open.
    }
  }
}
