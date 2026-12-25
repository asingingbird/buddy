import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Linux-only hardware identity used to key the encrypted secure-store file
/// (see [FileSecureKeyStore]). There is NO OS keyring in this design; at-rest
/// protection comes from a `0600` file encrypted with a key derived here, plus
/// a change-detection digest that lets the app notice a hardware swap and ask
/// the user to re-enter their API keys.
///
/// Two distinct outputs, deliberately keyed off DIFFERENT source tiers:
///
///  - [deriveFileKey] (FK) uses ONLY the **primary tier** — `/etc/machine-id`,
///    the user's uid, and a compiled-in app salt. These are rock-stable for a
///    given install, so FK is stable and a user can ALWAYS decrypt their own
///    file. A swapped NIC or added disk can never lock you out of your own key.
///
///  - [fingerprintDigest] (`fpr`) hashes the primary tier PLUS a **secondary
///    tier** of noisier hardware IDs (CPU, board, primary NIC MAC, root disk).
///    It is only a *change signal*: when it differs from the value stored in
///    the file, the app notifies the user "hardware changed, re-enter your key"
///    — but the entries stay decryptable via the stable FK.
///
/// The digests are combined with a position-dependent rotate-XOR fold (not a
/// flat concat) so both the identity AND the ordering of sources matter: a
/// single source flipping changes the whole accumulator, and two sources
/// swapping positions produce a different result.
class LinuxHardwareId {
  LinuxHardwareId({HardwareSources? sources, this.appSalt = _defaultAppSalt})
    : _sources = sources ?? const HardwareSources();

  final HardwareSources _sources;

  /// A compiled-in constant folded into every derivation. Kept SEPARATE from
  /// the platform APPLICATION_ID on purpose: renaming the bundle id (and thus
  /// the data-dir path) must NOT change FK and lock users out of their vault.
  final String appSalt;

  static const _defaultAppSalt = 'buddy.securestore.v10.9f3c1a';

  /// HKDF info label; bumping it (with a new `alg` tag) rotates all keys.
  static const _fkInfo = 'buddy.securestore.fk.v10';

  final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

  /// Derives the 32-byte file-encryption key (FK) from the PRIMARY tier only.
  /// Recomputed on the fly each run; never written anywhere.
  Future<List<int>> deriveFileKey() async {
    final material = await _primaryMaterial();
    final key = await _hkdf.deriveKey(
      secretKey: SecretKey(material),
      // Salt the KDF with the (stable) app salt; info binds the key version.
      nonce: utf8.encode(appSalt),
      info: utf8.encode(_fkInfo),
    );
    return key.extractBytes();
  }

  /// Base64 SHA-256 over the primary + secondary tiers. Stored in the file as
  /// the change-detection tag (`fpr`). NOT a secret — a one-way hash of
  /// public-ish machine identifiers.
  Future<String> fingerprintDigest() async {
    final primary = await _primaryMaterial();
    final secondary = await _secondaryFold();
    // Fold the secondary accumulator into the primary material at a fixed
    // trailing position so the two tiers can't collide with a reordering.
    final combined = _rotateXor(
      Uint8List.fromList(await Sha256().hash(primary).then((h) => h.bytes)),
      secondary,
      1,
    );
    final digest = await Sha256().hash(combined);
    return base64Encode(digest.bytes);
  }

  // --- source material -----------------------------------------------------

  /// PRIMARY tier bytes: machine-id ⊕ uid ⊕ appSalt, order-sensitive fold.
  Future<Uint8List> _primaryMaterial() async {
    final parts = <String>[
      await _sources.machineId() ?? '',
      _sources.uid()?.toString() ?? '',
      appSalt,
    ];
    return _foldStrings(parts);
  }

  /// SECONDARY tier accumulator over noisier hardware IDs. A missing source
  /// contributes its (empty-string) digest at its fixed index, so absence is
  /// itself part of the fingerprint but never crashes.
  Future<Uint8List> _secondaryFold() async {
    final parts = <String>[
      await _sources.cpuModel() ?? '',
      await _sources.boardId() ?? '',
      await _sources.primaryMac() ?? '',
      await _sources.rootDiskId() ?? '',
    ];
    return _foldStrings(parts);
  }

  /// SHA-256 each string, then combine with a position-dependent rotate-XOR:
  /// `acc ^= rotl(sha256(part_i), i bytes)`. Position `i` shifts each digest so
  /// identity + order both matter.
  Future<Uint8List> _foldStrings(List<String> parts) async {
    var acc = Uint8List(32);
    for (var i = 0; i < parts.length; i++) {
      final d = await Sha256().hash(utf8.encode(parts[i]));
      acc = _rotateXor(acc, Uint8List.fromList(d.bytes), i);
    }
    return acc;
  }

  /// XOR [other] (rotated right by `positions` bytes) into [acc]; returns a new
  /// 32-byte buffer. Byte-granularity rotation is enough to make position
  /// matter without pulling in bignum math.
  static Uint8List _rotateXor(Uint8List acc, Uint8List other, int positions) {
    final out = Uint8List(32);
    final shift = ((positions % 32) + 32) % 32;
    for (var j = 0; j < 32; j++) {
      final src = (j - shift + 32) % 32;
      out[j] = acc[j] ^ other[src];
    }
    return out;
  }
}

