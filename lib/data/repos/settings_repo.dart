import 'package:drift/drift.dart';

import '../../core/activity_registry.dart';
import '../attachments/attachment_references.dart';
import '../attachments/attachment_store.dart';
import '../db/database.dart' as db;

/// Global, persisted app settings backed by the [AppMeta] key-value table.
/// These apply across sessions (remembered on restart) — e.g. the Chat and
/// Draw config-bar settings. Values are stored as strings under namespaced keys.
class SettingsRepo {
  SettingsRepo(this._db);

  final db.AppDatabase _db;

  /// Set by a restore as it starts writing through this repository, and
  /// kept once it has committed, until the app scope restarts (the fresh
  /// scope has a fresh repository). What a notifier read before then is the
  /// pre-restore data: one that saves on its own when other data changes
  /// (Draw's agent and skills follow the agents) leaves storage to the
  /// restore, and the restart loads the restored values (REG-266).
  bool restored = false;

  Future<String?> _get(String key) async {
    final row = await (_db.select(
      _db.appMeta,
    )..where((m) => m.key.equals(key))).getSingleOrNull();
    return row?.value;
  }

  /// Whether a backup carries [key]: every setting except regenerable caches
  /// ([isRegenerableCache]), [retiredKeys], this device's backup receipt and
  /// last save and open folders (paths here only), chat-summary recovery
  /// checkpoints, the notification list and the notes of an open Incognito
  /// chat's pictures ([AttachmentStore.incognitoKey]), which are never saved.
  /// `ConfigService` exports exactly these (declared secrets only in the
  /// secrets section, when chosen), and only writes of these hold Back up and
  /// Restore (owner, 2026-11-08, DATA-42.4).
  static bool isBackedUp(String key) =>
      !isRegenerableCache(key) &&
      !retiredKeys.contains(key) &&
      key != 'backup.lastSuccess' &&
      key != 'files.lastSaveFolder' &&
      key != 'files.lastOpenFolder' &&
      key != AttachmentStore.incognitoKey &&
      !key.startsWith('chat.summaryRecovery.') &&
      !key.startsWith('notifications.');

  /// Settings › Network's proxy (`ProxySettingsStore`). Backed up like the
  /// other settings; a restore that would change it asks first, as for a
  /// provider's address (owner, 2026-11-26, proxy backups B).
  static const proxyPrefix = 'network.proxy.';

  /// Settings Buddy no longer reads: never backed up, and removed from this
  /// device as the app's font setting loads (UiFontFamilyNotifier).
  /// `ui.chineseFont`, the font for Chinese, went with the owner's single
  /// font picker (2026-11-14); `ocr.textLayout`, the OCR tool's Lines or
  /// Paragraphs, when its text became paragraphs only, its lines drawn on
  /// the picture (owner, 2026-11-24); `convert.fx.currencies` and its
  /// `.updatedAt`, the currency list Convert fetched from the rate sources
  /// and when, when its built-in list became the only one (owner,
  /// 2026-11-26, Currency list refresh B).
  static const retiredKeys = {
    'ui.chineseFont',
    'ocr.textLayout',
    'convert.fx.currencies',
    'convert.fx.currencies.updatedAt',
  };

  /// True when [key] holds a REGENERABLE cache — data the app re-fetches on
  /// demand. No backup carries one: it is pure bloat (~200KB today:
  /// dictionary lookups plus the FX rate history) and stale rates or
  /// definitions are worse than none.
  ///
  /// This is deliberately narrow: it must NOT catch user CONTENT that merely
  /// looks large. `translate.imageHistory` (the user's own translated images,
  /// ~119KB), `translate.history` and `scribe.history` are irreplaceable — they
  /// cannot be re-fetched from anywhere — so they stay in the export.
  static bool isRegenerableCache(String key) =>
      key.startsWith('dict.cache.') ||
      key.startsWith('convert.fx.history.cache.') ||
      key == 'convert.fxCache';

