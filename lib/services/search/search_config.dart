import '../../core/remote_endpoint.dart';
import '../../data/repos/settings_repo.dart';
import '../../data/secure/secure_key_store.dart';

/// Persisted web-search configuration: the ordered list of engines to try, and
/// how many keys each engine has. The keys themselves live in [SecureKeyStore]
/// under `search.<engineId>.<index>` (never in plain settings). Fallback tries
/// engines in order, and within each engine its keys in order.
class SearchConfig {
  const SearchConfig({required this.engineOrder, required this.keyCounts});

  /// Engine ids in the order they should be tried (e.g. ['tavily','brave']).
  final List<String> engineOrder;

  /// engineId -> number of stored keys for it.
  final Map<String, int> keyCounts;

  int keyCountFor(String engineId) => keyCounts[engineId] ?? 0;
}

/// Reads/writes [SearchConfig] (order + counts in [SettingsRepo]) and the keys
/// (in [SecureKeyStore]). Provides drag-reorder + add/remove of keys per engine.
class SearchConfigRepo {
  SearchConfigRepo(this._settings, this._keys);

  final SettingsRepo _settings;
  final SecureKeyStore _keys;
  final _removedKeys = <String, Map<Object, ({int index, String key})>>{};

  Object detachKey(String engineId, int index, String key) {
    final ticket = Object();
    (_removedKeys[engineId] ??= {})[ticket] = (index: index, key: key);
    return ticket;
  }

  void restoreKey(String engineId, Object ticket) =>
      _removedKeys[engineId]?.remove(ticket);

  Future<void> commitKey(String engineId, Object ticket) async {
    final removed = _removedKeys[engineId]?[ticket];
    if (removed == null) return;
    final visible = await keysFor(engineId);
    _removedKeys[engineId]!.remove(ticket);
    try {
      await setKeys(engineId, visible);
    } catch (_) {
      _removedKeys[engineId]![ticket] = removed;
      rethrow;
    }
  }

  static const _orderKey = 'search.engineOrder';
  static String _countKey(String engineId) => 'search.$engineId.count';
  static String _baseUrlKey(String engineId) => 'search.$engineId.baseUrl';
  static String _overrideOnKey(String engineId) =>
      'search.$engineId.overrideOn';

  /// Secret keyRef for engine [engineId]'s key at [index].
  static String keyRef(String engineId, int index) => 'search.$engineId.$index';

  /// Stable base order. With no saved order, engines with usable stored keys
  /// move ahead of the others; each group's relative order stays unchanged.
  /// Exa and Parallel remain keyless fallbacks (and lead an unconfigured app).
  static const defaultEngineOrder = [
    'exa',
    'parallel',
    'perplexity',
    'tavily',
    'brave',
  ];

  /// Human labels per engine id — single source of truth shared by the settings
  /// screen and the chat search-result card. Falls back to the raw id.
  static const engineLabels = {
    'exa': 'Exa',
    'tavily': 'Tavily',
    'brave': 'Brave',
    'perplexity': 'Perplexity',
    'parallel': 'Parallel',
  };

  /// Inserts engines the saved order predates, at their default position.
  ///
  /// Relative order of the engines the user has is untouched; a newcomer lands
  /// after whichever of its default predecessors is present, so an engine the
  /// default puts first ends up first.
  static List<String> _mergeNewEngines(List<String> saved) {
    final out = List<String>.from(saved);
    for (var i = 0; i < defaultEngineOrder.length; i++) {
      final id = defaultEngineOrder[i];
      if (out.contains(id)) continue;
      // The last default-predecessor that the user actually has.
      var at = 0;
      for (final earlier in defaultEngineOrder.take(i)) {
        final k = out.indexOf(earlier);
        if (k >= 0 && k + 1 > at) at = k + 1;
      }
      out.insert(at, id);
    }
    return out;
  }

  /// Friendly display name for an engine id (e.g. 'parallel' → 'Parallel').
  static String engineLabel(String engineId) =>
      engineLabels[engineId] ?? engineId;

  Future<SearchConfig> load() async {
    final orderStr = await _settings.getString(_orderKey);
    final saved = (orderStr == null || orderStr.isEmpty)
        ? <String>[]
        : orderStr.split(',').where((s) => s.isNotEmpty).toList();
    // A saved order is the user's, and is kept — but an engine added in a
    // later release is not in it, and taking the saved list verbatim would
    // hide that engine from every existing install FOREVER, with no way to
    // reach it: the settings screen can only reorder what this returns.
    //
    // So unknown engines are merged in at their default position. A user who
    // has deliberately reordered keeps their arrangement; a new engine simply
    // appears where the default would have put it.
    final order = saved.isEmpty
        ? List<String>.from(defaultEngineOrder)
        : _mergeNewEngines(saved);
    final counts = <String, int>{};
    for (final e in order) {
      counts[e] = await _settings.getInt(_countKey(e)) ?? 0;
    }
    if (saved.isEmpty) {
      final keyed = <String>[];
      final fallback = <String>[];
      for (final engine in order) {
        try {
          ((await keysFor(engine)).isNotEmpty ? keyed : fallback).add(engine);
        } catch (_) {
          // An unreadable key is not usable for ordering. Keep the engine so
          // search can report its read failure and try the remaining fallbacks.
          fallback.add(engine);
        }
      }
      order
        ..clear()
        ..addAll(keyed)
        ..addAll(fallback);
    }
    return SearchConfig(engineOrder: order, keyCounts: counts);
  }