/// Reads the individual hardware identifiers. Every getter is an overridable
/// field so the fold math is unit-testable with fakes and never touches real
/// `/sys` in CI. Each reader returns null on any failure — a missing source is
/// tolerated (it contributes an empty-string digest at its fixed index).
class HardwareSources {
  // Named params map to private override fields (the public names collide with
  // the reader methods below), so initializing formals don't apply here.
  const HardwareSources({
    this.networkDirectory = '/sys/class/net',
    Future<String?> Function()? machineId,
    int? Function()? uid,
    Future<String?> Function()? cpuModel,
    Future<String?> Function()? boardId,
    Future<String?> Function()? primaryMac,
    Future<String?> Function()? rootDiskId,
  }) : _machineId = machineId, // ignore: prefer_initializing_formals
       _uid = uid, // ignore: prefer_initializing_formals
       _cpuModel = cpuModel, // ignore: prefer_initializing_formals
       _boardId = boardId, // ignore: prefer_initializing_formals
       _primaryMac = primaryMac, // ignore: prefer_initializing_formals
       _rootDiskId = rootDiskId; // ignore: prefer_initializing_formals

  final Future<String?> Function()? _machineId;
  final int? Function()? _uid;
  final Future<String?> Function()? _cpuModel;
  final Future<String?> Function()? _boardId;
  final Future<String?> Function()? _primaryMac;
  final Future<String?> Function()? _rootDiskId;
  final String networkDirectory;

  /// `/etc/machine-id` (systemd) — the primary stable machine identifier.
  Future<String?> machineId() async => _machineId != null
      ? _machineId()
      : _firstLine(await _readFile('/etc/machine-id'));

  /// Current user's uid. From the `UID` env if present, else `id -u`.
  int? uid() {
    if (_uid != null) return _uid();
    final env = Platform.environment['UID'];
    final parsed = env == null ? null : int.tryParse(env.trim());
    if (parsed != null) return parsed;
    try {
      final r = Process.runSync('id', const ['-u']);
      if (r.exitCode == 0) return int.tryParse((r.stdout as String).trim());
    } catch (_) {}
    return null;
  }

  /// First `model name` line from `/proc/cpuinfo`.
  Future<String?> cpuModel() async {
    if (_cpuModel != null) return _cpuModel();
    final text = await _readFile('/proc/cpuinfo');
    if (text == null) return null;
    for (final line in const LineSplitter().convert(text)) {
      final i = line.indexOf(':');
      if (i > 0 && line.substring(0, i).trim() == 'model name') {
        return line.substring(i + 1).trim();
      }
    }
    return null;
  }

  /// Board identity from world-readable DMI fields (serials need root, so we
  /// use vendor/product/board names — stable per machine, non-privileged).
  Future<String?> boardId() async {
    if (_boardId != null) return _boardId();
    final parts = <String>[];
    for (final f in const [
      '/sys/class/dmi/id/sys_vendor',
      '/sys/class/dmi/id/product_name',
      '/sys/class/dmi/id/board_name',
    ]) {
      final v = _firstLine(await _readFile(f));
      if (v != null && v.isNotEmpty) parts.add(v);
    }
    return parts.isEmpty ? null : parts.join('|');
  }

  /// MAC of the first real (non-loopback, non-virtual) network interface, by
  /// sorted name for determinism.
  Future<String?> primaryMac() async {
    if (_primaryMac != null) return _primaryMac();
    try {
      final dir = Directory(networkDirectory);
      if (!dir.existsSync()) return null;
      final names =
          dir
              .listSync()
              .map((e) => e.uri.pathSegments.where((s) => s.isNotEmpty).last)
              .where(_isPhysicalNic)
              .toList()
            ..sort();
      for (final name in names) {
        final device = Link('$networkDirectory/$name/device');
        if (!await device.exists()) continue;
        final resolved = await device.resolveSymbolicLinks();
        final segments = resolved.split('/');
        if (!segments.any((part) => part.startsWith('pci')) ||
            segments.any((part) => part.startsWith('usb'))) {
          continue;
        }
        final mac = _firstLine(
          await _readFile('$networkDirectory/$name/address'),
        );
        if (mac != null && mac.isNotEmpty && mac != '00:00:00:00:00:00') {
          return mac;
        }
      }
    } catch (_) {}
    return null;
  }

  /// First stable disk id under `/dev/disk/by-id` (prefer nvme/ata whole-disk
  /// entries; skip partitions and unstable dm/wwn aliases).
  Future<String?> rootDiskId() async {
    if (_rootDiskId != null) return _rootDiskId();
    try {
      final dir = Directory('/dev/disk/by-id');
      if (!dir.existsSync()) return null;
      final ids =
          dir
              .listSync()
              .map((e) => e.uri.pathSegments.where((s) => s.isNotEmpty).last)
              .where(
                (n) =>
                    !n.contains('-part') &&
                    (n.startsWith('nvme-') || n.startsWith('ata-')),
              )
              .toList()
            ..sort();
      return ids.isEmpty ? null : ids.first;
    } catch (_) {}
    return null;
  }

  static bool _isPhysicalNic(String name) {
    if (name == 'lo') return false;
    const virtualPrefixes = [
      'docker',
      'veth',
      'br-',
      'virbr',
      'tun',
      'tap',
      'wg',
      'usb',
      'enx',
      'rndis',
    ];
    return !virtualPrefixes.any(name.startsWith);
  }

  static String? _firstLine(String? text) {
    if (text == null) return null;
    final t = text.trim();
    if (t.isEmpty) return null;
    final nl = t.indexOf('\n');
    return nl < 0 ? t : t.substring(0, nl).trim();
  }

  static Future<String?> _readFile(String path) async {
    try {
      final f = File(path);
      if (!f.existsSync()) return null;
      return await f.readAsString();
    } catch (_) {
      return null;
    }
  }
}