  /// Every write registers while in flight, and a write of a key a backup
  /// carries makes Back up and Restore wait for it. While one of them runs, a
  /// write from anywhere else (a background save, a toggle in another tab)
  /// waits until it ends: deferred, not lost.
  Future<void> _write(bool backedUp, Future<void> Function() write) =>
      ActivityRegistry.instance.run(
        Activity.settings,
        write,
        automatic: true,
        backedUp: backedUp,
      );

  /// In debug builds and tests, a value that names stored attachments is
  /// only written under a key [AttachmentReferences] lists: one it does not
  /// list holds pictures the launch recount takes for unused. Restores
  /// write through [setAll], unchecked: a backup's data is not this build's
  /// code.
  Future<void> _set(String key, String value) {
    assert(
      AttachmentReferences.isListedSetting(key, value),
      'Setting $key names stored attachments: list it in '
      'AttachmentReferences.settingHistories',
    );
    return _write(
      isBackedUp(key),
      () => _db
          .into(_db.appMeta)
          .insertOnConflictUpdate(
            db.AppMetaCompanion.insert(key: key, value: value),
          ),
    );
  }

  Future<void> _delete(String key) => _write(
    isBackedUp(key),
    () => (_db.delete(_db.appMeta)..where((m) => m.key.equals(key))).go(),
  );

  Future<String?> getString(String key) => _get(key);
  Future<void> setString(String key, String value) => _set(key, value);

  Future<bool?> getBool(String key) async {
    final v = await _get(key);
    return v == null ? null : v == 'true';
  }

  Future<void> setBool(String key, bool value) => _set(key, '$value');

  Future<double?> getDouble(String key) async {
    final v = await _get(key);
    return v == null ? null : double.tryParse(v);
  }

  Future<void> setDouble(String key, double value) => _set(key, '$value');

  Future<int?> getInt(String key) async {
    final v = await _get(key);
    return v == null ? null : int.tryParse(v);
  }

  Future<void> setInt(String key, int value) => _set(key, '$value');

  /// Removes a key (used to represent "unset / provider default").
  Future<void> remove(String key) => _delete(key);

  /// Removes [key] and overwrites the space its value took in the database
  /// file, where a plain delete leaves the old text readable in a freed page
  /// until the space is used again (SQLite's `secure_delete`, for this
  /// delete only): for a credential an earlier build kept here, as Weather's
  /// WAQI token on its move to the key store (owner, 2026-11-30, DOC-AB17 B).
  Future<void> removeSecret(String key) => _write(
    isBackedUp(key),
    () => _db.transaction(() async {
      final was = await _db.customSelect('PRAGMA secure_delete').getSingle();
      await _db.customStatement('PRAGMA secure_delete = ON');
      try {
        await (_db.delete(_db.appMeta)..where((m) => m.key.equals(key))).go();
      } finally {
        await _db.customStatement(
          'PRAGMA secure_delete = ${was.data.values.first}',
        );
      }
    }),
  );

  /// All key/value pairs whose key starts with [prefix]. Used for namespaced
  /// families of settings (e.g. per-fingerprint key-health marks).
  Future<Map<String, String>> entriesWithPrefix(String prefix) async {
    final rows = await (_db.select(
      _db.appMeta,
    )..where((m) => m.key.like('$prefix%'))).get();
    return {for (final r in rows) r.key: r.value};
  }

  /// Every key/value pair in the settings table. Used by backup/export so the
  /// user's full app configuration (UI prefs, default models, target language,
  /// config-bar state, …) survives a reinstall via export → import.
  Future<Map<String, String>> allEntries() async {
    final rows = await _db.select(_db.appMeta).get();
    return {for (final r in rows) r.key: r.value};
  }

  /// Writes many settings at once (used by import). Existing keys are updated.
  Future<void> setAll(Map<String, String> entries) => _write(
    entries.keys.any(isBackedUp),
    () => _db.batch((b) {
      for (final e in entries.entries) {
        b.insert(
          _db.appMeta,
          db.AppMetaCompanion.insert(key: e.key, value: e.value),
          onConflict: DoUpdate(
            (_) => db.AppMetaCompanion(value: Value(e.value)),
          ),
        );
      }
    }),
  );
}