  Future<void> setEngineOrder(List<String> order) =>
      _settings.setString(_orderKey, order.join(','));

  /// The stored override URL text for an engine, regardless of whether the
  /// override is currently enabled. Kept even when the toggle is off so the
  /// user's typed value survives toggling. Empty/absent → no text stored.
  Future<String?> baseUrlTextFor(String engineId) =>
      _settings.getString(_baseUrlKey(engineId));

  /// Whether the override is switched ON for an engine. Off (default) → the
  /// backend uses its official endpoint even if URL text is stored.
  Future<bool> overrideEnabledFor(String engineId) async =>
      (await _settings.getBool(_overrideOnKey(engineId))) ?? false;

  Future<void> setOverrideEnabled(String engineId, bool enabled) =>
      _settings.setBool(_overrideOnKey(engineId), enabled);

  /// The EFFECTIVE override to hand the backend: the stored URL text only when
  /// the toggle is enabled AND the text is non-empty; otherwise null (→ the
  /// backend falls back to its official endpoint). [withKey] is whether the
  /// request carries one of the engine's keys: only one that doesn't may go
  /// over plain HTTP to a local network address (owner, 2026-11-29,
  /// LAN-HTTP C).
  Future<String?> baseUrlFor(String engineId, {required bool withKey}) async {
    if (!await overrideEnabledFor(engineId)) return null;
    final text = await _settings.getString(_baseUrlKey(engineId));
    if (text == null || text.trim().isEmpty) return null;
    return requireSafeRemoteEndpoint(text, withKey: withKey);
  }

  /// Persists the override URL text (does not change the enabled toggle).
  Future<void> setBaseUrl(String engineId, String? url) async {
    if (url == null || url.trim().isEmpty) {
      await _settings.remove(_baseUrlKey(engineId));
    } else {
      await _settings.setString(_baseUrlKey(engineId), url.trim());
    }
  }

  /// Returns the ordered non-empty keys for an engine.
  Future<List<String>> keysFor(String engineId) async {
    final count = await _settings.getInt(_countKey(engineId)) ?? 0;
    final out = <String>[];
    for (var i = 0; i < count; i++) {
      final ref = keyRef(engineId, i);
      // Enumeration also runs during backup and default-engine ordering;
      // stale optional slots are not a request to re-enter a credential.
      if (!await _keys.has(ref)) continue;
      final k = await _keys.read(ref);
      if (k != null && k.trim().isNotEmpty) out.add(k);
    }
    for (final removed
        in _removedKeys[engineId]?.values ?? <({int index, String key})>[]) {
      out.remove(removed.key);
    }
    return out;
  }

  /// Appends a key to an engine's ordered list.
  Future<void> addKey(String engineId, String key) async {
    final count = await _settings.getInt(_countKey(engineId)) ?? 0;
    await _keys.write(keyRef(engineId, count), key);
    await _settings.setInt(_countKey(engineId), count + 1);
  }

  /// Replaces an engine's entire ordered key list (used by add/remove/reorder).
  /// Rewrites slots 0..n-1 and clears any trailing old slots.
  Future<void> setKeys(String engineId, List<String> keys) async {
    keys = [...keys];
    for (final removed
        in _removedKeys[engineId]?.values ?? <({int index, String key})>[]) {
      keys.insert(removed.index.clamp(0, keys.length), removed.key);
    }
    final oldCount = await _settings.getInt(_countKey(engineId)) ?? 0;
    final oldSlots = [
      for (var i = 0; i < oldCount; i++)
        await _keys.has(keyRef(engineId, i))
            ? await _keys.read(keyRef(engineId, i))
            : null,
    ];
    try {
      for (var i = 0; i < keys.length; i++) {
        await _keys.write(keyRef(engineId, i), keys[i]);
      }
      for (var i = keys.length; i < oldCount; i++) {
        await _keys.delete(keyRef(engineId, i));
      }
      await _settings.setInt(_countKey(engineId), keys.length);
    } catch (_) {
      // The count still describes the old slots. Restore secrets before the
      // removal ticket is restored, so Undo and a fresh load see the same keys.
      for (var i = 0; i < oldSlots.length; i++) {
        final key = oldSlots[i];
        if (key == null) {
          await _keys.delete(keyRef(engineId, i));
        } else {
          await _keys.write(keyRef(engineId, i), key);
        }
      }
      for (var i = oldCount; i < keys.length; i++) {
        await _keys.delete(keyRef(engineId, i));
      }
      rethrow;
    }
  }
}
