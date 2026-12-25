import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';

/// The 10,000 most common breached passwords, for rejecting a backup
/// passphrase that composition rules would wave through.
///
/// Held as a set of both the literal and leet-folded spellings, so a lookup is
/// one membership test rather than a transform per entry.
class CommonPasswords {
  const CommonPasswords._(this._entries);

  final Set<String> _entries;

  static CommonPasswords? _instance;
  static Future<CommonPasswords>? _loading;

  /// The list, loading it on first call. Concurrent callers share one load
  /// rather than each inflating 82 KB.
  static Future<CommonPasswords> load() {
    final ready = _instance;
    if (ready != null) return Future.value(ready);
    return _loading ??= _load();
  }

  static Future<CommonPasswords> _load() async {
    try {
      final loaded = await _read();
      _instance = loaded;
      return loaded;
    } finally {
      _loading = null;
    }
  }

  /// The loaded list, or null if [load] has not completed.
  ///
  /// Lets a synchronous validator consult the list when it is warm without
  /// forcing every caller to be async; the export path awaits [load] first.
  static CommonPasswords? get loadedOrNull => _instance;

  static Future<CommonPasswords> _read() async {
    final gz = await rootBundle.load('assets/security/common_passwords.txt.gz');
    // GZipDecoder from `archive` rather than dart:io's gzip.
    final text = utf8.decode(
      GZipDecoder().decodeBytes(
        gz.buffer.asUint8List(gz.offsetInBytes, gz.lengthInBytes),
      ),
    );
    return CommonPasswords._({
      for (final line in LineSplitter.split(text))
        if (line.isNotEmpty) line,
    });
  }

  /// Whether [candidate] is one of the listed passwords.
  ///
  /// Expects an already-lowercased string; the caller folds.
  bool contains(String candidate) => _entries.contains(candidate);

  int get length => _entries.length;

  /// Replaces the loaded list, for tests that must not touch the asset bundle.
  static void debugSetForTesting(Set<String> entries) {
    _instance = CommonPasswords._(entries);
    _loading = null;
  }

  static void debugClearForTesting() {
    _instance = null;
    _loading = null;
  }
}
