import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';

import 'linux_hardware_id.dart';
import 'secure_key_store.dart';

/// Linux-only, KEYLESS [SecureKeyStore]. There is no OS keyring in this design:
/// secrets live in a single `0600` file that only the owning user can read,
/// encrypted with a file key (FK) derived on the fly from stable machine
/// identity (see [LinuxHardwareId]). FK is never written anywhere.
///
/// Layout of `secure_store.enc`:
/// ```json
/// {
///   "version": 1,
///   "fpr": "<base64 SHA-256 of the hardware fingerprint>",
///   "entries": {
///     "p1.key": { "alg": "v10", "nonce": "<b64>", "ct": "<b64>", "mac": "<b64>" }
///   }
/// }
/// ```
///
/// Guarantees this store provides that the keyring store cannot:
///  - **No mid-session lock can block a read.** Reads hit the cache, then the
///    file — no D-Bus / Secret Service call is ever made.
///  - **Hardware-change awareness.** FK depends only on the STABLE primary tier
///    (machine-id + uid + app salt), so a user can always decrypt their own
///    file. A broader fingerprint (`fpr`, incl. CPU/board/NIC/disk) is stored
///    only as a change *signal*: when it differs on load, [onHardwareChanged]
///    fires so the app can ask the user to re-enter keys — entries stay
///    decryptable meanwhile, and the next successful [write] refreshes `fpr`.
///
/// A requested-but-absent key fires [onKeyMissing] once so the app can prompt
/// the user to re-enter it.
class FileSecureKeyStore
    implements EnumerableSecureKeyStore, HardwareChangeAwareKeyStore {
  FileSecureKeyStore({
    required this.resolvePath,
    LinuxHardwareId? hardwareId,
    this.onHardwareChanged,
    this.onKeyMissing,
  }) : _hw = hardwareId ?? LinuxHardwareId();

  /// Resolves the absolute path to `secure_store.enc`. Deferred (a function,
  /// not a value) because the app support dir is resolved asynchronously via
  /// path_provider, while the store is constructed synchronously in a Riverpod
  /// provider. Resolved once on first file access.
  final Future<String> Function() resolvePath;

  final LinuxHardwareId _hw;

  /// Fired at most once per instance when the stored `fpr` no longer matches
  /// the current hardware fingerprint, i.e. the machine's hardware changed.
  final void Function()? onHardwareChanged;

  /// Fired at most once per instance when a key is requested but absent from
  /// the local store. Lets the app prompt the user to
  /// re-enter their API keys (which then persist in the local encrypted file).
  final void Function()? onKeyMissing;

  static const _version = 1;
  static const _alg = 'v10';

  final _aes = AesGcm.with256bits();

  /// keyRef -> plaintext secret, this process only. Populated write-through and
  /// on decrypt; never persisted.
  final Map<String, String> _cache = {};

  /// Loaded document and cache are invalidated by writes from any instance
  /// using this path, including overlapping pre/post-restart provider scopes.
  Map<String, dynamic>? _doc;
  Future<void>? _loading;
  int _revision = -1;
  _StoreFileState? _state;
  // Coordination only: no plaintext, document or hardware-derived key is shared.
  static final _fileStates = <String, _StoreFileState>{};
  static int _temporarySequence = 0;
  bool _hardwareChangeNotified = false;
  bool _keyMissingNotified = false;

  /// Resolved once from [resolvePath] on first file access.
  String? _path;
  Future<String> _filePath() async => _path ??= await resolvePath();

  Future<_StoreFileState> _fileState() async => _state ??= _fileStates
      .putIfAbsent(await _filePath(), _StoreFileState.new);

  @override
  Future<void> write(String keyRef, String secret) => _queueWrite(() async {
    await _loadDocument();
    final fk = await _hw.deriveFileKey();
    final box = await _aes.encrypt(
      utf8.encode(secret),
      secretKey: SecretKey(fk),
    );
    final entries = _entries();
    entries[keyRef] = {
      'alg': _alg,
      'nonce': base64Encode(box.nonce),
      'ct': base64Encode(box.cipherText),
      'mac': base64Encode(box.mac.bytes),
    };
    // A successful write is also the moment to (re)stamp the current hardware
    // fingerprint, clearing any prior change signal.
    _doc!['fpr'] = await _hw.fingerprintDigest();
    await _persist();
    _cache[keyRef] = secret;
  });

  @override
  Future<String?> read(String keyRef) async {
    await _ensureLoaded();
    final cached = _cache[keyRef];
    if (cached != null) return cached;

    final entry = _entries()[keyRef];
    final revision = _revision;
    if (entry is! Map) {
      _notifyKeyMissing();
      return null;
    }

    try {
      final fk = await _hw.deriveFileKey();
      final box = SecretBox(
        base64Decode(entry['ct'] as String),
        nonce: base64Decode(entry['nonce'] as String),
        mac: Mac(base64Decode(entry['mac'] as String)),
      );
      final clear = await _aes.decrypt(box, secretKey: SecretKey(fk));
      final secret = utf8.decode(clear);
      // A concurrent restore can finish while decryption is in flight. Return
      // this read's snapshot, but never cache it over the newly written secret.
      if (_revision == revision && _state!.revision == revision) {
        _cache[keyRef] = secret;
      }
      return secret;
    } catch (_) {
      // Corrupt entry or (with hard-invalidate FK, not the default) an
      // undecryptable one. Degrade to "no key" rather than crashing a send.
      _notifyKeyMissing();
      return null;
    }
  }

  /// Fires [onKeyMissing] at most once per instance. Called when a key the app
  /// asked for isn't in the local store — the signal to prompt the user to
  /// re-enter it.
  void _notifyKeyMissing() {
    if (_keyMissingNotified) return;
    _keyMissingNotified = true;
    onKeyMissing?.call();
  }

  @override
  Future<void> delete(String keyRef) => _queueWrite(() async {
    await _loadDocument();
    final entries = _entries();
    if (entries.remove(keyRef) != null) await _persist();
    _cache.remove(keyRef);
  });

  @override
  Future<void> acknowledgeHardwareChange() => _queueWrite(() async {
    await _loadDocument();
    final fk = await _hw.deriveFileKey();
    for (final raw in _entries().values) {
      final entry = raw as Map;
      await _aes.decrypt(
        SecretBox(
          base64Decode(entry['ct'] as String),
          nonce: base64Decode(entry['nonce'] as String),
          mac: Mac(base64Decode(entry['mac'] as String)),
        ),
        secretKey: SecretKey(fk),
      );
    }
    _doc!['fpr'] = await _hw.fingerprintDigest();
    await _persist();
  });

  @override
  Future<bool> has(String keyRef) async {
    await _ensureLoaded();
    return _entries().containsKey(keyRef);
  }

  @override
  Future<Set<String>> keyRefs() async {
    await _ensureLoaded();
    return {..._entries().keys, ..._cache.keys};
  }

  // --- internals -----------------------------------------------------------

  Map<String, dynamic> _entries() =>
      (_doc!['entries'] as Map).cast<String, dynamic>();

  /// Reads + parses the file once. Also runs the hardware-change check: if the
  /// stored `fpr` differs from the current fingerprint, fire [onHardwareChanged]
  /// (once). Entries remain decryptable — this is advisory only.
  Future<void> _ensureLoaded() async {
    final state = await _fileState();
    await state.writes;
    if (_revision != state.revision) {
      _cache.clear();
      _loading = null;
      _revision = state.revision;
    }
    await (_loading ??= _load());
  }

  Future<void> _load() => _queueWrite(() async {
    try {
      final path = await _filePath();
      final parent = File(path).parent;
      await parent.create(recursive: true);
      await _chmod(parent.path, '700');
      await _loadDocument();
      await for (final entry in parent.list(followLinks: false)) {
        if (entry is File && entry.path.startsWith('$path.tmp.')) {
          if (await entry.exists()) await entry.delete();
        }
      }
      await _checkHardwareChange();
    } on Object {
      _loading = null;
      rethrow;
    }
  });

  Future<void> _loadDocument() async {
    final state = await _fileState();
    if (_revision != state.revision) _cache.clear();
    _revision = state.revision;
    final path = await _filePath();
    final file = File(path);
    List<int> bytes;
    try {
      bytes = await file.readAsBytes();
    } on FileSystemException catch (error) {
      if (error.osError?.errorCode != 2) rethrow;
      _doc = _emptyDoc();
      return;
    }
    try {
      final parsed = jsonDecode(utf8.decode(bytes));
      if (parsed is Map<String, dynamic> && parsed['entries'] is Map) {
        _doc = parsed;
      } else {
        throw const FormatException('Invalid secure store document');
      }
    } on FormatException {
      await file.rename('$path.corrupt.$pid.${_temporarySequence++}');
      _revision = ++state.revision;
      _doc = _emptyDoc();
    }
  }

  Future<void> _checkHardwareChange() async {
    final stored = _doc!['fpr'];
    if (stored is! String || stored.isEmpty) return; // nothing to compare yet
    final current = await _hw.fingerprintDigest();
    if (current != stored && !_hardwareChangeNotified) {
      _hardwareChangeNotified = true;
      onHardwareChanged?.call();
    }
  }

  Map<String, dynamic> _emptyDoc() => {
    'version': _version,
    'fpr': '',
    'entries': <String, dynamic>{},
  };

  /// Atomically writes the doc and forces `0600` perms. Writes to a temp file
  /// then renames so a crash mid-write can't truncate the store.
  Future<void> _persist() async {
    final path = await _filePath();
    final file = File(path);
    await file.parent.create(recursive: true);
    await _chmod(file.parent.path, '700');
    final tmp = File('$path.tmp.$pid.${_temporarySequence++}');
    await tmp.writeAsString(jsonEncode(_doc), flush: true);
    await _chmod(tmp.path, '600');
    await tmp.rename(path);
    _revision = ++_state!.revision;
  }

  Future<void> _queueWrite(Future<void> Function() action) async {
    final state = await _fileState();
    final previous = state.writes;
    final completed = Completer<void>();
    state.writes = completed.future;
    await previous;
    try {
      await action();
    } finally {
      completed.complete();
    }
  }

  static Future<void> _chmod(String path, String mode) async {
    final result = await Process.run('chmod', [mode, path]);
    if (result.exitCode != 0) {
      throw FileSystemException('chmod $mode failed: ${result.stderr}', path);
    }
  }
}

class _StoreFileState {
  int revision = 0;
  Future<void> writes = Future.value();
}
