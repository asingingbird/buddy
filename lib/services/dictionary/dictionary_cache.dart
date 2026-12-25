import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/activity_registry.dart';
import '../../data/repos/repos_provider.dart';
import '../../features/dictionary/dictionary_entry.dart';

/// A 30-day cache for fast-path dictionary lookups (STARRED words never expire), stored as JSON in the
/// AppMeta key-value table (keyed by `dict.cache.{direction}:{word}`). Avoids
/// re-hitting Youdao for repeated lookups; stale entries are ignored and
/// overwritten. Never throws — a cache miss/parse error just returns null.
class DictionaryCache {
  DictionaryCache(this._ref) {
    // A launch sweep: it waits for a running backup or restore, then
    // registers. It deletes only cache rows no backup carries, so it doesn't
    // hold Back up or Restore (owner, 2026-11-08, DATA-42.4).
    ready = ActivityRegistry.instance.run(
      Activity.cleanup,
      pruneExpired,
      automatic: true,
      backedUp: false,
    );
  }
  final Ref _ref;
  late final Future<void> ready;

  Future<void> pruneExpired() async {
    try {
      final settings = _ref.read(settingsRepoProvider);
      final savedWords = _ref.read(savedWordsRepoProvider);
      final rows = await settings.entriesWithPrefix(_prefix);
      for (final row in rows.entries) {
        try {
          final value = jsonDecode(row.value);
          if (value is! Map<String, dynamic> || value['_at'] is! num) continue;
          final savedAt = DateTime.fromMillisecondsSinceEpoch(
            (value['_at'] as num).toInt(),
          );
          if (DateTime.now().difference(savedAt) <= _ttl) continue;
          final identity = row.key.substring(_prefix.length);
          final separator = identity.indexOf(':');
          if (separator < 0) continue;
          final direction = identity.substring(0, separator);
          final entry = value['entry'];
          final word = entry is Map && entry['word'] is String
              ? entry['word'] as String
              : identity.substring(separator + 1);
          if (await savedWords.isSaved(word, direction)) continue;
          // Do not delete a replacement written while the saved-word read awaited.
          if (await settings.getString(row.key) == row.value) {
            await settings.remove(row.key);
          }
        } catch (_) {
          continue;
        }
      }
    } catch (_) {
      // Cache maintenance must not prevent a live lookup or later cache write.
    }
  }

  // Bump [_version] whenever the parser/entry shape changes so old cached
  // entries (parsed by the previous logic) are invalidated automatically —
  // otherwise a persisted mis-parse survives across rebuilds.
  static const _version = 'v1';
  static const _prefix = 'dict.cache.$_version.';
  static const _ttl = Duration(days: 30);

  static String _key(String word, DictDirection dir) =>
      '$_prefix${dir.name}:${word.toLowerCase().trim()}';

  Future<YoudaoEntry?> get(String word, DictDirection dir) async {
    try {
      await ready;
      final raw = await _ref
          .read(settingsRepoProvider)
          .getString(_key(word, dir));
      if (raw == null) return null;
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final savedAt = DateTime.fromMillisecondsSinceEpoch(
        (map['_at'] as num).toInt(),
      );
      final entry = YoudaoEntry.fromJson(map['entry'] as Map<String, dynamic>);
      // A STARRED word never expires: the user asked to keep it, and its entry
      // carries the AI Forms & Synonyms block, which would otherwise have to be
      // re-fetched (and re-paid for) after 30 days. Un-starring restores the
      // normal TTL, measured from when it was cached — so it drops out on the
      // ordinary schedule rather than lingering forever.
      if (DateTime.now().difference(savedAt) > _ttl &&
          !await _isStarred(entry.word, dir)) {
        return null;
      }
      return entry;
    } catch (_) {
      return null;
    }
  }

  Future<bool> _isStarred(String word, DictDirection dir) async {
    try {
      return await _ref.read(savedWordsRepoProvider).isSaved(word, dir.name);
    } catch (_) {
      return false;
    }
  }

  Future<void> put(YoudaoEntry entry) async {
    try {
      await ready;
      await _ref
          .read(settingsRepoProvider)
          .setString(
            _key(entry.word, entry.direction),
            jsonEncode({
              '_at': DateTime.now().millisecondsSinceEpoch,
              'entry': entry.toJson(),
            }),
          );
    } catch (_) {
      // Caching is best-effort.
    }
  }
}

final dictionaryCacheProvider = Provider<DictionaryCache>(
  (ref) => DictionaryCache(ref),
);
